// ---------------------------------------------------------------------------
// container.iss - an n8n container that Docker Compose did not make
//
// Up to version 0.3.1 Setup made the container of n8n with "docker run", and people make some of their own. Such a container has all its
// settings in itself. Its first update, and taking one over, bring them into .env, and everything else that it was made with into
// compose.override.yml. docker-settings.ps1 reads the container and writes these files.
// ---------------------------------------------------------------------------

// Which n8n it has, and the names on the Docker page (docker.iss).
function VersionBefore: String; forward;
procedure SuggestVolume(const Name: String); forward;
// The install folder that a volume was made for (move.iss).
function FolderOfVolume(const Volume: String; var Folder, Problem: String): Boolean; forward;

var
  GMadeWith: String;            // the last answer of docker-settings.ps1, an .ini file. The words are at the top of that script
  GTagBefore: String;           // the version that the files for the backup have, see WriteFilesBefore

// The containers that Docker finds with this filter, running or not. '' when there are none.
function ContainersWith(const Filter: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if GDryRun then Exit;
  if CaptureTool('docker.exe', 'ps -a --filter ' + Q(Filter) + ' --format {{.Names}}', Lines, Code) and (Code = 0) then
    Result := Trim(StringJoin(' ', Lines));
end;

// Did Docker only say about its items that they are not there?
function OnlyNotThere: Boolean;
var
  Line, Rest: String;
begin
  Result := False;
  Rest := Lowercase(LastLinesText);
  while Rest <> '' do
  begin
    SplitOnce(Rest, #13#10, Line, Rest);
    if (Pos('no such', Line) > 0) or (Pos('not found', Line) > 0) then
      Result := True
    else if Pos('error', Line) = 1 then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

// Deletes something in Docker. What is it called in the log, with more than one item on a line each. Returns '', also when it is not there any
// more, or why Docker could not delete it.
function DockerDeletes(const Command, What: String): String;
var
  Code: Integer;
begin
  Result := '';
  Code := RunCmd('docker ' + Command, '');
  if OnlyNotThere then Exit;
  if Code = 0 then SayDeleted(What) else Result := ErrorOf('The docker command', Code);
end;

// The ID of a container. '' when Docker does not say it.
function ContainerId(const Name: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if GDryRun then
    Result := 'id-of-' + Name
  else if CaptureTool('docker.exe', 'inspect --type container --format {{.Id}} ' + Name, Lines, Code) and (Code = 0) then
    Result := FirstNonEmpty(Lines);
end;

// The filter for the container with exactly this name. (A dot would stand for any letter.)
function OnlyThis(const Container: String): String;
begin
  Result := 'name=^' + ReplaceAll(Container, '.', '\.') + '$';
end;

// Does Docker have a container with this name? When it did not say, Problem has the reason.
// Test mode: with /FAKEMADE=file, "state=none" in its part [container] means that there is none.
function ContainerIsThere(const Name: String; var Problem: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Problem := '';
  if GDryRun then
  begin
    Result := GetIniString('container', 'state', '', Switch('FAKEMADE', '')) <> 'none';
    Exit;
  end;
  CaptureTool('docker.exe', 'ps -a -q --filter ' + Q(OnlyThis(Name)), Lines, Code);
  if Code <> 0 then Problem := 'The Docker containers could not be listed' + ItSaid(GCaptureErrors, Code);
  Result := FirstNonEmpty(Lines) <> '';
end;

// Docker deletes a container that was made with "docker run --rm" just after it has stopped. Until then its name is taken.
procedure WaitUntilGone(const Name: String);
var
  Problem: String;
  I: Integer;
begin
  if GDryRun then Exit;
  for I := 1 to N8nStopSeconds do
  begin
    if not ContainerIsThere(Name, Problem) then Exit;
    Pause(1000);
  end;
end;

// ---------------------------------------------------------------------------
// What it was made with
// ---------------------------------------------------------------------------

function MadeWith(const Name: String): String;
begin
  Result := GetIniString('container', Name, '', GMadeWith);
end;

// Asks docker-settings.ps1 about a container. More are the parameters with which it writes files too. Returns '' or why it cannot be
// made again.
function AskAboutContainer(const Name, More: String): String;
var
  Lines: TArrayOfString;
  Params, Dir: String;
  Code: Integer;
begin
  Result := '';
  GMadeWith := GenerateUniqueName(ExpandConstant('{tmp}'), '.ini');
  Params := '-Container ' + Name + ' -Answer ' + Q(GMadeWith) + More;
  if GDryRun then
  begin
    // Test mode: /FAKEMADE=file is the answer. Without it the container is as Setup made it up to version 0.3.1.
    FileLog('(dry run) would run: ' + PowerShellExe + ' ' + PsParams('docker-settings.ps1', Params));
    if SwitchGiven('FAKEMADE') then
      FileCopy(Switch('FAKEMADE', ''), GMadeWith, False)
    else
    begin
      Dir := CutBackslash(WizardDirValue);
      SetIniString('container', 'restart', 'unless-stopped', GMadeWith);
      SetIniString('container', 'port', InstallRecord(Dir, 'port'), GMadeWith);
      if InstallRecord(Dir, 'lan') <> '1' then SetIniString('container', 'ip', '127.0.0.1', GMadeWith);
    end;
    if GetIniString('container', 'state', 'ok', GMadeWith) <> 'ok' then Result := MadeWith('problem');
    Exit;
  end;
  UnpackScript('docker-tag.ps1');
  UnpackScript('common.ps1');
  UnpackScript('compose-files.ps1');
  Code := RunHelperCapture('docker-settings.ps1', Params, Lines);
  if MadeWith('state') <> 'ok' then
    Result := GetIniString('container', 'problem', OddAnswer(FirstNonEmpty(Lines), Code), GMadeWith);
end;

function CannotMove(const Name, Problem: String): String;
begin
  Result := ErrorMessage('The container ' + Name + ' cannot be migrated to Docker Compose.', 'No changes were made.', Problem);
end;

// Is this container from the compose.yml in this folder?
function IsFromFolder(const Container, Dir: String): Boolean;
var
  Project: String;
begin
  Result := GDryRun or (InstallSetting(Dir, 'COMPOSE_PROJECT_NAME', Project) and
    (Pos(' ' + Container + ' ', ' ' + ContainersWith('label=com.docker.compose.project=' + Project) + ' ') > 0));
end;

// The container of the n8n in this folder, or of the one that is taken over into it, when Docker Compose did not make it. Otherwise ''.
// When Docker did not say it, Problem has the reason.
function PlainContainerOf(const Dir: String; var Problem: String): String;
var
  Container, Volume, Aside: String;
begin
  Problem := '';
  Result := '';
  if GTakeOver then
  begin
    Result := Cfg.DockerName;
    Exit;
  end;
  if (InstallRecord(Dir, 'method') <> MethodDocker) or not DockerNamesOf(Dir, Container, Volume) then Exit;
  // When its first update was cut off, it can have the other name already, and the files of Docker Compose can be there.
  if (InstallRecord(Dir, 'change') = '') and IsCompose(Dir) then Exit;
  Aside := InstallRecord(Dir, 'change_container');
  if (Aside <> '') and ContainerIsThere(Aside, Problem) then
    Result := Aside
  else if (Problem = '') and ContainerIsThere(Container, Problem) then
    if not IsCompose(Dir) or not IsFromFolder(Container, Dir) then Result := Container;
end;

// Finds out what the container of this n8n was made with, when Docker Compose did not make it. HasPlain says afterwards whether there is
// such a container. False when that did not work, after a message that says why.
function LookAtContainer(const Dir: String): Boolean;
var
  Name, Problem, Ip: String;
begin
  GPlain.Name := '';
  ShowBusy(True);
  try
    Name := PlainContainerOf(Dir, Problem);
    if (Name <> '') and (Problem = '') then Problem := AskAboutContainer(Name, '');
  finally
    ShowBusy(False);
  end;
  Result := Problem = '';
  if not Result then
  begin
    if Name = '' then Name := Cfg.DockerName;
    Complain(CannotMove(Name, Problem));
  end;
  if not Result or (Name = '') then Exit;
  GPlain.Name := Name;
  GPlain.Dir := Dir;
  GPlain.Version := MadeWith('version');
  GPlain.Port := MadeWith('port');
  Ip := MadeWith('ip');
  GPlain.Lan := (GPlain.Port <> '') and ((Ip = '') or (Ip = '0.0.0.0'));
  GPlain.TimeZone := MadeWith('timezone');
  GPlain.Unverified := MadeWith('unverified');
  // While a new n8n is tried, Docker is told not to start the old one. The record says then what it was before.
  GPlain.Restart := InstallRecord(Dir, 'change_restart');
  if GPlain.Restart = '' then GPlain.Restart := MadeWith('restart');
  // (Docker deletes it when it stops. One that does not run stays.)
  GPlain.Temporary := (MadeWith('temporary') = '1') and (MadeWith('running') <> '0');
  GPlain.ComposeDir := MadeWith('folder');
  GPlain.CodeInside := MadeWith('codenodes') = 'inside';
  GPlain.InnerFiles := False;
  // (LookInside finds these out, together with where its data is.)
  GPlain.Inside := False;
  GPlain.InnerDatabase := '';
  GPlain.Copied := False;
  GLookedUp := '';
end;

// The pages have the settings for this folder again, without those of a container.
procedure ForgetContainer;
begin
  if GPlain.Name = '' then Exit;
  GPlain.Name := '';
  SuggestSettings;
  CollectConfig;
end;

// ---------------------------------------------------------------------------
// Where its data is. The old container is deleted when the new one works, so the data has to be in a place that stays
// ---------------------------------------------------------------------------

// Docker calls a volume that nobody has given a name by 64 hexadecimal digits.
function HasNoName(const Volume: String): Boolean;
var
  I: Integer;
begin
  Result := Length(Volume) = 64;
  for I := 1 to Length(Volume) do
    if Pos(Copy(Volume, I, 1), '0123456789abcdef') = 0 then Result := False;
end;

// The folder of a file in a container.
function FolderInDocker(const Path: String): String;
begin
  Result := Path;
  while (Result <> '') and (Copy(Result, Length(Result), 1) <> '/') do SetLength(Result, Length(Result) - 1);
  if Length(Result) > 1 then SetLength(Result, Length(Result) - 1);
end;

// The name of a file in a container, without its folder.
function NameInDocker(const Path: String): String;
begin
  Result := Path;
  while Pos('/', Result) > 0 do Result := Copy(Result, Pos('/', Result) + 1, Length(Result));
end;

// Does this file or folder go away together with the container? Then it is only inside the container, or in a volume without a name: Docker
// deletes that together with a container that was made with --rm.
function GoesAway(const Path: String): Boolean;
var
  Kind, Source: String;
begin
  Kind := WhereInDocker(GData, Path, Source);
  Result := (Kind = '') or (GPlain.Temporary and (Kind = 'volume') and HasNoName(Source));
end;

// Did Setup make this volume for the n8n in this folder?
function IsVolumeOf(const Dir, Volume: String): Boolean;
var
  Folder, Problem: String;
begin
  Result := Volume <> '';
  if Result and not GDryRun then Result := FolderOfVolume(Volume, Folder, Problem) and IsOwnFolder(Folder, Dir);
end;

// The volume that a run was still filling when it was cut off, or ''.
function HalfCopyIn(const Dir: String): String;
begin
  Result := InstallRecord(Dir, 'change_volume');
  if (InstallRecord(Dir, 'change') = 'move') or (InstallRecord(Dir, 'change_copied') = '1') or not IsVolumeOf(Dir, Result) then Result := '';
end;

// The backup that this run had made before, or ''.
function BackupOfHalfCopy(const Dir: String): String;
begin
  Result := InstallRecord(Dir, 'change_backup');
  if Result = '' then Exit;
  Result := BackupsDir(Dir) + '\' + Result;
  if not FileExists(Result + '\backup.ini') then Result := '';
end;

// Is the data that this run was copying still in the container that is taken over now? (Docker deletes a container that was made with --rm when
// the computer restarts, so there it has to be the same one.)
function HalfCopyIsFromHere(const Dir: String): Boolean;
var
  Id: String;
begin
  Id := InstallRecord(Dir, 'change_paused');
  Result := CopiesData(Dir) and ((Id = '') or (Id = ContainerId(GPlain.Name)));
end;

// Can the half filled volume go? Then all of the data is in that container or in the backup.
function HalfCopyCanGo(const Dir: String): Boolean;
begin
  Result := (BackupOfHalfCopy(Dir) <> '') or HalfCopyIsFromHere(Dir);
end;

// The copy does not count any more, and nothing is paused.
procedure ForgetCopy;
begin
  if not FileExists(StateFile) then Exit;
  SaveMark('change_paused', '');
  SaveMark('change_volume', '');
  SaveMark('change_copied', '');
  SaveMark('change_backup', '');
end;

// The same data after it was copied into this volume.
function InNewVolume(const D: TData; const Volume: String): TData;
var
  Mounts, Mount, Kind, Source, Target, Rest: String;
begin
  Result := NoData;
  Result.Method := D.Method;
  Result.Folder := D.Folder;
  Result.FileName := D.FileName;
  Result.Database := D.Database;
  Result.UnknownDatabase := D.UnknownDatabase;
  Result.DatabaseFile := D.DatabaseFile;
  Result.Outside := D.Outside;
  Result.KeyInFolder := D.KeyInFolder;
  Result.Problem := D.Problem;
  Result.Image := D.Image;
  Result.Files := D.Files;
  Result.Bytes := D.Bytes;
  Result.Fixed := D.Fixed;
  Result.Mount := 'volume';
  Result.Source := Volume;
  Result.Target := D.Folder;
  Result.Mounts := Volume + ':' + D.Folder;
  Result.AllMounts := 'volume|' + Volume + '|' + D.Folder;
  Mounts := D.AllMounts;
  while Mounts <> '' do
  begin
    SplitOnce(Mounts, #13#10, Mount, Mounts);
    SplitOnce(Mount, '|', Kind, Rest);
    SplitOnce(Rest, '|', Source, Target);
    if (Target = '') or (Target = D.Folder) then Continue;
    Result.AllMounts := Result.AllMounts + #13#10 + Mount;
    // What the person has put inside that folder is there in the new container too. A volume that Docker deletes is not.
    if (PathInside(D.Folder, Target) <> '') and not (GPlain.Temporary and (Kind = 'volume') and HasNoName(Source)) then
      Result.Mounts := Result.Mounts + #13#10 + Source + ':' + Target;
  end;
end;

// Finds out whether the data of the container that gets a new one goes away together with it (GData has just been filled in). It is copied
// into a new volume then. A run that was cut off after that has the copy already, and n8n may have changed it since.
procedure LookInside(const Dir: String);
var
  Volume, Id: String;
begin
  GPlain.Inside := False;
  GPlain.InnerDatabase := '';
  GPlain.Copied := False;
  if (GData.Folder = '') or (GData.Container = '') then Exit;
  if (GData.DatabaseFile <> '') and GoesAway(GData.DatabaseFile) then
  begin
    // The database comes to the rest of the data.
    GPlain.InnerDatabase := GData.DatabaseFile;
    GData.FileName := NameInDocker(GData.DatabaseFile);
    GData.DatabaseFile := '';
    GData.Problem := '';
  end;
  GPlain.Inside := (GPlain.InnerDatabase <> '') or GoesAway(GData.Folder);
  GData.Estimate := GPlain.Inside and ((GData.Mount = '') or (GPlain.InnerDatabase <> ''));
  Volume := InstallRecord(Dir, 'change_volume');
  if not GPlain.Inside or (InstallRecord(Dir, 'change_copied') <> '1') or not IsVolumeOf(Dir, Volume) then Exit;
  Id := InstallRecord(Dir, 'change_paused');
  GPlain.Copied := (GPlain.Name = InstallRecord(Dir, 'change_container')) or
    ((Id <> '') and (Id = ContainerId(GPlain.Name)) and (MadeWith('paused') = '1'));
  if GPlain.Copied then GData := InNewVolume(GData, Volume);
end;

// Why an n8n with Docker Compose files that the person has changed cannot get a new container, or '': something that must not get lost is only
// inside the one that it has. (A container that Docker Compose did not make gets a volume for that.)
function OnlyInside: String;
var
  Path, Source: String;
begin
  Result := '';
  if HasPlain(CutBackslash(WizardDirValue)) or (GData.Folder = '') or (GData.Container = '') then Exit;
  Path := GData.DatabaseFile;
  if Path = '' then Path := GData.Folder;
  if (GData.Database = '') and (WhereInDocker(GData, Path, Source) = '') then
  begin
    if GData.DatabaseFile <> '' then Path := FolderInDocker(Path);
    Result := ErrorMessage('The workflows are stored inside the container and not in a Docker volume. An update would delete them.',
      'No changes were made. Copy ' + Path + ' from the container to a Docker volume, then add the volume to compose.override.yml.', '');
  end
  else if GData.KeyInFolder and (WhereInDocker(GData, GData.Folder, Source) = '') then
    Result := ErrorMessage('The encryption key is stored inside the container and not in a Docker volume. An update would delete it.',
      'No changes were made. Copy ' + GData.Folder + ' from the container to a Docker volume, then add the volume to compose.override.yml.', '');
end;

// Finds the data of the container that is going to be replaced, and fills in the volume that has it or gets it. False when it is not known
// where the data is, after a message that says why. Next is a name that is free, for data that is not in a volume.
function FindContainerData(const Next: String): Boolean;
var
  Volume: String;
begin
  LookUpData;
  Result := GData.Folder <> '';
  if not Result then
  begin
    Complain(CannotMove(GPlain.Name, GData.Problem));
    Exit;
  end;
  if GPlain.Inside then
  begin
    // The volume of a run that was cut off is used again, except when it has the only copy of something else.
    if GPlain.Copied then Volume := InstallRecord(GPlain.Dir, 'change_volume') else Volume := HalfCopyIn(GPlain.Dir);
    if (Volume = '') or (not GPlain.Copied and not HalfCopyCanGo(GPlain.Dir)) then Volume := Next;
    if Volume <> '' then SuggestVolume(Volume);
    Exit;
  end;
  if (GData.Mount = 'volume') and (GData.Source <> Cfg.DockerVolume) then
  begin
    SuggestVolume(GData.Source);
    LogLine('Using the existing Docker volume ' + GData.Source + '.');
  end;
  if GData.Mount = 'volume' then Exit;
  if GData.Mount = 'bind' then LogLine('Using the existing data folder ' + GData.Source + '.');
  if GTakeOver and (Next <> '') then SuggestVolume(Next);
end;

// The answer was yes: this container is taken over. What it has takes the place of what is on the pages, as that was meant for another n8n.
// Again: it was taken over before, and somebody has gone back and may have changed something. That stays then. False when it cannot be
// taken over, after a message that says why.
function TakeContainer(const Dir, Next: String; const Again: Boolean): Boolean;
begin
  Result := LookAtContainer(Dir);
  if Result then
  begin
    if not Again then
    begin
      GAuto.Port := EdPort.Text;
      GAuto.Lan := CbLan.Checked;
      GAuto.DockerTz := EdDockerTz.Text;
    end;
    SuggestSettings;
    CollectConfig;
    Result := FindContainerData(Next);
  end;
  if Result then Exit;
  GTakeOver := False;
  ForgetContainer;
end;

// ---------------------------------------------------------------------------
// The files that make the same n8n with Docker Compose
// ---------------------------------------------------------------------------

// They are written into the folder ContainerFiles(When): 'before' has the version that the container has, 'after' the new one. Returns '' or why that does not work. Nothing of the container or in the install folder is changed.
function WriteContainerFiles(const When, Tag, Number: String; const WithRunners: Boolean; const More: String): String;
var
  Dir, Params: String;
  Chosen: TConfig;
  Written: Boolean;
begin
  Dir := ContainerFiles(When);
  DelTree(Dir, True, True, True);
  ForceDirectories(Dir);
  // What was chosen differently from what the container has is changed in the install folder, see WriteEnvFile.
  Chosen := Cfg;
  try
    if GPlain.Port <> '' then
    begin
      Cfg.Port := StrToIntDef(GPlain.Port, Cfg.Port);
      Cfg.Lan := GPlain.Lan;
    end;
    if GPlain.TimeZone <> '' then Cfg.DockerTz := GPlain.TimeZone;
    Cfg.UnverifiedChosen := False;
    Written := SaveStringToFile(Dir + '\.env', EnvTemplate(Tag, Number), False) and
      SaveStringToFile(Dir + '\compose.yml', ComposeText(WithRunners), False);
  finally
    Cfg := Chosen;
  end;
  if not Written then
  begin
    Result := 'Could not write to ' + Dir + '.';
    Exit;
  end;
  Params := ' -EnvFile ' + Q(Dir + '\.env') + ' -OverrideFile ' + Q(Dir + '\compose.override.yml');
  if GPlain.Inside then
  begin
    Params := Params + ' -Data ' + Q(GData.Folder) + ' -Copied';
    if GPlain.InnerDatabase <> '' then Params := Params + ' -DatabaseFile ' + Q(GPlain.InnerDatabase);
  end
  else if GData.Target <> '' then Params := Params + ' -Data ' + Q(GData.Target);
  if not WithRunners then Params := Params + ' -NoRunner';
  Params := Params + More;
  if GPlain.Restart <> MadeWith('restart') then Params := Params + ' -RestartRule ' + GPlain.Restart;
  Result := AskAboutContainer(GPlain.Name, Params);
end;

// The ones for the backup, so that "Restore a backup" can bring the n8n in the container back.
function WriteFilesBefore(const Tag, More: String): String;
begin
  GTagBefore := Tag;
  Result := WriteContainerFiles('before', Tag, Tag, not GPlain.CodeInside and (CompareDotted(Tag, '2') >= 0), More);
end;

// Can Docker Compose make this container again? That is found out before anything is changed. When the new one would lack something, the
// person decides. False: this run stops here.
function CheckContainer: Boolean;
var
  Tag, Problem, Others, Other: String;
  I: Integer;
begin
  Result := True;
  if not HasPlain(CutBackslash(WizardDirValue)) then Exit;
  Tag := VersionBefore;
  if not IsVersion(Tag) then Tag := ExpectedVersion;
  ShowBusy(True);
  try
    Problem := WriteFilesBefore(Tag, ' -Files');
    ForgetComposeNames;
    if (Problem = '') and (RunCompose(ContainerFiles('before'), 'config --quiet') <> 0) then
      Problem := 'The container configuration could not be converted. ' + ComposeWords;
  finally
    ShowBusy(False);
  end;
  if Problem <> '' then
  begin
    Complain(CannotMove(GPlain.Name, Problem));
    Result := False;
    Exit;
  end;
  GPlain.InnerFiles := MadeWith('innerfiles') = '1';

  Others := '';
  I := 1;
  Other := GetIniString('other', 'other1', '', GMadeWith);
  while Other <> '' do
  begin
    if Others <> '' then Others := Others + ', ';
    Others := Others + Other;
    I := I + 1;
    Other := GetIniString('other', 'other' + IntToStr(I), '', GMadeWith);
  end;
  if Others = '' then Exit;
  Others := 'The container has options that Setup does not support: ' + Others + '.' + #13#10#13#10;
  if IsRestore then
    Others := Others + 'The restored container is created without them.'
  else
    Others := Others + 'The update creates a new container without them. Workflows, credentials and settings are preserved.';
  Result := AskYesNo(Others + #13#10#13#10 + 'Do you want to continue?', False);
end;

// Puts one of the files from there into the install folder.
procedure PutContainerFile(const From, Name: String);
begin
  RememberFile(AppDir + '\' + Name, AppDir + '\' + Name);
  if GDryRun then
  begin
    LogLine('(dry run) would copy ' + From + '\' + Name + ' to ' + AppDir + '\' + Name);
    NoteWouldWrite(AppDir + '\' + Name);
  end
  else if not FileCopy(From + '\' + Name, AppDir + '\' + Name, False) then
    RaiseException('Could not write to ' + AppDir + '\' + Name + '.')
  else
    ForOwnerOnly(AppDir + '\' + Name);                  // there can be passwords in it
end;

// The settings of the old container, or of an n8n that moves to Docker, go into the install folder. WriteEnvFile changes what was chosen
// differently now. When the settings come from a backup, WriteEnvFile and RestoreOverrides write these files.
procedure PutContainerFiles;
var
  From, Own, Whose: String;
  Names: TArrayOfString;
  Moves: Boolean;
begin
  if SettingsOf(GBackupToRestore, AppDir) <> AppDir then Exit;
  Moves := MovesToDocker(AppDir);
  if HasPlain(AppDir) or Moves then
  begin
    From := ContainerFiles('after');
    Own := GetIniString('files', 'own', '', GMadeWith);
    // An uninstall can have left the settings of another n8n here. And an n8n without Docker reads a file .env too, when there is one.
    if Moves and FileExists(EnvFile(AppDir)) then SaveMark('change_env', ExtractFileName(OldNameFor(EnvFile(AppDir))));
    Names := OverrideNames;
    if GTakeOver or Moves then
      SetSettingsAside([EnvFile(AppDir), AppDir + '\' + Names[0], AppDir + '\' + Names[1], AppDir + '\' + Names[2], AppDir + '\' + Names[3]]);
  end
  // The first update was cut off, and somebody has deleted the old container since. The backup from before has its settings.
  else if (GCutOff.Backup <> '') and not FileExists(EnvFile(AppDir)) then
  begin
    From := BackupsDir(AppDir) + '\' + GCutOff.Backup + '\settings';
    if not FileExists(From + '\.env') then Exit;
    Own := '';
    if FileExists(From + '\compose.override.yml') then Own := 'compose.override.yml';
  end
  else
    Exit;
  PutContainerFile(From, '.env');
  if Own <> '' then PutContainerFile(From, 'compose.override.yml');
  if not HasPlain(AppDir) and not Moves then Exit;
  // (The values can be passwords, so they do not go into the log.)
  Whose := 'The settings of the container ' + Cfg.DockerName;
  if Moves then Whose := 'The settings of the existing installation';
  if GetIniString('files', 'names', '', GMadeWith) <> '' then
    LogLine(Whose + ' were saved in .env: ' + ReplaceAll(GetIniString('files', 'names', '', GMadeWith), ' ', ', '));
  if Own <> '' then LogLine('Additional container options were saved in compose.override.yml: ' + ReplaceAll(Own, ' ', ', '));
end;

// Files that its workflows read and write can be only inside the old container. They are copied into the folder that n8n has for them now.
procedure CopyInnerFiles;
var
  Code: Integer;
begin
  if not HasPlain(AppDir) or not GPlain.InnerFiles then Exit;
  Step('Copying workflow files...');
  MakeFilesFolder;
  Code := RunCmd('docker cp ' + GPlain.Name + ':/home/node/.n8n-files/. ' + Q(FilesFolder), '');
  if Code <> 0 then Fail(ErrorMessage('The workflow files could not be copied from the container.', '', ErrorOf('docker cp', Code)));
end;

// ---------------------------------------------------------------------------
// How n8n starts
// ---------------------------------------------------------------------------

// Do the settings in this folder say that n8n runs its Code nodes itself? Then it gets no container for them.
function CodeNodesInside(const From: String): Boolean;
var
  Value: String;
begin
  if MovesToDocker(From) then
    Result := GOld.CodeInside
  else if HasPlain(From) then
    Result := GPlain.CodeInside
  else
    Result := InstallSetting(From, 'N8N_RUNNERS_MODE', Value) and (CompareText(Value, 'internal') = 0);
end;

// Can Docker start a container with this rule again after somebody has stopped it?
function StartsAgain(const Rule: String): Boolean;
begin
  Result := (Rule = 'always') or (Pos('on-failure', Rule) = 1);
end;

// Does n8n start together with Docker Desktop?
function StartsWithDocker: Boolean;
var
  Lines: TArrayOfString;
  Rule: String;
  Code: Integer;
begin
  if not GDryRun then
  begin
    CaptureTool('docker.exe', 'inspect --type container --format {{.HostConfig.RestartPolicy.Name}} ' + Cfg.DockerName, Lines, Code);
    Rule := FirstNonEmpty(Lines);
  end
  else if HasPlain(AppDir) then
    Rule := GPlain.Restart
  else
    Rule := 'unless-stopped';
  Result := (Rule = 'always') or (Rule = 'unless-stopped');
end;

// ---------------------------------------------------------------------------
// A container that is paused
//
// The data of a container that was made with --rm is copied while it is paused, because Docker deletes it when it stops. A run that is cut
// off in between leaves it like that. The record says so: change_paused has its ID.
// ---------------------------------------------------------------------------

// Is this container paused? Name is what it is called.
function IsPaused(const Id: String; var Name: String): Boolean;
var
  Lines: TArrayOfString;
  State: String;
  Code: Integer;
begin
  Name := '';
  Result := False;
  if Id = '' then Exit;
  if GDryRun then
  begin
    Name := Copy(Id, Length('id-of-') + 1, Length(Id));
    Result := SwitchGiven('FAKEMADE') and (GetIniString('container', 'paused', '', Switch('FAKEMADE', '')) = '1');
    Exit;
  end;
  if not CaptureTool('docker.exe', 'inspect --type container --format "{{.State.Paused}} {{.Name}}" ' + Id, Lines, Code) or (Code <> 0) then Exit;
  SplitOnce(FirstNonEmpty(Lines), ' /', State, Name);
  Result := State = 'true';
end;

// The container that Setup has left paused. The record that says so is in one of the folders with an n8n, or in the one that a new n8n gets.
procedure FindPausedContainer;
var
  Dirs: TArrayOfString;
  Why: String;
  I: Integer;
begin
  GPausedId := '';
  GPausedName := '';
  GPausedIn := '';
  if not DockerReady then Exit;
  SetArrayLength(Dirs, 0);
  for I := 0 to GetArrayLength(GInstalls) - 1 do AddTo(Dirs, GInstalls[I].Dir);
  AddTo(Dirs, SuggestedDir(MethodDocker, Why));
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if IsPaused(InstallRecord(Dirs[I], 'change_paused'), GPausedName) then
    begin
      GPausedId := InstallRecord(Dirs[I], 'change_paused');
      GPausedIn := Dirs[I];
      Exit;
    end;
end;

// Lets this container go on. Returns '' or the message about why it could not.
function ResumeContainer(const Id, Name: String): String;
var
  Code: Integer;
begin
  Result := '';
  Code := RunCmd('docker unpause ' + Id, '');
  if Code <> 0 then Result := ErrorMessage('The container ' + Name + ' could not be resumed.', '', ErrorOf('docker unpause', Code));
end;

// Setup is closed while the container is still paused from the last run.
procedure AskAboutPaused;
var
  Problem: String;
begin
  if (GPausedId = '') or WizardSilent then Exit;
  if AskYesNo('The container ' + GPausedName + ' is paused because the last installation was interrupted.' + #13#10#13#10 + 'Do you want to resume it?', True) then
  begin
    Problem := ResumeContainer(GPausedId, GPausedName);
    if Problem <> '' then
      Complain(Problem)
    else
    begin
      // n8n can change its data again, so a copy of it does not count any more.
      DeleteIniEntry('install', 'change_paused', GPausedIn + '\n8n-installer.ini');
      DeleteIniEntry('install', 'change_copied', GPausedIn + '\n8n-installer.ini');
    end;
  end;
  GPausedId := '';
end;
