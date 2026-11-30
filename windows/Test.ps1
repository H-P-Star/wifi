# These tests compile the native interop and check validation/rollback with mocks.
# They do not start a hotspot, change ICS, or require administrator rights.
$ErrorActionPreference = 'Stop'
foreach ($file in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1') {
    $tokens = $null; $parseErrors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw ($file.Name + ': ' + ($parseErrors | Out-String)) }
}
. (Join-Path $PSScriptRoot 'Core.ps1')
. (Join-Path $PSScriptRoot 'Desktop.ps1')
$script:DataDir = Join-Path ([IO.Path]::GetTempPath()) ('WifiOwn-Test-' + [Guid]::NewGuid())
New-Item -ItemType Directory $script:DataDir | Out-Null
$script:SessionPath = Join-Path $script:DataDir 'session.json'
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath = Join-Path $script:DataDir 'test.log'
$script:Passed = 0
function Assert-True($Condition, [string]$Message) { if (-not $Condition) { throw $Message }; $script:Passed++ }
function Assert-Rejected([scriptblock]$Operation) {
    $rejected = $false
    try { & $Operation } catch { $rejected = $true }
    Assert-True $rejected 'Expected validation failure'
}
try {
    Assert-WifiCredentials 'WiFi-Own' 'test-password-123'
    Assert-Rejected { Assert-WifiCredentials '' 'test-password-123' }
    Assert-Rejected { Assert-WifiCredentials ('я' * 17) 'test-password-123' }
    Assert-WifiCredentials ('я' * 16) 'test-password-123'
    Assert-Rejected { Assert-WifiCredentials 'WiFi-Own' 'short' }
    Assert-Rejected { Assert-WifiCredentials 'WiFi-Own' ('x' * 64) }
    Assert-Rejected { Assert-WifiCredentials 'WiFi-Own' 'пароль-тест' }
    Assert-True ([WifiOwn.NativeWifi]::StatusHeaderSize() -eq 40) 'Native WLAN status layout mismatch'
    $password = New-WifiPassword
    Assert-True ($password.Length -eq 20) 'Generated password length mismatch'
    $encrypted = Protect-Password $password
    Assert-True ((Unprotect-Password $encrypted) -eq $password) 'DPAPI roundtrip failed'
    Assert-True (-not $encrypted.Contains($password)) 'Password was not encrypted'
    $script:SensitivePassword = $password
    Write-WifiLog ('test ' + $password)
    Assert-True (-not (Get-Content $script:LogPath -Raw).Contains($password)) 'Password leaked into log'
    Assert-True ((Get-WifiStartupCommand 'C:\Apps\My Wifi\WifiOwn.exe') -eq '"C:\Apps\My Wifi\WifiOwn.exe" --tray') 'Startup path must be quoted and tray-only'
    Assert-Rejected { Get-WifiStartupCommand ('C:\' + ('x' * 260) + '\WifiOwn.exe') }
    Assert-Rejected { Get-WifiStartupCommand 'C:\bad"path\WifiOwn.exe' }
    Assert-Rejected { Start-WifiElevated 'arbitrary command' }
    Save-WifiPreferences ([pscustomobject]@{ Id='public' }) ([pscustomobject]@{ Id='wifi' }) 'Modern' 'My Wifi' $password
    $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
    Assert-True ($saved.ProfileId -eq 'public' -and $saved.TargetId -eq 'wifi') 'Elevation handoff lost the selected adapters'
    Assert-True ((Unprotect-Password $saved.Password) -eq $password) 'Elevation handoff lost credentials'
    $script:Disabled = @()
    $fakeConfig = New-Object PSObject
    $fakeConfig | Add-Member ScriptMethod DisableSharing { $script:Disabled += 'private' }
    function Get-IcsConnections {
        return @([pscustomobject]@{ Id='private'; Name='Test'; Enabled=$true; Role=1; Config=$fakeConfig },
                 [pscustomobject]@{ Id='untouched'; Name='Other'; Enabled=$true; Role=0; Config=$fakeConfig })
    }
    $script:Session = [pscustomobject]@{ IcsChanges=@([pscustomobject]@{ Id='private'; ExpectedRole=1 }) }
    Restore-LegacySharing
    Assert-True ($script:Disabled.Count -eq 1) 'Rollback touched an unrelated ICS connection'
    $script:Session.IcsChanges[0].ExpectedRole = 0
    Assert-Rejected { Restore-LegacySharing }
    function Get-IcsConnections { throw 'COM is deliberately unavailable in this test' }
    $script:Session.IcsChanges = @()
    Restore-LegacySharing
    Assert-True $true 'An empty rollback must not require ICS'
    Write-Host ('PASS: ' + $script:Passed + ' checks. Radio and ICS were not changed.') -ForegroundColor Green
} finally { Remove-Item -LiteralPath $script:DataDir -Recurse -Force }
