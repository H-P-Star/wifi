# Desktop integration is separate from the working network implementation.
function Test-WifiAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Get-WifiExecutable {
    $path = Join-Path $PSScriptRoot 'WifiOwn.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Распакуй весь архив: рядом со скриптами нужен WifiOwn.exe.' }
    return [IO.Path]::GetFullPath($path)
}
function Get-WifiStartupCommand([string]$Executable) {
    if ($Executable.Contains('"')) { throw 'Недопустимый путь к приложению.' }
    $command = '"' + $Executable + '" --tray'
    if ($command.Length -gt 260) { throw 'Для автозапуска перемести папку WifiOwn в более короткий постоянный путь.' }
    return $command
}
function Register-WifiStartup {
    $command = Get-WifiStartupCommand (Get-WifiExecutable)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Run')
    try { $key.SetValue('WifiOwn', $command, [Microsoft.Win32.RegistryValueKind]::String) }
    finally { $key.Dispose() }
    Write-WifiLog 'WifiOwn добавлена в список автозапуска Windows. При входе будет показан только значок; раздача включается вручную.'
}
function Unregister-WifiStartup {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run', $true)
    if ($key) {
        try { $key.DeleteValue('WifiOwn', $false) } finally { $key.Dispose() }
    }
    Write-WifiLog 'Запись автозапуска WifiOwn удалена.'
}
function Show-WifiStartupSettings { Start-Process 'ms-settings:startupapps' }
function Start-WifiElevated([string]$Action) {
    if ($Action -notin @('resume', 'restore', 'restore-exit')) { throw 'Неизвестное действие повышения прав.' }
    # Only an action flag crosses the command line. The password stays DPAPI-encrypted.
    Start-Process -FilePath (Get-WifiExecutable) -Verb RunAs -ArgumentList ('--' + $Action) -PassThru | Out-Null
}
