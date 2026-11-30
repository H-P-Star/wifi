Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:DataDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WifiOwn'
$script:SessionPath = Join-Path $script:DataDir 'session.json'
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath = Join-Path $script:DataDir 'wifi-own.log'
$script:Session = $null
$script:Manager = $null
$script:PumpEvents = $null
$script:SensitivePassword = ''
$script:WinRtLoaded = $false
New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null
Add-Type -AssemblyName System.Security
if (-not ('WifiOwn.NativeWifi' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'NativeWifi.cs') }

function Write-WifiLog([string]$Message) {
    if ($script:SensitivePassword) { $Message = $Message.Replace($script:SensitivePassword, '[password hidden]') }
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
    if ((Test-Path $script:LogPath) -and (Get-Item $script:LogPath).Length -gt 2MB) {
        Move-Item -LiteralPath $script:LogPath -Destination ($script:LogPath + '.1') -Force
    }
    Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    if ($script:LogSink) { & $script:LogSink $line }
}
$script:LogSink = $null

function Save-JsonAtomic($Value, [string]$Path) {
    $temp = $Path + '.tmp'
    $Value | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $temp -Encoding UTF8
    Move-Item -LiteralPath $temp -Destination $Path -Force
}
function Protect-Password([string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    try { return [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect($bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)) }
    finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}
function Unprotect-Password([string]$Text) {
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Text), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    try { return [Text.Encoding]::UTF8.GetString($bytes) }
    finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}
