// ---------------------------------------------------------------------------
// events.iss - what the wizard does at each stage
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Command line switches -> the controls
// ---------------------------------------------------------------------------

function CleanMethod(const M: String): String;
begin
  Result := Lowercase(Trim(M));
  if (Result <> MethodDocker) and (Result <> MethodWsl) and (Result <> MethodGlobal) and (Result <> MethodFolder) then
    Result := '';
end;

procedure ApplySwitches;
var
  M: String;
begin
  M := CleanMethod(Switch('METHOD', ''));
  GWantedMethod := M;
  if M <> '' then
  begin
    ChoiceCustom.Radio.Checked := True;
    ChooseMethod(M);
  end;
  if SwitchGiven('PORT') then EdPort.Text := Switch('PORT', IntToStr(DefaultPort));
  if SwitchGiven('LAN') then CbLan.Checked := S2B(Switch('LAN', '0'));
  if SwitchGiven('DOCKERNAME') then EdDockerName.Text := Switch('DOCKERNAME', 'n8n');
  if SwitchGiven('DOCKERVOLUME') then EdDockerVolume.Text := Switch('DOCKERVOLUME', 'n8n_data');
  if SwitchGiven('DOCKERTAG') then EdDockerTag.Text := Switch('DOCKERTAG', '');
  if Switch('DOCKERVERSION', '') = '3' then CbxDockerVersion.ItemIndex := ChannelNewest3
  else if Switch('DOCKERVERSION', '') = '2' then CbxDockerVersion.ItemIndex := ChannelNewest2;
  if SwitchGiven('TZ') then EdDockerTz.Text := Switch('TZ', 'UTC');
  if SwitchGiven('SANDBOX') then GWantsSandbox := S2B(Switch('SANDBOX', '1'));
  GWantDistro := Switch('WSLDISTRO', '');
  // Silent installs do not put icons on the desktop unless asked.
  if WizardSilent then CbDesktop.Checked := S2B(Switch('DESKTOP', '0'))
  else if SwitchGiven('DESKTOP') then CbDesktop.Checked := S2B(Switch('DESKTOP', '1'));
  if SwitchGiven('ADDPATH') then CbPath.Checked := S2B(Switch('ADDPATH', '1'));
  if SwitchGiven('CHECKUPDATES') then CbCheckUpdates.Checked := S2B(Switch('CHECKUPDATES', '1'));
  if SwitchGiven('UNVERIFIEDNODES') then CheckUnverified(S2B(Switch('UNVERIFIEDNODES', '1')));
end;

// ---------------------------------------------------------------------------
// Checks before moving on
// ---------------------------------------------------------------------------

// The data of the n8n that is in this folder. When nobody can say where it is now, for example because Docker does not run, it
// is taken for where Setup has put it.
function DataThere(const Dir: String): TData;
var
  Distro, Container: String;
  TakeOver: Boolean;
begin
  // What was chosen for the new n8n does not count here.
  Distro := Cfg.WslDistro;
  TakeOver := GTakeOver;
  Cfg.WslDistro := InstallRecord(Dir, 'wsl_distro');
  GTakeOver := False;
  ShowBusy(True);
  try
    Result := DataOf(Dir, InstallRecord(Dir, 'method'));
  finally
    ShowBusy(False);
    Cfg.WslDistro := Distro;
    GTakeOver := TakeOver;
  end;
  if Result.Problem <> '' then FileLog('The data of the installation in ' + Dir + ': ' + Result.Problem);
  if Result.Method = MethodDocker then
  begin
    if (Result.Problem <> '') and DockerNamesOf(Dir, Container, Result.Source) then Result.Mount := 'volume';
  end
  else if Result.Folder = '' then
  begin
    if Result.Method = MethodWsl then Result.Folder := InstallRecord(Dir, 'wsl_home') + '/.n8n'
    else if Result.Method = MethodGlobal then Result.Folder := GlobalDataDir
    else Result.Folder := Dir + '\.n8n';
  end;
end;

// Where a new n8n finds data that it goes on with, or '' when it starts empty. (What Docker has, SettleDockerNames asks about.)
function DataForNew(const Dir, Method: String): String;
begin
  Result := '';
  if Method = MethodFolder then Result := Dir + '\.n8n'
  else if Method = MethodGlobal then Result := GlobalDataDir;
  if (Result <> '') and FileExists(Result + '\database.sqlite') then
    Result := 'in the folder ' + Result
  else
    Result := '';
end;

// Each install option keeps its data in another place, so one that is new in a folder does not have the workflows of the n8n
// that is there. NewData is where it finds other ones, or ''.
function OtherOptionText(const Dir, NewData, NewLine: String): String;
begin
  Result := 'This folder already contains n8n (install option: ' + MethodTitle(InstallRecord(Dir, 'method')) + ').' + NewLine;
  if NewData = '' then
    Result := Result + 'Its data is not transferred to the new installation, which uses a different data location and starts without data.'
  else
    Result := Result + 'Its data is not transferred to the new installation, which uses the existing data ' + NewData + '.';
  Result := Result + NewLine + 'The current data is not changed: ' + DataName(DataThere(Dir));
end;

