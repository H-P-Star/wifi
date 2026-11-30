; Requires Inno Setup 6.
#ifndef BuildDir
  #error Specify /DBuildDir pointing to the CMake build directory.
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

[Setup]
AppId=WifiOwn.Desktop
AppName=WifiOwn
AppVersion=3.0.0
DefaultDirName={localappdata}\Programs\WifiOwn Desktop
DefaultGroupName=WifiOwn
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
AppMutex=Local\WifiOwn-Controller
CloseApplications=no
UninstallDisplayIcon={app}\WifiOwn.exe
SetupIconFile={#BuildDir}\WifiOwn.ico
OutputDir={#OutputDir}
OutputBaseFilename=WifiOwn-Setup-x64
WizardStyle=modern
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked
Name: "startup"; Description: "{cm:StartupDescription}"; Flags: unchecked

[CustomMessages]
russian.StartupDescription=Показывать значок WifiOwn после входа в Windows
english.StartupDescription=Show WifiOwn in the notification area when signing in

[Files]
Source: "{#BuildDir}\Release\WifiOwn.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\WifiOwn"; Filename: "{app}\WifiOwn.exe"
Name: "{autodesktop}\WifiOwn"; Filename: "{app}\WifiOwn.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "WifiOwnDesktop"; ValueData: """{app}\WifiOwn.exe"" --tray"; Flags: uninsdeletevalue; Tasks: startup
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "WifiOwnDesktop"; Flags: deletevalue; Tasks: not startup

[Run]
Filename: "{app}\WifiOwn.exe"; Description: "{cm:LaunchProgram,WifiOwn}"; Flags: nowait postinstall skipifsilent
