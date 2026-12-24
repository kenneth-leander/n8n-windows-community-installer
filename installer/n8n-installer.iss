; ---------------------------------------------------------------------------
; n8n Windows Community Installer
;
; One installer, four install options for n8n on Windows: Docker, npm folder
; install, npm global install and WSL2. Unofficial community project, not
; affiliated with n8n GmbH.
;
; Build:  ISCC.exe installer\n8n-installer.iss [/DAppVersion=0.3.0]
; See installer\README.md for the full build and test notes.
; ---------------------------------------------------------------------------

#ifndef AppVersion
  #define AppVersion "0.3.2-dev"
#endif
; Numeric form for the file properties (digits and dots only).
#ifndef AppVersionNumeric
  #define AppVersionNumeric "0.3.2.0"
#endif

#define AppName       "n8n"
#define AppPublisher  "kenneth-leander (unofficial community project)"
#define AppUrl        "https://github.com/kenneth-leander/n8n-windows-community-installer"
; The part of the README that says how to update. n8n's own update message opens it, and "Update n8n" in the Start menu when Setup could not be copied.
#define UpdateUrl     AppUrl + "#update-n8n"
#define DownloadUrl   AppUrl + "/releases/latest/download/n8n-Windows-Community-Installer.exe"
; Only one Setup runs at a time: Windows knows it by this name.
#define MutexName     "n8nCommunityInstallerSetup"

