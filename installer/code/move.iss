// ---------------------------------------------------------------------------
// move.iss - "Move to Docker"
//
// The n8n of another install option goes on in Docker, with its workflows, saved passwords and settings. Its data is copied into a new
// volume, so the old n8n stays as it is until the new one has started. Only then its program goes.
// ---------------------------------------------------------------------------

function CannotMoveIt(const Problem: String): String;
begin
  Result := 'This installation cannot be migrated to Docker.' + #13#10#13#10 + AsSentence(Problem) + #13#10#13#10 + 'No changes were made.';
end;

function OtherDatabase(const Name: String): String;
begin
  Result := 'This installation uses a ' + Name + ' database. Only the default SQLite database can be migrated.';
end;

// Why the data of this n8n cannot go into a volume, or ''.
function WhyDataStays: String;
begin
  Result := GData.Problem;
  if GData.Database <> '' then Result := OtherDatabase(GData.Database);
end;

// Something about this n8n that can be seen without running its settings file. The rest is found out as soon as the move is chosen.
function WhyNoMove(const I: TInstall; var Why, Help: String): Boolean;
var
  Text: AnsiString;
  Kind: String;
begin
  Why := '';
  Help := '';
  Kind := '';
  if not InstallSetting(I.Dir, 'DB_TYPE', Kind) and (I.Method <> MethodWsl) then
  begin
    Kind := GetEnv('DB_TYPE');
    if (Kind = '') and LoadStringFromFile(I.Dir + '\.env', Text) then EnvValue(Text, 'DB_TYPE', Kind);
  end;
  if DatabaseName(Kind) <> '' then
    Why := OtherDatabase(DatabaseName(Kind));
  Result := Why <> '';
end;

// ---------------------------------------------------------------------------
// A port that Windows forwards to Linux. Docker cannot use it, so a move removes the forwarding. When it was there for other devices, they can access the n8n
// in Docker too
// ---------------------------------------------------------------------------

// The ones that keep Docker from using the port of this n8n.
function ForwardingsInTheWay(const Dir: String; const Port: Integer): TForwardings;
begin
  SetArrayLength(Result, 0);
  if InstallRecord(Dir, 'method') = MethodWsl then Result := ForwardingsOf(Port);
end;

// Could other devices access this n8n in Linux? Windows forwards the port to it, or did so until a move removed that and was cut off. (With WSL2 the record has
// lan=1 only when Setup has made n8n accessible itself.)
function WasOpenToOthers(const Dir: String; const Port: Integer): Boolean;
begin
  Result := S2B(InstallRecord(Dir, 'lan')) or OpenToOthers(ForwardingsInTheWay(Dir, Port)) or
    OpenToOthers(ForwardingsIn(InstallRecord(Dir, 'change_forwarding')));
end;

procedure ForwardingOnPage(const Dir: String; var Text, Tip: String);
var
  Found: TForwardings;
  Port: String;
begin
  Text := '';
  Tip := '';
  Found := ForwardingsInTheWay(Dir, InstallPort(Dir));
  if GetArrayLength(Found) = 0 then Exit;
  Port := IntToStr(InstallPort(Dir));
  Text := ' Removes the port forwarding of port ' + Port + '.';
  Tip := 'Port ' + Port + ' is forwarded ' + FromAndTo(Found) + '. ';
  if OpenToOthers(Found) then Tip := Tip + 'Docker allows access from other devices without it. ';
  Tip := Tip + 'Removing it requires administrator rights. ';
end;

// The part of the summary page about it.
function ForwardingInSummary(const Dir, NewLine: String): String;
var
  Found: TForwardings;
begin
  Result := '';
  Found := ForwardingsInTheWay(Dir, Cfg.Port);
  if GetArrayLength(Found) > 0 then
    Result := 'The port forwarding ' + FromAndTo(Found) + ' is removed (administrator rights required).' + NewLine + NewLine;
end;

// Removes the forwardings, and allows the port in Windows Firewall with the same prompt (see firewall.iss). Until here nothing has been changed, and n8n runs.
// The record says from now on what was there. When Setup is cut off, the next move knows from it that n8n was accessible from other devices.
procedure RemoveForwardings;
var
  Found, All: TForwardings;
  Commands: TArrayOfString;
  Port, State, ToDo, Error: String;
  Code, I: Integer;
begin
  All := ForwardingsIn(GForwardingWas);
  for I := 0 to GetArrayLength(All) - 1 do
    NoteForwarding(GForwardingsGone, All[I]);
  GForwardingsKnown := False;                            // the download can have taken a while
  Found := ForwardingsInTheWay(AppDir, Cfg.Port);
  if GetArrayLength(Found) = 0 then Exit;
  Step('Removing the port forwarding...');
  All := Found;
  for I := 0 to GetArrayLength(All) - 1 do
    NoteForwarding(GForwardingsGone, All[I]);
  SaveMark('change_forwarding', ForwardingsForRecord(GForwardingsGone));

  Port := IntToStr(Cfg.Port);
  repeat
    SetArrayLength(Commands, 0);
    for I := 0 to GetArrayLength(Found) - 1 do
      AddTo(Commands, PortProxy('delete', Found[I]));
    AddFirewallCommands(Commands);
    Code := RunAsAdmin(Commands);
    // What Windows has now counts, and not only the exit code. (When netsh does not say it, the next try is with the same ones.)
    GForwardingsKnown := False;
    ReadForwardings;
    if (GForwardingsError = '') or (Code = 0) then Found := ForwardingsInTheWay(AppDir, Cfg.Port);
    if GetArrayLength(Found) = 0 then
    begin
      LogLine('The port forwarding ' + FromAndTo(All) + ' was removed.');
      SettleNetwork;
      Exit;
    end;

    if Code = AdminDeclined then
    begin
      State := 'The port forwarding of port ' + Port + ' was not removed because administrator rights were not granted.';
      ToDo := 'Click Try again, then click Yes when Windows prompts for permission.';
      Error := '';
    end
    else
    begin
      State := 'The port forwarding of port ' + Port + ' could not be removed.';
      ToDo := ResolveError;
      Error := ErrorOfNetsh(Code, 'Windows still forwards port ' + Port + ' ' + FromAndTo(Found) + '.');
    end;
  until not SomebodyIsThere or not AskTryAgain(State, ToDo, Error);

  // Usually all of them are still there. What this run has removed comes back, see PutNetworkBack.
  GForwardingsGone := ForwardingsLost(All);
  if GetArrayLength(GForwardingsGone) = 0 then SaveMark('change_forwarding', GForwardingWas);
  GCanceled := SomebodyIsThere;
  if GCanceled then Fail('The installation was canceled. No changes were made.');
  Fail(ErrorMessage(State, 'No changes were made.', Error));
end;

// ---------------------------------------------------------------------------
// The settings of the old n8n
// ---------------------------------------------------------------------------

function OldSetting(const Name: String): String;
begin
  Result := GetIniString('settings', Name, '', GMadeWith);
end;

// Runs the settings file, or the start script in Linux, and writes down the variables that there are before and after it. There can be
// passwords in these files, so they are deleted as soon as read-settings.ps1 has read them.
function ListVariables(const Dir, Before, After: String): String;
var
  Distro: String;
  Code: Integer;
begin
  Result := '';
  if InstallRecord(Dir, 'method') = MethodWsl then
  begin
    Distro := InstallRecord(Dir, 'wsl_distro');
    RunHidden(ExpandConstant('{cmd}'), '/S /C ""%SystemRoot%\System32\wsl.exe" ' + WslArg(Distro) + ' --exec env -0 >' + Q(Before) + ' 2>nul"', '');
    RunInsteadOfN8n(Dir, Distro, 'env -0; exit 0;', After, False, Code);
  end
  else
  begin
    // (cmd /U writes two bytes for every letter.)
    RunHidden(ExpandConstant('{cmd}'), '/D /U /S /C "set >' + Q(Before) + '"', Dir);
    RunHidden(ExpandConstant('{cmd}'), '/D /U /S /C "call .\n8n-env.cmd <nul >nul 2>&1 & set >' + Q(After) + '"', Dir);
  end;
  if not FileExists(Before) or not FileExists(After) then Result := 'The settings of this installation could not be read.';
end;

// Asks read-settings.ps1 about it. The answer is in GMadeWith. Returns '' or why that did not work.
function AskAboutOldN8n(const Dir, More: String): String;
var
  Lines: TArrayOfString;
  Before, After, DotEnv, Params, Value: String;
  Code: Integer;
begin
  GMadeWith := GenerateUniqueName(ExpandConstant('{tmp}'), '.ini');
  Before := ExpandConstant('{tmp}\n8n-before.txt');
  After := ExpandConstant('{tmp}\n8n-after.txt');
  DotEnv := ExpandConstant('{tmp}\n8n-dotenv.txt');
  Params := '-Before ' + Q(Before) + ' -After ' + Q(After);
  if InstallRecord(Dir, 'method') = MethodWsl then Params := Params + ' -Linux';
  if GDataDotEnv <> '' then Params := Params + ' -DotEnv ' + Q(DotEnv);
  Params := Params + ' -DataFolder ' + Q(GData.Folder) + ' -TimeZone ' + IanaTimeZone + ' -Answer ' + Q(GMadeWith) + More;

  if GDryRun then
  begin
    // Test mode: /FAKEOLD=file is the answer. Without it n8n has what its settings file says.
    FileLog('(dry run) would run: ' + PowerShellExe + ' ' + PsParams('read-settings.ps1', Params));
    if SwitchGiven('FAKEOLD') then
      FileCopy(Switch('FAKEOLD', ''), GMadeWith, False)
    else
    begin
      SetIniString('settings', 'state', 'ok', GMadeWith);
      SetIniString('settings', 'port', IntToStr(InstallPort(Dir)), GMadeWith);
      if not InstallLan(Dir) then SetIniString('settings', 'ip', '127.0.0.1', GMadeWith);
      if InstallSetting(Dir, 'GENERIC_TIMEZONE', Value) then SetIniString('settings', 'timezone', Value, GMadeWith);
      if InstallSetting(Dir, UnverifiedSetting, Value) then SetIniString('settings', 'unverified', Value, GMadeWith);
    end;
    Result := OldSetting('problem');
    Exit;
  end;

  if GDataDotEnv <> '' then SaveStringToFile(DotEnv, GDataDotEnv, False);
  Result := ListVariables(Dir, Before, After);
  if Result = '' then
  begin
    UnpackScript('docker-tag.ps1');
    UnpackScript('common.ps1');
    UnpackScript('compose-files.ps1');
    Code := RunHelperCapture('read-settings.ps1', Params, Lines);
    if OldSetting('state') <> 'ok' then Result := GetIniString('settings', 'problem', OddAnswer(FirstNonEmpty(Lines), Code), GMadeWith);
  end;
  DeleteFile(Before);
  DeleteFile(After);
  DeleteFile(DotEnv);
end;

// The version of the program that is there now. '' when nobody knows it.
function VersionOfProgram(const Dir: String): String;
var
  Lines: TArrayOfString;
  Method, Distro, Exe, BinPath, Params: String;
  Code: Integer;
begin
  Method := InstallRecord(Dir, 'method');
  Result := '';
  if Method = MethodFolder then
    Result := PackageVersion(Dir + '\node_modules\n8n\package.json')
  else if Method = MethodGlobal then
    Result := GlobalN8nVersion(Dir)
  else
  begin
    Distro := InstallRecord(Dir, 'wsl_distro');
    Exe := InstallRecord(Dir, 'wsl_n8n');
    BinPath := InstallRecord(Dir, 'wsl_binpath');
    if (WslArg(Distro) <> '') and WslIsPath(Exe) and WslArePaths(BinPath) then
    begin
      Params := WslSh(Distro, False, 'sh', WslScriptStart + WslPathLine(BinPath) + 'echo N8NVER=$(' + WslWord(Exe) + ' --version 2>/dev/null)');
      if GDryRun then
        FileLog('(dry run) would ask: ' + WslExe + ' ' + Params)
      else if CaptureTool(WslExe, Params, Lines, Code) then
        Result := WslNumber(WslValue(Lines, 'N8NVER', ''));
    end;
  end;
  if not IsVersion(Result) then Result := InstalledVersion(Dir);
  if not IsVersion(Result) then Result := '';
end;

// Looks at the n8n that is going to move: where its data is, how much that is, and which settings it has. False: it cannot move, and a
// message has said why.
function LookAtOldN8n(const Dir: String): Boolean;
var
  Problem: String;
begin
  Result := False;
  GOld.Dir := '';
  CollectConfig;
  LookUpData;
  Problem := WhyDataStays;
  if Problem = '' then
  begin
    ShowBusy(True);
    try
      Problem := AskAboutOldN8n(Dir, '');
      if Problem = '' then GOld.Version := VersionOfProgram(Dir);
    finally
      ShowBusy(False);
    end;
  end;
  if Problem <> '' then
  begin
    Complain(CannotMoveIt(Problem));
    Exit;
  end;
  GOld.Method := InstallRecord(Dir, 'method');
  GOld.Port := StrToIntDef(OldSetting('port'), InstallPort(Dir));
  GOld.Ip := OldSetting('ip');
  GOld.TimeZone := GetIniString('settings', 'timezone', 'America/New_York', GMadeWith);          // n8n uses that one when nobody has said another
  GOld.Unverified := OldSetting('unverified');
  GOld.Address := OldSetting('address');
  GOld.Later := OldSetting('later');
  GOld.Sandbox := OldSetting('sandbox');
  GOld.OpenedByHand := (GOld.Method = MethodWsl) and (CompareText(OldSetting('cookie'), 'false') = 0);
  GOld.CodeInside := OldSetting('codenodes') = 'inside';
  if (GOld.Method = MethodWsl) and WasOpenToOthers(Dir, GOld.Port) then
  begin
    GOld.Ip := '0.0.0.0';
    GOld.OpenedByHand := False;
  end;
  GOld.Dir := Dir;
  FileLog('Migrating to Docker: ' + N8nOf(GOld.Version) + ' in ' + Dir + ' (' + GOld.Method + ')');
  Result := True;
