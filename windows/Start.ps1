#requires -Version 5.1
param([switch]$SelfTest, [Alias('Tray')][switch]$StartInTray, [switch]$ResumeStart, [switch]$RestoreSession, [switch]$ExitAfterRestore)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Запусти Launch.cmd: нужен встроенный Windows PowerShell 5.1.' }
if ($SelfTest) { & (Join-Path $PSScriptRoot 'Test.ps1'); exit }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$mutex = New-Object System.Threading.Mutex($false, 'Local\WifiOwn-Controller')
try { $locked = $mutex.WaitOne($(if ($ResumeStart -or $RestoreSession) { 10000 } else { 0 })) } catch [Threading.AbandonedMutexException] { $locked = $true }
if (-not $locked) { [Windows.Forms.MessageBox]::Show('WifiOwn уже запущена. Проверь значок в области уведомлений.', 'WifiOwn') | Out-Null; exit }
try {
    . (Join-Path $PSScriptRoot 'Core.ps1')
    . (Join-Path $PSScriptRoot 'Desktop.ps1')
    $script:Busy = $false
    $script:Exiting = $false
    $script:Profiles = @()
    $script:Targets = @()
    $script:TrayNotice = $false
    $script:ConnectionsLoaded = $false
    $script:SavedSettings = $null
    $script:SavedProfileFound = $false
    $script:Administrator = Test-WifiAdministrator

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'WifiOwn — своя точка доступа'
    $form.Size = New-Object System.Drawing.Size(820, 720)
    $form.MinimumSize = New-Object System.Drawing.Size(820, 720)
    $form.StartPosition = 'CenterScreen'
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $form.BackColor = [Drawing.Color]::FromArgb(247, 249, 252)
    $form.AutoScaleMode = 'Dpi'
    if ($StartInTray) { $form.Opacity = 0 }
    $form.Icon = [Drawing.SystemIcons]::Application
    try { $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon((Get-WifiExecutable)) } catch { }
    $script:PumpEvents = { [Windows.Forms.Application]::DoEvents() }

    function New-Label([string]$Text, [int]$X, [int]$Y, [int]$Width = 740) {
        $control = New-Object System.Windows.Forms.Label
        $control.Text = $Text; $control.Location = New-Object System.Drawing.Point($X, $Y)
        $control.Size = New-Object System.Drawing.Size($Width, 25)
        $form.Controls.Add($control)
        return $control
    }
    function New-Combo([int]$Y) {
        $control = New-Object System.Windows.Forms.ComboBox
        $control.Location = New-Object System.Drawing.Point(24, $Y)
        $control.Size = New-Object System.Drawing.Size(750, 28)
        $control.DropDownStyle = 'DropDownList'
        $form.Controls.Add($control)
        return $control
    }
    function New-Button([string]$Text, [int]$X, [int]$Y, [int]$Width = 170) {
        $control = New-Object System.Windows.Forms.Button
        $control.Text = $Text; $control.Location = New-Object System.Drawing.Point($X, $Y)
        $control.Size = New-Object System.Drawing.Size($Width, 36)
        $form.Controls.Add($control)
        return $control
    }
    $title = New-Label 'Твой интернет. Твоя Wi-Fi-сеть.' 24 20
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 17, [Drawing.FontStyle]::Bold)
    $title.Height = 40
    $hideButton = New-Button 'В трей' 650 25 124
    $null = New-Label 'Выбери входящее подключение, задай имя сети и включи раздачу.' 24 65
    $null = New-Label 'Подключение с интернетом' 24 104
    $profilesBox = New-Combo 130
    $null = New-Label 'Способ раздачи' 24 172
    $engineBox = New-Combo 198
    $null = $engineBox.Items.Add('Mobile Hotspot — современный API Windows')
    $null = $engineBox.Items.Add('Hosted Network — для старых Wi-Fi-драйверов')
    $engineBox.SelectedIndex = 0
    $null = New-Label 'Wi-Fi-адаптер (в Hosted Network его выбирает Windows)' 24 240
    $targetsBox = New-Combo 266
    $null = New-Label 'Имя сети' 24 310 350
    $null = New-Label 'Пароль WPA2' 410 310 350
    $ssidBox = New-Object System.Windows.Forms.TextBox
    $ssidBox.Location = New-Object System.Drawing.Point(24, 338)
    $ssidBox.Size = New-Object System.Drawing.Size(360, 28)
    $ssidBox.Text = 'WiFi-Own'
    $form.Controls.Add($ssidBox)
    $passwordBox = New-Object System.Windows.Forms.TextBox
    $passwordBox.Location = New-Object System.Drawing.Point(410, 338)
    $passwordBox.Size = New-Object System.Drawing.Size(364, 28)
    $passwordBox.UseSystemPasswordChar = $true
    $passwordBox.Text = New-WifiPassword
    $form.Controls.Add($passwordBox)
    $showPassword = New-Object System.Windows.Forms.CheckBox
    $showPassword.Location = New-Object System.Drawing.Point(410, 374)
    $showPassword.Size = New-Object System.Drawing.Size(190, 28)
    $showPassword.Text = 'Показать пароль'
    $showPassword.Add_CheckedChanged({ $passwordBox.UseSystemPasswordChar = -not $showPassword.Checked })
    $form.Controls.Add($showPassword)
    $startupButton = New-Button 'Автозапуск…' 24 374 180
    $sleepButton = New-Button 'Спящий режим' 220 374 175
    $hint = New-Label 'Mobile Hotspot: 2,4 ГГц. Hosted Network: диапазон выбирает драйвер.' 24 410
    $hint.ForeColor = [Drawing.Color]::DimGray
    $start = New-Button 'Включить' 24 446
    $start.BackColor = [Drawing.Color]::FromArgb(25, 96, 220)
    $start.ForeColor = [Drawing.Color]::White
    $start.FlatStyle = 'Flat'
    $stop = New-Button 'Остановить' 204 446
    $refresh = New-Button 'Обновить список' 384 446
    $diagnostics = New-Button 'Диагностика' 564 446 210
    $stateLabel = New-Label 'Раздача выключена' 24 496
    $stateLabel.Font = New-Object System.Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
    $logBox = New-Object System.Windows.Forms.TextBox
    $logBox.Location = New-Object System.Drawing.Point(24, 531)
    $logBox.Size = New-Object System.Drawing.Size(750, 130)
    $logBox.Multiline = $true; $logBox.ScrollBars = 'Vertical'; $logBox.ReadOnly = $true
    $logBox.BackColor = [Drawing.Color]::White
    $logBox.Anchor = 'Top, Bottom, Left, Right'
    $form.Controls.Add($logBox)
    $script:LogSink = { param($Line) $logBox.AppendText($Line + [Environment]::NewLine) }

    $trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $openItem = $trayMenu.Items.Add('Открыть WifiOwn')
    $trayStartItem = $trayMenu.Items.Add('Включить раздачу')
    $trayStopItem = $trayMenu.Items.Add('Остановить раздачу')
    $traySleepItem = $trayMenu.Items.Add('Спящий режим')
    $null = $trayMenu.Items.Add('-')
    $exitItem = $trayMenu.Items.Add('Остановить и выйти')
    $tray = New-Object System.Windows.Forms.NotifyIcon
    $tray.Icon = $form.Icon
    $tray.Text = 'WifiOwn'; $tray.ContextMenuStrip = $trayMenu; $tray.Visible = $true
    $openWindow = {
        $form.WindowState = 'Normal'
        $form.Show()
        $form.Activate()
        if (-not $script:ConnectionsLoaded -and -not $script:Busy) { Invoke-UiOperation { Refresh-Connections } }
    }
    $openItem.Add_Click($openWindow); $tray.Add_DoubleClick($openWindow)
    $startupMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $startupAdd = $startupMenu.Items.Add('Добавить WifiOwn в автозапуск Windows')
    $startupRemove = $startupMenu.Items.Add('Убрать WifiOwn из автозапуска')
    $startupSettings = $startupMenu.Items.Add('Настройки автозапуска Windows')
    $startupButton.Add_Click({ $startupMenu.Show($startupButton, 0, $startupButton.Height) })
    $startupAdd.Add_Click({ Invoke-UiOperation { Register-WifiStartup; Show-WifiStartupSettings } })
    $startupRemove.Add_Click({ Invoke-UiOperation { Unregister-WifiStartup } })
    $startupSettings.Add_Click({ Invoke-UiOperation { Show-WifiStartupSettings } })

    function Update-Controls {
        $running = $null -ne $script:Session
        foreach ($control in @($profilesBox, $engineBox, $ssidBox, $passwordBox, $refresh)) { $control.Enabled = -not ($script:Busy -or $running) }
        $targetsBox.Enabled = -not ($script:Busy -or $running) -and $engineBox.SelectedIndex -eq 0
        $start.Enabled = -not ($script:Busy -or $running) -and $profilesBox.SelectedIndex -ge 0
        $stop.Enabled = -not $script:Busy -and $running
        $diagnostics.Enabled = -not $script:Busy
        $exitItem.Enabled = -not $script:Busy
        $startupButton.Enabled = -not $script:Busy
        $sleepButton.Enabled = -not $script:Busy
        $traySleepItem.Enabled = $sleepButton.Enabled
        $trayStartItem.Enabled = $start.Enabled
        # A deferred tray startup has not enumerated connections yet.
        if (-not $script:ConnectionsLoaded -and -not ($script:Busy -or $running)) { $trayStartItem.Enabled = $true }
        $trayStopItem.Enabled = $stop.Enabled
    }
    function Invoke-UiOperation([scriptblock]$Action) {
        if ($script:Busy) { return }
        $script:Busy = $true; Update-Controls
        try { & $Action }
        catch {
            Write-WifiLog $_.Exception.Message
            $stateLabel.Text = 'Операция не завершилась — смотри журнал'
        }
        finally { $script:Busy = $false; if (-not $script:Exiting) { Update-Controls } }
    }
    function Refresh-Connections {
        $profilesBox.Items.Clear()
        $script:Profiles = @(Get-WifiProfiles)
        foreach ($profile in $script:Profiles) { $null = $profilesBox.Items.Add($profile.Label) }
        if ($script:Profiles.Count -gt 0) { $profilesBox.SelectedIndex = 0 }
        $targetsBox.Items.Clear()
        $null = $targetsBox.Items.Add('Автоматически — выбор Windows')
        $script:Targets = @()
        try {
            $script:Targets = @(Get-WifiTargets)
            foreach ($target in $script:Targets) { $null = $targetsBox.Items.Add($target.Label) }
        } catch { Write-WifiLog ('Список Wi-Fi-адаптеров недоступен: ' + $_.Exception.Message + '. Можно оставить автоматический выбор или использовать Hosted Network.') }
        $targetsBox.SelectedIndex = 0
        if ($script:Targets.Count -eq 1) { $targetsBox.SelectedIndex = 1 }
        $script:SavedProfileFound = $false
        if ($script:SavedSettings) {
            for ($i = 0; $i -lt $script:Profiles.Count; $i++) {
                if ($script:Profiles[$i].Id -eq $script:SavedSettings.ProfileId) { $profilesBox.SelectedIndex = $i; $script:SavedProfileFound = $true; break }
            }
            $targetsBox.SelectedIndex = 0
            if ($script:SavedSettings.PSObject.Properties['TargetId'] -and $script:SavedSettings.TargetId) {
                for ($i = 0; $i -lt $script:Targets.Count; $i++) {
                    if ($script:Targets[$i].Id -eq $script:SavedSettings.TargetId) { $targetsBox.SelectedIndex = $i + 1; break }
                }
            }
        }
        $script:ConnectionsLoaded = $true
        if ($script:Profiles.Count -eq 0) { Write-WifiLog 'Не найдено подключений. Проверь Ethernet и авторизацию Windows.' }
    }
    function Update-RadioStatus {
        if ($script:Busy -or -not $script:Session) { return }
        try {
            if ($script:Session.Engine -eq 'Modern' -and $script:Manager) {
                $stateLabel.Text = 'Mobile Hotspot: ' + $script:Manager.TetheringOperationalState + ' • клиентов: ' + $script:Manager.ClientCount
            } elseif ($script:Session.Engine -eq 'Legacy') {
                $status = [WifiOwn.NativeWifi]::Query()
                $stateLabel.Text = 'Hosted Network: ' + @('недоступен', 'ожидание', 'работает')[$status.State] + ' • клиентов: ' + $status.Clients
            } else { $stateLabel.Text = 'Есть незавершённая сессия — нажми «Остановить»' }
        } catch { $stateLabel.Text = 'Состояние недоступно. Сохрани диагностику.' }
    }
    $engineBox.Add_SelectedIndexChanged({ Update-Controls })
    function Invoke-StartSharing {
        if ($profilesBox.SelectedIndex -lt 0) { throw 'Выбери подключение с интернетом.' }
        $target = $null
        if ($targetsBox.SelectedIndex -gt 0) { $target = $script:Targets[$targetsBox.SelectedIndex - 1] }
        $engine = @('Modern', 'Legacy')[$engineBox.SelectedIndex]
        if (-not $script:Administrator) {
            Save-WifiPreferences $script:Profiles[$profilesBox.SelectedIndex] $target $engine $ssidBox.Text $passwordBox.Text
            Start-WifiElevated 'resume'
            $script:Exiting = $true; $form.Close()
            return
        }
        Start-WifiSession $script:Profiles[$profilesBox.SelectedIndex] $target $engine $ssidBox.Text $passwordBox.Text
        $stateLabel.Text = 'Раздача включена — подключи телефон к ' + $ssidBox.Text
    }
    function Invoke-StopSharing {
        if ($script:Session -and -not $script:Administrator) {
            Start-WifiElevated 'restore'
            $script:Exiting = $true; $form.Close()
            return
        }
        Stop-WifiSession; $stateLabel.Text = 'Раздача выключена'
    }
    $start.Add_Click({ Invoke-UiOperation { Invoke-StartSharing } })
    $stop.Add_Click({ Invoke-UiOperation { Invoke-StopSharing } })
    $trayStartItem.Add_Click({ & $openWindow; if (-not $script:Busy) { $start.PerformClick() } })
    $trayStopItem.Add_Click({ Invoke-UiOperation { Invoke-StopSharing } })
    $sleepAction = { Invoke-UiOperation {
        if ($script:Session -and -not $script:Administrator) {
            throw 'Сначала нажми «Остановить», чтобы восстановить настройки прошлой сессии с правами администратора.'
        }
        Stop-WifiSession
        $stateLabel.Text = 'Раздача выключена'
        Write-WifiLog 'WifiOwn запрашивает спящий режим Windows.'
        if (-not [Windows.Forms.Application]::SetSuspendState([Windows.Forms.PowerState]::Suspend, $false, $false)) {
            throw 'Windows не приняла запрос на сон. Сохрани диагностику с выводом powercfg /requests.'
        }
    } }
    $sleepButton.Add_Click($sleepAction)
    $traySleepItem.Add_Click($sleepAction)
    $refresh.Add_Click({ Invoke-UiOperation { Refresh-Connections } })
    $diagnostics.Add_Click({ Invoke-UiOperation {
        $path = Export-WifiDiagnostics
        Write-WifiLog ('Диагностика сохранена: ' + $path)
        Start-Process explorer.exe -ArgumentList ('/select,"' + $path + '"')
    } })
    $exitItem.Add_Click({ Invoke-UiOperation {
        if ($script:Session -and -not $script:Administrator) {
            Start-WifiElevated 'restore-exit'
            $script:Exiting = $true; $form.Close()
            return
        }
        Stop-WifiSession
        $script:Exiting = $true
        $form.Close()
    } })
    function Hide-WifiWindow {
        if (-not $form.Visible) { return }
        $form.Hide()
        $form.WindowState = 'Normal'
        if (-not $script:TrayNotice -and -not $StartInTray) {
            $tray.ShowBalloonTip(4000, 'WifiOwn в области уведомлений', 'Двойной щелчок открывает окно. Выход — через меню значка.', [Windows.Forms.ToolTipIcon]::Info)
            $script:TrayNotice = $true
        }
    }
    $hideButton.Add_Click({ Hide-WifiWindow })
    $form.Add_Resize({ if ($form.WindowState -eq 'Minimized') { Hide-WifiWindow } })
    $form.Add_FormClosing({ param($Sender, $EventArgs)
        if ($script:Exiting) { return }
        if ($script:Busy) { $EventArgs.Cancel = $true; return }
        if ($EventArgs.CloseReason -eq 'UserClosing') {
            $EventArgs.Cancel = $true; Hide-WifiWindow
        } elseif ($script:Session -and $script:Administrator) {
            try { Stop-WifiSession } catch { Write-WifiLog ('При завершении Windows: ' + $_.Exception.Message) }
        }
    })
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 3000
    $timer.Add_Tick({ Update-RadioStatus })
    $form.Add_Shown({ Invoke-UiOperation {
        if ($StartInTray) { $form.Hide(); $form.Opacity = 1 }
        Write-WifiLog 'WifiOwn запущена. Раздача включается вручную; крестик и сворачивание убирают окно в трей.'
        if (Test-Path $script:SessionPath) {
            $script:Session = Get-Content -LiteralPath $script:SessionPath -Raw | ConvertFrom-Json
            $stateLabel.Text = 'Обнаружена незавершённая сессия — нажми «Остановить» для восстановления'
            Write-WifiLog 'Найдена запись прошлой сессии. Восстановление доступно кнопкой «Остановить».'
        }
        if (Test-Path $script:SettingsPath) {
            try {
                $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
                $ssidBox.Text = $saved.Ssid
                $passwordBox.Text = Unprotect-Password $saved.Password
                $script:SensitivePassword = $passwordBox.Text
                $engineBox.SelectedIndex = [int]($saved.Engine -eq 'Legacy')
                $script:SavedSettings = $saved
            } catch { Write-WifiLog ('Не удалось загрузить сохранённые настройки: ' + $_.Exception.Message) }
        }
        if (-not $StartInTray) { Refresh-Connections }
        if ($ResumeStart) {
            if (-not $script:Administrator -or -not $script:SavedSettings -or -not $script:SavedProfileFound) {
                throw 'Не удалось восстановить выбранное подключение после запроса UAC. Используй ту же учётную запись Windows и проверь Ethernet.'
            }
            Invoke-StartSharing
        }
        if ($RestoreSession) {
            if (-not $script:Administrator) { throw 'Для восстановления предыдущей сессии нужны права администратора.' }
            Stop-WifiSession
            if ($ExitAfterRestore) { $script:Exiting = $true; $form.Close(); return }
        }
    } })
    Update-Controls
    $timer.Start()
    [Windows.Forms.Application]::Run($form)
} catch {
    [Windows.Forms.MessageBox]::Show($_.Exception.ToString(), 'Ошибка запуска WifiOwn', 'OK', 'Error') | Out-Null
    throw
} finally {
    if (Get-Variable timer -ErrorAction SilentlyContinue) { $timer.Dispose() }
    if (Get-Variable tray -ErrorAction SilentlyContinue) { $tray.Visible = $false; $tray.Dispose() }
    if ('WifiOwn.NativeWifi' -as [type]) { [WifiOwn.NativeWifi]::Close() }
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