function New-WifiPassword {
    $bytes = New-Object byte[] 15
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes); return [Convert]::ToBase64String($bytes) }
    finally { $random.Dispose() }
}
function Assert-WifiCredentials([string]$Ssid, [string]$Password) {
    $count = [Text.Encoding]::UTF8.GetByteCount($Ssid)
    if ($count -lt 1 -or $count -gt 32 -or $Ssid -match '[\x00-\x1f\x7f]') { throw 'Имя сети должно занимать 1–32 байта UTF-8 и не содержать управляющих символов.' }
    if ($Password.Length -lt 8 -or $Password.Length -gt 63 -or $Password -match '[^\x20-\x7e]') { throw 'Пароль: 8–63 символа; используй латинские буквы, цифры и знаки.' }
}
function Save-WifiPreferences($ProfileRecord, $TargetRecord, [string]$Engine, [string]$Ssid, [string]$Password) {
    Assert-WifiCredentials $Ssid $Password
    $targetId = ''
    if ($TargetRecord -and $Engine -eq 'Modern') { $targetId = $TargetRecord.Id }
    Save-JsonAtomic ([pscustomobject]@{ Ssid=$Ssid; Password=(Protect-Password $Password); Engine=$Engine; ProfileId=$ProfileRecord.Id; TargetId=$targetId }) $script:SettingsPath
}
function Initialize-WinRt {
    if ($script:WinRtLoaded) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Networking.Connectivity.NetworkInformation, Windows, ContentType=WindowsRuntime]
    $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows, ContentType=WindowsRuntime]
    $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration, Windows, ContentType=WindowsRuntime]
    $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult, Windows, ContentType=WindowsRuntime]
    $null = [Windows.Networking.NetworkOperators.TetheringWiFiBand, Windows, ContentType=WindowsRuntime]
    $null = [Windows.Foundation.Metadata.ApiInformation, Windows, ContentType=WindowsRuntime]
    if ([Windows.Foundation.Metadata.ApiInformation]::IsPropertyPresent('Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration','AuthenticationKind')) {
        $null = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind, Windows, ContentType=WindowsRuntime]
    }
    $script:WinRtLoaded = $true
}
function Wait-WinRt($Operation, [Type]$ResultType = $null, [int]$TimeoutMs = 45000) {
    $methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
    if ($null -eq $ResultType) {
        $method = $methods | Where-Object { -not $_.IsGenericMethod -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
    } else {
        $method = $methods | Where-Object { $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
        $method = $method.MakeGenericMethod($ResultType)
    }
    if ($null -eq $method) { throw 'Не найден Windows Runtime AsTask.' }
    $task = $method.Invoke($null, @($Operation))
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not $task.IsCompleted) {
        if ($script:PumpEvents) { & $script:PumpEvents }
        if ($watch.ElapsedMilliseconds -gt $TimeoutMs) {
            try { $Operation.Cancel() } catch { }
            throw 'Windows не завершила операцию за 45 секунд. Нажми «Остановить» и сохрани диагностику.'
        }
        Start-Sleep -Milliseconds 50
    }
    return $task.GetAwaiter().GetResult()
}
function Get-WifiProfiles {
    Initialize-WinRt
    $nics = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())
    foreach ($profile in [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles()) {
        if ($null -eq $profile.NetworkAdapter) { continue }
        $id = $profile.NetworkAdapter.NetworkAdapterId.ToString()
        $nic = $nics | Where-Object { $_.Id.Trim('{}') -eq $id } | Select-Object -First 1
        $name = $profile.ProfileName
        if ($nic) { $name = $nic.Name + ' — ' + $nic.Description }
        [pscustomobject]@{ Id=$id; Label=($name + ' [' + $profile.GetNetworkConnectivityLevel() + ']'); Profile=$profile }
    }
}
function Get-WifiTargets {
    Initialize-WinRt
    $null = [Windows.Devices.WiFi.WiFiAdapter, Windows, ContentType=WindowsRuntime]
    $type = [System.Collections.Generic.IReadOnlyList[Windows.Devices.WiFi.WiFiAdapter]]
    $adapters = Wait-WinRt ([Windows.Devices.WiFi.WiFiAdapter]::FindAllAdaptersAsync()) $type
    $nics = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())
    foreach ($adapter in $adapters) {
        $id = $adapter.NetworkAdapter.NetworkAdapterId.ToString()
        $nic = $nics | Where-Object { $_.Id.Trim('{}') -eq $id } | Select-Object -First 1
        $name = $id
        if ($nic) { $name = $nic.Name + ' — ' + $nic.Description }
        [pscustomobject]@{ Id=$id; Label=$name; Adapter=$adapter.NetworkAdapter }
    }
}
function New-TetheringManager($Profile, $Adapter = $null) {
    Initialize-WinRt
    if ($null -eq $Adapter) { return [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($Profile) }
    return [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($Profile, $Adapter)
}
function Save-Session { Save-JsonAtomic $script:Session $script:SessionPath }
function Get-IcsConnections {
    $sharing = New-Object -ComObject HNetCfg.HNetShare
    foreach ($connection in $sharing.EnumEveryConnection) {
        $properties = $sharing.NetConnectionProps.Invoke($connection)
        $configuration = $sharing.INetSharingConfigurationForINetConnection.Invoke($connection)
        $role = -1
        if ($configuration.SharingEnabled) { $role = [int]$configuration.SharingConnectionType }
        [pscustomobject]@{ Id=([Guid]$properties.Guid).ToString(); Name=$properties.Name; Config=$configuration; Enabled=[bool]$configuration.SharingEnabled; Role=$role }
    }
}
function Enable-LegacySharing([string]$PublicId, [string]$PrivateId) {
    if ($PublicId -eq $PrivateId) { throw 'Входящий и выходящий интерфейсы должны различаться.' }
    $connections = @(Get-IcsConnections)
    $public = $connections | Where-Object { $_.Id -eq $PublicId } | Select-Object -First 1
    $private = $connections | Where-Object { $_.Id -eq $PrivateId } | Select-Object -First 1
    if (-not $public -or -not $private) { throw 'Windows ещё не создала интерфейс Hosted Network или не нашла входящее подключение.' }
    foreach ($item in $connections) {
        if ($item.Enabled -and -not (($item.Id -eq $PublicId -and $item.Role -eq 0) -or ($item.Id -eq $PrivateId -and $item.Role -eq 1))) {
            throw ('Общий доступ уже настроен на «' + $item.Name + '». Отключи прежнюю раздачу, затем повтори запуск.')
        }
    }
    foreach ($pair in @(@($public, 0), @($private, 1))) {
        $item = $pair[0]; $role = [int]$pair[1]
        if ($item.Enabled) { continue }
        $script:Session.IcsChanges += [pscustomobject]@{ Id=$item.Id; ExpectedRole=$role }
        Save-Session # Persist intent before changing ICS; allows crash recovery.
        $item.Config.EnableSharing($role)
    }
}
function Restore-LegacySharing {
    $changes = @($script:Session.IcsChanges)
    if ($changes.Count -eq 0) { return }
    $connections = @(Get-IcsConnections)
    [Array]::Reverse($changes)
    foreach ($change in $changes) {
        $item = $connections | Where-Object { $_.Id -eq $change.Id } | Select-Object -First 1
        if (-not $item) { throw ('Для восстановления ICS подключи интерфейс ' + $change.Id) }
        if ($item.Enabled -and $item.Role -eq $change.ExpectedRole) { $item.Config.DisableSharing() }
        elseif ($item.Enabled) { throw ('Настройки ICS изменились вне программы: ' + $item.Name + '. Автоматический откат остановлен.') }
    }
}
function Get-PreviousModernConfig($Configuration) {
    $auth = $null
    if ([Windows.Foundation.Metadata.ApiInformation]::IsPropertyPresent('Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration','AuthenticationKind')) { $auth = $Configuration.AuthenticationKind.ToString() }
    return [pscustomobject]@{ Ssid=$Configuration.Ssid; Password=(Protect-Password $Configuration.Passphrase); Band=$Configuration.Band.ToString(); Auth=$auth }
}
function Stop-WifiSession {
    if (-not $script:Session) { return }
    if ($script:Session.Engine -eq 'Modern') {
        if (-not $script:Manager) {
            $profile = @(Get-WifiProfiles) | Where-Object { $_.Id -eq $script:Session.ProfileId } | Select-Object -First 1
            if (-not $profile) { throw 'Верни входящее подключение для восстановления предыдущей настройки.' }
            $target = $null
            if ($script:Session.TargetId) {
                $target = @(Get-WifiTargets) | Where-Object { $_.Id -eq $script:Session.TargetId } | Select-Object -First 1
                if (-not $target) { throw 'Верни выбранный Wi-Fi-адаптер для восстановления настройки.' }
            }
            if ($target) { $script:Manager = New-TetheringManager $profile.Profile $target.Adapter }
            else { $script:Manager = New-TetheringManager $profile.Profile }
        }
        $current = $script:Manager.GetCurrentAccessPointConfiguration()
        if ($script:Manager.TetheringOperationalState.ToString() -ne 'Off') {
            if ($current.Ssid -ne $script:Session.Ssid) { throw 'Настройки работающей точки изменены другой программой. Автоматическая остановка отменена.' }
            $result = Wait-WinRt ($script:Manager.StopTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
            if ($result.Status.ToString() -ne 'Success') { throw ('Остановка: ' + $result.Status + ' ' + $result.AdditionalErrorMessage) }
        }
        $old = $script:Session.Previous
        $configuration = New-Object Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration
        $configuration.Ssid = $old.Ssid
        $configuration.Passphrase = Unprotect-Password $old.Password
        $configuration.Band = [Enum]::Parse([Windows.Networking.NetworkOperators.TetheringWiFiBand], $old.Band)
        if ($old.Auth) { $configuration.AuthenticationKind = [Enum]::Parse([Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind], $old.Auth) }
        Wait-WinRt ($script:Manager.ConfigureAccessPointAsync($configuration))
    } else {
        [WifiOwn.NativeWifi]::Stop()
        Restore-LegacySharing
        [WifiOwn.NativeWifi]::Close()
    }
    Remove-Item -LiteralPath $script:SessionPath -Force -ErrorAction SilentlyContinue
    $script:Session = $null
    $script:Manager = $null
    Write-WifiLog 'Раздача остановлена; изменения общего доступа отменены.'
}
function Start-WifiSession($ProfileRecord, $TargetRecord, [string]$Engine, [string]$Ssid, [string]$Password) {
    Assert-WifiCredentials $Ssid $Password
    $script:SensitivePassword = $Password
    if ($script:Session -or (Test-Path $script:SessionPath)) { throw 'Сначала останови текущую раздачу или восстанови настройки после сбоя.' }
    $wlan = Get-Service WlanSvc
    if ($wlan.Status -ne 'Running') { Start-Service WlanSvc }
    if ($Engine -eq 'Modern') {
        $capability = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($ProfileRecord.Profile).ToString()
        if ($capability -ne 'Enabled') { throw ('Windows Mobile Hotspot: ' + $capability + '. При DisabledBySystemCapability этому процессу недоступен wiFiControl; попробуй Hosted Network. Политики Windows программа не изменяет.') }
        $adapter = $null
        if ($TargetRecord) { $adapter = $TargetRecord.Adapter }
        $script:Manager = New-TetheringManager $ProfileRecord.Profile $adapter
        if ($script:Manager.TetheringOperationalState.ToString() -ne 'Off') { $script:Manager = $null; throw 'Точка Windows уже работает. Сначала останови прежнюю раздачу.' }
        $previous = Get-PreviousModernConfig ($script:Manager.GetCurrentAccessPointConfiguration())
        $targetId = ''
        if ($TargetRecord) { $targetId = $TargetRecord.Id }
        $script:Session = [pscustomobject]@{ Engine='Modern'; ProfileId=$ProfileRecord.Id; TargetId=$targetId; Ssid=$Ssid; Previous=$previous; IcsChanges=@() }
    } else {
        if ([WifiOwn.NativeWifi]::Query().State -eq 2) { throw 'Hosted Network уже работает. Сначала останови прежнюю раздачу.' }
        $script:Session = [pscustomobject]@{ Engine='Legacy'; ProfileId=$ProfileRecord.Id; TargetId=''; Ssid=$Ssid; Previous=$null; IcsChanges=@() }
    }
    Save-Session
    try {
        Write-WifiLog ('Запуск ' + $Engine + '; входящий интерфейс ' + $ProfileRecord.Id)
        if ($Engine -eq 'Modern') {
            $configuration = New-Object Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration
            $configuration.Ssid = $Ssid
            $configuration.Passphrase = $Password
            $configuration.Band = [Windows.Networking.NetworkOperators.TetheringWiFiBand]::TwoPointFourGigahertz
            if ([Windows.Foundation.Metadata.ApiInformation]::IsPropertyPresent('Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration','AuthenticationKind')) {
                $null = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind, Windows, ContentType=WindowsRuntime]
                $configuration.AuthenticationKind = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
            }
            Wait-WinRt ($script:Manager.ConfigureAccessPointAsync($configuration))
            $result = Wait-WinRt ($script:Manager.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
            if ($result.Status.ToString() -ne 'Success') { throw ('Запуск: ' + $result.Status + ' ' + $result.AdditionalErrorMessage) }
            if ($script:Manager.TetheringOperationalState.ToString() -ne 'On') { throw 'Windows ещё не подтвердила состояние On.' }
        } else {
            [WifiOwn.NativeWifi]::Start($Ssid, $Password)
            $status = [WifiOwn.NativeWifi]::Query()
            if ($status.State -ne 2) { throw 'Драйвер не подтвердил запуск Hosted Network.' }
            Enable-LegacySharing $ProfileRecord.Id $status.PrivateAdapterId.ToString()
        }
        Save-WifiPreferences $ProfileRecord $TargetRecord $Engine $Ssid $Password
        Write-WifiLog 'Радио и раздача включены. Подключи телефон и проверь сайт с отключённым мобильным интернетом.'
    } catch {
        $failure = $_
        Write-WifiLog ('Ошибка запуска: ' + $failure.Exception.Message)
        try { Stop-WifiSession } catch { Write-WifiLog ('Откат требует внимания: ' + $_.Exception.Message) }
        throw $failure
    }
}
function Export-WifiDiagnostics {
    $path = Join-Path $script:DataDir ('diagnostics-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
    $parts = New-Object 'System.Collections.Generic.List[string]'
    $parts.Add('WifiOwn diagnostics ' + (Get-Date).ToString('o'))
    $parts.Add('Windows: ' + [Environment]::OSVersion.VersionString)
    $parts.Add('PowerShell: ' + $PSVersionTable.PSVersion)
    foreach ($command in @('netsh wlan show drivers', 'netsh wlan show interfaces', 'netsh wlan show hostednetwork', 'ipconfig /all', 'powercfg /requests')) {
        $parts.Add('=== ' + $command + ' ===')
        $parts.Add((& $env:ComSpec /d /c $command 2>&1 | Out-String))
    }
    try { $parts.Add((Get-Service WlanSvc, SharedAccess, icssvc | Format-Table Name,Status,StartType | Out-String)) } catch { $parts.Add($_.Exception.Message) }
    try { $parts.Add((Get-IcsConnections | Select-Object Id,Name,Enabled,Role | Format-Table | Out-String)) } catch { $parts.Add($_.Exception.Message) }
    try { $parts.Add(([WifiOwn.NativeWifi]::Query() | Format-List | Out-String)) } catch { $parts.Add($_.Exception.Message) }
    if ($script:Manager) { $parts.Add('Mobile Hotspot state=' + $script:Manager.TetheringOperationalState + '; clients=' + $script:Manager.ClientCount) }
    if (Test-Path $script:LogPath) { $parts.Add((Get-Content $script:LogPath -Tail 150 | Out-String)) }
    $text = $parts -join [Environment]::NewLine
    if ($script:SensitivePassword) { $text = $text.Replace($script:SensitivePassword, '[password hidden]') }
    Set-Content -LiteralPath $path -Value $text -Encoding UTF8
    return $path
}