end;

// ---------------------------------------------------------------------------
// Before anything is changed
// ---------------------------------------------------------------------------

function VolumeInUse(const Volume: String): String;
begin
  Result := 'The volume name ' + Volume + ' is already in use. The migration requires a new volume.';
end;

// The names in Docker. The data goes into a new volume, so the name of one that is there is never used.
function SettleMove(const Dir: String): Boolean;
var
  Names: TDockerNames;
  Settled: Boolean;
begin
  Result := False;
  if (InstallRecord(Dir, 'method') = MethodWsl) and IsPassedOn(Cfg.Port) and not CanBeAdmin then
  begin
    Complain('Port ' + IntToStr(Cfg.Port) + ' is forwarded to WSL2 by Windows and cannot be used by Docker.' + #13#10#13#10 +
      'Run Setup as administrator to remove the port forwarding.');
    Exit;
  end;
  repeat
    if not AskDockerNames(Dir, Names) then Exit;
    Settled := True;
    if Names.ContainerState <> 'free' then
    begin
      if SwitchGiven('DOCKERNAME') or (Cfg.DockerName <> GAuto.DockerName) or (Names.ContainerNext = '') then
      begin
        Complain('The container name ' + Cfg.DockerName + ' is already in use. ' + ChooseAnother('name'));
        Exit;
      end;
      SuggestContainer(Names.ContainerNext);
      Settled := False;
    end
    else if Names.VolumeState <> 'none' then
    begin
      if SwitchGiven('DOCKERVOLUME') or (Cfg.DockerVolume <> GAuto.DockerVolume) or (Names.VolumeNext = '') then
      begin
        Complain(VolumeInUse(Cfg.DockerVolume) + ' ' + ChooseAnother('name'));
        Exit;
      end;
      SuggestVolume(Names.VolumeNext);
      Settled := False;
    end;
  until Settled;
  // The summary says which n8n it is going to be.
  if Cfg.DockerChannel <> ChannelCustom then
  begin
    ShowBusy(True);
    try
      NewestOf(ChosenMajor);
    finally
      ShowBusy(False);
    end;
  end;
  GVolumeIsNew := True;
  GProject := Names.Project;
  FileLog('In Docker: container ' + Cfg.DockerName + ', volume ' + Cfg.DockerVolume + ', Compose project ' + GProject);
  Result := True;
end;

// Writes the files that make the same n8n with Docker Compose into the folder ContainerFiles('after'). WriteEnvFile changes what was chosen
// differently for the new one. Returns '' or why that does not work.
function WriteMoveFiles(const Tag, Number: String; const WithRunners: Boolean): String;
var
  Dir, Params: String;
  Env: AnsiString;
  Chosen: TConfig;
  Written: Boolean;
begin
  Dir := ContainerFiles('after');
  DelTree(Dir, True, True, True);
  ForceDirectories(Dir);
  Chosen := Cfg;
  try
    Cfg.Port := GOld.Port;
    Cfg.Lan := GOld.Ip <> '127.0.0.1';
    Cfg.DockerTz := GOld.TimeZone;
    Cfg.UnverifiedChosen := False;
    Env := EnvTemplate(Tag, Number);
    Written := SaveStringToFile(Dir + '\compose.yml', ComposeText(WithRunners), False);
  finally
    Cfg := Chosen;
  end;
  SetEnvLine(Env, 'HOST_IP', GOld.Ip);
  if GOld.Address <> '' then SetEnvLine(Env, WebAddressName(Number), GOld.Address);
  if not Written or not SaveStringToFile(Dir + '\.env', Env, False) then
  begin
    Result := 'Could not write to ' + Dir + '.';
    Exit;
  end;
  Params := ' -EnvFile ' + Q(Dir + '\.env') + ' -OverrideFile ' + Q(Dir + '\compose.override.yml');
  if not WithRunners then Params := Params + ' -NoRunner';
  Result := AskAboutOldN8n(GOld.Dir, Params);
end;

// Can Docker Compose make this n8n? That is found out before anything is changed.
function CheckMove: Boolean;
var
  Problem: String;
begin
  ShowBusy(True);
  try
    Problem := WriteMoveFiles(ExpectedVersion, ExpectedVersion, not GOld.CodeInside);
    ForgetComposeNames;
    if (Problem = '') and (RunCompose(ContainerFiles('after'), 'config --quiet') <> 0) then
      Problem := WithCause('Docker Compose could not read the configuration', ComposeWords);
  finally
    ShowBusy(False);
  end;
  Result := Problem = '';
  if not Result then Complain(CannotMoveIt(Problem));
end;

// The first line of the summary.
function MoveInWords: String;
var
  Newest: String;
begin
  if Cfg.DockerChannel = ChannelCustom then
    Newest := N8nOf(Cfg.DockerCustomTag)
  else
  begin
    Newest := NewestOrBuiltIn(ChosenMajor);              // SettleMove has looked it up already
    if IsOlder(Newest, GOld.Version) then Newest := GOld.Version;
    Newest := N8nOf(Newest);
  end;
  Result := 'Migrate ' + N8nOf(GOld.Version) + ' to Docker (' + Newest + ')';
end;

// ---------------------------------------------------------------------------
// Going back, and a move that was cut off
// ---------------------------------------------------------------------------

// Removes one thing from Docker. Returns '', or what it is and why it is still there.
function GoneFromDocker(const Kind, Command, Name: String): String;
begin
  Result := DockerDeletes(Command + ' ' + Name, 'Docker ' + Kind + ' ' + Name);
  // A network that is still in use belongs to other containers, because those of the move are gone by now.
  if (Kind = 'network') and (Pos('active endpoints', Lowercase(Result)) > 0) then Result := '';
  if Result <> '' then Result := 'Docker ' + Kind + ' ' + Name + #13#10 + Result;
end;

