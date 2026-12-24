// ---------------------------------------------------------------------------
// docker.iss - n8n in Docker, with Docker Compose
//
//   compose.yml     says which containers there are: n8n, and one next to it that runs its Code nodes (compose.iss writes it)
//   .env            has the settings, and belongs to the person
//   Cfg.DockerName  is the container of n8n; it starts together with Docker Desktop
//   Cfg.DockerVolume  is where the workflows and passwords are; it survives updates, and removal too unless the person says so
// ---------------------------------------------------------------------------

var
  GOldData: Boolean;            // the volume has the data of an earlier n8n, and the new one goes on with it
  GDataVersion: String;         // from which n8n that data is, when the settings file that was left with it or the data says so
  GVolumeIsNew: Boolean;        // there was no such volume before
  GUpTried: Boolean;            // Docker Compose was told to start n8n, so there can be containers
  GOldIsThere: Boolean;         // the new n8n takes the place of one that is in Docker already
  GOldIsPlain: Boolean;         // that one is a container without Docker Compose, as it was up to version 0.3.1
  GOldCodeNodes: Boolean;       // its Code nodes worked, as far as Docker can say
  GFilesAreNew: Boolean;        // there was no folder local-files before

// ---------------------------------------------------------------------------
// The names of the container, of the volume and of the Compose project
// ---------------------------------------------------------------------------

type
  // What Docker says about them. The words are at the top of docker-names.ps1.
  TDockerNames = record
    ContainerState, ContainerNext, VolumeState, VolumeBy, VolumeNext, Project: String;
  end;

// Asks Docker about the names in Cfg, for an n8n in Dir. False when it did not say, after a message that says why.
function AskDockerNames(const Dir: String; var Names: TDockerNames): Boolean;
var
  Lines: TArrayOfString;
  Answer, Params, Installs, Container, Volume, State, Problem: String;
  Code, I: Integer;
begin
  Installs := '';
  for I := 0 to GetArrayLength(GInstalls) - 1 do
    if (GInstalls[I].Method = MethodDocker) and (CompareText(GInstalls[I].Dir, Dir) <> 0) and
       DockerNamesOf(GInstalls[I].Dir, Container, Volume) and IsSafeName(Container) and IsSafeName(Volume) then
    begin
      if Installs <> '' then Installs := Installs + ';';
      Installs := Installs + Container + '=' + Volume;
    end;
  Answer := ExpandConstant('{tmp}\docker-names.ini');
  Params := '-Container ' + Cfg.DockerName + ' -Volume ' + Cfg.DockerVolume + ' -Dir ' + Q(WithEarlierFolders(Dir)) + ' -Answer ' + Q(Answer);
  if Installs <> '' then Params := Params + ' -Installs ' + Q(Installs);
  Code := 0;
  Problem := '';
  if GDryRun then
  begin
    FileLog('(dry run) would run: ' + PowerShellExe + ' ' + PsParams('docker-names.ps1', Params));
    // Test mode: /FAKENAMES=file is the answer, with a section for each name: [container n8n], [volume n8n_data].
    // A name that it does not have is free.
    Answer := Switch('FAKENAMES', '');
    Container := 'container ' + Cfg.DockerName;
    Volume := 'volume ' + Cfg.DockerVolume;
    State := GetIniString('names', 'state', 'ok', Answer);
    Names.Project := GetIniString('project', 'name', Lowercase(Cfg.DockerName), Answer);
  end
  else
  begin
    DeleteFile(Answer);
    ExtractTemporaryFile('docker-tag.ps1');
    ExtractTemporaryFile('common.ps1');
    ShowBusy(True);
    try
      Code := RunHelperCapture('docker-names.ps1', Params, Lines);
    finally
      ShowBusy(False);
    end;
    Container := 'container';
    Volume := 'volume';
    State := GetIniString('names', 'state', '', Answer);
    Names.Project := GetIniString('project', 'name', '', Answer);
    Problem := OddAnswer(FirstNonEmpty(Lines), Code);
  end;
  Names.ContainerState := GetIniString(Container, 'state', 'free', Answer);
  Names.ContainerNext := GetIniString(Container, 'next', '', Answer);
  Names.VolumeState := GetIniString(Volume, 'state', 'none', Answer);
  Names.VolumeBy := GetIniString(Volume, 'by', '', Answer);
  Names.VolumeNext := GetIniString(Volume, 'next', '', Answer);
  GVolumeBytes := StrToInt64Def(GetIniString(Volume, 'size', '', Answer), -1);
  Result := State = 'ok';
  if not Result then
    Complain(ErrorMessage('The existing Docker containers and volumes could not be read.', '', GetIniString('names', 'problem', Problem, Answer)));
end;

// The names for an n8n that moves to Docker (move.iss).
function SettleMove(const Dir: String): Boolean; forward;
procedure RemoveOlderContainers(const Dir: String); forward;
procedure MakeNewVolume; forward;
function RemoveMoveFromDocker(const Dir, Name, Project, Volume: String): String; forward;
function RemoveVolumeOfMove(const Dir, Volume: String): String; forward;
procedure FillNewVolume; forward;
// Further down in this file.
function NewestInSummary(const Major: String): String; forward;

// These two put another name into Cfg and on the Docker page. It still counts as one that Setup chose.
procedure SuggestContainer(const Name: String);
begin
  EdDockerName.Text := Name;
  GAuto.DockerName := Name;
  Cfg.DockerName := Name;
end;

procedure SuggestVolume(const Name: String);
begin
  EdDockerVolume.Text := Name;
  GAuto.DockerVolume := Name;
  Cfg.DockerVolume := Name;
end;

// An n8n that is updated keeps its names. With others it would seem to have lost its workflows.
function KeepDockerNames(const Dir, Container, Volume: String): Boolean;
var
  Names: TDockerNames;
  Problem, Next: String;
begin
  if (Cfg.DockerName <> Container) or (Cfg.DockerVolume <> Volume) then
    LogLine('Using the existing container ' + Container + ' and volume ' + Volume + '.');
  SuggestContainer(Container);
  SuggestVolume(Volume);
  // Up to version 0.3.1 Docker Compose did not make it, so its settings are in the container.
  Result := LookAtContainer(Dir);
  if not Result then Exit;
  if HasPlain(Dir) then
  begin
    SuggestSettings;
    CollectConfig;
  end;
  Problem := ProblemWithConfig;
  if Problem <> '' then
  begin
    Complain(Problem);
    Result := False;
    Exit;
  end;
  // Then it has no name in Docker Compose either, and its data can be in no volume yet.
  Next := '';
  if not InstallSetting(Dir, 'COMPOSE_PROJECT_NAME', GProject) then GProject := '';
  if (GProject = '') or HasPlain(Dir) then
  begin
    Result := AskDockerNames(Dir, Names);
    if GProject = '' then GProject := Names.Project;
    if Names.VolumeState <> 'none' then Next := Names.VolumeNext;
  end;
  if Result and HasPlain(Dir) then Result := FindContainerData(Next);
end;

// Finds names that are free in Docker, before anything is changed. A name that Setup suggested makes room for the next free one.
// For a name that somebody typed it says what is in the way. False when the install cannot go on like this.
function SettleDockerNames: Boolean;
var
  Dir, Container, Volume, Next: String;
  Names: TDockerNames;
  Again, SaidNo, Kept, KeptVolume, Settled: Boolean;
