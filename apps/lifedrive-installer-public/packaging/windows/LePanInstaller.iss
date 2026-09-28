#ifndef AppVersion
  #error AppVersion must be provided to ISCC.
#endif
#ifndef SourceDir
  #error SourceDir must be provided to ISCC.
#endif
#ifndef OutputDir
  #error OutputDir must be provided to ISCC.
#endif

[Setup]
AppId={{A54048F2-81A2-489A-A4D8-107EE5368598}
AppName=LePan Setup
AppVersion={#AppVersion}
AppPublisher=Inoku
AppPublisherURL=https://github.com/cfa532/lifedrive-installer
AppSupportURL=https://github.com/cfa532/lifedrive-installer/issues
DefaultDirName={autopf}\LePan Setup
DefaultGroupName=LePan
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=LePan-Setup-windows-x64
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName=LePan Setup

[Files]
Source: "{#SourceDir}\runtime\*"; DestDir: "{app}\runtime"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#SourceDir}\package\*"; DestDir: "{app}\package"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#SourceDir}\run-setup.ps1"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Set up LePan"; Filename: "powershell.exe"; Parameters: "-NoLogo -NoProfile -ExecutionPolicy Bypass -File ""{app}\run-setup.ps1"""; WorkingDir: "{app}"
Name: "{group}\Upgrade LePan"; Filename: "powershell.exe"; Parameters: "-NoLogo -NoProfile -ExecutionPolicy Bypass -File ""{app}\run-setup.ps1"" -Upgrade"; WorkingDir: "{app}"

[Run]
Filename: "powershell.exe"; Parameters: "-NoLogo -NoProfile -ExecutionPolicy Bypass -File ""{app}\run-setup.ps1"""; WorkingDir: "{app}"; Description: "Set up LePan now"; Flags: postinstall skipifsilent waituntilterminated