// Can n8n live in the folder that is typed in the folder box?
function CheckInstallFolder: Boolean;
var
  Dir, Method, Other, Problem: String;
begin
  Result := True;
  Dir := CutBackslash(WizardDirValue);
  Problem := '';
  if (Length(Dir) < 3) or (Dir[2] <> ':') or (Dir[3] <> '\') then
    Problem := 'Enter a full path with a drive letter, for example C:\n8n.'
  else
  begin
    ForgetCutOffMove(Dir);
    if ChosenMethod = MethodDocker then
    begin
      Result := UseFreeFolder(Dir, Problem);
      if not Result and (Problem = '') then Exit;
    end;
  end;
  if Problem = '' then Problem := UnfinishedChange(Dir, ChosenMethod, '');
  if Problem <> '' then
  begin
    Complain(Problem);
    Result := False;
    Exit;
  end;

  if MovesToDocker(Dir) then
    Result := LookAtOldN8n(Dir)
  else if FileExists(Dir + '\n8n-installer.ini') then
  begin
    Method := GetIniString('install', 'method', '', Dir + '\n8n-installer.ini');
    if (Method <> '') and (Method <> ChosenMethod) and not SwitchesOption(Dir) then
      Result := AskYesNo(OtherOptionText(Dir, DataForNew(Dir, ChosenMethod), #13#10#13#10) + #13#10#13#10 + 'Do you want to continue?', False);
  end
  else if DirExists(Dir) and (ChosenMethod = MethodFolder) and not FileExists(Dir + '\node_modules\n8n\package.json') then
  begin
    // Something else lives here. n8n would add its own files next to them. (The data that an uninstall keeps does
    // not count: installing again into that folder picks it up.)
    Other := FirstOtherFileIn(Dir);
    if Other <> '' then
      Result := AskYesNo('The folder is not empty. It contains other files, for example "' + Other + '".' + #13#10#13#10 +
        'Setup adds the n8n files (node, node_modules, package.json and others) to this folder. An empty folder is recommended.' + #13#10#13#10 +
        'Do you want to use this folder anyway?', False);
  end;
end;

// The n8n whose place the chosen install takes: its number in GInstalls, or -1 when there is none. A user account and a
// Linux distribution have room for one n8n, whichever folder its start script is in.
function ReplacedInstall: Integer;
var
  I: Integer;
  Same: Boolean;
begin
  Result := -1;
  for I := 0 to GetArrayLength(GInstalls) - 1 do
  begin
    if GInstalls[I].Method <> Cfg.Method then Continue;
    if Cfg.Method = MethodGlobal then Same := True
    else if Cfg.Method = MethodWsl then Same := CompareText(InstallRecord(GInstalls[I].Dir, 'wsl_distro'), Cfg.WslDistro) = 0
    else Same := CompareText(GInstalls[I].Dir, CutBackslash(WizardDirValue)) = 0;
    if Same then Result := I;
  end;
end;

// npm brings the newest stable n8n v2, and the n8n that is there can be newer when the person put it in themselves. An older
// one may not be able to open its workflows, so it never takes its place without a question. The version that is there is
// read again, as it can be another one than on the first page. (Docker has every version, see CheckDockerVersions.)
function CheckVersions: Boolean;
var
  I: Integer;
  Have, Newest: String;
begin
  Result := True;
  if Cfg.Method = MethodDocker then
  begin
    Result := CheckDockerVersions;
    Exit;
  end;
  I := ReplacedInstall;
  if I < 0 then Exit;
  if Cfg.Method = MethodFolder then Have := PackageVersion(GInstalls[I].Dir + '\node_modules\n8n\package.json')
  else if Cfg.Method = MethodGlobal then Have := GlobalN8nVersion(GInstalls[I].Dir)
  else Have := GWslN8nVer;
  if (Have = '') or (Have = 'none') then Have := GInstalls[I].Have;
  Newest := GInstalls[I].Newest;
  if not IsOlder(Newest, Have) then Exit;

  if IsUpdate then
  begin
    Complain(NewerThanStable(Have, Newest) + ' ' + NothingToUpdate);
    Result := False;
  end
  else
    Result := AskYesNo(NewerThanStable(Have, Newest) + #13#10#13#10 +
      'An older version may not be able to read the existing data. Do you want to install ' + N8nOf(Newest) + ' anyway?', False);
end;

// The last look before anything is changed.
function CheckBeforeInstall: Boolean;
var
  Problem, Existing: String;
  Need, Have: Integer;
begin
  Result := True;
  Problem := ProblemWithConfig;
  if Problem = '' then Problem := UnfinishedChange(CutBackslash(WizardDirValue), Cfg.Method, Cfg.WslDistro);
  if Problem <> '' then
  begin
    Complain(Problem);
    Result := False;
    Exit;
  end;

  if Cfg.Method = MethodDocker then
  begin
    Result := CheckComposeFiles;
    if not Result then Exit;
    LookUpData;
    Problem := OnlyInside;
    if Problem <> '' then
    begin
      Complain(Problem);
      Result := False;
      Exit;
    end;
  end;

  if Cfg.Method = MethodDocker then
    Need := 3000
  else if Cfg.Method = MethodWsl then
  begin
    // An n8n that is already inside the distribution is replaced by n8n v2 (its data is kept).
    Existing := WslExistingN8nText;
    if (Existing <> '') and not FileExists(CutBackslash(WizardDirValue) + '\n8n-installer.ini') then
      Result := AskYesNo(Existing + ' is already installed in ' + Cfg.WslDistro + '.' + #13#10#13#10 +
        'Setup replaces it with ' + N8nOf(NpmVersion) + '. Workflows and settings are preserved.' + #13#10#13#10 +
        'Do you want to continue?', False);
    if not Result then Exit;
    Need := 4000;
  end
  else
    Need := 4000;

  if Cfg.Method = MethodDocker then Result := CheckPlaceInDocker;
  if Result then Result := MayReplace;
  if Result then Result := CheckBackup;
  if Result and not IsRestore then Result := CheckVersions;
  if Result and (Cfg.Method = MethodDocker) then Result := CheckContainer;
  if Result and MovesToDocker(CutBackslash(WizardDirValue)) then Result := CheckMove;
  if not Result then Exit;

  if Cfg.Sandbox and not HasSandbox(CutBackslash(WizardDirValue)) then Need := Need + 3000;
  Need := Need + BackupMB;
  // It is copied into a Docker volume then.
  if MovesToDocker(CutBackslash(WizardDirValue)) or (CopiesData(CutBackslash(WizardDirValue)) and not GPlain.Copied) then
    Need := Need + GData.Bytes div 1048576;
  if IsRestore then Need := Need + (GRestored.Bytes + GReplacedData.Bytes) div 1048576;
  Have := FreeSpaceMB(WizardDirValue);
  if (Have >= 0) and (Have < Need) then
    Result := AskYesNo('Setup requires about ' + IntToStr(Need) + ' MB of free disk space, but only ' + IntToStr(Have) +
      ' MB are available on this drive.' + #13#10#13#10 + 'Do you want to continue anyway?', False);
end;

// ---------------------------------------------------------------------------
// The summary on the "Ready to Install" page
// ---------------------------------------------------------------------------

const
  ClosedFirst = 'If n8n is running, it is stopped first.';

const
  OldGoesLater = 'The current installation is removed after the new installation has started.';

// What becomes of the n8n that is in the chosen folder.
function ThereAlreadyText(const Dir, NewLine: String): String;
var
  Method, NewData: String;
begin
  Method := InstallRecord(Dir, 'method');
  if (Method = '') or (Method = Cfg.Method) then
  begin
    Result := 'The existing installation in this folder is updated. Workflows and settings are preserved.';
    Exit;
  end;
  NewData := '';
  if GData.Files > 0 then NewData := DataPlace(GData);
  Result := OtherOptionText(Dir, NewData, NewLine) + NewLine + OldGoesLater;
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
var
  Moved: TInstalls;
  T, Shortcuts, Reach, Forwards, Node, Have, OldOne, Sandbox: String;
  Moves: Boolean;
  I: Integer;
begin
  CollectConfig;
  LookUpData;
  LookUpReplaced;
  Moves := MovesToDocker(CutBackslash(WizardDirValue));
  T := '';
  if ChangesExisting or Moves then
  begin
    if Moves then
      T := MoveInWords
    else if IsRestore then
      T := 'Restore the backup of ' + MadeInWords(GRestored.Made) + ' (' + N8nOf(GRestored.Version) + ')'
    else if IsRepair then
      T := 'Repair ' + N8nOf(GInstalls[CbxInstalls.ItemIndex].Have)
    else if IsUpgrade then
      T := 'Upgrade n8n from ' + VersionText(GInstalls[CbxInstalls.ItemIndex].Have) + ' to ' + VersionText(GInstalls[CbxInstalls.ItemIndex].Newest3)
    else
      T := 'Update n8n from ' + VersionText(GInstalls[CbxInstalls.ItemIndex].Have) + ' to ' + VersionText(GInstalls[CbxInstalls.ItemIndex].Newest);
    T := T + NewLine + ClosedFirst + NewLine + NewLine + BackupInWords(Space, NewLine);
  end;
  T := T + 'Install option:' + NewLine + Space + MethodTitle(Cfg.Method) + NewLine + NewLine;

  if Cfg.Method = MethodWsl then WslLookInside;                    // it depends on the network of WSL2 what has to be done
  if WillBeReached(CutBackslash(WizardDirValue)) then Reach := ' (accessible from the local network)'
  else Reach := ' (this computer only)';
  T := T + 'Address:' + NewLine + Space + LocalUrl(Cfg.Port) + Reach + NewLine + NewLine;
  Forwards := '';
  if Moves then Forwards := ForwardingInSummary(CutBackslash(WizardDirValue), NewLine);
  if Forwards = '' then Forwards := ForwardingInWords(CutBackslash(WizardDirValue), Space, NewLine);
  T := T + Forwards + FirewallInWords(CutBackslash(WizardDirValue), Space, NewLine);

  if Cfg.Method = MethodDocker then
  begin
    T := T + 'Docker container: ' + Cfg.DockerName + NewLine + 'n8n version: ' + DockerVersionText + NewLine +
      'Time zone: ' + Cfg.DockerTz + NewLine;
    Sandbox := SandboxInWords(CutBackslash(WizardDirValue));
    if Sandbox <> '' then T := T + Sandbox + NewLine;
    T := T + NewLine;
  end
  else if Cfg.Method = MethodWsl then
    T := T + WslReadyNote(Space, NewLine) + NewLine
  else if Cfg.Method = MethodFolder then
  begin
    T := T + 'n8n version: ' + NpmVersionText + NewLine;
    Node := FolderNodeVersion;
    if StaysInFolder(Node) then
      T := T + 'Node.js version: ' + Copy(Node, 2, Length(Node)) + ' (already in the installation folder)' + NewLine + NewLine
    else
      T := T + 'Node.js version: v' + PrivateNodeLine + ' (downloaded to the installation folder)' + NewLine + NewLine;
  end
  else
    T := T + 'n8n version: ' + NpmVersionText + NewLine +
      'Node.js version: ' + NodeInSummary(NodeRecord(CutBackslash(WizardDirValue))) + NewLine + NewLine;

  T := T + 'Installation folder:' + NewLine + Space + CutBackslash(WizardDirValue) + NewLine;
  Moved := MovedHere(CutBackslash(WizardDirValue));
  for I := 0 to GetArrayLength(Moved) - 1 do T := T + Space + 'Previous folder: ' + Moved[I].Dir + NewLine;
  T := T + NewLine;
  if not ChangesExisting and not Moves then
  begin
    Have := '';
    if Cfg.Method = MethodGlobal then Have := GlobalN8nVersion(CutBackslash(WizardDirValue));
    OldOne := '';
    if (Cfg.Method = MethodDocker) and GTakeOver then
      OldOne := 'The existing container ' + Cfg.DockerName + ' is migrated to Docker Compose.' + NewLine +
        'Workflows, credentials and settings are preserved.' + NewLine;
    if HasInstall(CutBackslash(WizardDirValue)) then
      OldOne := OldOne + ThereAlreadyText(CutBackslash(WizardDirValue), NewLine) + NewLine
    else if Have <> '' then
      OldOne := N8nOf(Have) + ' is already installed for this user account and is updated. Workflows and settings are preserved.' + NewLine;
    if OldOne <> '' then T := T + OldOne + ClosedFirst + NewLine + NewLine;
    T := T + BackupInWords(Space, NewLine);
  end;
  if IsRestore and (GRestored.Database <> '') then
    T := T + 'Restore location of the settings:'
  else if IsRestore then
    T := T + 'Restore location of the data:'
  else
    T := T + 'Data location:';
  T := T + NewLine + Space + DataLocationText;
  if CopiesData(CutBackslash(WizardDirValue)) and not IsRestore then T := T + ' (copied from the container)';
  T := T + NewLine + NewLine;
  if Moves then
    T := T + 'The current installation is removed after n8n has started in Docker. Its data is not changed:' + NewLine +
      Space + DataInWords(GData) + NewLine + NewLine;
  if SwitchesOption(CutBackslash(WizardDirValue)) then
  begin
    T := T + OldGoesLater;
    if GData.Folder <> '' then T := T + ' Its data is not changed:' + NewLine + Space + DataInWords(GData);
    T := T + NewLine + NewLine + ReplacedInWords(NewLine);
  end;

  Shortcuts := 'Start menu';
  if Cfg.Desktop then Shortcuts := Shortcuts + ', desktop';
  T := T + 'Shortcuts: ' + Shortcuts + NewLine;
  if Cfg.AddToPath then
    T := T + 'PATH: n8n is added' + NewLine;
  Result := T;
  FileLog('The summary:' + #13#10 + T);
end;

// ---------------------------------------------------------------------------
// The installing itself
// ---------------------------------------------------------------------------

procedure WriteInstallRecord;
begin
  // A dry run never rewrites the record of a real install. A fresh folder gets one, so the uninstaller can be tried too.
  if GDryRun and GReplacing then Exit;
  ForceDirectories(AppDir);
  SaveState('method', Cfg.Method);
  SaveState('installer_version', '{#AppVersion}');
  SaveState('port', IntToStr(Cfg.Port));
  SaveState('lan', B2S(Cfg.Lan));
  if GFirewallRule <> '' then SaveState('firewall', GFirewallRule) else DeleteIniEntry('install', 'firewall', StateFile);
  if GForwarding <> '' then SaveState('forwarding', GForwarding) else DeleteIniEntry('install', 'forwarding', StateFile);
  if GForwardingLater <> '' then SaveState('change_forwarding', GForwardingLater) else DeleteIniEntry('install', 'change_forwarding', StateFile);
  SaveState('n8n_version', GN8nVersion);
  SaveState('path_added', B2S(Cfg.AddToPath and not GDryRun));
  if Cfg.Method = MethodDocker then
  begin
    SaveState('docker_name', Cfg.DockerName);
    SaveState('docker_volume', Cfg.DockerVolume);
    SaveState('docker_project', GProject);
    SaveState('docker_image', GDockerImage);
    SaveState('compose_sha256', GComposeHash);
    SaveState('runners_sha256', GRunnersHash);
    if GSearxngHash <> '' then SaveState('searxng_sha256', GSearxngHash);
  end;
  if (Cfg.Method = MethodFolder) and not GDryRun then
    SaveState('node_version', FolderNodeVersion);
  if Cfg.Method = MethodGlobal then
    SaveGlobalState;
  if Cfg.Method = MethodWsl then
    SaveWslState;
end;

procedure LogRoomOn(const Drive: String);
var
  MB: Integer;
begin
  MB := FreeSpaceMB(Drive);
  if MB < 0 then
    FileLog('The free space on ' + Drive + ' could not be determined.')
  else
    FileLog('Free space on ' + Drive + ' ' + IntToStr(MB) + ' MB');
end;

// Writes in the log how much room is left on the drive of the install folder, and on the one where Windows keeps the files
// of npm, of Docker and of Linux.
procedure LogFreeSpace;
var
  Drive, Other: String;
begin
  Drive := ExtractFileDrive(AppDir);
  Other := ExtractFileDrive(ExpandConstant('{localappdata}'));
  LogRoomOn(Drive);
  if CompareText(Drive, Other) <> 0 then LogRoomOn(Other);
end;

const
  HowToStart = 'To start n8n, select Start n8n in the Start menu.';

// What the last page says after an update, a repair or an upgrade, and when there is something to know. The usual texts of a new
// install are in [Messages].
procedure SetEndTexts;
var
  Before: String;
begin
  if GMoved then
  begin
    GEndTitle := 'Migration Complete';
    GEndText := 'n8n has been migrated to Docker. Workflows, credentials and settings were preserved.' + #13#10#13#10 + HowToStart;
  end
  else if IsRestore then
  begin
    GEndTitle := 'Restore Complete';
    GEndText := N8nNow + ' has been restored';
    if (GOldOption <> '') or (GOtherBackup <> '') then GEndText := GEndText + ' with the install option "' + MethodTitle(Cfg.Method) + '"';
    GEndText := GEndText + '. ' + WhatIsIn(GRestored) + ' are from the backup of ' + MadeInWords(GRestored.Made) + '.' + #13#10#13#10;
    Before := GMark.Backup;
    if GOtherBackup <> '' then Before := GOtherBackup;
    // Otherwise the note about the backup (FinishBackup) says where it is.
    if (GBackupDir = '') and (GCutOff.Kind = 'restore') and (Before <> '') and (Before <> GRestored.Name) then
      GEndText := GEndText + 'The previous installation is included in the backup of ' + MadeOn(BackupsDir(AppDir) + '\' + Before) + '.' + #13#10#13#10;
    GEndText := GEndText + HowToStart;
  end
  else if ChangesExisting and (GEndTitle = '') then
  begin
    if IsRepair then
    begin
      GEndTitle := 'Repair Complete';
      GEndText := N8nNow + ' has been reinstalled.';
    end
    else
    begin
      GEndTitle := 'Update Complete';
      if IsUpgrade then GEndTitle := 'Upgrade Complete';
      GEndText := N8nNow + ' has been installed.';
    end;
    GEndText := GEndText + ' Workflows, credentials and settings were preserved.' + #13#10#13#10 + HowToStart;
  end;
  if (GEndTitle = '') and (GEndNotes <> '') then
  begin
    GEndTitle := SetupMessage(msgFinishedHeadingLabel);
    GEndText := SetupMessage(msgFinishedLabel);
  end;
  if GEndNotes <> '' then
    GEndText := GEndText + #13#10#13#10 + GEndNotes;
  if GEndTitle <> '' then
  begin
    FileLog('The last page: ' + GEndTitle + #13#10 + GEndText);
    GEndText := BreakLongWords(GEndText);
  end;
end;

procedure RunInstall;
var
  Again: String;
begin
  GAppDirExisted := DirExists(AppDir);
  GReplacing := FileExists(AppDir + '\n8n-installer.ini');
  ForgetChoices;
  if not GDryRun then ForceDirectories(AppDir);
  FileLog('Folder: ' + AppDir);
  FileLog('Method: ' + Cfg.Method + '   Port: ' + IntToStr(Cfg.Port) + '   All devices: ' + B2S(Cfg.Lan));
  LogFreeSpace;
  GCutOff := ReadMark(AppDir);
  ForgetCutOffSwitch;
  GBackupToRestore := BackupFor(AppDir);
  if IsRestore or (GCutOff.Kind = 'restore') then Again := '' else Again := ' Setup completes it now.';
  if GCutOff.Kind <> '' then LogLine('The last ' + ChangeName(GCutOff.Kind) + ' was interrupted.' + Again);

  if UpdatesWsl then
  begin
    NeedNewerWsl;
    // Until now this distribution could not be asked anything.
    if not CheckBeforeInstall then FailCanceled(InstalledVersion(AppDir));
  end;
  CorrectPaths;
  TakeFolder;
  RetryLeftovers(AppDir);
  PrepareSwitch;
  ConvertDistribution;
  SettleNetwork;
  if MovesToDocker(AppDir) then MoveToDocker
  else if Cfg.Method = MethodDocker then InstallDocker
  else if Cfg.Method = MethodWsl then InstallWsl
  else
  begin
    if Cfg.Method = MethodGlobal then InstallGlobal else InstallFolder;
    MakeFilesFolder;
  end;
  RemoveOldOption;

  KeepSetup;
  Step('Creating the Read me file...');
  WriteReadmeFile;
  WriteInstallRecord;
  // (An n8n that was in this folder before can have left its own.)
  if ((Cfg.Method = MethodFolder) or (Cfg.Method = MethodGlobal)) and FileExists(AppDir + '\stop-n8n.cmd') then
  begin
    Again := DeletePaths([AppDir + '\stop-n8n.cmd']);
    if Again <> '' then LogLine('Warning: Could not be removed: ' + Again);
  end;
  EndChange;
  FinishMove;
  if Cfg.Method = MethodDocker then
  begin
    FinishAddresses;
    FinishSandbox;
  end;
  ForgetPreviousFolders;
  FinishReplacing;
  LogLine('');
  LogLine('Setup completed successfully.');
  LogFreeSpace;
  SetEndTexts;
end;

// Take back what a failed first install left behind. A folder that held an install before is left alone.
// What could not be deleted, and why, is added to the reason of the failure.
procedure CleanUpAfterFailure;
var
  Left, Gone: String;
begin
  Left := '';
  if Cfg.Method = MethodDocker then Left := UndoInstallDocker;
  if Cfg.Method = MethodFolder then Left := UndoInstallFolder;
  if Cfg.Method = MethodWsl then Left := UndoInstallWsl;
  Gone := '';
  if (GOldOption <> '') and IsRestore then Gone := EmptyPlaceAgain;
  AddLine(Left, Gone);
  PutSettingsBack;
  PutPathBack;
  if GOldOption <> '' then
  begin
    Left := Trim(Left + #13#10 + GiveFolderBack);
    if Gone = '' then AddLine(Left, DeleteReplacedBackup);
  end
  else if SwitchesOption(AppDir) then
    GFailureText := BeforeError(GFailureText, WithSpace('The existing n8n installation was not changed.', StartReplaced));
  // There was no n8n in this folder, so there is nothing to write down about it. (See EmptyNewFolder for the other case.)
  if not GDryRun and not GReplacing and
     (LoadState('change_data', '') + LoadState('change_place', '') + LoadState('change_paused', '') = '') then DeleteFile(StateFile);
  if not GDryRun and not GAppDirExisted and DirExists(AppDir) then
  begin
    Step(SetupMessage(msgStatusRollback));
    Left := Trim(Left + #13#10 + EmptyNewFolder);
  end;
  if GSetupKept then AddLine(Left, DeleteKeptSetup(''));
  if GTemporaryGone then
  begin
    Gone := 'Docker deleted the previous container when it was stopped because it was created with --rm.';
    if CopiesData(AppDir) then
      Gone := Gone + ' Its data is in the Docker volume "' + Cfg.DockerVolume + '". To use it, run Setup again.'
    else if GDataIsBack or not GNewRan then
      Gone := Gone + ' The data is unchanged. To start n8n, run the previous docker command again.';
    if GPlain.InnerFiles then
      Gone := Gone + ' The workflow files inside the container were copied to ' + AppDir + '\local-files.';
    GFailureText := BeforeError(GFailureText, Gone);
  end
  else if GDataIsBack then
    GFailureText := BeforeError(GFailureText, 'The data is unchanged.');
  if not GDataIsBack and (GBackupDir <> '') then
  begin
    LogLine('Backup: ' + GBackupDir);
    GFailureText := BeforeError(GFailureText, 'Backup: ' + GBackupDir);
  end;
  if Left = '' then Exit;
  Left := 'The installed files were removed, except:' + #13#10 + Left;
  LogLine(Left);
  GFailureText := BeforeError(GFailureText, Left);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Title, Text: String;
begin
  if CurStep = ssPostInstall then ForgetMovedInstalls;
  if CurStep = ssDone then AskAboutPaused;
  if CurStep <> ssInstall then Exit;
  CollectConfig;
  GBusy := True;
  try
    Step('Checking system requirements...');
    RunInstall;
  except
    GFailureText := GetExceptionMessage;
    GInstallFailed := True;
  end;
  if GInstallFailed then
  begin
    LogLine('');
    LogLine('FAILED: ' + GFailureText);
    LogFreeSpace;
    if GMoved then
    begin
      Title := 'Migration completed with errors';
      Text := 'n8n was migrated to Docker, but Setup could not be completed. Run Setup again and select Update n8n or Repair n8n.';
      Text := Text + #13#10#13#10 + GFailureText;
    end
    else
    begin
      if GMark.Kind <> 'move' then PutNetworkBack;       // (after a move Docker still has the port, see GoBackFromMove)
      if GMark.Kind <> '' then
        GoBack(Title, Text)
      else
      begin
        CleanUpAfterFailure;
        Title := NotDone;
        Text := GFailureText;
      end;
      PutNetworkBack;
      Text := BeforeError(Text, GNetworkLeft);
      // The record can be the one from before now, and this is what is true.
      if GetArrayLength(GFirewallPorts) > 0 then SaveFirewallRule;
      SaveForwarding;
    end;
    if GNodeBrought <> '' then Text := BeforeError(Text, NodeOf(GNodeBrought) + ' remains installed.');
    Text := BeforeError(Text, DistroInWords);
    EndSteps;
    Text := Text + #13#10#13#10 + 'Log file:' + #13#10 + GLogFile;
    FileLog('');
    FileLog('The last message: ' + Title + #13#10 + Text);
    SuppressibleTaskDialogMsgBox(Title, BreakLongWords(Text), mbError, MB_OK, [], 0, IDOK);
    Abort;
  end;
  EndSteps;
end;

procedure CancelButtonClick(CurPageID: Integer; var Cancel, Confirm: Boolean);
var
  Doing: String;
begin
  if GAsking then
  begin
    Cancel := False;
    Exit;
  end;
  if GBusy and MayCancel then
  begin
    Cancel := False;
    GCancelWait := True;
    WizardForm.StatusLabel.Caption := 'Canceling...';          // a download can only end when the server has answered
    if GSetupDownload <> '' then ShowSetupDownload('Canceling...');
    Exit;
  end;
  if GBusy then
  begin
    Cancel := False;
    if CurPageID = PageComponents.ID then
    begin
      Doing := InstallsComponent;
      if Doing = '' then Exit;
    end
    else if GInstallFailed and (GMark.Kind <> '') then
      Doing := 'Setup is rolling back to ' + N8nBefore + '. Wait until the rollback is complete.'
    else if GInstallFailed then
      Doing := 'The installation failed. Wait until Setup has removed the installed files.'
    else if GWslDoesNow <> '' then
      Doing := GWslDoesNow
    else
      Doing := 'Setup is installing n8n. Wait until the installation is complete.';
    SuppressibleMsgBox('Setup cannot be canceled at this time.' + #13#10#13#10 + Doing, mbInformation, MB_OK, IDOK);
  end;
  if GClosing then Confirm := False;
  if GClosing or GBusy or (GPausedId = '') then Exit;
  // Setup asks its own question here, because another one comes after it.
  Confirm := False;
  Cancel := ExitSetupMsgBox;
  if Cancel then AskAboutPaused;
end;

// ---------------------------------------------------------------------------
// Entry points
// ---------------------------------------------------------------------------

// Windows looks for docker.exe first in the folder that Setup was started from. That is often the folder of all downloads, and a program of that
// name in there is not Docker. So Setup goes to a folder of Windows before it starts anything. (The uninstaller does that by itself.)
// The Setup that has downloaded this one is still closing. Without this, Windows would say that Setup is already running. (There is no window yet.)
function InitializeSetup: Boolean;
begin
  if SwitchGiven('WAITFOREXIT') then
    while CheckForMutexes('{#MutexName}') do Sleep(100);
  if not SetCurrentDir(ExpandConstant('{sys}')) then FileLog('Warning: The current directory could not be changed to ' + ExpandConstant('{sys}') + '.');
  Result := True;
end;

procedure DeinitializeSetup;
begin
  GWizardReady := False;
  StopCheckTimer;
  StopRestoreTimer;
  StopMovedTimer;
  StopComponentsTimer;
  StopGoingOn;
  StopPortTimer;
  EndHelper(GCheck);                          // Setup is about to delete its scripts
  EndHelper(GAsk);
  StartNewSetup;
end;

// The uninstaller understands the test mode too: with /DRYRUN it says which programs it would start and starts none.
function InitializeUninstall: Boolean;
begin
  GDryRun := SwitchGiven('DRYRUN');
  Result := True;
end;

// A silent install shows no pages and cannot wait for answers. Every check the pages make is made here instead,
// before anything is changed, so a problem ends Setup right away with an error code.
procedure SilentPreflight;
var
  Click: String;
begin
  if not WizardSilent then Exit;
  if not ModePageNext(nil) then Abort;        // finds out what this computer has, applies the Express rules
  if IsRestore then
  begin
    RestorePageActivate(nil);
    if not RestorePageNext(nil) then Abort;
  end;
  AskAboutWsl2;
  if GetArrayLength(MissingComponents) > 0 then
  begin
    ComponentsPageActivate(nil);
    // Test mode: /FAKECLICK="Try again|Install|" is what the user clicks each time that the page has stopped. Otherwise it is Cancel.
    while not ComponentsPageNext(nil) do
    begin
      Click := NextFake('FAKECLICK');
      if not GDryRun or ((Click <> 'Try again') and (Click <> 'Install')) then Abort;
    end;
  end;
  UpdateSuggestedDir;
  if not CheckInstallFolder then Abort;
  SuggestSettings;
  if not NetPageNext(nil) then Abort;
  if Cfg.Method = MethodDocker then
    if not DockerPageNext(nil) then Abort;
  if Cfg.Method = MethodWsl then
    if not WslPageNext(nil) then Abort;
  if not CheckBeforeInstall then Abort;
end;

procedure InitializeWizard;
begin
  GWizardReady := True;
  GDryRun := SwitchGiven('DRYRUN');
  OpenLogFile('install');
  FileLog('n8n Windows Community Installer version {#AppVersion}');
  FileLog('Command line: ' + GetCmdTail);
  ReadChoices;
  ReadUpdateSwitch;
  if SwitchGiven('DIR') then GSwitchDir := WizardForm.DirEdit.Text;
  BuildPages;
  BuildMovedPage;
  BuildLogMemo(WizardForm, WizardForm.InstallingPage, WizardForm.ProgressGauge);
  GAutoDir := WizardForm.DirEdit.Text;
  ApplySwitches;
  UpdateSuggestedDir;
  GAtStart := ShownPages;
  SilentPreflight;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := SkipThisPage(PageID) or ((PageID = PageMoved.ID) and not GFound.Shown);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if WizardSilent then Exit;                                 // SilentPreflight has done this already
  if CurPageID = wpSelectDir then
  begin
    Result := CheckInstallFolder;
    if Result then SuggestSettings;
  end
  else if CurPageID = wpReady then Result := CheckBeforeInstall;
  if not Result then FileLog('Page ' + IntToStr(CurPageID) + ' stays open.');
end;

procedure CurPageChanged(CurPageID: Integer);
var
  Doing: String;
  Longer: Integer;
begin
  if CurPageID <> PageComponents.ID then ReturnStatus;
  if CurPageID = wpWelcome then GoOnByItself;
  if CurPageID = wpSelectDir then
  begin
    WizardForm.DiskSpaceLabel.Visible := False;
    if ChosenMethod = MethodFolder then
      WizardForm.SelectDirBrowseLabel.Caption := 'The folder contains n8n, Node.js, workflows, credentials and settings.'
    else
      WizardForm.SelectDirBrowseLabel.Caption := 'The folder contains the start script, the settings file, backups and the uninstaller.';
    WizardForm.SelectDirBrowseLabel.Caption := WizardForm.SelectDirBrowseLabel.Caption + ' ' + SetupMessage(msgSelectDirBrowseLabel);
    // Setup has made room for its own text, which has one line. These can have two, so what is below them moves along.
    Longer := WizardForm.AdjustLabelHeight(WizardForm.SelectDirBrowseLabel);
    WizardForm.DirEdit.Top := WizardForm.DirEdit.Top + Longer;
    WizardForm.DirBrowseButton.Top := WizardForm.DirBrowseButton.Top + Longer;
  end
  else if (CurPageID = wpInstalling) and ChangesExisting then
  begin
    Doing := 'updates';
    if IsRepair then Doing := 'repairs';
    if IsUpgrade then Doing := 'upgrades';
    if IsRestore then Doing := 'restores';
    WizardForm.PageDescriptionLabel.Caption := 'Please wait while Setup ' + Doing + ' n8n on your computer.';
    if IsMove then WizardForm.PageDescriptionLabel.Caption := 'Please wait while Setup migrates n8n to Docker.';
    FileLogOnce(WizardForm.PageDescriptionLabel.Caption);
  end
  else if (CurPageID = wpFinished) and (GEndTitle <> '') then
  begin
    WizardForm.FinishedHeadingLabel.Caption := GEndTitle;
    WizardForm.FinishedLabel.Caption := GEndText + #13#10#13#10 + SetupMessage(msgClickFinish);
    // The box "Start n8n" under the text moves along when the text is longer or shorter than the usual one.
    WizardForm.IncTopDecHeight(WizardForm.RunList, WizardForm.AdjustLabelHeight(WizardForm.FinishedLabel));
  end;
end;

function GetInstanceId(Param: String): String;
begin
  // Called very early too, before there is a wizard to ask. An empty answer is allowed then.
  if GWizardReady then
    Result := InstanceIdForDir(WizardDirValue)
  else
    Result := '';
end;

function GetGroupName(Param: String): String;
begin
  Result := GroupNameOf(WizardDirValue);
end;

// The name in Windows Settings, Apps. Windows shows the version of this installer and its publisher there, so the name is the one of this installer too.
// Method, port and folder tell several installs apart.
function GetUninstallDisplayName(Param: String): String;
begin
  Result := 'n8n Windows Community Installer (' + MethodTitle(Cfg.Method) + ', port ' + IntToStr(Cfg.Port) + ', folder ' + GetGroupName('') + ')';
end;

// Where the icon "n8n settings" goes: the file with the settings of n8n, which people change in Notepad.
function GetSettingsFile(Param: String): String;
begin
  if Cfg.Method = MethodDocker then Result := EnvFile(AppDir) else Result := SettingsFile(AppDir);
end;

// Where the icon "n8n files" goes: the folder that the workflows of n8n can read and write.
function GetFilesFolder(Param: String): String;
begin
  Result := FilesFolder;
end;

function WantDesktop: Boolean;
begin
  Result := Cfg.Desktop;
end;

// Docker keeps n8n running after its window is closed. For Linux (WSL2) closing the window usually stops n8n, but not
// always, and a lost window, an automated start and the tests need a way to stop it too, so it gets a Stop n8n shortcut.
function HasStopScript: Boolean;
begin
  Result := (Cfg.Method = MethodDocker) or (Cfg.Method = MethodWsl);
end;

function OpenAddress(Param: String): String;
begin
  Result := LocalUrl(Cfg.Port);
end;