begin
  Result := False;
  CollectConfig;
  Dir := CutBackslash(WizardDirValue);
  // Somebody has said yes to taking over a container, has gone back, and comes here again.
  Again := GTakeOver and HasPlain(Dir) and (GPlain.Name = Cfg.DockerName);
  GTakeOver := False;
  GOldData := False;
  GDataVersion := '';
  GVolumeIsNew := False;
  GProject := '';
  if (InstallRecord(Dir, 'method') = MethodDocker) and DockerNamesOf(Dir, Container, Volume) then
  begin
    Result := KeepDockerNames(Dir, Container, Volume);
    Exit;
  end;
  if MovesToDocker(Dir) or SwitchesOption(Dir) then
  begin
    if SwitchesOption(Dir) then RemoveOlderContainers(Dir);
    Result := SettleMove(Dir);
    Exit;
  end;

  if not Again then ForgetContainer;
  SaidNo := False;
  Kept := HasKeptSettings(Dir);
  repeat
    if not AskDockerNames(Dir, Names) then Exit;
    Settled := True;
    KeptVolume := Kept and InstallSetting(Dir, 'DATA_VOLUME', Volume) and (Volume = Cfg.DockerVolume);
    if (Names.ContainerState = 'n8n') and not SaidNo then
      GTakeOver := AskYesNo('An n8n container named ' + Cfg.DockerName + ' already exists. It was not created by this installer.' + #13#10#13#10 +
        'Setup can migrate it to Docker Compose. Workflows, credentials and settings are preserved. A backup is created first.' + #13#10#13#10 +
        'Do you want to migrate the existing container?', False);
    if GTakeOver then
    begin
      Next := '';
      if Names.VolumeState <> 'none' then Next := Names.VolumeNext;
      if not TakeContainer(Dir, Next, Again) then Exit;
      GOldData := True;
      GDataVersion := GPlain.Version;
      Continue;
    end;
    if Again then
    begin
      // Now the answer was no. The pages still have the settings of that container, so it starts once more with the ones from before.
      Again := False;
      SaidNo := True;
      ForgetContainer;
      Settled := False;
      Continue;
    end;

    if (Names.ContainerState = 'n8n') or (Names.ContainerState = 'other') then
    begin
      if SwitchGiven('DOCKERNAME') or (Cfg.DockerName <> GAuto.DockerName) or (Names.ContainerNext = '') then
      begin
        Complain('The container name ' + Cfg.DockerName + ' is already in use. ' + ChooseAnother('name'));
        Exit;
      end;
      SuggestContainer(Names.ContainerNext);
      Settled := False;
    end
    else if (Names.VolumeState <> 'none') and (HalfCopyIn(Dir) = Cfg.DockerVolume) then
    begin
      // That is no data to go on with. When all of it is somewhere else, this volume is made again (RemoveHalfCopy), otherwise it stays.
      Settled := HalfCopyCanGo(Dir);
      GVolumeIsNew := Settled;
      if not Settled then SuggestVolume(Names.VolumeNext);
    end
    else if Names.VolumeState = 'used' then
    begin
      if SwitchGiven('DOCKERVOLUME') or (Cfg.DockerVolume <> GAuto.DockerVolume) or KeptVolume or (Names.VolumeNext = '') then
      begin
        Complain('The Docker volume ' + Cfg.DockerVolume + ' is already used by the container ' + Names.VolumeBy +
          '. Two instances of n8n cannot share the same data. ' + ChooseAnother('name'));
        Exit;
      end;
      SuggestVolume(Names.VolumeNext);
      Settled := False;
    end
    else if (Names.VolumeState = 'data') and KeptVolume then
    begin
      // The settings file and the data were left behind together, so the file says from which n8n they are.
      GOldData := True;
      if not InstallSetting(Dir, 'N8N_VERSION', GDataVersion) or not IsVersion(GDataVersion) then GDataVersion := '';
    end
    else if Names.VolumeState = 'data' then
    begin
      Volume := '';
      if Cfg.DockerChannel <> ChannelCustom then
        Volume := ' If the data was created with n8n v2, ' + N8nOf(NewestInSummary('2')) + ' is installed. It can be upgraded later.';
      GOldData := AskYesNo('Existing n8n data was found in the Docker volume ' + Cfg.DockerVolume + '.' + #13#10#13#10 +
        'Yes: Use the existing workflows and credentials.' + Volume + #13#10#13#10 +
        'No: Create a new volume. The existing data is not changed.' + #13#10#13#10 + 'Do you want to use the existing data?', True);
      Settled := GOldData;
      if not Settled then SuggestVolume(Names.VolumeNext);
    end
    else
      GVolumeIsNew := Names.VolumeState = 'none';
  until Settled;
  GProject := Names.Project;

  // The version that a settings file was left with counts for its data only. (On the Docker page the person saw it.)
  if Kept and not GOldData and (WizardSilent or IsExpress) and not SwitchGiven('DOCKERVERSION') then
  begin
    CbxDockerVersion.ItemIndex := ChannelNewest3;
    GAuto.DockerVersion := ChannelNewest3;
    CollectConfig;
  end;
  FileLog('In Docker: container ' + Cfg.DockerName + ', volume ' + Cfg.DockerVolume + ', Compose project ' + GProject);
  Result := True;
end;

// ---------------------------------------------------------------------------
// Where n8n in Docker keeps its data
// ---------------------------------------------------------------------------

// Which n8n that is, in the words of docker-data.ps1: the one in this folder, or the one that is going to be there.
function DataOfWhichN8n(const Dir: String): String;
var
  Container, Volume, ComposeFile: String;
  Text: AnsiString;
begin
  // (When its data was copied into a new volume, the files of Docker Compose say where it is.)
  if GTakeOver and (GNewVolume = '') then
    Result := '-Container ' + Cfg.DockerName
  // After an update that was cut off, the files of Docker Compose can be there already. The container from before has all its settings.
  else if HasPlain(Dir) and (GNewVolume = '') and DockerNamesOf(Dir, Container, Volume) then
    Result := '-Container ' + Q(GPlain.Name) + ' -Volume ' + Q(Volume)
  else if not IsUninstaller and (IsCompose(Dir) or HasKeptSettings(Dir)) and LoadEnvFile(Dir, Text) then
  begin
    Result := '-Dir ' + Q(Dir);
    if IsCompose(Dir) and FileExists(Dir + '\compose.yml') then Exit;
    // Setup is going to write this file there, so it counts already. (With everything in it, as compose.override.yml can have something
    // about each container.)
    ComposeFile := ExpandConstant('{tmp}\compose.yml');
    SaveStringToFile(ComposeFile, ComposeText(True), False);
    Result := Result + ' -File ' + Q(ComposeFile);
  end
  // (When a backup has brought another install option back, the record still has the names of the containers from before that.)
  else if ((InstallRecord(Dir, 'method') = MethodDocker) or ((InstallRecord(Dir, 'moved_from') = MethodDocker) and (Cfg.Method <> MethodDocker))) and
    DockerNamesOf(Dir, Container, Volume) then
    Result := '-Container ' + Q(Container) + ' -Volume ' + Q(Volume)
  else
    Result := '-Volume ' + Cfg.DockerVolume;
end;

// Test mode: this is what Docker says about the n8n in this folder. Its data is in its volume. With /FAKEMOUNT="kind|target|source;..."
// it has these: volume or bind (a folder of this computer), the name in the container, and which volume or folder it is. After that can
// come |readonly or |file. Another switch says it for the files of a backup, when that is given.
procedure TakeFakeMounts(const Dir, OtherSwitch: String);
var
  Mounts, Mount, Part, Text, Container, Volume, OldContainer, OldVolume, Problem: String;
  I: Integer;
begin
  Container := '';
  Volume := Cfg.DockerVolume;
  if (InstallRecord(Dir, 'method') = MethodDocker) and DockerNamesOf(Dir, OldContainer, OldVolume) then
  begin
    if ContainerIsThere(OldContainer, Problem) then Container := OldContainer;
    Volume := OldVolume;
  end;
  if HasPlain(Dir) then Container := GPlain.Name;
  SetIniString('data', 'home', '/home/node', GSettings);
  SetIniString('data', 'start', '/home/node', GSettings);
  SetIniString('data', 'container', Container, GSettings);

  Text := SettingOfN8n('N8N_USER_FOLDER');
  if Text = '' then Text := '/home/node';
  Mounts := Switch('FAKEMOUNT', 'volume|' + Text + '/.n8n|' + Volume);
  if OtherSwitch <> '' then Mounts := Switch(OtherSwitch, Mounts);
  I := 0;
  while Mounts <> '' do
  begin
    I := I + 1;
    Part := 'mount' + IntToStr(I);
    SplitOnce(Mounts, ';', Mount, Mounts);
    SplitOnce(Mount, '|', Text, Mount);
    SetIniString(Part, 'type', Text, GSettings);
    SplitOnce(Mount, '|', Text, Mount);
    SetIniString(Part, 'target', Text, GSettings);
    SplitOnce(Mount, '|', Text, Mount);
    SetIniString(Part, 'source', Text, GSettings);
    SetIniString(Part, 'fixed', Mount, GSettings);
    SetIniString(Part, 'there', B2S((SwitchGiven('FAKEDATASIZE') or (GVolumeBytes > 0)) and (Switch('FAKEVOLUME', '') <> 'gone')), GSettings);
    SetIniString(Part, 'container', Container, GSettings);
  end;
end;

// Asks Docker about one n8n, in the words of docker-data.ps1. The answer is in the file GSettings then. Returns '', or why Docker did
// not say it.
function AskDockerData(const Which: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  GSettings := GenerateUniqueName(ExpandConstant('{tmp}'), '.ini');
  UnpackScript('docker-tag.ps1');
  UnpackScript('common.ps1');
  Code := RunHelperCapture('docker-data.ps1', Which + ' -Answer ' + Q(GSettings), Lines);
  if GetIniString('data', 'state', '', GSettings) <> 'ok' then
    Result := WithCause('The data location of n8n could not be read from Docker', GetIniString('data', 'problem', OddAnswer(FirstNonEmpty(Lines), Code), GSettings));
end;

// The uninstaller removes the container, so what that one has counts. When there is none any more, the files of Docker Compose can
// say more than the name of the volume does. They can be damaged, though.
procedure AskComposeToo(const Dir: String);
var
  AboutVolume: String;
begin
  if (GetIniString('data', 'container', '', GSettings) <> '') or not FileExists(Dir + '\compose.yml') then Exit;
  AboutVolume := GSettings;
  if AskDockerData('-Dir ' + Q(Dir)) = '' then
    DeleteFile(AboutVolume)
  else
  begin
    DeleteFile(GSettings);
    GSettings := AboutVolume;
  end;
end;

// Fills in D with what Docker said, see AskDockerData: with which settings an n8n runs, and which volumes and folders of this computer it
// has. It is the one in the folder Dir, with the settings in the folder From.
procedure ReadDockerData(const Dir, From: String; var D: TData);
var
  Moved: TArrayOfString;
  Part, Home, Mount, Source, Target, Fixed, There: String;
  I: Integer;
begin
  Moved := FoldersSince(Dir, From);
  D.Image := GetIniString('data', 'image', '', GSettings);
  Home := SettingOfN8n('N8N_USER_FOLDER');
  if Home = '' then Home := GetIniString('data', 'home', '', GSettings);
  if Home = '' then
  begin
    D.Problem := 'The home folder of the container user ' + GetIniString('data', 'user', '', GSettings) + ' could not be determined.';
    Exit;
  end;
  ReadDataSettings(Home, GetIniString('data', 'start', '', GSettings), D);

  // A volume or folder can also lie inside another one. The innermost one around the data has it.
  I := 1;
  Part := 'mount1';
  Mount := GetIniString(Part, 'type', '', GSettings);
  while Mount <> '' do
  begin
    Source := GetIniString(Part, 'source', '', GSettings);
    Target := GetIniString(Part, 'target', '', GSettings);
    There := GetIniString(Part, 'there', '', GSettings);
    if (Mount = 'bind') and (PathNow(Moved, Dir, Source) <> Source) then
    begin
      Source := PathNow(Moved, Dir, Source);
      if not GDryRun then There := B2S(FileOrDirExists(Source));
    end;
    if (Mount = 'volume') or (Mount = 'bind') then
    begin
      AddLine(D.AllMounts, Mount + '|' + Source + '|' + Target);
      if PathInside(D.Folder, Target) <> '' then
      begin
        D.Mounts := D.Mounts + #13#10 + Source + ':' + Target;
        Fixed := GetIniString(Part, 'fixed', '', GSettings);
        if Fixed <> '' then AddLine(D.Fixed, Fixed + '|' + Target + '|' + Source);
      end
      else if ((D.Folder = Target) or (PathInside(Target, D.Folder) <> '')) and (Length(Target) > Length(D.Target)) then
      begin
        D.Mount := Mount;
        D.Source := Source;
        D.Target := Target;
        D.IsThere := There = '1';
        D.Container := GetIniString(Part, 'container', '', GSettings);
      end;
    end;
    I := I + 1;
    Part := 'mount' + IntToStr(I);
    Mount := GetIniString(Part, 'type', '', GSettings);
  end;
  if D.Mount <> '' then
    D.Mounts := D.Source + ':' + D.Target + D.Mounts
  else
    D.Container := GetIniString('data', 'container', '', GSettings);
end;

// Test mode: Docker is not asked.
procedure TakeFakeDockerData(const Params, Dir, OtherSwitch: String);
begin
  FileLog('(dry run) would run: ' + PowerShellExe + ' ' + PsParams('docker-data.ps1', Params));
  TakeFakeSettings;
  TakeFakeMounts(Dir, OtherSwitch);
end;

// Asks Docker about the n8n in this folder, or about the one that is going to be there.
procedure FindDockerData(const Dir: String; var D: TData);
var
  Params, Container, Volume: String;
begin
  ForgetComposeNames;
  if IsUninstaller and not DockerNamesOf(Dir, Container, Volume) then
  begin
    D.Problem := 'The container and volume names of this installation are unknown.';
    Exit;
  end;
  Params := DataOfWhichN8n(Dir);
  if GDryRun then
    TakeFakeDockerData(Params, Dir, '')
  else
  begin
    D.Problem := AskDockerData(Params);
    // A mistake in the files of today can be why somebody restores a backup. As long as nothing is changed, the container knows it too.
    if (D.Problem <> '') and not IsUninstaller and (GMark.Kind = '') and IsRestore and (Pos('-Dir ', Params) = 1) then
      if AskDockerData('-Container ' + Cfg.DockerName) = '' then D.Problem := '';
  end;
  if D.Problem <> '' then Exit;
  if IsUninstaller and not GDryRun then AskComposeToo(Dir);
  ReadDockerData(Dir, Dir, D);
end;

// The compose.yml that goes with the settings in a backup. An n8n that Docker Compose did not make had none, so there it is the one that
// Setup is going to write.
function ComposeOfBackup(const From: String): String;
var
  Version: String;
  WithRunners: Boolean;
begin
  Result := From + '\compose.yml';
  if FileExists(Result) then Exit;
  Result := ExpandConstant('{tmp}\compose.yml');
  // (An n8n v1 has no container for Code nodes.)
  WithRunners := InstallSetting(From, 'N8N_VERSION', Version) and (CompareDotted(Version, '2') >= 0) and not CodeNodesInside(From);
  SaveStringToFile(Result, ComposeText(WithRunners), False);
end;

// Where would the data be when the files of a backup are in the folder of this n8n, with the additions to compose.yml that the folder
// Additions has? What belongs to this n8n is as it is today. OtherSwitch is the answer in test mode.
function DataWithBackup(const Dir, From, Additions, OtherSwitch: String): TData;
var
  Params, Path: String;
  Env: AnsiString;
begin
  Result := NoData;
  Result.Method := MethodDocker;
  GDotEnv := '';
  Params := '-Dir ' + Q(Dir) + ' -File ' + Q(ComposeOfBackup(From)) + ' -Additions ' + Q(Additions);
  if GDryRun then
    TakeFakeDockerData(Params, Dir, OtherSwitch)
  else
  begin
    LoadStringFromFile(EnvFile(From), Env);
    CorrectFolders(Env, 'env', FoldersSince(Dir, From), Dir);
    SetDockerNames(Env);
    KeepUserFolder(Env, Dir);
    Path := ExpandConstant('{tmp}\backup.env');
    SaveStringToFile(Path, Env, False);
    Result.Problem := AskDockerData(Params + ' -EnvFile ' + Q(Path));
    DeleteFile(Path);                                    // there can be passwords in it
  end;
  if Result.Problem = '' then ReadDockerData(Dir, From, Result);
  DeleteFile(GSettings);
end;

// ---------------------------------------------------------------------------
// Which n8n
// ---------------------------------------------------------------------------

var
  GDockerHubAsked: String;      // for which n8n Docker Hub was asked: '2', '3', both, or '' when it was not asked yet
  GDockerHubProblem: String;    // why it did not say which one is the newest

// Asks Docker Hub for the newest n8n v2 or the newest stable n8n v3 (Major is '2' or '3'). '' when it did not say.
function AskDockerHub(const Major: String): String;
var
  Lines: TArrayOfString;
  Code, I: Integer;
  Head, Tail, Problem: String;
begin
  Result := '';
  Problem := '';
  GDockerHubAsked := GDockerHubAsked + Major;
  FileLog('Checking Docker Hub for the latest version of n8n v' + Major + '.');
  // Test hook: with /DRYRUN, /FAKEHUB=2.50.17;3.6.8 pretends that these are the newest n8n v2 and the newest n8n v3, and
  // /FAKEHUBMSG="..." is why it did not say.
  if GDryRun then
  begin
    Tail := Switch('FAKEHUB', '');
    while Tail <> '' do
    begin
      SplitOnce(Tail, ';', Head, Tail);
      if Copy(Head, 1, 2) = Major + '.' then Result := Head;
    end;
    if Result = '' then
      GDockerHubProblem := Switch('FAKEHUBMSG', 'Docker Hub is not available in test mode.');
    Exit;
  end;
  Code := RunHelperCapture('docker-tag.ps1', '-Major ' + Major, Lines);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Trim(Lines[I]), '=', Head, Tail);
    if (Head = 'v' + Major) and IsTagSafe(Tail) then Result := Tail;
    if Head = 'error' then Problem := Tail;
  end;
  if Result <> '' then Exit;
  if Problem = '' then Problem := OddAnswer(FirstNonEmpty(Lines), Code);
  GDockerHubProblem := Problem;
end;

// The newest n8n v2 or n8n v3. The check for updates on the first page has mostly found it. Otherwise Docker Hub is asked once more. '' when it
// did not say; GDockerHubProblem then has the reason.
function NewestOf(const Major: String): String;
begin
  if Major = '3' then Result := GNewestDocker3 else Result := GNewestDocker2;
  if (Result <> '') or (Pos(Major, GDockerHubAsked) > 0) then Exit;
  Result := AskDockerHub(Major);
  if Major = '3' then GNewestDocker3 := Result else GNewestDocker2 := Result;
end;

// The n8n v2 or n8n v3 that a first install takes when Docker Hub does not say which one is the newest.
function BuiltInVersion(const Major: String): String;
begin
  if Major = '3' then Result := DockerFallbackTag3 else Result := DockerFallbackTag;
end;

// The newest n8n v2 or n8n v3 for a first install. That one can go on without Docker Hub, with the version that is built in.
function NewestOrBuiltIn(const Major: String): String;
begin
  Result := NewestOf(Major);
  if Result <> '' then Exit;
  Result := BuiltInVersion(Major);
  LogLine(ErrorLine('Warning: The latest version of n8n v' + Major + ' could not be determined. ' + N8nOf(Result) + ' is installed instead.', GDockerHubProblem));
end;

function ChosenMajor: String;
begin
  if Cfg.DockerChannel = ChannelNewest3 then Result := '3' else Result := '2';
end;

// Which n8n it will be, as far as that is known before the download: a version that was typed, or only "2" or "3".
function ExpectedVersion: String;
begin
  Result := '2';
  if Cfg.Method <> MethodDocker then Exit;
  if Cfg.DockerChannel = ChannelCustom then
    Result := Cfg.DockerCustomTag
  else if not GOldData then
    Result := ChosenMajor
  else if GDataVersion <> '' then
    Result := GDataVersion;
  // A word such as "next" stands for one of the newest.
  if CompareDotted(Result, '1') < 0 then Result := '3';
end;

// The n8n whose place this one takes, or whose data it goes on with. '' when there was none, or when it is not known which.
function VersionBefore: String;
var
  Dir: String;
begin
  Result := '';
  Dir := CutBackslash(WizardDirValue);
  if InstallRecord(Dir, 'method') = Cfg.Method then Result := VersionOfData(Dir)
  else if MovesToDocker(Dir) then Result := GOld.Version
  else if GOldData and (Cfg.Method = MethodDocker) then Result := GDataVersion;
  if CompareDotted(Result, '1') < 0 then Result := '';
end;

// Does an n8n v2 become an n8n v3? Number is the version that it will be.
function GoesFrom2To3(const Number: String): Boolean;
begin
  Result := (CompareDotted(VersionBefore, '2') >= 0) and (CompareDotted(VersionBefore, '3') < 0) and (CompareDotted(Number, '3') >= 0);
end;

// Can community nodes that n8n has not checked be installed in the n8n that it will be? What was chosen counts. When nobody has
// chosen, it goes on as the n8n before it, whose workflows can have such nodes. One that starts empty does what its version
// does by itself. Number is that version.
function WantsUnverified(const Number: String): Boolean;
var
  Dir, From, Before, Value: String;
begin
  Result := Cfg.Unverified;
  if Cfg.UnverifiedChosen then Exit;
  Dir := CutBackslash(WizardDirValue);
  Before := VersionBefore;
  if Before = '' then Before := Number;
  Value := '';
  From := SettingsOf(BackupFor(Dir), Dir);
  if MovesToDocker(Dir) then Value := GOld.Unverified
  else if (From = Dir) and (Cfg.Method = MethodDocker) and HasPlain(Dir) then Value := GPlain.Unverified
  else if (InstallRecord(Dir, 'method') = Cfg.Method) or HasKeptSettings(Dir) then InstallSetting(From, UnverifiedSetting, Value);
  Result := AllowsUnverified(Value, Before);
end;

// Can the data say from which n8n it is? Another database cannot be asked.
function DataSaysVersion: Boolean;
begin
  Result := (GData.Database = '') and not GData.UnknownDatabase;
end;

// Where the data is that the new n8n goes on with, as a part of a sentence.
function OldDataPlace: String;
begin
  if GData.Folder = '' then Result := 'in the Docker volume ' + Cfg.DockerVolume else Result := DataPlace(GData);
end;

// Docker cannot give another container what is only inside this one. So data-version.js gets a container with a copy of n8n's database, which is
// removed again after that. Returns its ID, or '' when Docker did not make it, and then Reason says why.
function ContainerWithDatabase(const Image, Path: String; var Reason: String): String;
var
  Lines, Endings: TArrayOfString;
  Params, Said: String;
  I, Code: Integer;
begin
  Reason := '';
  Params := 'create -i --network none --label com.docker.compose.project=' + GProject + ' --label com.docker.compose.oneoff=True --entrypoint node ' +
    Image + ' - ' + Q('/tmp/' + NameInDocker(Path));
  if GDryRun then
  begin
    LogLine('  (dry run) would run: docker ' + Params);
    Result := 'the-new-container';
    Exit;
  end;
  CaptureTool('docker.exe', Params, Lines, Code);
  Result := FirstNonEmpty(Lines);
  if (Code <> 0) or (Result = '') then
  begin
    Result := '';
    Reason := AsSentence(FirstNonEmpty(GCaptureErrors));
    Exit;
  end;
  // (What is not in the database yet is in the file -wal next to it, when there is one.)
  Endings := ['', '-wal', '-shm'];
  for I := 0 to GetArrayLength(Endings) - 1 do
  begin
    CaptureCmd('docker cp ' + Q(GData.Container + ':' + Path + Endings[I]) + ' - | docker cp - ' + Result + ':/tmp', Lines, Code);
    Said := StringJoin(#13#10, GCaptureErrors);
    if (Code <> 0) and (Pos(CopyNotFound, Lowercase(Said)) = 0) and (Reason = '') then Reason := AsSentence(FirstNonEmpty(GCaptureErrors));
  end;
end;

// From which n8n is that data? It is '2.50.17', or only '2' or '1' when the data does not say it exactly, or 'none' when no n8n has
// used it yet. Windows cannot open a volume, so data-version.js looks, in a container of n8n.
function DataVersion(const Image: String): String;
var
  Lines: TArrayOfString;
  Command, Reason, Path, Kind, Source, Target, Id: String;
  Code: Integer;
begin
  if not DataSaysVersion then
    Fail(ErrorMessage('The n8n version of the existing data could not be determined.',
      'No changes were made. Enter the installed version of n8n under Specific version on the Docker Settings page.',
      'The version cannot be read from this database: ' + DatabaseInWords(GData)));
  Path := GData.DatabaseFile;
  if (Path = '') and HasPlain(CutBackslash(WizardDirValue)) then Path := GPlain.InnerDatabase;
  if Path = '' then Path := GData.Folder + '/' + GData.FileName;
  ExtractTemporaryFile('data-version.js');
  Reason := '';
  Id := '';
  if (GData.Folder <> '') and (GData.Container <> '') and not MountAround(GData, Path, Kind, Source, Target) then
  begin
    Id := ContainerWithDatabase(Image, Path, Reason);
    Command := 'docker start -a -i ' + Id;
  end
  else
  begin
    if (GData.Folder = '') or not MountAround(GData, Path, Kind, Source, Target) then
    begin
      Source := Cfg.DockerVolume;
      Target := '/home/node/.n8n';
      Path := Target + '/database.sqlite';
    end;
    Command := 'docker run --rm -i --network none -v ' + Q(Source + ':' + Target + ':ro') + ' --entrypoint node ' + Image + ' - ' + Q(Path);
  end;
  Command := Command + ' < ' + Q(ExpandConstant('{tmp}\data-version.js'));
  if Reason <> '' then
    Result := ''
  else if GDryRun then
  begin
    // Test mode: /FAKEDATA=2.50.17 is what it finds, and /FAKEDATA="error: ..." is why it cannot.
    LogLine('  (dry run) would run: ' + Command);
    Result := Switch('FAKEDATA', 'none');
    if Copy(Result, 1, 7) = 'error: ' then
    begin
      Reason := Copy(Result, 8, Length(Result));
      Result := '';
    end;
  end
  else
  begin
    FileLog('> ' + Command);
    CaptureCmd(Command, Lines, Code);
    Result := FirstNonEmpty(Lines);
    if Code <> 0 then
    begin
      Reason := FirstNonEmpty(GCaptureErrors);
      if Reason = '' then Reason := OddAnswer(Result, Code);
      Result := '';
    end
    else
      Reason := OddAnswer(Result, Code);
  end;
  if (Id <> '') and not GDryRun then CaptureTool('docker.exe', 'rm -f ' + Id, Lines, Code);
  if not IsVersion(Result) and (Result <> '2') and (Result <> '1') and (Result <> 'none') then
    Fail(ErrorMessage('The n8n version of the data ' + OldDataPlace + ' could not be determined.', '', Reason));
  if Result = 'none' then
    LogLine('No existing n8n data found ' + OldDataPlace + '.')
  else
    LogLine('The existing data was created with ' + N8nOf(Result) + '.');
  GDataVersion := Result;
end;

// n8n v1 cannot become n8n v3 in one step. n8n v2 has to run in between, and its Migration Report says what to change in the workflows.
function SkipsN8n2(const Have, Want: String): Boolean;
begin
  Result := (Have <> '') and (Have <> 'none') and IsVersion(Want) and (CompareDotted(Have, '2') < 0) and (CompareDotted(Want, '3') >= 0);
end;

function NoNewest(const Major: String): String;
begin
  Result := ErrorMessage('The latest version of n8n v' + Major + ' could not be determined.',
    'No changes were made. Check the internet connection, then try again.', GDockerHubProblem);
end;

var
  GN8n2First: Boolean;          // the answer was to install n8n v2 now, and n8n v3 after that

// Asks whether to install the newest n8n v2 now. With Yes it is chosen on the pages, in place of the n8n v3 that was chosen there. Without that,
// Problem says what stands in the way, and it is '' when the person said no. Place: see VersionFits.
function TakeN8n2First(const Have, Newest, Place: String; var Problem: String): Boolean;
var
  Skipped: String;
begin
  Result := False;
  Problem := '';
  Skipped := N8nOf(Have) + ' is installed.';
  if Place <> '' then Skipped := 'The data ' + Place + ' was created with ' + N8nOf(Have) + '.';
  Skipped := 'A direct upgrade from n8n v1 to n8n v3 is not supported. ' + Skipped;
  if not SomebodyIsThere then
    Problem := ErrorMessage(Skipped, 'No changes were made. Install n8n v2 first and start it once. Then upgrade to n8n v3.', '')
  else if Newest = '' then
    Problem := NoNewest('2')
  else
    Result := AskYesNo(Skipped + #13#10#13#10 +
      'Setup can install ' + N8nOf(Newest) + ' now. The upgrade to n8n v3 is available after that.' + #13#10#13#10 +
      'Do you want to install ' + N8nOf(Newest) + '?', False);
  if not Result then Exit;
  GN8n2First := True;
  EdDockerTag.Text := '';
  CbxDockerVersion.ItemIndex := ChannelNewest2;
  Cfg.DockerCustomTag := '';
  Cfg.DockerChannel := ChannelNewest2;
end;

// The last page says why it is an n8n v2, and what comes next.
procedure SayWhyN8n2(const Tag, Major: String);
begin
  SayAtTheEnd(N8nOf(Tag) + ' was installed because the existing data was created with n8n v' + Major +
    '. To upgrade to n8n v3, check Settings > Migration Report in n8n first. Then click Update n8n in the Start menu and select Upgrade to n8n v3.');
end;

var
  GVersionAgreed: String;       // the last two versions for which the answer was yes, so that it is not asked twice

// Can n8n Want take the place of n8n Have? (From n8n v1 to n8n v3 it cannot, see SkipsN8n2, which comes first.) Place is where the data of an earlier n8n is, in the words of OldDataPlace, or '' for the n8n
// that is in the folder. When it cannot, Problem says why. When Problem is '', the person was asked and said no.
function VersionFits(const Have, Want, Place: String; var Problem: String): Boolean;
var
  Present, Question, Back: String;
begin
  Result := True;
  Problem := '';
  if (Have = '') or (Have = 'none') or not IsVersion(Want) or (GVersionAgreed = Have + ' ' + Want) then Exit;
  Present := 'the installed ' + VersionText(Have);
  if Place <> '' then Present := N8nOf(Have) + ', which created the data ' + Place;

  Question := '';
  if CompareDotted(Want, Have) < 0 then
  begin
    if ChangesExisting then
      Problem := NewerThanStable(Have, Want) + ' ' + NothingToUpdate
    else
      Question := N8nOf(Want) + ' is older than ' + Present + '. An older version may not be able to open the existing workflows.' + #13#10#13#10 +
        'Do you want to install ' + N8nOf(Want) + ' anyway?';
  end
  else if not IsVersion(Have) and (Copy(Want, 1, 2) = Have + '.') and (CompareDotted(Want, FirstWithVersion) < 0) then
    Question := 'The data ' + Place + ' was created with ' + N8nOf(Have) + '. The exact version could not be determined. ' + N8nOf(Want) +
      ' may be older and may not be able to open the existing workflows.' + #13#10#13#10 + 'Do you want to install ' + N8nOf(Want) + ' anyway?'
  else if (CompareDotted(Have, '3') < 0) and (CompareDotted(Want, '3') >= 0) then
  begin
    Back := 'The data is not backed up. The upgrade cannot be undone.';
    if BringsBack then
      Back := 'The data is backed up first. To return to ' + N8nOf(Have) + ', select Restore a backup. Changes made after the upgrade are not included in the backup.';
    Question := N8nOf(Have) + ' will be upgraded to ' + VersionText(Want) + '. Some nodes work differently in n8n v3.' + #13#10#13#10 +
      'Check Settings > Migration Report in n8n first. It lists the workflows that must be changed.' + #13#10#13#10 + Back + #13#10#13#10 +
      'Do you want to continue?';
  end;

  Result := (Problem = '') and ((Question = '') or AskYesNo(Question, False));
  if Result and (Question <> '') then GVersionAgreed := Have + ' ' + Want;
end;

// The newest n8n v2 or n8n v3, asked while the pages are still open.
function NewestBusy(const Major: String): String;
begin
  ShowBusy(True);
  try
    Result := NewestOf(Major);
  finally
    ShowBusy(False);
  end;
end;

// The version that was chosen on the pages: the one that was typed, or the newest n8n v2 or v3. '' when Docker Hub did not say. Have is the
// n8n that is in this folder.
function VersionToInstall(const Dir, Have: String): String;
begin
  Result := Cfg.DockerCustomTag;
  if Cfg.DockerChannel = ChannelCustom then Exit;
  Result := NewestBusy(ChosenMajor);
  // One that moves to Docker gets at least the version that it has.
  if not MovesToDocker(Dir) then Exit;
  if Result = '' then Result := NewestOrBuiltIn(ChosenMajor);
  if IsOlder(Result, Have) then Result := Have;
end;

// The number of the newest n8n v2 or n8n v3 in the summary: the one that NewestOrBuiltIn installs.
function NewestInSummary(const Major: String): String;
begin
  Result := NewestBusy(Major);
  if Result = '' then Result := BuiltInVersion(Major);
end;

// The version of n8n in the summary. The data of an earlier n8n decides it too, see DownloadDocker.
function DockerVersionText: String;
var
  Major, Have: String;
begin
  Result := Cfg.DockerCustomTag;
  if Cfg.DockerChannel = ChannelCustom then Exit;
  Major := ChosenMajor;
  Have := '';
  if GOldData then
  begin
    Have := GDataVersion;
    if Have = '' then
    begin
      Result := NewestInSummary('2') + ', or ' + NewestInSummary('3') + ' if the data was created with n8n v3';
      Exit;
    end;
    if CompareDotted(Have, '3') >= 0 then Major := '3' else Major := '2';
  end
  else if MovesToDocker(CutBackslash(WizardDirValue)) then
    Have := GOld.Version;
  Result := NewestInSummary(Major);
  if IsOlder(Result, Have) then Result := Have;
end;

// The last look before anything is changed: does the chosen version fit the n8n that is there? What is not known yet, because it
// takes the download first, is looked at again after that.
function CheckDockerVersions: Boolean;
var
  Dir, Have, Want, Newest, Place, Problem: String;
begin
  Result := True;
  Dir := CutBackslash(WizardDirValue);
  Place := '';
  if InstallRecord(Dir, 'method') = MethodDocker then
    Have := VersionOfData(Dir)
  else if MovesToDocker(Dir) then
    Have := GOld.Version
  else if GOldData and (Cfg.DockerChannel = ChannelCustom) then
  begin
    Have := GDataVersion;
    Place := OldDataPlace;
  end
  else
    Exit;

  Want := VersionToInstall(Dir, Have);
  if SkipsN8n2(Have, Want) then
  begin
    Newest := '';
    if SomebodyIsThere then Newest := NewestBusy('2');
    Result := TakeN8n2First(Have, Newest, Place, Problem);
    if Problem <> '' then Complain(Problem);
    if Result then CollectConfig;
    // (For the data of an n8n that is gone, DownloadDocker takes the newest n8n v2 now.)
    if not Result or (Place <> '') then Exit;
    Want := VersionToInstall(Dir, Have);
  end;
  if Want = '' then
  begin
    Complain(NoNewest(ChosenMajor));
    GDockerHubAsked := '';                   // the next try asks again
    Result := False;
    Exit;
  end;
  Result := VersionFits(Have, Want, Place, Problem);
  if Problem <> '' then Complain(Problem);
end;

// ---------------------------------------------------------------------------
// The install
// ---------------------------------------------------------------------------

// Which image Docker has under this name: its ID, or '' when there is none.
function ImageId(const Name: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if not GDryRun and CaptureTool('docker.exe', 'image inspect --format {{.Id}} ' + Name, Lines, Code) and (Code = 0) then
    Result := FirstNonEmpty(Lines);
end;

// Which of the images of this version Docker does not have yet: n8n, and the one that runs its Code nodes.
function ImagesNotThere(const Tag: String; const WithRunners: Boolean): String;
begin
  Result := '';
  if ImageId(DockerImage + ':' + Tag) = '' then Result := DockerImage + ':' + Tag;
  if WithRunners and (ImageId(RunnersImage + ':' + Tag) = '') then Result := Trim(Result + ' ' + RunnersImage + ':' + Tag);
end;

// The user has canceled before n8n was changed. Have is the version of the n8n that is there.
procedure FailCanceled(const Have: String);
var
  Changes: String;
begin
  GCanceled := True;
  Changes := 'No changes were made.';
  if GWslUpdated then Changes := 'WSL2 was updated. No other changes were made.';
  if HasInstall(AppDir) then
    Fail('The operation was canceled. ' + Changes + ' ' + N8nOf(Have) + ' is still installed.')
  else
    Fail('The installation was canceled. ' + Changes);
end;

// Finds out which n8n it will be, and downloads it. Tag is the name that the images have, and Number the version in numbers. WithRunners
// says whether it needs the container for Code nodes too, and is False after that when this version has none.
//
// The data of an earlier n8n decides it too. n8n cannot open data of a newer version, and going from n8n v2 to n8n v3 is a step of
// its own. Only an n8n can read from which version the data is, so the newest n8n v2 is downloaded first: that is mostly the
// right one already.
procedure DownloadDocker(var Tag, Number: String; var WithRunners: Boolean);
var
  Have, Reader, OnlyToRead, NotNeeded, Place, Problem: String;
  Wanted, Fits: Boolean;
begin
  Step('Determining the n8n version to install...');
  Wanted := WithRunners;
  Reader := '';
  OnlyToRead := '';
  if GOldData and (Cfg.DockerChannel <> ChannelCustom) then
  begin
    Have := GDataVersion;
    if (Have = '') and not DataSaysVersion then DataVersion('');
    if Have = '' then
    begin
      Reader := NewestOrBuiltIn('2');
      LogLine('  ' + N8nOf(Reader) + ' is used to read the version of the data ' + OldDataPlace + '.');
      OnlyToRead := ImagesNotThere(Reader, Wanted);
      PullImages(Reader, WithRunners, Number);
      Step('Reading the version of the existing data...');
      Have := DataVersion(DockerImage + ':' + Reader);
    end;
    if Have = 'none' then
      Tag := NewestOrBuiltIn(ChosenMajor)
    else if CompareDotted(Have, '3') >= 0 then
      Tag := NewestOrBuiltIn('3')
    else
      Tag := NewestOrBuiltIn('2');
    if IsVersion(Have) and (CompareDotted(Tag, Have) < 0) then Tag := Have;
    if (Have <> 'none') and (CompareDotted(Have, '3') < 0) then
      SayWhyN8n2(Tag, Copy(Have, 1, 1))
    else if (Have <> 'none') and (ChosenMajor <> '3') then
      SayAtTheEnd(N8nOf(Tag) + ' was installed because the existing data was created with n8n v3.');
  end
  else if Cfg.DockerChannel = ChannelCustom then
    Tag := Cfg.DockerCustomTag
  else
  begin
    Tag := NewestOrBuiltIn(ChosenMajor);
    if MovesToDocker(AppDir) and IsOlder(Tag, GOld.Version) then Tag := GOld.Version;
    Have := VersionOfData(AppDir);
    if (ChosenMajor = '2') and (GN8n2First or (IsUpdate and IsVersion(Have) and (CompareDotted(Have, '2') < 0))) then SayWhyN8n2(Tag, '1');
  end;
  LogLine('  ' + N8nOf(Tag));

  NotNeeded := '';
  if Tag <> Reader then
  begin
    WithRunners := Wanted;
    if Cfg.DockerChannel = ChannelCustom then NotNeeded := ImagesNotThere(Tag, Wanted);
    PullImages(Tag, WithRunners, Number);
    if Number <> Tag then LogLine('  ' + N8nOf(Number));
    if OnlyToRead <> '' then RunCmd('docker rmi ' + OnlyToRead, '');
  end;
  if IsRestore then Exit;                      // its data comes from the backup, together with this n8n

  // What a word such as "next" stands for is known now, and so is what the data says.
  Have := '';
  Place := '';
  if InstallRecord(AppDir, 'method') = MethodDocker then
  begin
    Have := VersionOfData(AppDir);
    if not IsVersion(Have) then Place := OldDataPlace;
  end
  else if MovesToDocker(AppDir) then
    Have := GOld.Version
  else if GOldData and (Cfg.DockerChannel = ChannelCustom) then
  begin
    Have := GDataVersion;
    Place := OldDataPlace;
  end;
  // (With another database, the person has typed the version. Then nothing can be compared.)
  if (Place <> '') and not IsVersion(Have) and (DataSaysVersion or (Cfg.DockerChannel <> ChannelCustom)) then
    Have := DataVersion(DockerImage + ':' + Tag);
  if not SkipsN8n2(Have, Number) then
    Fits := VersionFits(Have, Number, Place, Problem)
  else
  begin
    Fits := TakeN8n2First(Have, NewestOf('2'), Place, Problem);
    if Fits then
    begin
      Tag := NewestOf('2');
      LogLine('  ' + N8nOf(Tag));
      WithRunners := Wanted;
      PullImages(Tag, WithRunners, Number);
      if NotNeeded <> '' then RunCmd('docker rmi ' + NotNeeded, '');
      SayWhyN8n2(Tag, '1');
    end;
  end;
  if Fits then Exit;
  if Problem = '' then FailCanceled(Have);
  Fail(Problem);
end;

// The two services of Setup, as far as compose.yml has them.
function OurServices: String;
var
  Lines: TArrayOfString;
  Code, I: Integer;
begin
  Result := ' n8n runners';
  if GDryRun then Exit;
  Result := '';
  CaptureTool('docker.exe', 'compose --project-directory ' + Q(AppDir) + ' config --services', Lines, Code);
  for I := 0 to GetArrayLength(Lines) - 1 do
    if IsOurService(Trim(Lines[I])) then Result := Result + ' ' + Trim(Lines[I]);
end;

// The new compose.yml has no container for Code nodes, so Docker Compose would leave the one from before as it is. When it cannot be deleted, the
// next run finds it in the same way.
procedure RemoveOldRunner;
var
  Parts: TArrayOfString;
  Name, Service, Folder, Rest, Why: String;
  I: Integer;
begin
  Parts := ProjectParts('container', GProject, [GProject + '-runners-1|runners||']);
  for I := 0 to GetArrayLength(Parts) - 1 do
  begin
    SplitOnce(Parts[I], '|', Name, Rest);
    SplitOnce(Rest, '|', Service, Rest);
    SplitOnce(Rest, '|', Folder, Rest);
    if (Service <> 'runners') or ((Folder <> '') and not IsOwnFolder(Folder, AppDir)) then Continue;
    Why := DockerDeletes('rm -f -v ' + Name, 'Docker container ' + Name);
    if Why <> '' then SayAtTheEnd(StaysForNow('The previous task runner container', Why));
  end;
end;

// Writes compose.yml, n8n-task-runners.json and .env, and makes the folder for files.
procedure WriteDockerFiles(const Tag, Number: String; const WithRunners: Boolean);
var
  Config: AnsiString;
  FromBackup, WithSandbox: Boolean;
begin
  Step('Saving the settings...');
  WithSandbox := Cfg.Sandbox and not GSandbox.LeftAlone;
  // (Reading that file from the image can fail, so it comes before the first change.)
  FromBackup := IsRestore and BackupHas('n8n-task-runners.json');
  if WithRunners and not FromBackup then Config := RunnersConfig(Tag);
  BeginRestoring;
  PutContainerFiles;
  if not WithRunners and GOldIsThere and not GOldIsPlain then RemoveOldRunner;
  GComposeHash := WriteOwnFile('compose.yml', ComposeText(WithRunners), 'compose_sha256');
  GRunnersHash := LoadState('runners_sha256', '');
  if WithRunners or FromBackup then GRunnersHash := WriteOwnFile('n8n-task-runners.json', Config, 'runners_sha256');
  GSearxngHash := LoadState('searxng_sha256', '');
  if WithSandbox then GSearxngHash := WriteOwnFile('searxng-settings.yml', LoadTemplate('searxng-settings.yml'), 'searxng_sha256');
  if ((GMark.Kind <> '') or (InstallRecord(AppDir, 'method') = MethodDocker)) and not GDryRun then
  begin
    // When this run is cut off, the next one has to know that the person did not change these files.
    if (GMark.Kind = '') and (GOldOption = '') and (GRecordBefore.Path = '') then GRecordBefore := FileBefore(StateFile, StateFile);
    SaveState('compose_sha256', GComposeHash);
    SaveState('runners_sha256', GRunnersHash);
    if WithSandbox then SaveState('searxng_sha256', GSearxngHash);
  end;
  WriteEnvFile(Tag, Number);
  RestoreOverrides;
  MakeFilesFolder;
end;

// The version of the n8n whose data the new one goes on with, or '' when that is not known. (Of data from before n8n version 2.17.0 only the
// first number is.)
function VersionInDocker: String;
var
  Started: String;
begin
  Result := '';
  if (InstallRecord(AppDir, 'method') = MethodDocker) and not GTakeOver then Result := InstalledVersion(AppDir);
  // After an update that was cut off, .env says which n8n has been started last.
  if (GCutOff.Kind <> '') and InstallSetting(AppDir, 'N8N_VERSION', Started) and IsVersion(Started) then Result := Started;
  if not IsVersion(Result) then Result := GDataVersion;
  if not IsVersion(Result) then Result := '';
end;

// ---------------------------------------------------------------------------
// The n8n that is in Docker already
// ---------------------------------------------------------------------------

type
  TOldImage = record
    Name, Id: String;           // like docker.io/n8nio/n8n:3.6.8, and which image had that name before the download
  end;

var
  GOldImages: array of TOldImage;

procedure RememberImage(const Name: String);
var
  N, I: Integer;
begin
  N := GetArrayLength(GOldImages);
  for I := 0 to N - 1 do
    if GOldImages[I].Name = Name then Exit;
  SetArrayLength(GOldImages, N + 1);
  GOldImages[N].Name := Name;
  GOldImages[N].Id := ImageId(Name);
  if (GOldImages[N].Id = '') and not GDryRun then SetArrayLength(GOldImages, N);
end;

// Does the container for Code nodes run? One that Docker starts again and again does not. When n8n itself does not run now, or has no
// such container, nothing speaks against it.
// Test mode: /FAKERUNNERS=0 means that it does not.
function CodeNodesWork: Boolean;
var
  Lines: TArrayOfString;
  Service, Status, N8n, Runners: String;
  Code, I: Integer;
begin
  Result := not GDryRun or (Switch('FAKERUNNERS', '1') <> '0');
  if GDryRun then Exit;
  CaptureTool('docker.exe', 'ps -a --filter "label=com.docker.compose.project=' + GProject + '" --filter "label=com.docker.compose.oneoff=False" ' +
    '--format "{{.Label `com.docker.compose.service`}}|{{.Status}}"', Lines, Code);
  N8n := '';
  Runners := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Lines[I], '|', Service, Status);
    if Service = 'n8n' then N8n := Status;
    if Service = 'runners' then Runners := Status;
  end;
  if (Pos('Up ', N8n) <> 1) or (Runners = '') then Exit;
  // It is "Up Less than a second", "Up 5 seconds", "Up 3 minutes". Docker takes a container for started when it has run for 10 seconds:
  // https://docs.docker.com/engine/containers/start-containers-automatically/
  Result := Pos('Up ', Runners) = 1;
  if Result and (Pos(' second', Runners) > 0) then
    Result := StrToIntDef(Copy(Runners, 4, Pos(' second', Runners) - 4), 0) >= 10;
end;

// Finds out what the new n8n replaces, before the download and while it still runs: it may have to come back, and when it does not,
// its images are not needed any more.
procedure LookAtOldDocker;
var
  Lines: TArrayOfString;
  Settings, Name: String;
  Code: Integer;
begin
  if not GOldIsThere then Exit;
  GOldIsPlain := HasPlain(AppDir);
  // The mark is written just before the container gets the other name, so it may still have its own.
  if not GOldIsPlain or (GCutOff.Container <> GPlain.Name) then GCutOff.Container := '';
  // Somebody has deleted the container from before Docker Compose. Its data is there, but no n8n that could come back. The installer
  // that made it has written down which image it had.
  if not GOldIsPlain and not IsCompose(AppDir) then
  begin
    GOldIsThere := False;
    Name := InstallRecord(AppDir, 'docker_image');
    if Name <> '' then RememberImage(Name);
    Exit;
  end;
  GOldCodeNodes := True;
  // What an earlier run had downloaded before it was cut off goes too, unless this one needs it.
  if GCutOff.ToVersion <> '' then
  begin
    RememberImage(DockerImage + ':' + GCutOff.ToVersion);
    RememberImage(RunnersImage + ':' + GCutOff.ToVersion);
  end;
  if GOldIsPlain then
  begin
    // The image of a container that a person made is theirs. When its taking over was cut off, the record has no version of Setup yet.
    if GTakeOver or (InstallRecord(AppDir, 'installer_version') = '') then Exit;
    Name := DockerImage + ':' + InstalledVersion(AppDir);
    if not GDryRun then
    begin
      CaptureTool('docker.exe', 'inspect --type container --format {{.Config.Image}} ' + GPlain.Name, Lines, Code);
      Name := FirstNonEmpty(Lines);
    end;
    if Name <> '' then RememberImage(Name);
    Exit;
  end;
  // After an update that was cut off, the settings may name the new version already.
  Settings := AppDir;
  if GCutOff.Backup <> '' then Settings := BackupsDir(AppDir) + '\' + GCutOff.Backup + '\settings';
  if InstallSetting(Settings, 'N8N_VERSION', Name) and (Name <> '') then
  begin
    RememberImage(DockerImage + ':' + Name);
    RememberImage(RunnersImage + ':' + Name);
  end;
  GOldCodeNodes := CodeNodesWork;
end;

// Can Docker Compose read the files in this backup, when they are put into the folder Dir? What it says about them is in Words.
function ReadsBackup(const From, Dir: String; var Words: String): Boolean;
var
  Params: String;
begin
  Words := '';
  if FileExists(From + '\compose.yml') then
  begin
    Result := RunCompose(From, 'config --quiet') = 0;
    Words := ComposeWords;
    if Result then Exit;
  end;
  // What somebody has added to them can need more files, such as one with settings of its own. Those are in no backup, but they can be
  // in the folder of the n8n. So Docker Compose looks for them there.
  Params := '--project-directory . --env-file ' + Q(From + '\.env') + ' -f ' + Q(ComposeOfBackup(From));
  if OverrideIn(From) <> '' then Params := Params + ' -f ' + Q(From + '\' + OverrideIn(From));
  Result := RunCompose(Dir, Params + ' config --quiet') = 0;
  if Words = '' then Words := ComposeWords;
end;

// Docker Compose has to be able to read the files of this n8n before anything is changed. Somebody may have made a mistake in them. When
// a backup is restored, it is about the files in there.
function CheckComposeFiles: Boolean;
var
  Dir, From, Where, Words: String;
begin
  Dir := CutBackslash(WizardDirValue);
  From := SettingsOf(BackupFor(Dir), Dir);
  // (After an update that was cut off, half of the files in the folder can be from Setup. It writes them again.)
  Result := (From = Dir) and (GTakeOver or not IsCompose(Dir) or (InstallRecord(Dir, 'change') <> ''));
  if Result then Exit;
  ForgetComposeNames;
  ShowBusy(True);
  if From <> Dir then
  begin
    Where := ' of the backup';
    Result := ReadsBackup(From, Dir, Words);
  end
  else
  begin
    Where := '';
    Result := RunCompose(Dir, 'config --quiet') = 0;
    Words := ComposeWords;
  end;
  ShowBusy(False);
  if not Result then
    Complain(ErrorMessage('Docker Compose could not read the configuration' + Where + '.',
      'No changes were made. Check the configuration files in this folder:' + #13#10 + From, Words));
end;

// When a backup is restored, the data stays where it is today, also when somebody has moved it since that backup, or when the backup is
// from another computer. A person says where it is in the additions to compose.yml. So when n8n would look for it in another place with
// those of the backup, the ones of today stay. When that does not help, the other place is in compose.yml or .env of the backup. Setup
// cannot tell what else the person wants to have back from those lines, so it changes nothing then.
function CheckPlaceInDocker: Boolean;
var
  Dir, From: String;
  Here, There, Kept: TData;
begin
  Result := True;
  GOtherPlace := '';
  Dir := CutBackslash(WizardDirValue);
  From := SettingsOf(BackupFor(Dir), Dir);
  if (From = Dir) or SwitchesOption(Dir) then Exit;      // (its data gets a place of its own then)
  LookUpData;
  if GData.Folder = '' then Exit;                        // nobody knows where it is today
  Here := GData;
  if CopiesData(Dir) then Here := InNewVolume(GData, Cfg.DockerVolume);
  ShowBusy(True);
  There := DataWithBackup(Dir, From, From, 'FAKEMOUNTBACKUP');
  if (There.Folder <> '') and not IsSamePlace(There, Here) then
  begin
    GOtherPlace := DataInWords(There);
    Kept := DataWithBackup(Dir, From, Dir, 'FAKEMOUNTFILE');
    Result := (Kept.Folder <> '') and IsSamePlace(Kept, Here);
  end;
  ShowBusy(False);
  if not Result then
    Complain(ErrorMessage(InAnotherPlace(There, Here), 'No changes were made. ' + ChangeThatPlace(From), ''));
end;

// Does this container run now?
function RunsInDocker(const Name: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  CaptureTool('docker.exe', 'ps -q --filter ' + Q(OnlyThis(Name)), Lines, Code);
  if Code <> 0 then
    LogLine('Warning: The status of the container ' + Name + ' could not be read' + ItSaid(GCaptureErrors, Code));
  Result := FirstNonEmpty(Lines) <> '';
end;

// Stops the n8n in Docker whose place the new one takes, when it runs. Returns '', or why it still runs.
function StopDockerN8n: String;
var
  WithCompose, AsideRuns: Boolean;
  Code: Integer;
begin
  Result := '';
  if not GOldIsThere then Exit;
  WithCompose := IsCompose(AppDir) and not GTakeOver;
  GN8nRan := GDryRun or RunsInDocker(Cfg.DockerName);
  // After an update that was cut off, somebody can have started the container that was set aside.
  AsideRuns := not GDryRun and (GCutOff.Container <> '') and RunsInDocker(GCutOff.Container);
  if not GN8nRan and not AsideRuns then Exit;

  StoppingN8n;
  Code := 0;
  if AsideRuns then Code := RunCmd('docker stop -t ' + IntToStr(N8nStopSeconds) + ' ' + GCutOff.Container, '');
  if (Code = 0) and GN8nRan then
  begin
    if WithCompose then Code := RunCompose(AppDir, 'stop');
    // (After an update that was cut off, Docker Compose may not be able to read its files. And that can be why a backup is restored.)
    if not WithCompose or ((Code <> 0) and ((GCutOff.Kind <> '') or IsRestore)) then
      Code := RunCmd('docker stop -t ' + IntToStr(N8nStopSeconds) + ' ' + Cfg.DockerName, '');
  end;
  GN8nRan := True;
  if Code = 0 then
    LogLine('n8n was stopped.')
  else
    Result := ErrorMessage('n8n could not be stopped.', '', ComposeSaid(Code));
end;

// A container without Docker Compose has all its settings in itself. While the new n8n is tried it has another name, so it can come back
// as it was. Docker must not start it then, because two n8n on the same data would damage it.
procedure SetOldContainerAside;
var
  Aside: String;
  Code: Integer;
begin
  if not GOldIsThere or not GOldIsPlain or GPlain.Temporary then Exit;
  Aside := GMark.Container;
  if Aside = '' then Aside := GPlain.Name + '-before-update';
  SaveMark('change_container', Aside);
  if StartsAgain(GPlain.Restart) then
  begin
    GMark.Restart := GPlain.Restart;
    SaveMark('change_restart', GMark.Restart);
  end;
  // (After an update that was cut off, it has that name already, and Docker does not start it.)
  Code := 0;
  if GMark.Container = '' then Code := RunCmd('docker rename ' + GPlain.Name + ' ' + Aside, '');
  if Code <> 0 then Fail(ErrorMessage('The existing container could not be renamed.', '', ErrorOf('docker rename', Code)));
  GMark.Container := Aside;
  GPlain.Name := Aside;
  if StartsAgain(MadeWith('restart')) then Code := RunCmd('docker update --restart=no ' + Aside, '');
  if Code <> 0 then
    Fail(ErrorMessage('The restart policy of the existing container could not be changed.', '', ErrorOf('docker update', Code)));
end;

// n8n runs, but its Code nodes do not. When they worked before, that is as bad as an n8n that does not start.
procedure CodeNodesDoNotWork(Said: String);
var
  What: String;
begin
  What := 'The task runner of ' + N8nNow + ' did not start. Code nodes do not work.';
  if Said = '' then Said := 'No error message available.' else Said := Labeled(Said);
  if CanGoBack and GOldCodeNodes then FailToGoBack(What, Said, '');
  SayAtTheEnd(What + ' ' + Said + #13#10 + 'Log file: ' + GLogFile);
end;

// Once it is known which n8n it will be, the settings of the old container are written for that one, unless those of a backup count. After
// this nothing more has to be found out about it.
procedure PrepareContainerFiles(const Tag, Number: String; const WithRunners: Boolean);
var
  Before, Problem: String;
begin
  if not HasPlain(AppDir) then Exit;
  Problem := '';
  Before := VersionInDocker;
  if Before = '' then Before := Tag;
  if Before <> GTagBefore then Problem := WriteFilesBefore(Before, '');
  if (Problem = '') and (SettingsOf(GBackupToRestore, AppDir) = AppDir) then
    Problem := WriteContainerFiles('after', Tag, Number, WithRunners, '');
  if Problem <> '' then Fail(CannotMove(GPlain.Name, Problem));
end;

procedure NeedDocker;
var
  Start: TDesktopStart;
  ToDo: String;
begin
  Step('Checking Docker...');
  LookAtDockerAgain;
  while not DockerReady do
  begin
    if not DesktopCanStart then Fail(DockerStatusText);
    Start := StartDesktop(False);
    if DockerReady then Break;
    if Start.State = 'ready' then Fail(DockerStatusText);
    if not SomebodyIsThere then Fail(ErrorMessage(Start.Problem, 'Start Docker Desktop, then run Setup again.', Start.Reason));
    ToDo := 'Click Try again to start it.';
    if Start.State <> 'closed' then ToDo := ResolveError;
    if (Start.State = 'canceled') or not AskTryAgain(Start.Problem, ToDo, Start.Reason) then FailCanceled(InstalledVersion(AppDir));
  end;
  LogLine('  Docker version ' + GDockerVersion + ', Docker Compose version ' + GComposeVersion);
  ForgetComposeNames;
end;

// Without a container of their own, Code nodes run inside n8n, and that has no Python. (n8n v1 runs Python itself.)
procedure SayAboutPython(const WithRunners, Inside: Boolean; const Number: String);
begin
  if WithRunners or (CompareDotted(Number, '2') < 0) then Exit;
  if Inside then
    SayAtTheEnd('Python is not available in Code nodes because the task runner is set to internal mode (N8N_RUNNERS_MODE=internal in .env).')
  else
    SayAtTheEnd('Python is not available in Code nodes because n8n does not provide a task runner image for this version.');
end;

procedure WriteDockerScripts;
begin
  Step('Creating the start and stop scripts...');
  SetCommonVars;
  SetVar('COMPOSE_NAMES', ComposeNames);
  SetVar('SANDBOX_SERVICES', SandboxServices);
  // (A folder of this computer can have letters in its name that cmd reads in its own way.)
  if (GData.Folder = '') or (GData.Mount = 'volume') then
    SetVar('KEPT_IN', ' Workflows and credentials are stored in the ' + DataLocationText + '.')
  else
    SetVar('KEPT_IN', '');
  WriteFromTemplate('start-docker.cmd', AppDir + '\start-n8n.cmd');
  WriteFromTemplate('stop-docker.cmd', AppDir + '\stop-n8n.cmd');
end;

// ---------------------------------------------------------------------------
// Data that goes away together with the old container (see LookInside in container.iss)
//
// It is copied into a new volume, and the old container keeps its own until the new n8n works. Docker deletes a container that was made with --rm
// when it stops. So that one is paused while its data is copied, and it is stopped when the copy is complete and everything else is ready.
// ---------------------------------------------------------------------------

var
  GPausedNow: String;           // the ID of the old container while Setup has it paused, in this run or since one that was cut off

// Has a run that was cut off left this container paused? When a person has paused it, it stays like that.
function WasPaused: Boolean;
var
  Id: String;
begin
  Id := LoadState('change_paused', '');
  Result := CopiesData(AppDir) and (Id <> '') and (Id = ContainerId(GPlain.Name)) and (MadeWith('paused') = '1');
end;

// The volume that a run was still filling when it was cut off. It goes when all of the data is somewhere else.
procedure RemoveHalfCopy;
var
  Volume, Backup, What, Why: String;
begin
  Volume := HalfCopyIn(AppDir);
  if Volume = '' then Exit;
  if not HalfCopyCanGo(AppDir) then
  begin
    SayAtTheEnd('The last installation was interrupted. The incomplete data was kept in:' + #13#10 + 'Docker volume "' + Volume + '"');
    Exit;
  end;
  SplitOnce(RemoveVolumeOfMove(AppDir, Volume), #13#10, What, Why);
  if What <> '' then Fail(ErrorMessage('The incomplete Docker volume "' + Volume + '" could not be deleted.', '', Why));
  SaveMark('change_volume', '');
  Backup := BackupOfHalfCopy(AppDir);
  if not HalfCopyIsFromHere(AppDir) then
    SayAtTheEnd('The last installation was interrupted. To restore its data, run Setup again, select Restore a backup, then select the backup of ' +
      MadeOn(Backup) + '.');
end;

procedure PauseOldDocker;
var
  Id: String;
  Code: Integer;
begin
  if MadeWith('paused') = '1' then Exit;
  // The next run has to know it when this one is cut off.
  if GRecordBefore.Path = '' then GRecordBefore := FileBefore(StateFile, StateFile);
  Id := ContainerId(GPlain.Name);
  SaveMark('change_paused', Id);
  Code := RunCmd('docker pause ' + GPlain.Name, '');
  if Code = 0 then
  begin
    GPausedNow := Id;
    Exit;
  end;
  SaveMark('change_paused', '');
  Fail(ErrorMessage('The container ' + GPlain.Name + ' could not be paused.', 'No changes were made.', ErrorOf('docker pause', Code)));
end;

// The data is in the new volume, and everything is ready for the new n8n. From here on that volume has the data, because Docker deletes the old
// container.
procedure StopPausedDocker;
begin
  SaveMark('change_copied', '1');
  FailIf(StopDockerN8n);
  WaitUntilGone(GPlain.Name);
  SaveMark('change_paused', '');
  if CompareText(GPausedIn, AppDir) = 0 then GPausedId := '';
  GOldIsThere := False;
  GTemporaryGone := True;
end;

// The old container goes on with its own data, so the copy is not needed. Returns '' or what is still there and why.
function RemoveCopy: String;
var
  What, Why: String;
begin
  Result := '';
  if GNewVolume = '' then Exit;
  if GPlain.Copied and (GCutOff.Kind <> '') and (GBackupDir = '') and (GData.Files > 0) then
  begin
    // The new n8n ran with it before the last run was cut off, and there is no backup of that.
    KeepAside(GData.Folder, 'The data from the interrupted ' + ChangeName(GCutOff.Kind));
    Exit;
  end;
  SplitOnce(RemoveVolumeOfMove(AppDir, GNewVolume), #13#10, What, Why);
  if What = '' then
  begin
    GNewVolume := '';
    SaveMark('change_volume', '');
    SaveMark('change_copied', '');
    Exit;
  end;
  What := 'The incomplete Docker volume "' + GNewVolume + '"';
  if RecordStays then
  begin
    RememberLeftover(AppDir, 'migration|' + GProject + '|' + Cfg.DockerName + '|' + GNewVolume);
    Result := StaysForNow(What, Why);
  end
  else
    Result := ErrorMessage(What + ' could not be deleted.', '', Why);
end;

// The installation has failed before the old container was touched, except that it is paused. So it goes on.
procedure GoOnInOldContainer;
var
  Problem, Left: String;
begin
  Problem := '';
  if GPausedNow <> '' then Problem := ResumeContainer(GPausedNow, GPlain.Name);
  if (Problem = '') and (GPausedId = GPausedNow) then GPausedId := '';
  Left := RemoveCopy;
  PutFilesBack;
  if GRecordBefore.Path <> '' then PutRecordBack;
  ForgetCopy;
  if Left <> '' then GFailureText := BeforeError(GFailureText, Left);
  if Problem = '' then Exit;
  GFailureText := GFailureText + #13#10#13#10 + Problem;
  SaveMark('change_paused', GPausedNow);
end;

// Docker has deleted the old container, and the new n8n does not run. Its data is in the new volume. With its settings next to it, the next run
// goes on with both of them.
procedure KeepSettingsOfOld;
var
  From: String;
begin
  From := ContainerFiles('before');
  PutContainerFile(From, '.env');
  if FileExists(From + '\compose.override.yml') then PutContainerFile(From, 'compose.override.yml');
  SetArrayLength(GSettingsBefore, 0);
  SetArrayLength(GSettingsNow, 0);
  ForgetCopy;
  if LoadState('method', '') = MethodDocker then SaveMark('docker_volume', Cfg.DockerVolume);
end;

procedure InstallDocker;
var
  Tag, Number, Settings, OldPlace: String;
  WithRunners, Temporary, Inside: Boolean;
  Code: Integer;
  Start: TStart;
begin
  GOldIsThere := GTakeOver or (GReplacing and (InstallRecord(AppDir, 'method') = MethodDocker));
  GFilesAreNew := not DirExists(AppDir + '\local-files');
  NeedDocker;
  LookAtOldDocker;

  Settings := SettingsOf(GBackupToRestore, AppDir);
  WithRunners := not CodeNodesInside(Settings);
  DownloadDocker(Tag, Number, WithRunners);
  GDockerImage := DockerImage + ':' + Tag;
  GRunnersImage := '';
  if WithRunners then GRunnersImage := RunnersImage + ':' + Tag;
  GN8nVersion := Number;
  PrepareContainerFiles(Tag, Number, WithRunners);
  PrepareSandbox(Number);
  if GReplacing and not SwitchesOption(AppDir) then CloseStartWindow(AppDir);
  // The new n8n is on this computer now, so the old one stands still only for as long as the backup takes.
  RememberPorts;
  // Docker deletes a container that was made with --rm as soon as it stops. After that it cannot come back.
  Temporary := HasPlain(AppDir) and GPlain.Temporary;
  Inside := CopiesData(AppDir);
  GPausedNow := '';
  if WasPaused then GPausedNow := LoadState('change_paused', '');
  RemoveHalfCopy;
  if Temporary then CopyInnerFiles;
  if Temporary and Inside then PauseOldDocker else FailIf(StopDockerN8n);
  if Temporary and not Inside then
  begin
    WaitUntilGone(GPlain.Name);
    GOldIsThere := False;
    GData.Container := '';
  end;
  OldPlace := '';
  if Inside and GPlain.Copied then
    GNewVolume := Cfg.DockerVolume
  else if Inside and (GData.Mount <> '') and not HasNoName(GData.Source) then
    OldPlace := DataInWords(GData);
  // (A backup has the database next to the rest of the data, so the two come together first.)
  if Inside and (GNewVolume = '') and (GPlain.InnerDatabase <> '') then FillNewVolume;
  BeginChange(VersionInDocker, Number, GOldIsThere and not Temporary);
  // (Without a mark for the way back, the next run finds this backup in the record all the same.)
  if Inside and Temporary and (GBackupDir <> '') then SaveMark('change_backup', ExtractFileName(GBackupDir));
  if Inside and (GNewVolume = '') then FillNewVolume;
  if not Inside then GTemporaryGone := Temporary;
  if (GOldIsThere and not Temporary) or (GOldOption <> '') then PortIsFree(False);
  SetOldContainerAside;
  if not Temporary then CopyInnerFiles;
  WriteDockerFiles(Tag, Number, WithRunners);
  if Inside and Temporary then StopPausedDocker;
  if GOldOption <> '' then
  begin
    // The files of the backup say where its data belongs: in a new volume, unless they name a folder of this computer.
    if not GDryRun then GData := DataOf(AppDir, MethodDocker);
    if GData.Mount <> 'bind' then MakeNewVolume;
  end
  // (compose.override.yml puts a folder of Windows in the place of the volume.)
  else if (GData.Mount <> 'bind') and (GNewVolume = '') then
  begin
    Code := RunCmd('docker volume create ' + Cfg.DockerVolume, '');
    if Code <> 0 then
      Fail(ErrorMessage('The Docker volume ' + Cfg.DockerVolume + ' could not be created.', '', ErrorOf('docker volume create', Code)));
  end;
  RestoreData;

  Step('Starting ' + N8nOf(Number) + '...');
  if IsOlder(GMark.DataVersion, GN8nVersion) then DataIsFrom(GN8nVersion);       // it changes the data that it opens
  if Inside and not Temporary then SaveMark('change_copied', '1');               // (also the copy in the new volume)
  GUpTried := True;
  GNewRan := True;
  Code := RunCompose(AppDir, 'up -d' + AllButSandbox(Cfg.Sandbox));
  if Code <> 0 then
    Fail(ErrorMessage(N8nOf(Number) + ' could not be started in Docker.', '', ComposeSaid(Code)));

  Start := CheckStart('-Compose ' + Q(AppDir));
  if Start.State = 'runners' then
    CodeNodesDoNotWork(AsSentence(Start.Reason));
  SayAboutPython(WithRunners, CodeNodesInside(Settings), Number);
  if HasPlain(AppDir) and (GPlain.ComposeDir <> '') then
    SayAtTheEnd('n8n was previously started with the Docker Compose file in ' + GPlain.ComposeDir + '. It now uses the Docker Compose file in ' +
      AppDir + '. Do not use the previous file to start n8n.');
  if OldPlace <> '' then SayAtTheEnd('The previous data was not changed: ' + OldPlace);

  WriteDockerScripts;
end;

// ---------------------------------------------------------------------------
// Going back to the n8n in Docker that was there
// ---------------------------------------------------------------------------

procedure StopNewDocker;
begin
  RunCompose(AppDir, 'stop');
end;

// Puts the end of what the containers wrote into the log: those of the services in Names, or all of them. What the new n8n wrote is gone
// with its container.
procedure KeepWhatTheyWrote(const Names: String);
var
  Params: String;
  Lines: TArrayOfString;
  Code, I: Integer;
begin
  Params := 'compose --project-directory ' + Q(AppDir) + ' logs --no-color --tail 200' + Names;
  if PretendToRun('docker.exe', Params, Code) then Exit;
  CaptureTool('docker.exe', Params, Lines, Code);
  for I := 0 to GetArrayLength(Lines) - 1 do
    FileLog('  | ' + Lines[I]);
end;

function RemoveNewDocker: String;
var
  Code: Integer;
begin
  Result := '';
  // (After a run that was cut off, there can be containers which that one has made.)
  if not GUpTried and (GCutOff.Kind = '') then Exit;
  if not GDryRun and not FileExists(AppDir + '\compose.yml') then Exit;
  KeepWhatTheyWrote('');
  // Containers that somebody has added to compose.override.yml stay. An n8n from before Docker Compose has none.
  if GOldIsPlain then
    Code := RunCompose(AppDir, 'down')
  else
    Code := RunCompose(AppDir, 'rm --stop --force' + OurServices);
  if Code <> 0 then Result := WithCause('The new containers could not be removed', ComposeSaid(Code));
end;

// The folder for the files of workflows goes again when this run has made it. Returns '' or that it could not be deleted and why.
function DeleteNewFilesFolder: String;
begin
  Result := '';
  if GFilesAreNew and (GDryRun or DirExists(AppDir + '\local-files')) then Result := DeletePaths([AppDir + '\local-files']);
end;

function PutDockerBack: String;
var
  Code: Integer;
begin
  Result := '';
  if not GOldIsPlain then
  begin
    // Its containers have to be there before the data can be put into them.
    Code := 0;
    if GNewRan then Code := RunCompose(AppDir, 'create' + AllButSandbox(GSandbox.Was));
    if Code <> 0 then Result := WithCause('The previous containers could not be created', ComposeSaid(Code));
    Exit;
  end;
  // (The old container has the files of its workflows. Setup has only copied them.)
  GAlsoSay := DeleteNewFilesFolder;
  GAlsoSay := Trim(GAlsoSay + #13#10#13#10 + RemoveCopy);
  if GMark.Container = '' then Exit;
  Code := RunCmd('docker rename ' + GMark.Container + ' ' + Cfg.DockerName, '');
  if Code <> 0 then
  begin
    Result := WithCause('The previous container could not be renamed to ' + Cfg.DockerName, ErrorOf('docker rename', Code));
    Exit;
  end;
  GPlain.Name := Cfg.DockerName;
  if GMark.Restart <> '' then Code := RunCmd('docker update --restart=' + GMark.Restart + ' ' + Cfg.DockerName, '');
  if Code <> 0 then
    GAlsoSay := Trim(GAlsoSay + #13#10#13#10 + ErrorLine('n8n no longer starts automatically with Docker Desktop because the restart policy could not be restored.',
      ErrorOf('docker update', Code)));
end;

function StartOldDocker: String;
var
  Start: TStart;
  Code: Integer;
begin
  Result := '';
  if GOldIsPlain then
  begin
    Code := RunCmd('docker start ' + Cfg.DockerName, '');
    if Code <> 0 then Result := WithCause('The previous container could not be started', ErrorOf('docker start', Code));
    if Result = '' then Start := WaitForN8n('-ContainerName ' + Cfg.DockerName);
  end
  else
  begin
    Code := RunCompose(AppDir, 'up -d' + AllButSandbox(GSandbox.Was));
    if Code <> 0 then Result := WithCause('The previous containers could not be started', ComposeSaid(Code));
    if Result = '' then Start := WaitForN8n('-Compose ' + Q(AppDir));
  end;
  if Result = '' then Result := WhyNotBack(Start);
  if Result = '' then GAlsoSay := Trim(GAlsoSay + #13#10#13#10 + StartOldSandbox);
end;

// The new n8n works, so the container from before Docker Compose is not needed any more, and neither are the images of the version
// before. An image that another container uses stays.
procedure RemoveOldDocker;
var
  Name, Id, Why: String;
  I: Integer;
begin
  Why := '';
  if GMark.Container <> '' then
  begin
    Id := ContainerId(GMark.Container);                  // (asked first, because Docker can be the reason that it stays)
    if Id = '' then Id := GMark.Container;
    Why := DockerDeletes('rm ' + GMark.Container, 'Docker container ' + GMark.Container);
  end;
  if Why <> '' then
  begin
    RememberLeftover(AppDir, 'container|' + Id + '|' + GMark.Container);
    SayAtTheEnd(StaysForNow('The previous container ' + GMark.Container, Why));
  end;
  for I := 0 to GetArrayLength(GOldImages) - 1 do
  begin
    Name := GOldImages[I].Name;
    DeleteOldImage(Name, GOldImages[I].Id, (Name = GDockerImage) or (Name = GRunnersImage));
  end;
end;

// Takes away what a first install that failed has made in Docker, and puts the files in the folder back. Data that was there
// before stays, and is as it was. Returns what could not be removed, and why.
function UndoInstallDocker: String;
var
  Problem: String;
  Code: Integer;
begin
  Result := '';
  // A backup brought n8n back into Docker, and it does not go on there. So everything of it goes. (Another n8n had this folder until now.)
  if GOldOption <> '' then
  begin
    if GUpTried then KeepWhatTheyWrote('');
    Code := 0;
    if GNewVolume <> '' then
    begin
      Result := RemoveMoveFromDocker(AppDir, Cfg.DockerName, GProject, GNewVolume);
      if (Result <> '') and RecordStays then
      begin
        RememberLeftover(AppDir, 'migration|' + GProject + '|' + Cfg.DockerName + '|' + GNewVolume);
        AddLine(Result, RetriesLater + '.');
      end;
    end
    else if GUpTried then
      Code := RunCompose(AppDir, 'down');
    if Code <> 0 then Result := WithCause('Container ' + Cfg.DockerName, ComposeSaid(Code));
    PutFilesBack;
    if GFilesAreNew and not GDryRun then RemoveDir(AppDir + '\local-files');             // only when it is empty
    Exit;
  end;
  if GOldIsThere then
  begin
    // The old container is as it was. It could not be stopped, so it also has the files that were copied from it.
    if GOldIsPlain and GPlain.Temporary then Result := DeleteNewFilesFolder;
    if CopiesData(AppDir) then GoOnInOldContainer;
    Exit;
  end;
  if GUpTried then
  begin
    Code := RunCompose(AppDir, 'down');
    if Code <> 0 then Result := WithCause('Container ' + Cfg.DockerName, ComposeSaid(Code));
    Code := 0;
    if GVolumeIsNew then Code := RunCmd('docker volume rm ' + Cfg.DockerVolume, '');
    if Code <> 0 then Result := Trim(Result + #13#10 + WithCause('Volume ' + Cfg.DockerVolume, ErrorOf('docker volume rm', Code)));
  end;
  // (Restoring a backup changes the data before the new n8n is started.)
  if GNewRan and not GVolumeIsNew and (GBackupDir <> '') then
  begin
    Problem := PutBackupBack(GBackupDir);
    GDataIsBack := Problem = '';
    if Problem <> '' then GFailureText := GFailureText + #13#10#13#10 + Problem;
  end;
  PutFilesBack;
  // (Not when data is still missing in its place. The next run reads that in the record.)
  if (GRecordBefore.Path <> '') and (LoadState('change_data', '') = '') then PutRecordBack;
  if GTemporaryGone and CopiesData(AppDir) then KeepSettingsOfOld;
  if not GDryRun and not GReplacing then RemoveDir(AppDir + '\local-files');             // it only goes when it is empty
end;