[Setup]
; The AppId ends in a short code worked out from the install folder, so every
; folder gets its own entry in Apps & features and can be removed on its own.
AppId={{3E8EFF73-81C1-46E7-B2C0-1D0164C986A5}-{code:GetInstanceId}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}/issues
AppUpdatesURL={#AppUrl}/releases
VersionInfoVersion={#AppVersionNumeric}
VersionInfoDescription=n8n Windows Community Installer
VersionInfoCompany={#AppPublisher}
VersionInfoProductName=n8n Windows Community Installer
VersionInfoProductVersion={#AppVersionNumeric}
VersionInfoTextVersion={#AppVersion}
VersionInfoProductTextVersion={#AppVersion}

; Per-user install: no administrator prompt. The one step that needs one
; (installing Node.js for everybody) asks for it on its own.
PrivilegesRequired=lowest
DefaultDirName={autopf}\n8n
UsePreviousAppDir=no
UsePreviousLanguage=no
UsePreviousTasks=no
DisableProgramGroupPage=yes
DisableWelcomePage=no
DisableDirPage=no
DirExistsWarning=no
AppendDefaultDirName=no
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
SetupMutex={#MutexName}
CloseApplications=no
RestartApplications=no
ChangesEnvironment=yes

; Looks
WizardStyle=modern dynamic
WizardSizePercent=135,125
WizardImageFile=assets\wizard-side.bmp
WizardSmallImageFile=assets\wizard-small.png
; Windows in dark mode: the same pictures (without these the wizard shows the stock Setup picture instead)
WizardImageFileDynamicDark=assets\wizard-side.bmp
WizardSmallImageFileDynamicDark=assets\wizard-small.png
SetupIconFile=assets\n8n.ico
UninstallDisplayIcon={app}\n8n.ico
UninstallDisplayName={code:GetUninstallDisplayName}

; Output
OutputDir=dist
OutputBaseFilename=n8n-Windows-Community-Installer
Compression=lzma2
SolidCompression=yes
SetupLogging=yes
; Unpacking Node.js (a .7z with one big file) needs much less memory this way.
ArchiveExtraction=enhanced/nopassword

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
; The name of the installer, not of what it installs.
SetupWindowTitle=n8n Windows Community Installer
UninstallAppFullTitle=n8n Windows Community Installer - Uninstall
WelcomeLabel1=Welcome to the n8n Windows Community Installer
WelcomeLabel2=Setup will install n8n on your computer.%n%nThis is an unofficial community installer. It is not affiliated with n8n GmbH.%n%nThe installation takes a few minutes. Administrator rights are only required if additional software must be installed.
FinishedHeadingLabel=Installation Complete
FinishedLabelNoIcons=n8n has been installed on your computer.
FinishedLabel=n8n has been installed on your computer. Workflows, credentials and settings are stored locally.%n%nTo start n8n, select Start n8n in the Start menu.
UninstalledAll=%1 was uninstalled.
ConfirmUninstall=Are you sure you want to uninstall %1?%n%nYou can keep your workflows, credentials and settings in the next step.

[Files]
; Shipped with the install, used by the Start n8n shortcut
Source: "assets\n8n.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "scripts\common.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\wait-n8n.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\wait-sandbox.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\check-updates.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\docker-tag.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
; and by the uninstaller
Source: "scripts\docker-probe.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\docker-start.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\docker-data.ps1"; DestDir: "{app}\support"; Flags: ignoreversion
Source: "scripts\firewall.ps1"; DestDir: "{app}\support"; Flags: ignoreversion

; Used by the installer itself while it runs (unpacked on demand into the setup's temporary folder)
Source: "scripts\*.ps1"; Flags: dontcopy
Source: "scripts\*.js"; Flags: dontcopy
Source: "templates\*"; Flags: dontcopy

[InstallDelete]
; The n8n that was in this folder before can have had a "Stop n8n", and not every install option has one.
Type: files; Name: "{autoprograms}\{code:GetGroupName}\Stop n8n.lnk"; Check: not HasStopScript
; The names of two shortcuts up to version 0.3.1.
Type: files; Name: "{autoprograms}\{code:GetGroupName}\Open n8n in my web browser.url"
Type: files; Name: "{autoprograms}\{code:GetGroupName}\The n8n folder.lnk"
; "Update n8n" is one of these two, see update-setup.iss.
Type: files; Name: "{autoprograms}\{code:GetGroupName}\Update n8n.url"; Check: SetupIsKept
Type: files; Name: "{autoprograms}\{code:GetGroupName}\Update n8n.lnk"; Check: not SetupIsKept

[Icons]
Name: "{autoprograms}\{code:GetGroupName}\Start n8n"; Filename: "{app}\start-n8n.cmd"; WorkingDir: "{app}"; IconFilename: "{app}\n8n.ico"; Comment: "Starts n8n and opens it in the default web browser"
Name: "{autoprograms}\{code:GetGroupName}\Open n8n"; Filename: "{code:OpenAddress}"; IconFilename: "{app}\n8n.ico"
Name: "{autoprograms}\{code:GetGroupName}\Stop n8n"; Filename: "{app}\stop-n8n.cmd"; WorkingDir: "{app}"; IconFilename: "{app}\n8n.ico"; Check: HasStopScript
Name: "{autoprograms}\{code:GetGroupName}\n8n settings"; Filename: "{sys}\notepad.exe"; Parameters: """{code:GetSettingsFile}"""; WorkingDir: "{app}"; IconFilename: "{app}\n8n.ico"; Comment: "Opens the n8n settings file in Notepad"
Name: "{autoprograms}\{code:GetGroupName}\n8n files"; Filename: "{code:GetFilesFolder}"; Comment: "Folder for files used by workflows"; Check: HasFilesFolder
Name: "{autoprograms}\{code:GetGroupName}\Update n8n"; Filename: "{code:KeptSetup}"; Parameters: "/UPDATE=""{app}"""; IconFilename: "{app}\n8n.ico"; Comment: "Opens the installer to update n8n"; Check: SetupIsKept
Name: "{autoprograms}\{code:GetGroupName}\Update n8n"; Filename: "{#UpdateUrl}"; IconFilename: "{app}\n8n.ico"; Check: not SetupIsKept
Name: "{autoprograms}\{code:GetGroupName}\Installation folder"; Filename: "{app}"
Name: "{autoprograms}\{code:GetGroupName}\Read me"; Filename: "{app}\README.txt"
Name: "{autoprograms}\{code:GetGroupName}\Uninstall n8n"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Start n8n"; Filename: "{app}\start-n8n.cmd"; WorkingDir: "{app}"; IconFilename: "{app}\n8n.ico"; Comment: "Starts n8n and opens it in the default web browser"; Check: WantDesktop

[UninstallDelete]
; The note this install keeps about itself is written by the install code, so Setup does not know about it.
Type: files; Name: "{app}\n8n-installer.ini"
; When Start n8n last looked for newer versions.
Type: files; Name: "{app}\support\last-update-check.txt"
; Setup only removes folders that it has made itself, and after a move of the installation folder this one was there already.
Type: dirifempty; Name: "{app}\support"
; The install code makes the folder too. It only goes when nothing is left in it.
Type: dirifempty; Name: "{app}"

[Run]
; Without shellexec: Setup is a 32-bit program, and Windows would open the script in the 32-bit command prompt, which cannot find wsl.exe.
Filename: "{app}\start-n8n.cmd"; Description: "Start n8n"; WorkingDir: "{app}"; Flags: postinstall nowait skipifsilent; BeforeInstall: HearCtrlC

[Code]
#include "code\util.iss"
#include "code\run.iss"
#include "code\settings.iss"
#include "code\relocate.iss"
#include "code\detect.iss"
#include "code\programs.iss"
#include "code\tips.iss"
#include "code\pages.iss"
#include "code\list.iss"
#include "code\install.iss"
#include "code\desktop.iss"
#include "code\stop.iss"
#include "code\compose.iss"
#include "code\backup.iss"
#include "code\restore.iss"
#include "code\change.iss"
#include "code\start.iss"
#include "code\folder.iss"
#include "code\node.iss"
#include "code\global.iss"
#include "code\container.iss"
#include "code\sandbox.iss"
#include "code\docker.iss"
#include "code\wsl.iss"
#include "code\replace.iss"
#include "code\restore-backup.iss"
#include "code\forwarding.iss"
#include "code\firewall.iss"
#include "code\restart.iss"
#include "code\components.iss"
#include "code\update-setup.iss"
#include "code\uninstall.iss"
#include "code\workflows.iss"
#include "code\move.iss"
#include "code\events.iss"