// The install folder of the n8n that a volume was made for, or '' when it was not made by a move. False when Docker does not have this
// volume, or cannot say it, and then Problem says why.
function FolderOfVolume(const Volume: String; var Folder, Problem: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Folder := '';
  Problem := '';
  Result := CaptureTool('docker.exe', 'volume inspect --format "{{index .Labels `com.docker.compose.project.working_dir`}}" ' + Volume, Lines, Code) and (Code = 0);
  if Result then
    Folder := FirstNonEmpty(Lines)
  else if Pos('no such', Lowercase(FirstNonEmpty(GCaptureErrors))) = 0 then
    Problem := JoinText(FirstNonEmpty(GCaptureErrors), FirstNonEmpty(Lines));
end;

// Removes the containers of an n8n in Docker and their network. Returns what is still there and why.
function RemoveContainers(const Dir, Name, Project: String): String;
var
  Lines: TArrayOfString;
  C: TContainer;
  I: Integer;
begin
  Result := '';
  Lines := ProjectParts('container', Project, [Name + '|n8n||', Project + '-runners-1|runners||']);
  if GRetries and (GNotListed <> '') then
  begin
    // In a later run the usual names can be those of somebody else.
    Result := 'Docker container ' + Name + #13#10 + GNotListed;
    Exit;
  end;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    C := ToContainer(Lines[I]);
    if (C.Folder = '') or IsOwnFolder(C.Folder, Dir) then AddLine(Result, GoneFromDocker('container', 'rm -f -v', C.Name));
  end;
  Lines := ProjectParts('network', Project, [Project + '_default']);
  for I := 0 to GetArrayLength(Lines) - 1 do
    AddLine(Result, GoneFromDocker('network', 'network rm', Lines[I]));
end;

// Removes the volume that a move has made. It has the install folder on it. Without that it is somebody else's, and stays.
function RemoveVolumeOfMove(const Dir, Volume: String): String;
var
  Folder, Problem: String;
begin
  Result := '';
  if GDryRun then
    Result := GoneFromDocker('volume', 'volume rm', Volume)
  else if FolderOfVolume(Volume, Folder, Problem) then
  begin
    if IsOwnFolder(Folder, Dir) then
      Result := GoneFromDocker('volume', 'volume rm', Volume)
    else
      LogLine('The Docker volume ' + Volume + ' was not removed because it does not belong to this installation.');
  end
  else if Problem <> '' then
    Result := 'Docker volume ' + Volume + #13#10 + Problem;
end;

// Removes what a move has made in Docker: the containers, their network and the new volume. Returns what is still there and why.
// The volume comes first in a move, so without one there is nothing yet.
function RemoveMoveFromDocker(const Dir, Name, Project, Volume: String): String;
begin
  Result := '';
  if Volume = '' then Exit;
  Result := RemoveContainers(Dir, Name, Project);
  AddLine(Result, RemoveVolumeOfMove(Dir, Volume));
end;

// A restore that was cut off had brought another install option back, and now a backup goes back into Docker. The containers from before that are
// still there then. The data of that n8n is outside of them, so they go, and their names are free again. The volume stays.
procedure RemoveOlderContainers(const Dir: String);
var
  Left: String;
begin
  if (InstallRecord(Dir, 'moved_from') <> MethodDocker) or (InstallRecord(Dir, 'moved_volume') + InstallRecord(Dir, 'moved_data') = '') then Exit;
  if not GDryRun and not DockerReady then Exit;
  ShowBusy(True);
  try
    Left := RemoveContainers(Dir, InstallRecord(Dir, 'docker_name'), InstallRecord(Dir, 'docker_project'));
  finally
    ShowBusy(False);
  end;
  if Left <> '' then RememberLeftover(Dir, 'project|' + InstallRecord(Dir, 'docker_project') + '|' + InstallRecord(Dir, 'docker_name'));
end;

// The run that brought another install option back was cut off before the settings of the old n8n had other names. The new one would read them.
procedure FinishSettingsAside(const Dir: String);
var
  Paths: TArrayOfString;
  NewName: String;
  I: Integer;
begin
  if InstallRecord(Dir, 'moved_settings') = '' then Exit;
  Paths := [EnvFile(Dir), Dir + '\compose.override.yml', SettingsFile(Dir)];
  for I := 0 to GetArrayLength(Paths) - 1 do
  begin
    if not FileExists(Paths[I]) then Continue;
    NewName := OldNameFor(Paths[I]);
    if GDryRun then
      LogLine('(dry run) would rename ' + Paths[I] + ' to ' + NewName)
    else if not RenameFile(Paths[I], NewName) then
      Exit;                                              // (the next run tries it again)
    SayAtTheEnd('The settings of the previous installation were saved as ' + ExtractFileName(NewName) + '.');
  end;
  if not GDryRun then DeleteIniEntry('install', 'moved_settings', Dir + '\n8n-installer.ini');
end;

// Why nothing can be removed from Docker now, or ''. Gone: Docker is not installed any more, and has taken its containers, images and volumes along.
function WhyNotInDocker(var Gone: Boolean): String;
begin
  Result := '';
  if IsUninstaller then
  begin
    ConnectToDocker;
    Gone := DockerIsGone;
    if not DockerAnswers then
      Result := 'The connection to Docker failed. Start Docker Desktop, then uninstall n8n again.' + #13#10 + Labeled(DockerError);
    Exit;
  end;
  if not GDryRun and not DockerReady then DetectDocker;  // it can have been started since then
  Gone := DockerIsGone;
  if not DockerReady then Result := WhyNoDocker;
end;

// The old n8n gets its settings file back, which has made room for the one of a move. Returns '', or why it has not.
function SettingsBack(const Dir, Other: String): String;
var
  What, Why: String;
begin
  Result := '';
  if (Other = '') or not FileExists(Dir + '\' + Other) then Exit;
  SplitOnce(RenamePath(Dir + '\' + Other, EnvFile(Dir)), #13#10, What, Why);
  if What <> '' then Result := 'The settings file ' + Dir + '\' + Other + ' could not be renamed to .env.' + #13#10 + Why;
end;

// A move to Docker that was cut off has not changed the old n8n. What it has left goes: in Docker, and the files that it wrote. What cannot be
// removed now, Setup tries again at the beginning of the installation (RetryLeftovers), and the uninstaller when it runs the next time.
procedure ForgetCutOffMove(const Dir: String);
var
  Mark: TMark;
  Env: AnsiString;
  Names, Keys: TArrayOfString;
  Left, Why, Problem, Path, Stamp, Other, Forgotten: String;
  Gone, Ours, InTheWay: Boolean;
  I: Integer;
begin
  if not IsUninstaller then FinishSettingsAside(Dir);
  Mark := ReadMark(Dir);
  if Mark.Kind <> 'move' then Exit;
  LogLine('The last migration to Docker was interrupted. Removing its files and Docker items...');
  Left := '';
  Why := '';
  Gone := False;
  if not IsUninstaller then ShowBusy(True);
  try
    if Mark.Volume <> '' then                              // (or nothing of it is in Docker yet)
    begin
      Left := 'Docker container ' + Mark.Name + #13#10 + 'Docker volume ' + Mark.Volume;
      if IsUninstaller then Why := WhyNotInDocker(Gone) else if not DockerReady then Why := WhyNoDocker;
      if Why = '' then Left := RemoveMoveFromDocker(Dir, Mark.Name, Mark.Project, Mark.Volume);
      if (Left <> '') and not IsUninstaller then RememberLeftover(Dir, 'migration|' + Mark.Project + '|' + Mark.Name + '|' + Mark.Volume);
    end;

    // The settings file .env is from the move, or it is one that the old n8n reads itself.
    Ours := False;
    InTheWay := FileExists(EnvFile(Dir));
    if LoadStringFromFile(EnvFile(Dir), Env) then Ours := IsOurEnv(Env);
    if Ours then
    begin
      Names := ['.env', 'compose.yml', 'compose.override.yml', 'n8n-task-runners.json', 'searxng-settings.yml'];
      Other := ExtractFileName(Mark.Env);                  // is only for the first of them
      for I := 0 to GetArrayLength(Names) - 1 do
      begin
        Path := Dir + '\' + Names[I];
        Stamp := FileStamp(Path);
        Problem := '';
        if Stamp <> '' then Problem := DeletePaths([Path]);
        if I = 0 then InTheWay := Problem <> '';
        if (Problem <> '') and not IsUninstaller then RememberLeftover(Dir, 'file|' + Stamp + '|' + Names[I] + '|' + Other);
        AddLine(Left, Problem);
        Other := '';
      end;
    end;
    if not InTheWay then
    begin
      Problem := SettingsBack(Dir, ExtractFileName(Mark.Env));
      if (Problem <> '') and not IsUninstaller then RememberLeftover(Dir, 'file||.env|' + ExtractFileName(Mark.Env));
      AddLine(Left, Problem);
    end;
    if not GDryRun then RemoveDir(Dir + '\local-files');  // only when it is empty
    // When the uninstaller could not remove everything from Docker, n8n can stay in the list of installed apps. The next try finds the
    // rest of it with these keys. (change_forwarding stays. Only it says that this n8n was accessible from other devices, see RemoveForwardings.)
    if IsUninstaller and (Left <> '') and not Gone then
      Forgotten := 'the interrupted migration was kept for the next attempt'
    else
    begin
      Forgotten := 'the interrupted migration was removed';
      Keys := ['change', 'change_method', 'change_distro', 'change_from', 'change_to', 'change_backup', 'change_restore',
        'change_data_version', 'change_name', 'change_project', 'change_volume', 'change_env', 'compose_sha256', 'runners_sha256',
        'searxng_sha256', 'docker_name', 'docker_volume', 'docker_project', 'docker_image', 'moved_from', 'moved_data', 'moved_distro', 'moved_path'];
      if not GDryRun then
        for I := 0 to GetArrayLength(Keys) - 1 do
          DeleteIniEntry('install', Keys[I], Dir + '\n8n-installer.ini');
    end;
    FileLog('n8n-installer.ini: ' + Forgotten);
  finally
    if not IsUninstaller then ShowBusy(False);
  end;
  GForgotten := Dir;
  if IsUninstaller and (Left <> '') and not Gone then NotRemoved(Left, Why);
end;

// ---------------------------------------------------------------------------
// What earlier runs could not delete. (The lines in the install record about it are in change.iss.)
// ---------------------------------------------------------------------------

// Does the n8n of today have this project or this volume in Docker? The names of what is left can have an owner again.
function IsItsProject(const Dir, Project: String): Boolean;
var
  Its: String;
begin
  if not InstallSetting(Dir, 'COMPOSE_PROJECT_NAME', Its) or (Its = '') then Its := InstallRecord(Dir, 'docker_project');
  Result := (InstallRecord(Dir, 'method') = MethodDocker) and (Its = Project);
end;

function IsItsVolume(const Dir, Volume: String): Boolean;
var
  Container, Its: String;
begin
  DockerNamesOf(Dir, Container, Its);
  Result := (InstallRecord(Dir, 'method') = MethodDocker) and (Its = Volume);
  // The data from before a restore is kept.
  if Pos(';' + Volume + ';', ';' + InstallRecord(Dir, 'moved_volume') + ';') > 0 then Result := True;
end;

// Removes from Docker what a line stands for. Returns '', or what is still there and why. When Docker cannot be asked, these are only the names.
function RetryInDocker(const Dir, Kind, Id, Rest: String; const Reachable: Boolean): String;
var
  What, Name, Volume, Why: String;
begin
  Result := '';
  Why := '';
  SplitOnce(Rest, '|', Name, Volume);
  if (Kind = 'container') or (Kind = 'image') then
  begin
    What := 'Docker ' + Kind + ' ' + Name;
    if not Reachable then Result := What
    else if Kind = 'image' then Why := DeleteImage(Name, Id)
    else Why := DockerDeletes('rm ' + Id, What);
    if Why <> '' then Result := What + #13#10 + Why;
    Exit;
  end;
  if not IsItsProject(Dir, Id) then
  begin
    Result := 'Docker container ' + Name;
    if Reachable then Result := RemoveContainers(Dir, Name, Id);
  end;
  if (Volume <> '') and not IsItsVolume(Dir, Volume) then
  begin
    Why := 'Docker volume ' + Volume;
    if Reachable then Why := RemoveVolumeOfMove(Dir, Volume);
    AddLine(Result, Why);
  end;
end;

// Deletes a folder where data was set aside, when it is still there and still the same one.
function RetryFolder(const Distro, Stamp, Path: String): String;
var
  Its: String;
  Gone: Boolean;
begin
  Result := '';
  if Distro <> '' then
  begin
    // A distribution that was unregistered has taken it along.
    if GDryRun then Gone := (GWslCount > 0) and not WslHas(Distro) else Gone := not WslRegistered(Distro);
    if Gone then Exit;
  end;
  Its := FolderStamp(Distro, Path, Result);
  if Result = '' then
  begin
    if (Its <> Stamp) or ((Its = '') and not GDryRun) then Exit;
    Result := DeleteDataFolder(Distro, Path);
  end;
  if Result = '' then
    SayDeleted(FolderName(Distro, Path))
  else if Distro <> '' then
    Result := FolderName(Distro, Path) + #13#10 + Result;
end;

// Deletes a file of a move that was cut off, when nobody has written another one since then. After that the old n8n gets back the settings file
// that has the name Other. Line becomes what is left to do.
function RetryFile(const Dir, Stamp, Name, Other: String; var Line: String): String;
var
  Path, Its: String;
begin
  Result := '';
  if InstallRecord(Dir, 'method') = MethodDocker then Exit;            // that n8n has files with the same names
  Path := Dir + '\' + Name;
  Its := FileStamp(Path);
  if (Its <> '') and (Its <> Stamp) then Exit;
  if Its <> '' then
  begin
    Result := DeletePaths([Path]);
    if Result <> '' then Exit;
    SayDeleted(Path);
  end;
  Result := SettingsBack(Dir, Other);
  if Result <> '' then Line := 'file||' + Name + '|' + Other;
end;

// This comes at the beginning of every run on an n8n that is there. It never stops the run: what cannot be deleted again stays in the install
// record, and the last page says it, or the message of the uninstaller.
procedure RetryLeftovers(const Dir: String);
var
  Stay, Earlier: TArrayOfString;
  Line, Kind, Second, Rest, Third, Fourth, Left, Why, Text, Unused, Moved, LeftFiles, Folders: String;
  Asked, Gone, InDocker: Boolean;
  I: Integer;
begin
  ReadLeftovers(Dir);
  if GetArrayLength(GLeftovers) = 0 then Exit;
  UninstallStep('Removing the previous version...', '');
  Earlier := EarlierFolders(Dir);
  SetArrayLength(Stay, 0);
  Why := '';
  Unused := '';
  Moved := '';
  LeftFiles := '';
  Folders := '';
  Asked := False;
  Gone := False;
  GRetries := True;
  try
    for I := 0 to GetArrayLength(GLeftovers) - 1 do
    begin
      Line := GLeftovers[I];
      SplitOnce(Line, '|', Kind, Rest);
      SplitOnce(Rest, '|', Second, Rest);
      SplitOnce(Rest, '|', Third, Fourth);
      InDocker := (Kind = 'container') or (Kind = 'image') or (Kind = 'project') or (Kind = 'migration');
      Left := '';
      if InDocker then
      begin
        if not Asked then Why := WhyNotInDocker(Gone);
        Asked := True;
        if not Gone then Left := RetryInDocker(Dir, Kind, Second, Rest, Why = '');
        if Kind = 'migration' then AddLine(Moved, Left) else AddLine(Unused, Left);
      end
      else if Kind = 'folder' then
      begin
        Second := PathFromRecord(Second);
        Fourth := PathNow(Earlier, Dir, PathFromRecord(Fourth));
        Left := RetryFolder(Second, Third, Fourth);
        if Left <> '' then
        begin
          LogLine('Warning: ' + Left);
          Folders := Trim(Folders + #13#10#13#10 + FolderStays(Second, Fourth));
        end;
      end
      else if Kind = 'file' then
      begin
        Left := RetryFile(Dir, Second, Third, Fourth, Line);
        AddLine(LeftFiles, Left);
      end
      else
      begin
        AddTo(Stay, Line);                                 // only a later version knows what this is
        Continue;
      end;
      if Left = '' then LogForgotten(GLeftovers[I]) else AddTo(Stay, Line);
      if IsUninstaller and (Left <> '') and not (InDocker and (Why <> '')) then NotRemoved(Left, '');
    end;
  finally
    GRetries := False;
  end;
  GLeftovers := Stay;
  SaveLeftovers;

  if IsUninstaller then
  begin
    AddLine(Unused, Moved);
    if (Why <> '') and (Unused <> '') then NotRemoved(Unused, Why);
    Exit;
  end;
  if Unused <> '' then
  begin
    if Why <> '' then AddLine(Unused, Labeled(Why));
    SayAtTheEnd('The following Docker items are no longer used and could not be deleted. ' + RetriesLater + ':' + #13#10 + Unused);
  end;
  Text := 'The last migration to Docker was interrupted. The following items could not be deleted';
  if (Moved <> '') and (Why <> '') and (GDockerState = 'stopped') then
    SayAtTheEnd(Text + ' because Docker is not running. ' + RetriesLater + ':' + #13#10 + Moved)
  else if Moved <> '' then
  begin
    if Why <> '' then AddLine(Moved, Labeled(Why));
    SayAtTheEnd(Text + '. ' + RetriesLater + ':' + #13#10 + Moved);
  end;
  if LeftFiles <> '' then SayAtTheEnd(Text + '. ' + RetriesLater + ':' + #13#10 + LeftFiles);
  SayAtTheEnd(Folders);
end;

// The new n8n does not work, and the old one is as it was. So what is new goes, and the old one starts again when it ran.
procedure GoBackFromMove(var Title, Text: String);
var
  Left, Again: String;
begin
  Title := NotDone;
  Step('Rolling back to ' + N8nBefore + '...');
  ConnectToDocker;
  if DockerReady then
  begin
    if GUpTried then KeepWhatTheyWrote('');
    Left := RemoveMoveFromDocker(AppDir, Cfg.DockerName, GProject, GNewVolume);
  end
  else if GNewVolume <> '' then
    Left := 'Docker container ' + Cfg.DockerName + #13#10 + 'Docker volume ' + GNewVolume + #13#10 + DockerStatusText;
  Again := '';
  try
    PutSettingsBack;
    PutFilesBack;
    if GFilesAreNew and not GDryRun then RemoveDir(AppDir + '\local-files');                // only when it is empty
    // As long as something is left in Docker, the record says so. The next run removes it then.
    if Left = '' then PutRecordBack;
  except
    AddLine(Left, AsSentence(GetExceptionMessage));
  end;
  if not GPortIsTaken then Again := StartAgain;

  Text := Trim(GWhyBack.What + #13#10#13#10 + WithSpace('The existing installation was not changed.', Again));
  if GWhyBack.AndThen <> '' then Text := Text + #13#10#13#10 + GWhyBack.AndThen;
  if GWhyBack.Said <> '' then Text := Text + #13#10#13#10 + GWhyBack.Said;
  if Left <> '' then
    Text := BeforeError(Text, 'The following items could not be removed. To remove them, run Setup again and select Move to Docker or ' +
      'Update n8n.' + #13#10 + Left);
  DeleteOldBackups(AppDir, 3);
end;

// ---------------------------------------------------------------------------
// The program of the old n8n
// ---------------------------------------------------------------------------

// Closes the n8n of the record, when it runs. Returns '' or why it still runs.
function StopOldOption(const Method: String): String;
var
  Distro, Exe, BinPath, Container, Volume: String;
begin
  Result := '';
  if Method = MethodFolder then
    Result := StopFolderN8n
  else if Method = MethodGlobal then
  begin
    if GGlobalRoot = '' then GGlobalRoot := OwnGlobalRoot(AppDir);
    Result := StopGlobalN8n;
  end
  else if Method = MethodDocker then
  begin
    // When Docker does not run, it does not run either.
    if not GDryRun then DetectDocker;
    if not (GDryRun or DockerReady) or not DockerNamesOf(AppDir, Container, Volume) then Exit;
    Cfg.DockerName := Container;
    GOldIsThere := True;
    Result := StopDockerN8n;
  end
  else
  begin
    Distro := LoadState('wsl_distro', '');
    Exe := LoadState('wsl_n8n', '');
    BinPath := LoadState('wsl_binpath', '');
    if WslHas(Distro) and (WslArg(Distro) <> '') and WslIsPath(Exe) and WslArePaths(BinPath) then
      Result := StopWslN8n(Distro, Exe, BinPath);
  end;
end;

// The folder of another install that uses the same program, or ''.
function OtherWithProgram(const Method: String): String;
var
  Dirs: TArrayOfString;
  I: Integer;
begin
  Result := '';
  if Method = MethodGlobal then Result := OtherWithGlobalN8n(OwnGlobalRoot(AppDir));
  if Method <> MethodWsl then Exit;
  Dirs := OtherInstalls(MethodWsl);
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if (CompareText(InstallRecord(Dirs[I], 'wsl_distro'), LoadState('wsl_distro', '')) = 0) and
       (InstallRecord(Dirs[I], 'wsl_n8n') = LoadState('wsl_n8n', '')) then
      Result := Dirs[I];
end;

// What the record says about an n8n with this install option alone. (npm folder install and npm global install share a key.)
function KeysOf(const Method: String): TArrayOfString;
begin
  SetArrayLength(Result, 0);
  if Method = MethodDocker then
    Result := ['docker_name', 'docker_volume', 'docker_project', 'docker_image', 'compose_sha256', 'runners_sha256', 'searxng_sha256']
  else if Method = MethodWsl then
    Result := ['wsl_distro', 'wsl_user', 'wsl_home', 'wsl_data', 'wsl_binpath', 'wsl_n8n', 'wsl_root', 'wsl_node', 'wsl_node_dir']
  else if Method = MethodGlobal then
    Result := ['npm_root', 'node_dir'];
  if ((Method = MethodFolder) or (Method = MethodGlobal)) and (Cfg.Method <> MethodFolder) and (Cfg.Method <> MethodGlobal) then
  begin
    SetArrayLength(Result, GetArrayLength(Result) + 1);
    Result[GetArrayLength(Result) - 1] := 'node_version';
  end;
end;

const
  OldIsLeft = 'The previous installation could not be removed completely. It is no longer used.';

// Removes it in the same way as the uninstaller, and never its data. When something of an n8n that has moved to Docker is left, the record
// keeps moved_from, and the next run tries again.
procedure RemoveOldProgram(const Method: String);
var
  Kept, Remarks, Yours, Volumes, NotGone, Other, Distro, Problem: String;
  Workflows, Deletes, HaveNpm, DeleteData, Takes: Boolean;
  Keys: TArrayOfString;
  I: Integer;
begin
  Takes := (GOldOption <> '') and not IsRestore;
  Other := OtherWithProgram(Method);
  if Other <> '' then
  begin
    LogLine('The previous n8n installation was not removed because the installation in ' + Other + ' also uses it.');
    if not IsUninstaller then
      SayAtTheEnd('The previous n8n installation was not removed because the installation in ' + Other + ' also uses it.');
  end
  else
  begin
    if not IsUninstaller then
    begin
      Step('Removing the previous installation...');
      GFileLabel := WizardForm.FilenameLabel;
      GFileBar := WizardForm.ProgressGauge;
    end;
    // What the uninstaller names for its last window is said in other words here.
    Kept := GKeptNote;
    Remarks := GRemarks;
    Volumes := GOtherVolumes;
    Workflows := GHasWorkflows;
    NotGone := GNotRemoved;
    Deletes := GDeleteData;
    GNotRemoved := '';
    GDeleteData := False;
    if Method = MethodDocker then
    begin
      UninstallDockerInstall;
      if GNotRemoved = '' then
      begin
        RemoveOwnFile(AppDir + '\compose.yml', 'compose_sha256');
        RemoveOwnFile(AppDir + '\n8n-task-runners.json', 'runners_sha256');
        RemoveOwnFile(AppDir + '\searxng-settings.yml', 'searxng_sha256');
        if FileExists(AppDir + '\compose.new.yml') then DeletePaths([AppDir + '\compose.new.yml']);
        if FileExists(AppDir + '\n8n-task-runners.new.json') then DeletePaths([AppDir + '\n8n-task-runners.new.json']);
        if FileExists(AppDir + '\searxng-settings.new.yml') then DeletePaths([AppDir + '\searxng-settings.new.yml']);
        if FileExists(AppDir + '\moved-to-docker.txt') then DeletePaths([AppDir + '\moved-to-docker.txt']);
      end;
    end
    else if Method = MethodWsl then
    begin
      DeleteData := False;
      Yours := '';
      Distro := Cfg.WslDistro;
      Cfg.WslDistro := LoadState('wsl_distro', '');
      UninstallWslRun(DeleteData, Yours);
      Cfg.WslDistro := Distro;
    end
    else
    begin
      if Method = MethodGlobal then
      begin
        GGlobalRoot := OwnGlobalRoot(AppDir);
        UseNodeOf(AppDir);
        HaveNpm := GDryRun or (NpmGlobalRoot <> '');
      end;
      Problem := StopOldOption(Method);
      if Problem <> '' then
        NotRemoved('Previous n8n installation', Problem)
      else if Method = MethodGlobal then
        RemoveGlobalProgram(GGlobalRoot, HaveNpm, '', '')
      else
        RemoveFolderProgram(AppDir, '', '');
    end;
    GKeptNote := Kept;
    GRemarks := Remarks;
    GOtherVolumes := Volumes;
    GHasWorkflows := Workflows;
    GDeleteData := Deletes;
    Problem := Trim(GNotRemoved);
    GNotRemoved := NotGone;
    if (Problem <> '') and Takes then
      SayAtTheEnd(OldIsLeft + ' The following items were not removed:' + #13#10 + Problem)
    else if (Problem <> '') and not IsUninstaller then
      SayAtTheEnd(OldIsLeft + ' Setup retries the removal at the next update or repair. The following items were not removed:' + #13#10 + Problem)
    else if Problem <> '' then
      GNotRemoved := GNotRemoved + Problem + #13#10#13#10;
    if (Problem <> '') and not Takes then Exit;
  end;
  if not ((Cfg.Method = MethodFolder) and Cfg.AddToPath) and
     (S2B(LoadState('moved_path', '0')) or (S2B(LoadState('path_added', '0')) and ((GDryRun and GMoved) or (GOldOption <> '')))) then
  begin
    RemoveFromUserPath(AppDir + '\bin');
    // (The one that npm installs for this user account has the same command.)
    if not IsUninstaller and (Cfg.Method = MethodDocker) then
      SayAtTheEnd('The n8n command is no longer available in Windows terminals. Use this command instead:' + #13#10 +
        'docker exec -it ' + Cfg.DockerName + ' n8n')
    else if not IsUninstaller and (Cfg.Method = MethodWsl) then
      SayAtTheEnd('The n8n command is no longer available in Windows terminals because n8n is installed in WSL2.');
  end;
  if Takes and (Method = GOldOption) then
    Keys := ['wsl_distro', 'wsl_user', 'wsl_home', 'wsl_data', 'wsl_binpath', 'wsl_n8n', 'wsl_root', 'wsl_node', 'wsl_node_dir', 'node_version',
      'moved_from', 'moved_path', 'moved_data', 'moved_distro', 'docker_name', 'docker_volume', 'docker_project', 'docker_image', 'compose_sha256', 'runners_sha256',
      'searxng_sha256', 'npm_root', 'node_dir']
  else
    Keys := KeysOf(Method);
  for I := 0 to GetArrayLength(Keys) - 1 do
    if LoadState(Keys[I], '') <> '' then SaveMark(Keys[I], '');
  // (The record can name the one that is removed next.)
  if LoadState('moved_from', '') = Method then SaveMark('moved_from', '');
  if LoadState('moved_path', '') <> '' then SaveMark('moved_path', '');
  if (GOldOption <> '') or (not IsUninstaller and (Cfg.Method <> MethodDocker)) then
    FileLog('n8n-installer.ini: the previous installation was removed')
  else
    FileLog('n8n-installer.ini: the migration is complete');
end;

// Where the data of the n8n is that was in this folder before, as the record says it.
function MovedPlace: TData;
begin
  Result := NoData;
  Result.Folder := PathNow(EarlierFolders(AppDir), AppDir, PathFromRecord(LoadState('moved_data', '')));
  Result.Distro := LoadState('moved_distro', '');
  if Result.Distro <> '' then Result.Method := MethodWsl;
end;

const
  DataFromBefore = 'The data from before the restore was not changed: ';

// The run that moved this n8n, or that brought another install option back, was cut off after the new one worked. Or it could not remove
// everything of the old one.
procedure FinishMove;
var
  From, Volume, Volumes: String;
  Old: TData;
begin
  // The run that was cut off has set it aside. (See FinishReplacing about the data of another n8n that it has replaced.)
  if (GCutOff.FoundThere <> '') and (CompareText(GCutOff.FoundThere, ReplacedAside) <> 0) then
  begin
    Old := NoData;
    Old.Method := GCutOff.Method;
    Old.Distro := GCutOff.Distro;
    SayAtTheEnd(DataWasMoved + #13#10 + PathInWords(Old, GCutOff.FoundThere));
  end;
  From := LoadState('moved_from', '');
  if GMoved or (GOldOption <> '') or (From = '') then Exit;
  if GCutOff.Kind = 'restore' then
  begin
    // That run did not come to its last page.
    Old := MovedPlace;
    Volume := '';
    Volumes := LoadState('moved_volume', '');
    while Volumes <> '' do SplitOnce(Volumes, ';', Volume, Volumes);
    if (From = MethodDocker) and (Volume <> '') then
      SayAtTheEnd(DataFromBefore + 'Docker volume "' + Volume + '"')
    else if (From <> MethodDocker) and (Old.Folder <> '') then
      SayAtTheEnd(DataFromBefore + DataName(Old));
  end;
  if From = Cfg.Method then
  begin
    SaveMark('moved_from', '');                          // the new one has the same place, so it has replaced the old program
    SaveMark('moved_path', '');
    Exit;
  end;
  if GNotSure then Exit;
  if Cfg.Method = MethodDocker then
  begin
    if StartsWithDocker then RunCmd('docker update --restart=unless-stopped ' + Cfg.DockerName, '');
    if FileExists(SettingsFile(AppDir)) then SetSettingsAside([SettingsFile(AppDir)]);
  end;
  RemoveOldProgram(From);
end;

// The uninstaller, after it has removed this n8n: what is left of one with another install option that was in the folder before. Its data in the
// install folder goes with "delete". In another place another n8n can use it, so there it is only named.
procedure UninstallMoved(const Dir: String);
var
  Old: TData;
  Volumes, Volume, Folder, Problem: String;
begin
  if LoadState('moved_from', '') <> '' then RemoveOldProgram(LoadState('moved_from', ''));
  Volumes := LoadState('moved_volume', '');
  while Volumes <> '' do
  begin
    SplitOnce(Volumes, ';', Volume, Volumes);
    // (When Docker says that it does not have this one, somebody has deleted it.)
    if GDryRun or FolderOfVolume(Volume, Folder, Problem) or (Problem <> '') then NamePlace('Docker volume "' + Volume + '"');
  end;
  Old := MovedPlace;
  if Old.Folder = '' then Exit;
  if IsSameFolder(Old.Folder, Dir + '\.n8n') and GDeleteData then
    UninstallFolders([Old.Folder])
  else
    NamePlace(PlaceNow(Old, Old.Folder));
end;

// ---------------------------------------------------------------------------
// Another install option than Docker takes the folder of an n8n, or a backup brings another one back
// ---------------------------------------------------------------------------

var
  GOlderOption: String;                  // the n8n before the one of today whose program is still there, or ''
  GDataOfOld: TData;                     // the data that the n8n of today had until now
  GWhyNotKnown: String;                  // why nobody could say where that is, so this is its usual place. '' when it is known
  GSettingsInScript: Boolean;            // the settings of the old n8n are in its start script
  GPlaceAside: String;                   // where Setup has put what was in the place that the data of the backup belongs in, or ''
  GPlaceIsNew, GPlaceBegun: Boolean;     // that place was not there before, and Setup has begun to put the data in it

// The old n8n is closed first, because both can want the same port. Its scripts are remembered, so that it comes back when the new one cannot
// be installed.
procedure RememberOldOption(const Newcomer: String);
var
  Names: TArrayOfString;
  Text: AnsiString;
  I: Integer;
begin
  RememberPorts;                                         // (as long as it runs)
  GOldOption := LoadState('method', '');
  LogLine('The existing installation (install option: ' + MethodTitle(GOldOption) + ') is replaced by ' + Newcomer + '.');
  GRecordBefore := FileBefore(StateFile, StateFile);
  Names := ['start-n8n.cmd', 'stop-n8n.cmd', 'README.txt', 'bin\n8n.cmd'];
  for I := 0 to GetArrayLength(Names) - 1 do
    RememberFile(AppDir + '\' + Names[I], AppDir + '\' + Names[I]);
  GSettingsInScript := WslSettingsFromStartScript(AppDir, Text);
end;

procedure CloseOldOption;
var
  Problem: String;
begin
  GN8nRan := False;
  Problem := StopOldOption(GOldOption);
  GOldOptionRan := GN8nRan;
  GN8nRan := False;                                      // from here on that is about another n8n that the new one replaces
  FailIf(Problem);
end;

// What its containers are called is in the settings file, and they are removed when that has another name already.
procedure NoteOldNamesInDocker;
var
  Container, Volume, Value: String;
begin
  if GOldOption <> MethodDocker then Exit;
  if DockerNamesOf(AppDir, Container, Volume) then
  begin
    SaveMark('docker_name', Container);
    SaveMark('docker_volume', Volume);
  end;
  if InstallSetting(AppDir, 'COMPOSE_PROJECT_NAME', Value) and (Value <> '') then SaveMark('docker_project', Value);
end;

// A file .env in this folder counts for every n8n that starts here. So the settings of the old one get other names.
procedure OldSettingsAside;
begin
  if GSettingsInScript then
    SetSettingsAside([EnvFile(AppDir), StartScript(AppDir)])
  else
    SetSettingsAside([EnvFile(AppDir), AppDir + '\compose.override.yml', SettingsFile(AppDir)]);
end;

procedure TakeFolder;
var
  Value: String;
begin
  if (Cfg.Method = MethodDocker) or IsRestore or not HasInstall(AppDir) or (LoadState('method', '') = Cfg.Method) then Exit;
  RememberOldOption('the new installation');
  // When this run is cut off, what is there is half of each n8n, so the next run has to finish it.
  if GCutOff.Kind = '' then
  begin
    SaveMark('change', 'install');
    SaveMark('change_method', Cfg.Method);
    if Cfg.Method = MethodWsl then SaveMark('change_distro', Cfg.WslDistro);
  end;
  CloseOldOption;
  NoteOldNamesInDocker;
  if (GOldOption = MethodDocker) and InstallSetting(AppDir, 'N8N_VERSION', Value) and (Value <> '') then SaveMark('n8n_version', Value);
  OldSettingsAside;
end;

// Before anything is downloaded: can the n8n of today be closed and backed up? (As in MoveToDocker.)
procedure PrepareSwitch;
var
  Method: String;
begin
  if not SwitchesOption(AppDir) then Exit;
  Method := LoadState('method', '');
  if Method = MethodGlobal then
  begin
    GGlobalRoot := OwnGlobalRoot(AppDir);
    FailIf(MayNotStop(PathsOfGlobalN8n(GGlobalRoot), InstallPort(AppDir)));
  end;
  if Method = MethodFolder then FailIf(MayNotStop([AppDir + '\node\', AppDir + '\node_modules\'], 0));
  if GReplaced.Method = MethodGlobal then FailIf(MayNotStop(PathsOfGlobalN8n(GReplaced.Root), PortOfReplaced));
  if (Method = MethodWsl) and GData.NoTar and (GData.Files > 0) then
  begin
    GWslDistro := GData.Distro;
    WslAsk('');
    WslAddTar;
  end;
end;

// Where the n8n in this folder keeps its data as long as nobody has changed that in its settings.
function UsualPlace(const Method: String): TData;
var
  Container, Volume: String;
begin
  Result := NoData;
  Result.Method := Method;
  if Method = MethodDocker then
  begin
    if not DockerNamesOf(AppDir, Container, Volume) then Exit;
    Result.Folder := '/home/node/.n8n';
    Result.Mount := 'volume';
    Result.Source := Volume;
  end
  else if Method = MethodWsl then
  begin
    Result.Distro := LoadState('wsl_distro', '');
    Result.Folder := LoadState('wsl_data', '');
  end
  else if Method = MethodGlobal then
    Result.Folder := GlobalDataDir
  else
    Result.Folder := AppDir + '\.n8n';
end;

// Do the last page and the uninstaller say where this data is? (With a problem nobody knows how much there is.)
function IsNamed(const D: TData): Boolean;
begin
  Result := (D.Folder <> '') and ((D.Files > 0) or (D.Problem <> ''));
end;

// A backup brings another install option back. The n8n of today is closed and backed up, and from then on this folder belongs to the one of the
// backup. The program and the data of today stay until that one works. When it does not, today's n8n gets everything back (see GiveFolderBack).
procedure SwitchOption;
var
  Version, Value, Place, Volumes: String;
begin
  RememberOldOption('the installation from the backup');
  CloseOldOption;
  CloseStartWindow(AppDir);
  GOlderOption := LoadState('moved_from', '');
  if GOldOption = MethodDocker then Version := InstalledVersion(AppDir) else Version := VersionOfProgram(AppDir);
  if GCutOff.DataVersion <> '' then Version := GCutOff.DataVersion;
  BackUpData(Version, GRestored.Version);
  BackUpReplaced;
  if GCutOff.Kind <> '' then RemoveOldAside;
  GDataOfOld := GData;
  if (GData.Problem <> '') and (GData.Folder = '') then
  begin
    GDataOfOld := UsualPlace(GOldOption);
    GDataOfOld.Problem := GData.Problem;
    GWhyNotKnown := GData.Problem;
  end;

  // (GMark.Kind stays empty. That is about an n8n that is changed, and the one of today is not.)
  GMark.Restores := ExtractFileName(GBackupToRestore);
  GMark.Method := Cfg.Method;
  if Cfg.Method = MethodWsl then GMark.Distro := Cfg.WslDistro;
  GMark.FromVersion := Version;
  GMark.ToVersion := GRestored.Version;
  GMark.DataVersion := Version;
  GMark.Backup := ExtractFileName(GBackupDir);
  if (GCutOff.Backup <> '') and FileExists(BackupsDir(AppDir) + '\' + GCutOff.Backup + '\backup.ini') then
  begin
    // What counts is what was there before the restore that was cut off.
    GMark.Backup := GCutOff.Backup;
    GMark.FromVersion := GCutOff.FromVersion;
  end;
  RememberInstall(AppDir);
  GOldCodeNodes := True;

  SaveMark('change', 'restore');
  SaveMark('change_method', GMark.Method);
  SaveMark('change_distro', GMark.Distro);
  SaveMark('change_from', GMark.FromVersion);
  SaveMark('change_to', GMark.ToVersion);
  SaveMark('change_backup', GMark.Backup);
  SaveMark('change_restore', GMark.Restores);
  SaveMark('change_data_version', GMark.DataVersion);
  SaveMark('change_data', GMark.Restores);
  SaveReplaced;

  // What the old one has is written down too, so that the next run finds it when this one is cut off.
  NoteOldNamesInDocker;
  Place := '';
  if GOldOption <> MethodDocker then
  begin
    if IsNamed(GDataOfOld) then Place := GDataOfOld.Folder;
  end
  else
  begin
    if InstallSetting(AppDir, 'N8N_VERSION', Value) and (Value <> '') then SaveMark('docker_image', DockerImage + ':' + Value);
    if GDataOfOld.Mount = 'bind' then Place := GDataOfOld.Source;
    Volumes := LoadState('moved_volume', '');
    if (GDataOfOld.Mount <> 'bind') and (GDataOfOld.Source <> '') and (Pos(';' + GDataOfOld.Source + ';', ';' + Volumes + ';') = 0) then
    begin
      if Volumes <> '' then Volumes := Volumes + ';';
      SaveMark('moved_volume', Volumes + GDataOfOld.Source);
    end;
  end;
  if Place <> '' then
  begin
    SaveMark('moved_data', PathForRecord(Place));
    if GOldOption = MethodWsl then SaveMark('moved_distro', GDataOfOld.Distro) else SaveMark('moved_distro', '');
  end;
  if S2B(LoadState('path_added', '0')) then SaveMark('moved_path', '1');
  SaveMark('moved_from', GOldOption);
  SaveMark('moved_settings', '1');
  if Cfg.Method = MethodDocker then
  begin
    SaveMark('docker_name', Cfg.DockerName);
    SaveMark('docker_volume', Cfg.DockerVolume);
    SaveMark('docker_project', GProject);
  end;
  if Cfg.Method = MethodWsl then
  begin
    SaveMark('wsl_distro', GWslDistro);
    SaveMark('wsl_user', GWslUser);
    SaveMark('wsl_home', GWslHome);
    SaveMark('wsl_data', GWslHome + '/.n8n');
  end;
  // From here on the record is the one of the n8n in the backup.
  SaveMark('method', Cfg.Method);
  SaveMark('n8n_version', GMark.ToVersion);
  SaveMark('port', IntToStr(Cfg.Port));
  SaveMark('lan', B2S(Cfg.Lan));
  OldSettingsAside;
  SaveMark('moved_settings', '');
  GData := PlaceOfBackup;
end;

// The run before was cut off just before the record had the other install option. Nothing was changed then, so the record does not need what
// that run has written into it.
procedure ForgetCutOffSwitch;
var
  Method, Wanted, Volume, Volumes: String;
  Keys: TArrayOfString;
  I: Integer;
begin
  Method := LoadState('method', '');
  Wanted := LoadState('change_method', '');
  if (LoadState('change', '') <> 'restore') or (Wanted = '') or (Wanted = Method) then Exit;
  LogLine('The last restore was interrupted before any changes were made.');
  TakeMarkAway;
  ForgetReplaced;
  if (Wanted = MethodDocker) or (Wanted = MethodWsl) then
  begin
    Keys := KeysOf(Wanted);
    for I := 0 to GetArrayLength(Keys) - 1 do
      if LoadState(Keys[I], '') <> '' then SaveMark(Keys[I], '');
  end;
  if LoadState('moved_from', '') <> Method then Exit;
  Keys := ['moved_from', 'moved_data', 'moved_distro', 'moved_path'];
  for I := 0 to GetArrayLength(Keys) - 1 do
    if LoadState(Keys[I], '') <> '' then SaveMark(Keys[I], '');
  Volume := LoadState('docker_volume', '');
  Volumes := LoadState('moved_volume', '');
  if (Method <> MethodDocker) or (Volume = '') then Exit;
  if Volumes = Volume then
    SaveMark('moved_volume', '')
  else if Copy(Volumes, Length(Volumes) - Length(Volume), Length(Volume) + 1) = ';' + Volume then
    SaveMark('moved_volume', Copy(Volumes, 1, Length(Volumes) - Length(Volume) - 1));
end;

// The folder of Windows where this data is, or '' when it is in a Docker volume or in Linux.
function FolderOnWindows(const D: TData): String;
begin
  Result := '';
  if (D.Method = MethodDocker) and (D.Mount = 'bind') then Result := D.Source;
  if (D.Method = MethodFolder) or (D.Method = MethodGlobal) then Result := D.Folder;
end;

// Puts the data of the backup where its own n8n looks for it. The data of today stays where it is. After "Move to Docker" the data from before the
// move is still in that place. It is in no backup for sure, so Setup gives it another name and keeps it.
procedure RestoreElsewhere;
var
  There, Old: TData;
  Problem, Folder, ToDo, State: String;
  IsOld: Boolean;
begin
  State := 'The backup could not be restored.';
  if GDryRun then There := PlaceOfBackup else There := DataOf(AppDir, Cfg.Method);
  if There.Problem <> '' then Fail(ErrorMessage('The restore location of the data could not be determined.', '', There.Problem));
  if Cfg.Method = MethodDocker then
  begin
    There.Image := GDockerImage;                         // there is no container yet
    There.IsThere := True;
  end;
  Problem := '';
  if GDryRun then There.Files := StrToIntDef(Switch('FAKEINPLACE', '0'), 0) else Problem := CountData(There);
  // (Files without a database of n8n are somebody's too.)
  if (Problem <> '') and (There.Files = 0) then
    Fail(ErrorMessage('The restore location of the data could not be read.', '', Problem));
  Folder := FolderOnWindows(There);
  if There.Files > 0 then
  begin
    GPlaceAside := PlaceAside(There, GBackupToRestore);
    if GPlaceAside = '' then
      Fail(ErrorMessage('The restore location already contains data that could not be renamed.', 'Move the data ' + DataPlace(There) +
        ' to a different location, then restore the backup again.', ''));
    ForgetFolder(AppDir, There.Distro, GPlaceAside);
    SaveMark('moved_aside', PathForRecord(GPlaceAside));
    if not TakesReplacedPlace(There, GPlaceAside) then SayAtTheEnd(DataWasMoved + #13#10 + PathInWords(There, GPlaceAside));
    // (When the n8n of today has its data in the same folder, that is what gets the other name.)
    if (Folder <> '') and (FolderOnWindows(GDataOfOld) <> '') and IsSameFolder(Folder, FolderOnWindows(GDataOfOld)) then GDataOfOld := NoData;
  end
  else
    TakesReplacedPlace(There, '');
  // From now on this place has the data of this n8n, so it is not the one of an older n8n any more.
  Old := MovedPlace;
  if Old.Method = MethodWsl then
    IsOld := (There.Method = MethodWsl) and (Old.Folder = There.Folder) and (CompareText(Old.Distro, There.Distro) = 0)
  else
    IsOld := (Old.Folder <> '') and (Folder <> '') and IsSameFolder(Old.Folder, Folder);
  if IsOld then
  begin
    SaveMark('moved_data', '');
    SaveMark('moved_distro', '');
  end;

  GPlaceIsNew := (Folder <> '') and not DirExists(Folder);
  GData := There;
  GDataBefore := There;
  GPlaceBegun := True;
  GEmptied := False;
  Problem := PutDataBack(State, GData, GBackupToRestore, GPlaceAside, ToDo);
  if Problem <> '' then Fail(ErrorMessage(State, ToDo, Problem));
  DataIsFrom(GetIniString('backup', 'version', '', GBackupToRestore + '\backup.ini'));
  SaveMark('change_data', '');
end;

// The n8n of the backup does not go on. So the place of its data gets back what was there before. Returns '' or what did not work.
function EmptyPlaceAgain: String;
var
  D: TData;
  ToDo, State: String;
begin
  State := 'The data could not be restored.';
  Result := '';
  if not GPlaceBegun or (GNewVolume <> '') then Exit;    // (a new volume goes as a whole)
  if GData.Method = MethodDocker then
  begin
    Result := FillInDocker(WithoutFixed(GData), '');
    Exit;
  end;
  if GEmptied then
  begin
    if GData.Method = MethodWsl then Result := FillInLinux(GData, '', '') else Result := FillOnWindows(State, GData, '', '', ToDo);
  end;
  if (Result = '') and (GPlaceAside <> '') then
  begin
    D := GData;
    D.Folder := GPlaceAside;
    if D.Method = MethodWsl then Result := FillInLinux(D, '', GData.Folder) else Result := FillOnWindows(State, D, '', GData.Folder, ToDo);
    if (Result = '') and not GDryRun and (D.Method <> MethodWsl) then RemoveDir(GPlaceAside);
    if (Result = '') and (D.Method = MethodWsl) then
      RunTool(ExpandConstant('{sys}\wsl.exe'), WslCommand(D.Distro, 'rmdir ' + LinuxQ(GPlaceAside)), '');
  end
  else if (Result = '') and GPlaceIsNew and not GDryRun then
    RemoveDir(GData.Folder);
  if (Result <> '') and (GPlaceAside <> '') then
    Result := 'The existing data was moved to: ' + PathInWords(GData, GPlaceAside) + #13#10 + Result;
end;

function RemoveGlobalN8n(const Root: String): String;
begin
  GFileLabel := WizardForm.FilenameLabel;
  GFileBar := WizardForm.ProgressGauge;
  GNotRemoved := '';
  RemoveGlobalProgram(Root, True, '', '');
  Result := Trim(GNotRemoved);
  GNotRemoved := '';
end;

// npm has installed the new one for the whole user account, or in Linux, where there was none before. So it goes again. Returns what is left.
function RemoveNewByNpm: String;
begin
  Result := '';
  if GReplaced.InPlace <> '' then
  begin
    Result := BringReplacedBack;
    Exit;
  end;
  if GNpmHas = '' then Exit;
  if Cfg.Method = MethodGlobal then Result := RemoveGlobalN8n(GGlobalRoot);
  if Cfg.Method = MethodWsl then WslRemoveN8n(GWslN8nExe, GWslBinPath, GWslAsRoot);
  if GNewRan and not IsRestore and (GDataBefore.Files = 0) and (GData.Folder <> '') then AddLine(Result, DataInWords(GData));
end;

// The new one could not be installed. The old one has its settings back already, and it starts again when it ran. Returns what is left of
// the new one.
function GiveFolderBack: String;
var
  Again, What, Rest: String;
begin
  Result := RemoveNewByNpm;
  PutFilesBack;
  if (GCutOff.Kind <> '') and not IsRestore then
  begin
    if Pos(StillNotFinished, GFailureText) = 0 then GFailureText := BeforeError(GFailureText, StillNotFinished);
    Exit;
  end;
  PutRecordBack;
  if GWhyBack.Known and (GWhyBack.What = '') then GFailureText := '';      // that was the answer of the person
  Again := '';
  if not GPortIsTaken then Again := StartAgain;
  Again := WithSpace(Again, StartReplaced);
  // The first line says what went wrong. What to do about it and the error message come after it.
  SplitOnce(GFailureText, #13#10, What, Rest);
  GFailureText := Trim(Trim(What) + #13#10#13#10 + WithSpace('The existing installation was not changed.', Again));
  if GReplaced.Lost <> '' then GFailureText := GFailureText + #13#10#13#10 + GReplaced.Lost;
  if GWhyBack.AndThen <> '' then GFailureText := GFailureText + #13#10#13#10 + GWhyBack.AndThen;
  if Trim(Rest) <> '' then GFailureText := GFailureText + #13#10#13#10 + Trim(Rest);
  if (GCutOff.Kind <> '') and (Pos(StillNotFinished, GFailureText) = 0) then GFailureText := BeforeError(GFailureText, StillNotFinished);
end;

const
  OldComesLater = 'The previous installation was not removed because n8n has not responded yet. When n8n is running, run Setup again and select ' +
    'Update n8n or Repair n8n to remove it.';

// The new one works, so the old one goes. This comes before the record is written, because that says what the old one is.
procedure RemoveOldOption;
var
  Older, Text: String;
begin
  if GOldOption = '' then Exit;
  // One that has moved to Docker can still have its program from before that. When the new one has the same place, it has replaced it.
  Older := LoadState('moved_from', '');
  if IsRestore then
  begin
    Older := GOlderOption;                               // the record names the n8n of today there by now
    if IsNamed(GDataOfOld) then
    begin
      Text := 'The previous data was not changed: ' + DataName(GDataOfOld);
      if GWhyNotKnown <> '' then Text := Text + #13#10 + ErrorLine('n8n may have stored data in other locations.', GWhyNotKnown);
      SayAtTheEnd(Text);
    end;
    if GNotSure then
    begin
      SayAtTheEnd(OldComesLater);
      Exit;
    end;
  end;
  try
    if (Older <> '') and (Older <> Cfg.Method) and (Older <> GOldOption) then RemoveOldProgram(Older);
    RemoveOldProgram(GOldOption);
  except
    SayAtTheEnd(OldIsLeft + #13#10 + Labeled(GetExceptionMessage));
  end;
end;

// ---------------------------------------------------------------------------
// The page after it
// ---------------------------------------------------------------------------

type
  // The page and moved-to-docker.txt say the same. Kind is text, title, addresses (its rows are GFound.Addresses), list (GFound.Look), hint (Head is
  // its bold beginning) or note.
  TMovedPart = record
    Kind, Head, Text: String;
  end;
  TMovedParts = array of TMovedPart;

var
  PageMoved: TWizardPage;
  LstAddresses, LstMoved: TList;
  BtnUpdate: TNewButton;                 // "Update addresses". While it works, these two are in its place
  LblUpdating: TNewStaticText;
  BarUpdating: TNewProgressBar;
  GResults: array of TNewStaticText;     // what has become of the addresses
  GBelowResults, GMovedBottom: Integer;  // where the page goes on below them, and where it ends
  GMovedRows: Integer;                   // how many rows a list on the page shows
  GMovedTimer: Longword;
  GMovedPageMade: Boolean;
  GMovedNotes: String;                   // what moved-to-docker.txt says at its end
  GOldPlace: String;                     // where the old data is, or '' when there was none

// '14 workflows, ' and '1 workflow, '. None is '', and when nobody knows how many there are, it is 'workflows, '.
function HowMany(const Number: Integer; const One, More: String): String;
begin
  Result := '';
  if Number > 0 then Result := Counted(Number, One, More) + ', ';
  if Number < 0 then Result := More + ', ';
end;

procedure AddPart(var Parts: TMovedParts; const Kind, Head, Text: String);
var
  N: Integer;
begin
  N := GetArrayLength(Parts);
  SetArrayLength(Parts, N + 1);
  Parts[N].Kind := Kind;
  Parts[N].Head := Head;
  Parts[N].Text := Text;
end;

const
  MovedTitle = 'Migration to Docker Complete';
  OtherNames = 'Addresses and folders of this computer have different names in Docker.';

function MovedParts: TMovedParts;
var
  Results: TArrayOfString;
  Text: String;
  N, I: Integer;
  Unknown: Boolean;
begin
  AddPart(Result, 'text', '', N8nNow + ' is running at ' + LocalUrl(Cfg.Port) + '.');
  AddPart(Result, 'text', '', 'Migrated: ' + HowMany(GFound.Workflows, 'workflow', 'workflows') +
    HowMany(GFound.Credentials, 'credential', 'credentials') + 'executions and settings. n8n starts automatically with Docker Desktop.');
  if GOldPlace <> '' then AddPart(Result, 'text', '', 'The previous data was not changed: ' + GOldPlace);

  if GetArrayLength(GFound.Addresses) > 0 then
  begin
    AddPart(Result, 'title', '', 'Local addresses in workflows');
    AddPart(Result, 'text', '', WithTip('In Docker, localhost refers to the container. Other programs on this computer are available at ' +
      'host.docker.internal.', 'Addresses that n8n opens are selected. Clear the check box of an address that does not refer to this computer.'));
    Results := UpdateResults(0);
    for I := 0 to GetArrayLength(Results) - 1 do AddPart(Result, 'text', '', Results[I]);
    AddPart(Result, 'addresses', '', '');
  end;

  N := GetArrayLength(GFound.Look);
  Unknown := GFound.Problem <> '';
  if Unknown then
  begin
    AddPart(Result, 'title', '', 'Local addresses and folders in workflows');
    AddPart(Result, 'text', '', OtherNames + ' The affected workflows could not be determined. ' + Labeled(GFound.Problem));
  end
  else if N = 1 then
  begin
    AddPart(Result, 'title', '', '1 workflow requires review');
    AddPart(Result, 'text', '', OtherNames);
  end
  else if N > 1 then
  begin
    AddPart(Result, 'title', '', IntToStr(N) + ' workflows require review');
    AddPart(Result, 'text', '', OtherNames);
  end;
  if N > 0 then AddPart(Result, 'list', '', '');

  if Unknown then
    AddPart(Result, 'hint', 'Local services:', 'Use host.docker.internal instead of localhost.');
  if Unknown or HasKind('file') or HasKind('folder') then
    AddPart(Result, 'hint', 'Files:', 'Move them to the "n8n files" folder (Start menu). In n8n, its path is /home/node/.n8n-files.');
  if HasKind('folder') then
    AddPart(Result, 'hint', 'Local File Trigger:', 'Move the folder there and enable the option "Use Polling" in the node. File changes made in ' +
      'Windows are not reported to Docker containers.');
  if Unknown or HasKind('command') then
    AddPart(Result, 'hint', 'Execute Command:', 'Commands run in the container. Programs of this computer are not available there.');
  if GFound.Credentials = 0 then Exit;
  Text := 'If a credential contains localhost (for example, for a database), use host.docker.internal instead. Setup does not read credentials';
  if (N > 0) or (GetArrayLength(GFound.Addresses) > 0) then Text := Text + ', so they are not listed above';
  AddPart(Result, 'hint', 'Credentials:', Text + '.');
end;

// The addresses that are as they were, below the name of their workflow.
function AddressesNotUpdated: String;
var
  Id: String;
  I: Integer;
begin
  Result := '';
  Id := '';
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    if GFound.Addresses[I].State = 'done' then Continue;
    if GFound.Addresses[I].Id <> Id then Result := Result + #13#10 + '  ' + GFound.Addresses[I].Name + #13#10;
    Id := GFound.Addresses[I].Id;
    Result := Result + '    ' + GFound.Addresses[I].Old + ' -> ' + GFound.Addresses[I].New + #13#10;
  end;
  if Result <> '' then Result := #13#10 + 'The following addresses were not updated:' + #13#10 + Result;
end;

// Writes moved-to-docker.txt. Returns what went wrong, or ''.
function SaveMovedText: String;
var
  Parts: TMovedParts;
  Lines: TArrayOfString;
  Text, Shown, Tip: String;
  I, J: Integer;
begin
  Result := '';
  Parts := MovedParts;
  Text := MovedTitle + #13#10 + StringOfChar('=', Length(MovedTitle)) + #13#10;
  for I := 0 to GetArrayLength(Parts) - 1 do
    if Parts[I].Kind = 'addresses' then
      Text := Text + AddressesNotUpdated
    else if Parts[I].Kind = 'list' then
    begin
      for J := 0 to GetArrayLength(GFound.Look) - 1 do
        Text := Text + #13#10 + '  ' + GFound.Look[J].Name + #13#10 + '    ' + GFound.Look[J].Parts + #13#10;
    end
    else
    begin
      SplitOnce(JoinText(Parts[I].Head, Parts[I].Text), TipMark, Shown, Tip);
      Text := Text + #13#10 + Shown + #13#10;
    end;
  if GMovedNotes <> '' then Text := Text + #13#10 + GMovedNotes + #13#10;
  ShowFileInLog('moved-to-docker.txt', Text);
  if GDryRun then
  begin
    LogLine('(dry run) would write ' + AppDir + '\moved-to-docker.txt');
    Exit;
  end;
  Lines := StringSplit(Text, [#13#10], stAll);
  if not SaveStringsToUTF8File(AppDir + '\moved-to-docker.txt', Lines, False) then
    Result := 'Could not write to ' + AppDir + '\moved-to-docker.txt.';
end;

// A text with a bold beginning. A label has only one font, so the words that fit behind the beginning are in a second one, and what is left in
// a third. Returns where it ends.
function NewHint(const Page: TWizardPage; const Head, Text: String; const Top: Integer): Integer;
var
  First, Behind: TNewStaticText;
  Words: TArrayOfString;
  Line, Rest: String;
  I: Integer;
begin
  First := TNewStaticText.Create(Page);
  First.Parent := Page.Surface;
  First.Font.Style := [fsBold];
  First.Caption := Head;
  First.Top := Top;
  Behind := TNewStaticText.Create(Page);
  Behind.Parent := Page.Surface;
  Behind.Left := First.Width + ScaleX(4);
  Behind.Top := Top;
  Words := StringSplit(Text, [' '], stAll);
  Line := '';
  Rest := '';
  for I := 0 to GetArrayLength(Words) - 1 do
    if Rest <> '' then
      Rest := Rest + ' ' + Words[I]
    else
    begin
      Behind.Caption := JoinText(Line, Words[I]);
      // (Some fonts are drawn a little wider than Windows says before.)
      if Behind.Left + Behind.Width + ScaleX(8) <= Page.SurfaceWidth then Line := Behind.Caption else Rest := Words[I];
    end;
  Behind.Caption := Line;
  Behind.AutoSize := False;
  Behind.Width := Page.SurfaceWidth - Behind.Left;
  Result := Below(First, 0);
  if Rest <> '' then Result := Below(NewText(Page, Rest, 0, Result, False), 0);
end;

// ---------------------------------------------------------------------------
// The list of the addresses, and "Update addresses" below it
// ---------------------------------------------------------------------------

// The check box of an address (see CheckOf), and its last cell.
function CheckFor(const A: TFoundAddress): Integer;
begin
  Result := 1;
  if A.Chosen then Result := 2;
  if A.State = 'done' then Result := 0;
end;

function NewAddressOf(const A: TFoundAddress): String;
begin
  Result := A.New;
  if (A.State = 'left') or (A.State = 'offline') then Result := 'Not updated';
end;

procedure ShowAddressRows;
var
  I: Integer;
begin
  if LstAddresses.Wnd = 0 then Exit;
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    SetCell(LstAddresses, I, 2, NewAddressOf(GFound.Addresses[I]));
    SetCheck(LstAddresses, I, CheckFor(GFound.Addresses[I]));
  end;
end;

procedure LogAddresses;
var
  A: TFoundAddress;
  Mark: String;
  I: Integer;
begin
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    A := GFound.Addresses[I];
    Mark := '';
    if CheckFor(A) = 1 then Mark := '[ ] ';
    if CheckFor(A) = 2 then Mark := '[x] ';
    LogLine('    ' + Mark + A.Name + ' | ' + A.Old + ' | ' + NewAddressOf(A));
  end;
end;

procedure ShowUpdating(const Text: String; const Place, All: Integer);
begin
  if LblUpdating <> nil then
  begin
    LblUpdating.Caption := StartOf(Text, 90);
    if All = 0 then
      BarUpdating.Style := npbstMarquee
    else
    begin
      BarUpdating.Style := npbstNormal;
      BarUpdating.Max := All;
      BarUpdating.Position := Place - 1;
    end;
  end;
  DryRunPause;
end;

// The button can be clicked while an address is selected. While Setup works, the check boxes stay as they are.
procedure RefreshUpdateButton;
var
  I, Check: Integer;
  Any: Boolean;
begin
  Any := False;
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    Check := CheckOf(LstAddresses, I);
    if GBusy and (Check <> CheckFor(GFound.Addresses[I])) then SetCheck(LstAddresses, I, CheckFor(GFound.Addresses[I]));
    if Check = 2 then Any := True;
  end;
  if GBusy or (BtnUpdate.Enabled = Any) then Exit;
  BtnUpdate.Enabled := Any;
  if Any then SetTip(BtnUpdate, '') else SetTip(BtnUpdate, 'Select at least one address.');
  PlaceTips;
end;

procedure StopMovedTimer;
begin
  if GMovedTimer <> 0 then KillTimer(0, GMovedTimer);
  GMovedTimer := 0;
end;

procedure OnMovedTimer(Wnd, Msg, Id, Time: Longword);
begin
  if GMovedTimer = 0 then Exit;
  try
    if WizardForm.CurPageID <> PageMoved.ID then
      StopMovedTimer
    else
    begin
      ListChanged(LstAddresses);
      RefreshUpdateButton;
    end;
  except
    StopMovedTimer;
    ShowExceptionMessage;
  end;
end;

// Moves everything on the page that stands on this line or below it.
procedure MoveFrom(const Line, By: Integer);
var
  C: TControl;
  I: Integer;
begin
  for I := 0 to PageMoved.Surface.ControlCount - 1 do
  begin
    C := PageMoved.Surface.Controls[I];
    if C.Top >= Line then C.Top := C.Top + By;
  end;
  if GBelowResults >= Line then GBelowResults := GBelowResults + By;
  GMovedBottom := GMovedBottom + By;
end;

// Gives a list with this many rows its height.
procedure FitRows(const L: TList; const Count: Integer);
var
  Before, Rows: Integer;
begin
  if L.Wnd = 0 then Exit;
  Rows := Count;
  if Rows > GMovedRows then Rows := GMovedRows;
  Before := Below(L.Box, 0);
  SetVisibleRows(L, Rows);
  MoveFrom(Before, Below(L.Box, 0) - Before);
end;

// Makes the window as high as the page needs. When the screen has no room for that, the lists show fewer rows, down to two.
procedure FitMovedPage;
begin
  while not MakeRoom(PageMoved, GMovedBottom) and (GMovedRows > 2) do
  begin
    GMovedRows := GMovedRows - 1;
    FitRows(LstAddresses, GetArrayLength(GFound.Addresses));
    FitRows(LstMoved, GetArrayLength(GFound.Look));
  end;
  LogNoRoom(PageMoved, GMovedBottom);
  PlaceTips;
end;

procedure AddResult(const Text: String; const Bold: Boolean);
var
  N: Integer;
begin
  if Text = '' then Exit;
  N := GetArrayLength(GResults);
  SetArrayLength(GResults, N + 1);
  GResults[N] := NewText(PageMoved, Text, 0, 0, Bold);
  if not Bold then Exit;
  GResults[N].StyleElements := [];
  GResults[N].Font.Color := WhyColor;
end;

// Puts below the button what has become of the addresses. What did not work stands out.
procedure ShowResults;
var
  Results: TArrayOfString;
  State, Rest: String;
  I, Top, Height: Integer;
  Any, Updated: Boolean;
begin
  for I := 0 to GetArrayLength(GResults) - 1 do GResults[I].Free;
  SetArrayLength(GResults, 0);
  Any := False;
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
    if GFound.Addresses[I].State <> 'done' then Any := True;
  BtnUpdate.Visible := Any;                                // nothing is left to update
  Top := BtnUpdate.Top;
  if Any then Top := Below(BtnUpdate, 8);

  Results := UpdateResults(5);
  Height := 0;
  for I := 0 to GetArrayLength(Results) - 1 do
  begin
    SplitOnce(Results[I], #13#10#13#10, State, Rest);
    Updated := (I = 0) and ((Pos(' was updated.', State) > 0) or (Pos(' were updated.', State) > 0));
    AddResult(State, not Updated);
    AddResult(Rest, False);
  end;
  for I := 0 to GetArrayLength(GResults) - 1 do Height := Height + GResults[I].Height + ScaleY(4);
  MoveFrom(GBelowResults, Top + Height + ScaleY(4) - GBelowResults);
  for I := 0 to GetArrayLength(GResults) - 1 do
  begin
    GResults[I].Top := Top;
    Top := Below(GResults[I], 4);
  end;
  FitMovedPage;
end;

// Does what the button says, and writes down what has become of the addresses.
procedure UpdateNow;
var
  Results: TArrayOfString;
  Problem: String;
  I: Integer;
begin
  UpdateAddresses;
  Problem := SaveMovedText;
  if Problem <> '' then AddTo(GUpdateProblems, Problem);
  LogLine('');
  LogAddresses;
  Results := UpdateResults(0);
  for I := 0 to GetArrayLength(Results) - 1 do
    LogLine('  ' + ReplaceAll(ReplaceAll(Results[I], #13#10#13#10, #13#10), #13#10, #13#10 + '  '));
end;

procedure ShowUpdateWorks(const On: Boolean);
begin
  GBusy := On;
  BtnUpdate.Visible := not On;
  LblUpdating.Visible := On;
  BarUpdating.Visible := On;
  WizardForm.NextButton.Enabled := not On;
  if On then Exit;
  EndSteps;
  if WizardForm.ActiveControl = nil then WizardForm.ActiveControl := WizardForm.NextButton;
end;

procedure UpdateAddressesClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do GFound.Addresses[I].Chosen := CheckOf(LstAddresses, I) = 2;
  ShowUpdateWorks(True);
  try
    UpdateNow;
  finally
    ShowUpdateWorks(False);
  end;
  ShowAddressRows;
  ShowResults;
end;

// The list with its button. Returns where the page goes on below them.
function PlaceAddresses(const Top: Integer): Integer;
var
  Rows, I: Integer;
begin
  LstAddresses := NewList(PageMoved, Top, RowHeight * 3, ['Workflow', 'Address', 'New address'], [170, 150, 0]);
  LstAddresses.Checks := True;
  ClearRows(LstAddresses);
  Rows := GetArrayLength(GFound.Addresses);
  for I := 0 to Rows - 1 do AddRow(LstAddresses, [GFound.Addresses[I].Name, GFound.Addresses[I].Old, '']);
  ShowAddressRows;
  if Rows > GMovedRows then Rows := GMovedRows;
  SetVisibleRows(LstAddresses, Rows);

  BtnUpdate := NewButton(PageMoved, 'Update addresses');
  BtnUpdate.Top := Below(LstAddresses.Box, 8);
  BtnUpdate.OnClick := @UpdateAddressesClick;
  LblUpdating := NewText(PageMoved, '', 0, BtnUpdate.Top, False);
  LblUpdating.WordWrap := False;
  LblUpdating.Height := LineHeight;
  LblUpdating.Visible := False;
  BarUpdating := TNewProgressBar.Create(PageMoved);
  BarUpdating.Parent := PageMoved.Surface;
  BarUpdating.SetBounds(0, Below(LblUpdating, 4), PageMoved.SurfaceWidth, ScaleY(10));
  BarUpdating.Visible := False;
  GBelowResults := Below(BtnUpdate, 8);
  Result := GBelowResults;
end;

// ---------------------------------------------------------------------------
// The page
// ---------------------------------------------------------------------------

procedure MovedPageActivate(Page: TWizardPage);
var
  Parts: TMovedParts;
  Text: TNewStaticText;
  Top, Rows, I, J: Integer;
begin
  WizardForm.BackButton.Visible := False;
  if GMovedPageMade then Exit;
  GMovedPageMade := True;
  GMovedRows := 5;                                       // with more than that a list has a scroll bar
  Parts := MovedParts;
  Page.Description := Parts[0].Text;
  Top := 0;
  for I := 1 to GetArrayLength(Parts) - 1 do
    if Parts[I].Kind = 'addresses' then
      Top := PlaceAddresses(Top)
    else if Parts[I].Kind = 'list' then
    begin
      LstMoved := NewList(Page, Top, RowHeight * 3, ['Workflow', 'Uses'], [230, 0]);
      ClearRows(LstMoved);
      Rows := GetArrayLength(GFound.Look);
      for J := 0 to Rows - 1 do AddRow(LstMoved, [GFound.Look[J].Name, GFound.Look[J].Parts]);
      if Rows > GMovedRows then Rows := GMovedRows;
      SetVisibleRows(LstMoved, Rows);
      Top := Below(LstMoved.Box, 12);
    end
    else if Parts[I].Kind = 'hint' then
      Top := NewHint(Page, Parts[I].Head, Parts[I].Text, Top) + ScaleY(6)
    else
    begin
      if Parts[I].Kind = 'title' then Top := Top + ScaleY(6);
      Text := NewText(Page, Parts[I].Text, 0, Top, Parts[I].Kind = 'title');
      if Parts[I].Kind = 'title' then
      begin
        Text.StyleElements := [];
        Text.Font.Color := WhyColor;
        Top := Below(Text, 3);
      end
      else
        Top := Below(Text, 8);
    end;
  GMovedBottom := Top;
  FitMovedPage;
  if LstAddresses.Wnd <> 0 then GMovedTimer := SetTimer(0, 0, 100, CreateCallback(@OnMovedTimer));
end;

// Writes moved-to-docker.txt, and lets the page come. Without an answer from n8n there is nothing to show yet.
procedure ShowMovedPage(const Late: Boolean);
var
  Parts: TMovedParts;
  Problem, Shown, Tip, Rows: String;
  I, J: Integer;
begin
  GMovedNotes := GEndNotes;
  Problem := SaveMovedText;
  if Problem <> '' then SayAtTheEnd(Problem);
  if Late then Exit;
  GFound.Shown := not WizardSilent;
  LogLine('');
  LogLine('The page after it: ' + MovedTitle);
  Parts := MovedParts;
  for I := 0 to GetArrayLength(Parts) - 1 do
    if Parts[I].Kind = 'addresses' then
      LogAddresses
    else if Parts[I].Kind = 'list' then
    begin
      for J := 0 to GetArrayLength(GFound.Look) - 1 do LogLine('    ' + GFound.Look[J].Name + ' | ' + GFound.Look[J].Parts);
    end
    else
    begin
      SplitOnce(JoinText(Parts[I].Head, Parts[I].Text), TipMark, Shown, Tip);
      LogLine('  ' + Shown);
      if Tip <> '' then LogLine('      Tooltip: ' + Tip);
    end;

  // Test mode: /FAKEROWS= is a click on "Update addresses" in a silent install. With /FAKEROWS="1;3" these two addresses are selected, and no others.
  if not GDryRun or not WizardSilent or not SwitchGiven('FAKEROWS') then Exit;
  Rows := Switch('FAKEROWS', '');
  if Rows <> '' then
    for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
      GFound.Addresses[I].Chosen := Pos(';' + IntToStr(I + 1) + ';', ';' + Rows + ';') > 0;
  UpdateNow;
end;

procedure BuildMovedPage;
begin
  PageMoved := CreateCustomPage(wpInstalling, MovedTitle, '');
  if WizardSilent then Exit;
  PageMoved.OnActivate := @MovedPageActivate;
end;

// ---------------------------------------------------------------------------
// The move
// ---------------------------------------------------------------------------

procedure VolumeIsTaken(const Volume: String);
begin
  FailToGoBack(VolumeInUse(Volume), '', 'Run Setup again.');
end;

// Makes the volume for the data of an n8n that comes into Docker. The install folder is on it as a label, so that Setup knows later whose it is.
procedure MakeNewVolume;
var
  Volume, Folder, Problem: String;
  Code: Integer;
begin
  Volume := Cfg.DockerVolume;
  if not GDryRun and FolderOfVolume(Volume, Folder, Problem) then VolumeIsTaken(Volume);
  if (GMark.Kind = 'move') or CopiesData(AppDir) then
  begin
    if GRecordBefore.Path = '' then GRecordBefore := FileBefore(StateFile, StateFile);
    SaveMark('change_volume', Volume);
  end;
  GNewVolume := Volume;
  Code := RunTool('docker.exe', 'volume create --label com.docker.compose.project=' + GProject + ' --label ' +
    Q('com.docker.compose.project.working_dir=' + AppDir) + ' ' + Volume, '');
  // (Docker takes a volume that is there without a word.)
  if (Code = 0) and not GDryRun and FolderOfVolume(Volume, Folder, Problem) and not IsOwnFolder(Folder, AppDir) then VolumeIsTaken(Volume);
  if Code <> 0 then Fail(ErrorMessage('The Docker volume "' + Volume + '" could not be created.', '', ComposeSaid(Code)));
end;

// The copy did not work. When the change has begun already, n8n is rolled back after this. Before that it only has to run again.
procedure CopyFails(const What, Why: String);
var
  ToDo: String;
begin
  ToDo := '';
  if GMark.Kind = '' then ToDo := WithSpace('No changes were made.', StartAgain);
  Fail(ErrorMessage(What, ToDo, Why));
end;

// The rest of the docker command that unpacks a copy into the new volume, which is the folder Folder there.
function UnpackCommand(const Folder, Script: String): String;
begin
  Result := 'run --rm -i --user root --network none -v ' + GNewVolume + ':' + Folder + ' --entrypoint sh ' + GDockerImage + ' -c "' + Script + '"';
end;

// n8n's database was in another folder of the container than the rest of its data. In the new volume both are in one folder, and .env says so.
// SQLite can have up to three more files next to a database, with what is not in it yet.
procedure CopyInnerDatabase;
var
  Its: TData;
  Endings: TArrayOfString;
  Tar, Name, Problem, State: String;
  Size: Int64;
  I, Code: Integer;
begin
  State := 'The data could not be copied.';
  Tar := ExpandConstant('{tmp}\database.tar');
  Endings := ['', '-wal', '-shm', '-journal'];
  for I := 0 to GetArrayLength(Endings) - 1 do
  begin
    Its := GData;
    Its.Folder := GPlain.InnerDatabase + Endings[I];
    Its.Estimate := True;                                  // (it is no fault when this file is not there, see CopyData)
    Problem := CopyData(Its, Tar, State);
    if Problem <> '' then CopyFails(State, Problem);
    if not GDryRun and FileSize64(Tar, Size) and (Size = 0) then Continue;
    // (Another database with this name can be there already. n8n did not use that one.)
    Name := NameInDocker(Its.Folder);
    Code := RunWithInput('docker.exe', UnpackCommand('/x', 'cd /x && { [ ! -e ' + LinuxQ(Name) + ' ] || mv ' + LinuxQ(Name) + ' ' +
      LinuxQ(Name + '.old') + '; } && tar -xf -'), '', Tar);
    if Code <> 0 then CopyFails('The data could not be copied to Docker.', ErrorOf('The docker command', Code));
  end;
  DeleteFile(Tar);
end;

// Makes the volume and copies the data into it: that of an n8n that moves to Docker, or of a container that goes away with it (see LookInside).
procedure FillNewVolume;
var
  New, InVolume: TData;
  Volume, Tar, Problem, State: String;
  Inside: Boolean;
  Code: Integer;
begin
  State := 'The data could not be copied.';
  Step('Copying the data to Docker...');
  Inside := CopiesData(AppDir);
  MakeNewVolume;
  Volume := GNewVolume;
  if (GData.Files = 0) and not Inside then Exit;

  Tar := GBackupDir + '\data.tar';
  if GBackupDir = '' then
  begin
    Tar := ExpandConstant('{tmp}\data.tar');
    Problem := '';
    if Inside then Problem := CountData(GData);            // n8n can have changed its files since they were counted
    if (Problem = '') and (GData.Files > 0) then
    begin
      Problem := CopyData(GData, Tar, State);
      // (A database in another folder of the container is not in this copy. It comes afterwards.)
      if Inside then GData.DatabaseFile := GPlain.InnerDatabase;
      if (Problem = '') and not GDryRun then Problem := CheckCopy(GData, Tar);
      if Inside then GData.DatabaseFile := '';
    end;
    if Problem <> '' then CopyFails(State, Problem);
  end;
  if GData.Files > 0 then
  begin
    // (n8n can run as another user in a container that somebody has made, so its files keep their owners.)
    if Inside then
      Code := RunWithInput('docker.exe', UnpackCommand('/x/.n8n', 'tar -xf - -C /x'), '', Tar)
    else
      Code := RunWithInput('docker.exe', UnpackCommand('/data', 'tar -xf - -C /data --strip-components=1 && chown -R node:node /data && ' +
        'chmod 700 /data && if [ -f /data/config ]; then chmod 600 /data/config; fi'), '', Tar);
    if Code <> 0 then CopyFails('The data could not be copied to Docker.', ErrorOf('The docker command', Code));
  end;
  if Inside then
    New := InNewVolume(GData, Volume)
  else
  begin
    New := NoData;
    New.Method := MethodDocker;
    New.Folder := '/home/node/.n8n';
    New.FileName := GData.FileName;
    New.Mount := 'volume';
    New.Source := Volume;
    New.Target := New.Folder;
    New.Mounts := Volume + ':' + New.Folder;
    New.AllMounts := 'volume|' + Volume + '|' + New.Folder;
  end;
  New.Image := GDockerImage;
  // What has to be in the volume: everything that is in the copy, also the contents of volumes and folders inside this one.
  InVolume := New;
  InVolume.Mounts := Volume + ':' + New.Folder;
  InVolume.Fixed := '';
  if Inside then InVolume.DatabaseFile := GPlain.InnerDatabase;            // (it is not there yet)
  if not GDryRun and (GData.Files > 0) then
  begin
    Problem := CountData(InVolume);
    if Problem = '' then Problem := CheckCopy(InVolume, Tar);
    if Problem <> '' then CopyFails('The data in Docker is incomplete.', Problem);
  end;
  if GBackupDir = '' then DeleteFile(Tar);
  if not Inside then Exit;
  if GPlain.InnerDatabase <> '' then
  begin
    CopyInnerDatabase;
    InVolume.DatabaseFile := '';
    Problem := CountData(InVolume);
    if Problem <> '' then CopyFails('The data in Docker is incomplete.', Problem);
    New.Files := InVolume.Files;
    New.Bytes := InVolume.Bytes;
  end;
  // From here on the volume has the data of this n8n.
  GData := New;
  GDataBefore := New;
end;

// The new n8n works. From here on the record is the one of a Docker install, so nothing deletes what somebody makes in it, also when Setup is
// cut off now. The names in Docker come first, so the record is never half of each.
procedure NowInDocker(const Number: String);
begin
  SaveMark('docker_name', Cfg.DockerName);
  SaveMark('docker_volume', Cfg.DockerVolume);
  SaveMark('docker_project', GProject);
  SaveMark('docker_image', GDockerImage);
  SaveMark('moved_from', GOld.Method);
  if GData.Files > 0 then SaveMark('moved_data', PathForRecord(GData.Folder));
  if GOld.Method = MethodWsl then SaveMark('moved_distro', GData.Distro);
  if S2B(LoadState('path_added', '0')) then SaveMark('moved_path', '1');
  SaveMark('method', MethodDocker);
  SaveMark('n8n_version', Number);
  SaveMark('port', IntToStr(Cfg.Port));
  SaveMark('lan', B2S(Cfg.Lan));
  SaveMark('forwarding', GForwarding);                                  // one that could not be removed, see SettleNetwork
  SaveMark('change_forwarding', '');
  GForwardingLater := '';
  SetArrayLength(GForwardingsGone, 0);
  TakeMarkAway;
  GMoved := True;
  GMark.Kind := '';
  GUpTried := False;
  GNewRan := False;
  GVolumeIsNew := False;
  SetArrayLength(GFilesBefore, 0);
  SetArrayLength(GSettingsBefore, 0);
  SetArrayLength(GSettingsNow, 0);
end;

procedure MoveToDocker;
var
  Tag, Number, Problem, Services: String;
  WithRunners, Late: Boolean;
  Start: TStart;
  Code: Integer;
begin
  GOldIsThere := False;
  GFilesAreNew := not DirExists(AppDir + '\local-files');
  NeedDocker;
  if GOld.Method = MethodGlobal then
  begin
    GGlobalRoot := OwnGlobalRoot(AppDir);
    FailIf(MayNotStop(PathsOfGlobalN8n(GGlobalRoot), InstallPort(AppDir)));
  end;
  if GOld.Method = MethodFolder then FailIf(MayNotStop([AppDir + '\node\', AppDir + '\node_modules\'], 0));

  WithRunners := not GOld.CodeInside;
  DownloadDocker(Tag, Number, WithRunners);
  GDockerImage := DockerImage + ':' + Tag;
  GRunnersImage := '';
  if WithRunners then GRunnersImage := RunnersImage + ':' + Tag;
  GN8nVersion := Number;
  PrepareSandbox(Number);
  Problem := WriteMoveFiles(Tag, Number, WithRunners);
  if Problem <> '' then Fail(CannotMoveIt(Problem));
  if (GOld.Method = MethodWsl) and GData.NoTar and (GData.Files > 0) then
  begin
    GWslDistro := GData.Distro;
    WslAsk('');
    WslAddTar;
  end;
  RemoveForwardings;

  // The new n8n is on this computer now, so the old one stands still only for as long as the copy and the first start take.
  RememberPorts;
  FailIf(StopOldOption(GOld.Method));
  CloseStartWindow(AppDir);
  GOldCodeNodes := True;
  BeginChange(GOld.Version, Number, True);
  SaveMark('change_name', Cfg.DockerName);
  SaveMark('change_project', GProject);
  PortIsFree(False);
  FillNewVolume;
  WriteDockerFiles(Tag, Number, WithRunners);

  Step('Starting ' + N8nOf(Number) + '...');
  GUpTried := True;
  GNewRan := True;
  // Until the record is the new one, Docker must not start this n8n by itself: after a restart of the computer it would take the port of the
  // old one. (The sandbox comes when n8n works, see FinishSandbox.)
  Services := AllButSandbox(Cfg.Sandbox);
  Code := RunCompose(AppDir, 'create' + Services);
  if Code = 0 then Code := RunCmd('docker update --restart=no ' + Cfg.DockerName, '');
  if Code = 0 then Code := RunCompose(AppDir, 'up -d' + Services);
  if Code <> 0 then
    Fail(ErrorMessage(N8nOf(Number) + ' could not be started in Docker.', '', ComposeSaid(Code)));
  Start := CheckStart('-Compose ' + Q(AppDir));
  if Start.State = 'runners' then CodeNodesDoNotWork(AsSentence(Start.Reason));
  Late := (Start.State <> 'ready') and (Start.State <> 'runners');         // also when nobody can say whether it has started

  GOldPlace := '';
  if GData.Files > 0 then GOldPlace := DataInWords(GData);
  NowInDocker(Number);
  RunCmd('docker update --restart=unless-stopped ' + Cfg.DockerName, '');
  GData := DataOf(AppDir, MethodDocker);
  WriteDockerScripts;
  SetSettingsAside([SettingsFile(AppDir)]);
  SayAboutPython(WithRunners, GOld.CodeInside, Number);
  if GOld.Later <> '' then
    SayAtTheEnd('The following settings contain a local folder or address and were disabled in .env: ' +
      ReplaceAll(GOld.Later, ' ', ', ') + '. See the comments in .env to enable them.');
  if GOld.OpenedByHand then
    SayAtTheEnd('n8n is accessible from this computer only. To allow access from other devices, run Setup again, select Custom install, then ' +
      'select "Allow access from other devices on the network".');

  if Late then
  begin
    GFound.Workflows := -1;
    GFound.Credentials := -1;
    GFound.Problem := 'n8n has not responded yet.';
    SayAtTheEnd(OldComesLater);
  end
  else
  begin
    FindWorkflows;
    RemoveOldProgram(GOld.Method);
  end;
  ShowMovedPage(Late);
end;
