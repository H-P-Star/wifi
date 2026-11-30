$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build/wifiown-ninja'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) {
    throw 'Visual Studio with the MSVC x64 C++ tools was not found.'
}
& (Join-Path $vs 'Common7/Tools/Launch-VsDevShell.ps1') -Arch amd64 -HostArch amd64 -SkipAutomaticLocation

$sdk = "$env:WindowsSDKVersion".TrimEnd('\', '/')
if (-not $sdk -or ([version]$sdk -lt [version]'10.0.26100.0')) {
    throw "Windows SDK 10.0.26100.0 or newer is required. Selected SDK: '$sdk'."
}
Write-Host "Visual Studio: $vs"
Write-Host "Windows SDK: $sdk"
& cmake -S $PSScriptRoot -B $build -G 'Ninja Multi-Config'
if ($LASTEXITCODE -ne 0) { throw "CMake configure failed ($LASTEXITCODE)." }
& cmake --build $build --config Release
if ($LASTEXITCODE -ne 0) { throw "CMake build failed ($LASTEXITCODE)." }
