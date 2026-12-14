; XCross Studio installer for Windows (Inno Setup 6). Packs the portable folder
; built by `dart run tool/package.dart` (dist\xcross-studio-windows-x64).
;
;   iscc /DAppVersion=0.1.0 [/DAppName="Product Name"] apps\studio\installer\windows\xcross-studio.iss
;
; AppName is the user-visible product name: pass the same value given to
;
; Per-user installation. The app opens after setup for email sign-in.
; The xcross engine is installed separately by the app.

#ifndef AppVersion
  #define AppVersion "0.1.0-dev"
#endif
#ifndef AppName
  #define AppName "XEasy Studio"
#endif
; The app's exe: tool/package.dart names it after the product.
#ifndef AppExe
  #define AppExe AppName + ".exe"
#endif
#define Root "..\..\..\.."
#ifndef SourceDir
  #define SourceDir Root + "\dist\XEasyStudio-payload"
#endif
#ifndef InstallerDir
  #define InstallerDir Root + "\dist"
#endif

[Setup]
AppId={{6E1A0F5C-3B7D-4E59-9C1A-58D0B7C4E2A1}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppName}
DefaultDirName={localappdata}\Programs\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; NOTICE.txt: Studio is commercial; the separately installed xcross engine is AGPL.
InfoBeforeFile={#SourceDir}\NOTICE.txt
OutputDir={#InstallerDir}
OutputBaseFilename=XEasyStudio-Setup
SetupIconFile={#Root}\apps\studio\windows\runner\resources\app_icon.ico
MinVersion=10.0
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest

UninstallDisplayIcon={app}\{#AppExe}

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
; On by default, and only offered when Android Studio is installed. Per-user
; (HKCU), so no administrator rights; setup's uninstaller removes it again.
Name: "androidmenu"; Description: "Add ""Open with Android Studio"" to the folder right-click menu"; Check: AndroidStudioInstalled

[Files]
; The same menu entry as a registry file, for people who want it by hand
; (it writes the machine-wide key, so it needs administrator rights).
Source: "assets\add-android-studio.reg"; DestDir: "{app}\assets"; Flags: ignoreversion
Source: "{#SourceDir}\{#AppExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "{#AppExe},xcross_studio.exe,XEasyStudio.exe,xeasy_studio.exe"; Flags: recursesubdirs createallsubdirs ignoreversion

[InstallDelete]
; The app's exe under its older names, if an older version installed it here.
Type: files; Name: "{app}\xcross_studio.exe"
Type: files; Name: "{app}\XEasyStudio.exe"
Type: files; Name: "{app}\xeasy_studio.exe"

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; "Open with Android Studio" on a folder and on a folder's empty background. A
; key of our own (not "AndroidStudio") so Android Studio's own entry is never
; changed; the program is wherever Android Studio is installed on this PC.
Root: HKCU; Subkey: "Software\Classes\Directory\shell\XEasyAndroidStudio"; ValueType: string; ValueData: "Open with Android Studio"; Flags: uninsdeletekey; Tasks: androidmenu
Root: HKCU; Subkey: "Software\Classes\Directory\shell\XEasyAndroidStudio"; ValueType: string; ValueName: "Icon"; ValueData: """{code:AndroidStudioExe}"",0"; Tasks: androidmenu
Root: HKCU; Subkey: "Software\Classes\Directory\shell\XEasyAndroidStudio\command"; ValueType: string; ValueData: """{code:AndroidStudioExe}"" ""%1"""; Tasks: androidmenu
Root: HKCU; Subkey: "Software\Classes\Directory\Background\shell\XEasyAndroidStudio"; ValueType: string; ValueData: "Open with Android Studio"; Flags: uninsdeletekey; Tasks: androidmenu
Root: HKCU; Subkey: "Software\Classes\Directory\Background\shell\XEasyAndroidStudio"; ValueType: string; ValueName: "Icon"; ValueData: """{code:AndroidStudioExe}"",0"; Tasks: androidmenu
Root: HKCU; Subkey: "Software\Classes\Directory\Background\shell\XEasyAndroidStudio\command"; ValueType: string; ValueData: """{code:AndroidStudioExe}"" ""%V"""; Tasks: androidmenu

[Code]
{ Where Android Studio's program is: the JetBrains Toolbox / per-user place or the
  default machine-wide one. Empty when it is not installed. }
function AndroidStudioExe(Param: String): String;
var
  Candidate: String;
begin
  Result := '';
  Candidate := ExpandConstant('{localappdata}\Programs\Android Studio\bin\studio64.exe');
  if FileExists(Candidate) then
  begin
    Result := Candidate;
    Exit;
  end;
  Candidate := ExpandConstant('{commonpf64}\Android\Android Studio\bin\studio64.exe');
  if FileExists(Candidate) then
    Result := Candidate;
end;

function AndroidStudioInstalled: Boolean;
begin
  Result := AndroidStudioExe('') <> '';
end;

[Run]
Filename: "{app}\{#AppExe}"; Description: "Open {#AppName} to sign in with email"; Flags: nowait skipifsilent
; spec 045: "Update XEasy Studio" runs this installer with /SILENT after the
; app closed; open the app again when the update is in.
Filename: "{app}\{#AppExe}"; Flags: nowait; Check: WizardSilent

[Messages]
FinishedHeadingLabel=Ready to sign in
FinishedLabel={#AppName} is installed. The app will open so you can sign in with your email and the 6-digit code sent to you. An internet connection is required.
