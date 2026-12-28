; 番剧库 Windows 安装包（Inno Setup 6）
; 请通过 tool\build_installer.ps1 生成：会先以公开模式构建并校验产物不含本机凭据，
; 再编译此脚本。输出：<repo>/dist/anime-library-windows-x64-setup-2.0.0.exe
; 直接运行 ISCC 前也必须完成公开构建（Release 目录存在 .public_build_ok 标记），
; 避免把含 S3 / 弹弹play账号的个人配置构建打进安装包。

#if !FileExists("..\build\windows\x64\runner\Release\.public_build_ok")
  #error "Public build marker missing. Run tool\build_installer.ps1 (public build) before compiling the installer."
#endif

#define MyAppName "番剧库"
#define MyAppVersion "2.0.0"
#define MyAppExeName "番剧库.exe"

[Setup]
AppId={{8E4B2F0A-6C3D-4F7B-9A51-2D7C9E6B1A20}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
DefaultDirName={autopf}\AnimeLibrary
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\dist
OutputBaseFilename=anime-library-windows-x64-setup-{#MyAppVersion}
SetupIconFile=..\assets\brand\app_icon.ico
UninstallDisplayIcon={app}\app\{#MyAppExeName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
VersionInfoVersion=2.0.0.0
VersionInfoProductName={#MyAppName}
VersionInfoDescription={#MyAppName} 安装程序

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional icons:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}\app"; Excludes: "anime_library.exe,anime_library.pdb,anime_library.exp,anime_library.lib,.public_build_ok,.personal_build"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\build\windows\x64\runner\Release\anime_library.exe"; DestDir: "{app}\app"; DestName: "{#MyAppExeName}"; Flags: ignoreversion
Source: "..\..\mpv\anime_library_bridge.lua"; DestDir: "{app}\mpv"; Flags: ignoreversion
Source: "..\..\使用说明.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\README.md"; DestDir: "{app}"; Flags: ignoreversion

[Dirs]
Name: "{app}\data"
Name: "{app}\covers"

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\app\{#MyAppExeName}"; WorkingDir: "{app}\app"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\app\{#MyAppExeName}"; WorkingDir: "{app}\app"; Tasks: desktopicon

[Run]
Filename: "{app}\app\{#MyAppExeName}"; WorkingDir: "{app}\app"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent
