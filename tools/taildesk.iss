; TailDesk 安装脚本（Inno Setup 6）
;
; 目标：双击一次装完，所有运行文件、快捷方式、卸载项一次就位，
; 不需要用户再手工复制 DLL 或配置环境。
;
; 编译：ISCC.exe taildesk.iss

#define MyAppName "TailDesk"
; MyAppVersion 是展示用版本号（可带 -beta.1 这样的预发布后缀，也进安装包文件名）；
; VersionInfoVersion 只接受数字段，所以另给一个 MyAppVersionNumeric。
#define MyAppVersion "1.0.0-beta.4"
#define MyAppVersionNumeric "1.0.0"
#define MyAppPublisher "TailDesk"
#define MyAppExeName "taildesk.exe"
#define SourceDir "D:\taildesk\app\flutter\build\windows\x64\runner\Release"

[Setup]
; AppId 一旦发布就不能改，否则升级会被当成两个不同产品。
AppId={{8F3A2C41-7D5E-4B9A-9C21-6E4B8D1F0A37}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
; 安装包自身/桌面快捷方式用金色新图标
SetupIconFile=D:\taildesk\app\res\icon.ico
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=D:\taildesk\dist
OutputBaseFilename=TailDesk-{#MyAppVersion}-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; 装服务、写 Program Files 都需要管理员
PrivilegesRequired=admin
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
VersionInfoVersion={#MyAppVersionNumeric}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup

[Languages]
Name: "chinese"; MessagesFile: "D:\taildesk\tools\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务："
Name: "startup"; Description: "开机自动启动"; GroupDescription: "附加任务："; Flags: unchecked

[Registry]
; 程序自己有一套安装机制，会在 HKLM 下写一条同名的卸载项
; （UninstallString = "taildesk.exe --uninstall"）。不清掉的话，
; 控制面板里会同时出现两个 TailDesk。
; dontcreatekey = 只删不建，键不存在时也不会报错。
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\TailDesk"; ValueType: none; Flags: deletekey dontcreatekey
Root: HKLM; Subkey: "SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\TailDesk"; ValueType: none; Flags: deletekey dontcreatekey

[Files]
; 整个 Release 目录原样铺进去：exe / libtaildesk.dll / tailcat.dll /
; data\app.so / data\icudtl.dat / data\flutter_assets / 各插件 dll 全在内。
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon
Name: "{commonstartup}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: startup

[Run]
; 装完提示重启应用，不强制，也给"稍后"的余地
Filename: "{app}\{#MyAppExeName}"; Description: "立即启动 {#MyAppName}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; 卸载前先停服务、杀掉提权代理，否则文件被占用删不掉
Filename: "{cmd}"; Parameters: "/c sc stop TailDesk >nul 2>&1 & sc delete TailDesk >nul 2>&1"; Flags: runhidden waituntilterminated; RunOnceId: "StopService"
Filename: "{cmd}"; Parameters: "/c taskkill /F /IM RuntimeBroker_{#MyAppName}.exe >nul 2>&1 & taskkill /F /IM {#MyAppExeName} >nul 2>&1"; Flags: runhidden waituntilterminated; RunOnceId: "KillProcs"
; 程序运行期间可能又把自己那条卸载项写回来，卸载时一并清掉
Filename: "{cmd}"; Parameters: "/c reg delete ""HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\TailDesk"" /f >nul 2>&1 & reg delete ""HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\TailDesk"" /f >nul 2>&1"; Flags: runhidden waituntilterminated; RunOnceId: "CleanOwnUninstallEntry"

[UninstallDelete]
; 运行时生成的缓存与可能残留的文件
Type: filesandordirs; Name: "{app}\taildesk-data"
Type: files; Name: "{app}\RuntimeBroker_{#MyAppName}.exe"

[Code]
// 安装前若程序正在运行，提示并尝试关闭，避免覆盖文件失败
function InitializeSetup(): Boolean;
var
  ResultCode: Integer;
begin
  Result := True;
  if Exec('taskkill', '/F /IM {#MyAppExeName}', '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
  begin
    // 没在运行也是返回非 0，忽略即可
  end;
end;

// 卸载时也确保进程退出
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    Exec('taskkill', '/F /IM {#MyAppExeName}', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end;
end;
