// ---------------------------------------------------------------------------
// uninstall.iss - removing n8n
//
// Removes only what the installer put there. Workflows and settings are kept
// unless the user says otherwise.
// ---------------------------------------------------------------------------

var
  GDeleteData: Boolean;

// ---------------------------------------------------------------------------
// The last window: what is still there
// ---------------------------------------------------------------------------

// Each of these texts holds one name on a line, except the second one.
var
  GKeptNote: String;         // where the workflows and settings are, when the person keeps them
  GRemarks: String;          // what else there is to say about them, with an empty line in between
  GYours: String;            // files that do not come from the installer, and data in a folder that the person chose
  GOtherVolumes: String;     // volumes in Docker that do not come from the installer
  GHasWorkflows: Boolean;    // there is a place of n8n's data or a backup among them, and not only settings

procedure Remark(const Text: String);
begin
  GRemarks := Trim(GRemarks + #13#10#13#10 + Text);
end;

// A settings file, or a folder of the person's data. It stays with the data, or goes with it.
procedure KeepOrDelete(const Path: String);
begin
  if GDeleteData then
    DeleteFile(Path)
  else if FileExists(Path) or DirExists(Path) then
    AddLine(GKeptNote, Path);
end;

// compose.yml and n8n-task-runners.json are the installer's, unless the person changed them. HashKey is where the install
// record has the SHA-256 of the file as Setup wrote it.
procedure RemoveOwnFile(const Path, HashKey: String);
var
  Changed: Boolean;
begin
  Changed := False;
  if FileExists(Path) then
    try
      Changed := GetSHA256OfFile(Path) <> LoadState(HashKey, '');
    except
      Changed := True;                         // another program has it open
    end;
  if Changed then
    KeepOrDelete(Path)
  else if GDryRun and not IsUninstaller then
  begin
    if FileExists(Path) then LogLine('(dry run) would delete ' + Path);
  end
  else
    DeleteFile(Path);
end;

// Names what is still in the install folder and does not come from the installer. That can be files of the person, and what an
// earlier uninstall of another install option left there. It all stays.
procedure NameWhatStays(const Dir: String);
var
  Found: TFindRec;
  Path, Named: String;
  Count: Integer;
begin
  Count := 0;
  Named := Lowercase(#13#10 + GKeptNote + #13#10 + GYours + #13#10);
  if not FindFirst(Dir + '\*', Found) then Exit;
  try
    repeat
      Path := Dir + '\' + Found.Name;
      if (Found.Name = '.') or (Found.Name = '..') or IsProgramPart(Found.Name) then Continue;
      // It can be named already, or something in it.
      if (Pos(#13#10 + Lowercase(Path) + #13#10, Named) > 0) or (Pos(#13#10 + Lowercase(Path) + '\', Named) > 0) or
         (Pos(Path, GNotRemoved) > 0) then Continue;
      Count := Count + 1;
      if Count <= 10 then AddLine(GYours, Path);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
  if Count > 10 then AddLine(GYours, 'and ' + IntToStr(Count - 10) + ' more in ' + Dir);
end;

// The folder for the files of workflows is the person's. It only goes when it is empty.
procedure RemoveFilesFolder(const Path: String);
begin
  if GDryRun then
    LogLine('(dry run) would remove ' + Path + ' if it is empty')
  else if DirExists(Path) and not RemoveDir(Path) then
    AddLine(GYours, Path);
end;

// '' when there is nothing to say.
function LastWindowText: String;
var
  Gap, Kept: String;
begin
  Result := '';
  Gap := #13#10#13#10;
  if GNothingToRemove <> '' then
    Result := Gap + GNothingToRemove;
  Kept := 'Settings';
  if GHasWorkflows then Kept := 'Workflows, credentials and settings';
  if (GKeptNote <> '') and (GNothingToRemove = '') then
    Result := Result + Gap + Kept + ' were kept:' + Gap + GKeptNote + Gap +
      'To use them again, install n8n with the same options. If they are no longer required, delete them manually.'
  else if GKeptNote <> '' then
    GYours := GKeptNote + #13#10 + GYours;     // Docker or Linux is gone, and the workflows with it
  if GRemarks <> '' then
    Result := Result + Gap + GRemarks;
  if GYours <> '' then
    Result := Result + Gap + 'The following user files were not deleted:' + Gap + Trim(GYours);
  if GOtherVolumes <> '' then
    Result := Result + Gap + 'The following Docker volumes were not created by Setup and were not deleted:' + Gap + GOtherVolumes;
  Result := Trim(Result);
end;

// ---------------------------------------------------------------------------
// The data
//
// People can move it, with a setting of n8n. So the uninstaller looks where it really is. It deletes the usual folder only: one that
// somebody chose can have more in it than what n8n put there. That one is named, whether the person keeps the data or not.
// ---------------------------------------------------------------------------

// Where this file or folder of n8n is, or '' when it is not there.
function PlaceNow(const D: TData; const Path: String): String;
var
  Source, Drive: String;
  Lines: TArrayOfString;
begin
  Result := PathInWords(D, Path);
  if D.Method = MethodWsl then
  begin
    if not GDryRun and (RunWhereDataIs(D, '[ -e ' + LinuxQ(Path) + ' ]', Lines) = 1) then
      Result := '';
    Exit;
  end;
  if (D.Method = MethodDocker) and (WhereInDocker(D, Path, Source) <> 'bind') then Exit;
  // Docker can also say its own name of a folder, without a drive: /run/desktop/mnt/host/c/...
  Drive := ExtractFileDrive(Result);
  if (Drive = '') or DirExists(Result) or FileExists(Result) then Exit;
  if DirExists(Drive + '\') then
    Result := ''
  else
    Result := Result + ' (drive ' + Drive + ' is not connected)';
end;

procedure NamePlace(const Place: String);
begin
  if Place = '' then Exit;
  GHasWorkflows := True;
  if GDeleteData then AddLine(GYours, Place) else AddLine(GKeptNote, Place);
end;

// The files, folders and databases that n8n uses in other places.
procedure NameOtherPlaces(const D: TData);
var
  Paths, Path: String;
begin
  Paths := OtherPaths(D);
  while Paths <> '' do
  begin
    SplitOnce(Paths, #13#10, Path, Paths);
    NamePlace(PlaceNow(D, Path));
  end;
  NamePlace(DatabaseInWords(D));
end;

// The data that a change had set aside before it was cut off, when the person keeps the data. After a restore without a backup
// it is what was there until then.
procedure NameAside(const D: TData);
var
  Aside: String;
begin
  Aside := LoadState('change_aside', '');
  if (Aside <> '') and not GDeleteData then NamePlace(PlaceNow(D, Aside));
  Aside := PathFromRecord(LoadState('moved_aside', ''));
  if Aside <> '' then NamePlace(PlaceNow(D, Aside));
end;

// Nobody knows where the data is, so what is named does not have to be all.
procedure SayMaybeMore(const D: TData);
begin
  Remark(ErrorLine('n8n may have stored data in other locations.', D.Problem));
end;

// Names the data of an n8n that is in this user account or in Linux. Its usual folder is in the home folder, where another n8n can
// use it too. Deleted: the uninstaller has deleted that one.
procedure NameData(const D: TData; const Usual: String; const Deleted: Boolean);
begin
  if D.Folder <> '' then
  begin
    if not Deleted then NamePlace(PlaceNow(D, D.Folder));
    if GDeleteData and not Deleted then NamePlace(PlaceNow(D, Usual));
  end
  else if not GDeleteData then
  begin
    NamePlace(PlaceNow(D, Usual));
    SayMaybeMore(D);
  end
  else if GDryRun or (PlaceNow(D, Usual) <> '') then
    NotRemoved(PathInWords(D, Usual), ErrorLine('Not deleted because the data location could not be determined.', D.Problem));
  NameAside(D);
  NameOtherPlaces(D);
end;

// ---------------------------------------------------------------------------
// n8n on Windows
// ---------------------------------------------------------------------------

// Deletes folders with everything in them, and keeps what could not be deleted for the message at the end.
procedure UninstallFolders(const Dirs: TArrayOfString);
var
  Left, ToDo: String;
begin
  UninstallStep('Deleting files...', '');
  repeat
    Left := RemoveFolders(Dirs);
  until (Left = '') or not InUseTryAgain('', Dirs, False, ToDo, Left);
  if Left <> '' then
    NotRemoved(Left, '');
end;

// The program of an n8n that has a folder of its own. Data and Aside are folders with its data, when those go too. (Setup calls this and
// RemoveGlobalProgram for an n8n that has moved to Docker.)
procedure RemoveFolderProgram(const Dir, Data, Aside: String);
var
  Dirs, Nodes, Files: TArrayOfString;
  I, N: Integer;
begin
  // The .old ones, n8n-update and the unpacked Node.js are what an update that was cut off leaves behind. n8n keeps a cache next to
  // its data. It is only a cache, so it goes in either case.
  Dirs := [Dir + '\node', Dir + '\node.old', Dir + '\node_modules', Dir + '\node_modules.old', Dir + '\n8n-update', Dir + '\bin',
    Dir + '\.cache\n8n', Data, Aside];
  Nodes := UnpackedNodes;
  N := GetArrayLength(Dirs);
  SetArrayLength(Dirs, N + GetArrayLength(Nodes));
  for I := 0 to GetArrayLength(Nodes) - 1 do
    Dirs[N + I] := Dir + '\' + Nodes[I];
  Files := ['package.json', 'package.json.old', 'package-lock.json', 'package-lock.json.old', '.npmrc', '.npmrc.old'];
  if GDryRun and not IsUninstaller then
  begin
    for I := 0 to GetArrayLength(Dirs) - 1 do
      if DirExists(Dirs[I]) then LogLine('(dry run) would delete ' + Dirs[I]);
    for I := 0 to GetArrayLength(Files) - 1 do
      if FileExists(Dir + '\' + Files[I]) then LogLine('(dry run) would delete ' + Dir + '\' + Files[I]);
    Exit;
  end;
  UninstallFolders(Dirs);
  RemoveDir(Dir + '\.cache');
  for I := 0 to GetArrayLength(Files) - 1 do DeleteFile(Dir + '\' + Files[I]);
end;

procedure UninstallFolderInstall;
var
  Dir, Usual, Data, Aside, Problem: String;
  D: TData;
begin
  Dir := CutBackslash(ExpandConstant('{app}'));
  // Stop an n8n that is still running from this folder, or its files cannot be removed.
  UninstallStep('Stopping n8n...', '');
  Problem := StopFolderN8n;
  if Problem <> '' then
  begin
    NotRemoved(Dir, Problem);
    Exit;
  end;
  D := DataOf(Dir, MethodFolder);
  if LoadState('path_added', '0') = '1' then
    RemoveFromUserPath(Dir + '\bin');
  Usual := Dir + '\.n8n';
  Data := '';
  Aside := '';
  if GDeleteData then
  begin
    Data := Usual;
    Aside := LoadState('change_aside', '');
  end;
  RemoveFolderProgram(Dir, Data, Aside);

  // The usual folder is in the install folder, so what is still in it is from this n8n too.
  if D.Folder = '' then
    SayMaybeMore(D)
  else if not IsSameFolder(D.Folder, Usual) and (PathInside(Usual, D.Folder) = '') then
    NamePlace(PlaceNow(D, D.Folder));
  if not GDeleteData then NamePlace(PlaceNow(D, Usual));
  NameAside(D);
  NameOtherPlaces(D);
end;

// All "npm global" installs share one n8n, as long as npm has the same global folder for them, and one data folder when nobody chose another.
// The folder of another such install that has its n8n in this one, or '' when there is none. (The record of an older version of this
// installer does not say which one it has.)
function OtherWithGlobalN8n(const Root: String): String;
var
  Dirs: TArrayOfString;
  Theirs: String;
  I: Integer;
begin
  Result := '';
  Dirs := OtherInstalls(MethodGlobal);
  for I := GetArrayLength(Dirs) - 1 downto 0 do
  begin
    Theirs := PathFromRecord(InstallRecord(Dirs[I], 'npm_root'));
    if (Theirs = '') or IsSameFolder(Theirs, RealRoot(Root)) then Result := Dirs[I];
  end;
end;

// The folder of another such install that has the data of this one, or '' when there is none.
function OtherWithGlobalData: String;
var
  Own, Other: TData;
  Dirs: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Dirs := OtherInstalls(MethodGlobal);
  if GetArrayLength(Dirs) = 0 then Exit;
  Own := DataOf(AppDir, MethodGlobal);
  for I := GetArrayLength(Dirs) - 1 downto 0 do
  begin
    Other := DataOf(Dirs[I], MethodGlobal);
    if (Own.Folder <> '') and (Other.Folder <> '') and IsSameFolder(Own.Folder, Other.Folder) then Result := Dirs[I];
  end;
end;

var
  GOtherGlobal: String;                // another install that uses the same n8n
  GOtherWithData: String;              // another install that uses the same data

// The n8n in npm's global folder Root. HaveNpm: npm is there too.
procedure RemoveGlobalProgram(const Root: String; const HaveNpm: Boolean; const Data, Aside: String);
var
  Dirs, Old: TArrayOfString;
  Dir, Left, ToDo: String;
  I, N, Code: Integer;
begin
  Dir := Root + '\n8n';
  // npm cannot say which file it is at or how far it has got, so nearly all of n8n is deleted here. npm then does the
  // rest, and needs the package.json in the n8n folder for that.
  if not HaveNpm then
    Dirs := [Dir, Data, Aside]
  else if IsPlainFolder(Dir) then
    Dirs := [Dir + '\node_modules', Dir + '\dist', Data, Aside]
  else
    Dirs := [Data, Aside];
  // What npm has left of an n8n that was replaced goes too.
  Old := LeftByNpm(Root);
  N := GetArrayLength(Dirs);
  SetArrayLength(Dirs, N + GetArrayLength(Old));
  for I := 0 to GetArrayLength(Old) - 1 do Dirs[N + I] := Old[I];
  if GDryRun then
  begin
    LogLine('  (dry run) would delete ' + Trim(Dir + ' ' + Data + ' ' + Aside));
    for I := 0 to GetArrayLength(Old) - 1 do LogLine('  (dry run) would delete ' + Old[I]);
  end
  else
    UninstallFolders(Dirs);
  if not HaveNpm then
  begin
    DeleteFile(ExtractFilePath(Root) + 'n8n');
    DeleteFile(ExtractFilePath(Root) + 'n8n.cmd');
    DeleteFile(ExtractFilePath(Root) + 'n8n.ps1');
  end
  else if not DirExists(Dir + '\node_modules') and not DirExists(Dir + '\dist') then
  begin
    UninstallStep('Uninstalling the npm package n8n...', '');
    Old := LeftByNpm(Root);                                              // what is still there has been named already
    // (The npm that is found now can have another global folder than the one that has installed this n8n.)
    Code := RunCmd('npm uninstall -g n8n --prefix ' + Q(ExtractFileDir(Root)), '');
    if Code <> 0 then
      NotRemoved(Dir, ErrorOf('npm', Code))
    else if GetArrayLength(Old) = 0 then
    begin
      repeat
        Left := DeletePaths(LeftByNpm(Root));                            // npm can leave the rest of this n8n in the same way
      until (Left = '') or not InUseTryAgain('', LeftByNpm(Root), False, ToDo, Left);
      if Left <> '' then NotRemoved(Left, '');
    end;
  end;
end;

procedure UninstallGlobalInstall;
var
  Root, Place, Data, Aside, Problem, Shared: String;
  HaveNpm, Deletes: Boolean;
  D, Other: TData;
begin
  if GOtherGlobal <> '' then
  begin
    // Removing the shared n8n or its data would break the other install.
    D := DataOf(AppDir, MethodGlobal);
    Other := DataOf(GOtherGlobal, MethodGlobal);
    NameData(D, GlobalDataDir, False);
    Shared := ' also uses it';
    if (D.Folder <> '') and (Other.Folder <> '') and IsSameFolder(D.Folder, Other.Folder) then
    begin
      LogLine('The npm package n8n and the data were not removed because the installation in ' + GOtherGlobal + ' also uses them.');
      if GHasWorkflows then Shared := Shared + ' and this data';     // (there is none yet when nobody has started n8n)
    end
    else
      LogLine('The npm package n8n was not removed because the installation in ' + GOtherGlobal + ' also uses it.');
    Remark('The npm package n8n was not removed because the installation in ' + GOtherGlobal + Shared + '.');
    Exit;
  end;

  UninstallStep('Stopping n8n...', '');
  Root := OwnGlobalRoot(AppDir);
  // An update with nvm for Windows was cut off, so the new n8n is there too. One that was in its place before is somebody's own.
  Place := '';
  if LoadState('change_other', '') = '' then Place := PathFromRecord(LoadState('change_place', ''));
  Problem := StopN8n(AppDir, PathsOfGlobalN8n(Root), InstallPort(AppDir));
  if Problem <> '' then
    NotRemoved(Root + '\n8n', Problem)
  else if Place <> '' then
  begin
    Problem := StopN8n(AppDir, PathsOfGlobalN8n(Place), InstallPort(AppDir));
    if Problem <> '' then NotRemoved(Place + '\n8n', Problem);
  end;
  if Problem <> '' then Exit;
  // Node.js, and npm with it, may be gone already.
  UseNodeOf(AppDir);
  HaveNpm := GDryRun or (NpmGlobalRoot <> '');
  if Place <> '' then RemoveGlobalProgram(Place, HaveNpm, '', '');

  D := DataOf(AppDir, MethodGlobal);
  if GOtherWithData <> '' then
  begin
    LogLine('The data was not removed because the installation in ' + GOtherWithData + ' also uses it.');
    if D.Files > 0 then Remark('The data was not removed because the installation in ' + GOtherWithData + ' also uses it.');
  end;
  Deletes := GDeleteData and (D.Folder <> '') and IsSameFolder(D.Folder, GlobalDataDir);
  Data := '';
  if Deletes then Data := GlobalDataDir;
  Aside := '';
  if GDeleteData then Aside := LoadState('change_aside', '');
  RemoveGlobalProgram(Root, HaveNpm, Data, Aside);
  NameData(D, GlobalDataDir, Deletes);
end;

// ---------------------------------------------------------------------------
// n8n in Docker
// ---------------------------------------------------------------------------

type
  // A container of the Compose project.
  TContainer = record
    Name: String;
    Service: String;           // what it is called in compose.yml
    Folder: String;            // the folder of that compose.yml
    Image: String;
    Volumes: String;           // and folders, with commas between them
  end;

var
  GNotListed: String;          // why Docker did not say what it has, or ''

// What Docker has with the name of this Compose project on it: all containers, networks or volumes, one on a line. When it does not
// say, these are the usual ones. (A dry run has those too, or what the file of the test hook /FAKEPARTS= says.)
function ProjectParts(const Kind, Project: String; const Usual: TArrayOfString): TArrayOfString;
var
  Command: String;
  Code: Integer;
begin
  Result := Usual;
  GNotListed := '';
  if GDryRun then
  begin
    if SwitchGiven('FAKEPARTS') then
      Result := StringSplitEx(GetIniString('parts', Kind, '', Switch('FAKEPARTS', '')), [';'], '"', stExcludeEmpty);
    Exit;
  end;
  if Kind = 'container' then
    Command := 'ps -a --no-trunc --format "{{.Names}}|{{.Label `com.docker.compose.service`}}|' +
      '{{.Label `com.docker.compose.project.working_dir`}}|{{.Image}}|{{.Mounts}}"'
  else
    Command := Kind + ' ls --format "{{.Name}}"';
  if not CaptureCmd('docker ' + Command + ' --filter "label=com.docker.compose.project=' + Project + '"', Result, Code) or (Code <> 0) then
  begin
    GNotListed := FirstNonEmpty(GCaptureErrors);
    if GNotListed = '' then GNotListed := 'The docker command failed with exit code ' + IntToStr(Code) + '.';
    LogLine(ErrorLine('Warning: The Docker ' + Kind + 's of this installation could not be listed.', GNotListed));
    Result := Usual;
  end;
end;

function ToContainer(const Line: String): TContainer;
var
  Fields: TArrayOfString;
begin
  Fields := StringSplit(Line + '||||', ['|'], stAll);
  Result.Name := Fields[0];
  Result.Service := Fields[1];
  Result.Folder := Fields[2];
  Result.Image := Fields[3];
  Result.Volumes := Fields[4];
end;

// Docker names a volume without a name with 64 letters and digits.
function IsUnnamedVolume(const Name: String): Boolean;
var
  I: Integer;
begin
  Result := Length(Name) = 64;
  for I := 1 to Length(Name) do
    if Pos(Name[I], '0123456789abcdef') = 0 then Result := False;
end;

// Removes one thing from Docker. If it is not there any more, that is fine too.
procedure RemoveFromDocker(const Kind, Command, Name: String);
var
  Code: Integer;
begin
  UninstallStep('Removing ' + Kind + '...', Name);
  Code := RunCmd('docker ' + Command + ' ' + Name, '');
  if (Code <> 0) and (Pos('no such', Lowercase(LastLinesText)) = 0) then
    NotRemoved('Docker ' + Kind + ' ' + Name, ErrorOf('The docker command', Code));
end;

// An image or a network that other containers use stays.
procedure RemoveUnlessUsed(const Kind, Command, Name, Filter: String);
var
  Others: String;
begin
  Others := ContainersWith(Filter + '=' + Name);
  if Others = '' then
    RemoveFromDocker(Kind, Command, Name)
  else
    LogLine('The Docker ' + Kind + ' ' + Name + ' was not removed because it is also used by: ' + Others);
end;

procedure DockerItemDone;
begin
  GItemsDone := GItemsDone + 1;
  GFileBar.Position := GFileBar.Max * GItemsDone div GItems;
end;

// Docker Desktop takes its containers, images and volumes along when it is uninstalled itself.
function DockerIsGone: Boolean;
begin
  Result := (GDockerState = 'missing') and (GDockerDetail <> 'installed');
end;

// A volume that does not come from the installer stays. It can be named already, as the one with the data. The volumes from before
// a restore are in the record: the installer made them, and UninstallMoved names them.
procedure NameOtherVolume(const Name: String);
begin
  if (Pos('volume "' + Name + '"', GKeptNote) = 0) and (Pos(';' + Name + ';', ';' + LoadState('moved_volume', '') + ';') = 0) then
    AddLine(GOtherVolumes, Name);
end;

// Names the data of an n8n in Docker. Volume is the one that the installer made for it, and HasContainer says whether there is a
// container of n8n. Returns how that is removed: 'rm -f -v' takes volumes without a name along, and the data can be in one of
// those. It can also be only inside the container. Then this is '', as the container has to stay.
function NameDockerData(const D: TData; const Volume: String; const HasContainer: Boolean): String;
var
  Paths, Path, Kind, Source: String;
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := 'rm -f -v';
  Paths := Trim(D.Folder + #13#10 + OtherPaths(D));
  while Paths <> '' do
  begin
    SplitOnce(Paths, #13#10, Path, Paths);
    Kind := WhereInDocker(D, Path, Source);
    if Kind = 'bind' then
      NamePlace(PlaceNow(D, Path))
    else if GDeleteData then
    begin
      if (Kind = 'volume') and (Source <> Volume) and not IsUnnamedVolume(Source) then NameOtherVolume(Source);
    end
    else if Kind = 'volume' then
    begin
      NamePlace(PathInWords(D, Path));
      if IsUnnamedVolume(Source) and (Result <> '') then Result := 'rm -f';
    end
    else if HasContainer then
    begin
      NamePlace(PathInWords(D, Path));
      Result := '';
    end;
  end;
  NamePlace(DatabaseInWords(D));
  if D.Folder = '' then SayMaybeMore(D);
  if GDeleteData then Exit;

  // The volume of the installer can have older data in it, when the data is in another place now.
  if GDryRun or not CaptureCmd('docker volume inspect ' + Volume, Lines, Code) or (Code = 0) or
     (Pos('no such', Lowercase(FirstNonEmpty(GCaptureErrors))) = 0) then
    NamePlace('Docker volume "' + Volume + '"');
end;

// Is it from compose.yml?
function IsOurs(const Service: String): Boolean;
begin
  Result := IsOurService(Service) or IsSandboxService(Service);
end;

// Adds the names that the parts of the sandbox have, when it is switched on.
procedure AddSandboxNames(const Dir, Project: String; var Containers, Images, Volumes: TArrayOfString);
var
  Text: AnsiString;
  Names, Name, Version, Image: String;
begin
  if not LoadEnvFile(Dir, Text) or not SandboxIsOn(Text) then Exit;
  EnvValue(Text, 'N8N_SANDBOX_VERSION', Version);
  Names := SandboxServices;
  while Names <> '' do
  begin
    SplitOnce(Names, ' ', Name, Names);
    Image := ImageOfSandbox(Name, Version);
    AddTo(Containers, Project + '-' + Name + '-1|' + Name + '|' + Dir + '|' + Image + '|');
    if Pos('|' + Image + '|', '|' + StringJoin('|', Images) + '|') = 0 then AddTo(Images, Image);
  end;
  Names := SandboxVolumes;
  while Names <> '' do
  begin
    SplitOnce(Names, ' ', Name, Names);
    AddTo(Volumes, Project + '_' + Name);
  end;
end;

// Up to version 0.3.1 n8n in Docker was one container without Docker Compose. The install record has its names then.
procedure UninstallDockerInstall;
var
  Dir, Name, Volume, Project, Tag, Rest, Why, Removal: String;
  Usual, Lines, Networks, Images, Volumes, UsualVolumes, SandboxParts: TArrayOfString;
  Containers: array of TContainer;
  C: TContainer;
  D: TData;
  Compose, HasContainer: Boolean;
  I, J, N: Integer;
begin
  Dir := CutBackslash(ExpandConstant('{app}'));
  Compose := LoadState('compose_sha256', '') <> '';       // (another install option can have this folder by now)
  if not DockerNamesOf(Dir, Name, Volume) then FileLog('Warning: The names of the Docker container and volume could not be determined.');
  Cfg.DockerName := Name;
  if not InstallSetting(Dir, 'COMPOSE_PROJECT_NAME', Project) or (Project = '') then Project := LoadState('docker_project', '');
  if not InstallSetting(Dir, 'N8N_VERSION', Tag) or (Tag = '') then
  begin
    Tag := LoadState('n8n_version', '');
    // (After a backup has brought another install option back, that is the version of the other one.)
    if LoadState('moved_from', '') = MethodDocker then SplitOnce(LoadState('docker_image', ''), ':', Rest, Tag);
  end;

  // The names that these have when Docker cannot be asked.
  SetArrayLength(Usual, 0);
  SetArrayLength(Images, 0);
  SetArrayLength(Networks, 0);
  SetArrayLength(UsualVolumes, 0);
  if Compose then
  begin
    Usual := [Name + '|n8n|' + Dir + '|' + DockerImage + ':' + Tag + '|' + Volume];
    Images := [DockerImage + ':' + Tag];
    Networks := [Project + '_default'];
    if LoadState('runners_sha256', '') <> '' then
    begin
      Usual := [Usual[0], Project + '-runners-1|runners|' + Dir + '|' + RunnersImage + ':' + Tag + '|'];
      Images := [Images[0], RunnersImage + ':' + Tag];
    end;
    AddSandboxNames(Dir, Project, Usual, Images, UsualVolumes);
  end
  else if Name <> '' then
    Usual := [Name + '|n8n|' + Dir + '|' + LoadState('docker_image', '') + '|' + Volume];
  if not Compose and (LoadState('docker_image', '') <> '') then Images := [LoadState('docker_image', '')];

  UninstallStep('Connecting to Docker...', '');
  ConnectToDocker;
  if DockerIsGone then
  begin
    NothingToRemove('Docker is not installed. Nothing was removed from Docker.');
    Exit;
  end;
  Why := '';
  if not DockerAnswers and not IsUninstaller then
    Why := 'The connection to Docker failed. Start Docker Desktop, then delete the items listed above there. Otherwise, the previous n8n starts with ' +
      'Docker Desktop.' + #13#10 + Labeled(DockerError)
  else if not DockerAnswers then
    Why := 'The connection to Docker failed. Start Docker Desktop, then uninstall n8n again.' + #13#10 + Labeled(DockerError)
  else
  begin
    D := DataOf(Dir, MethodDocker);
    if (D.Folder = '') and not GDeleteData then
      Why := 'The data location could not be determined. The data may be stored inside the container and would be deleted with it.' + #13#10 +
        Labeled(D.Problem);
  end;
  if Why <> '' then
  begin
    Rest := '';
    for I := 0 to GetArrayLength(Usual) - 1 do
    begin
      C := ToContainer(Usual[I]);
      AddLine(Rest, 'Docker container ' + C.Name);
    end;
    for I := 0 to GetArrayLength(Networks) - 1 do AddLine(Rest, 'Docker network ' + Networks[I]);
    for I := 0 to GetArrayLength(Images) - 1 do AddLine(Rest, 'Docker image ' + Images[I]);
    for I := 0 to GetArrayLength(UsualVolumes) - 1 do AddLine(Rest, 'Docker volume ' + UsualVolumes[I]);
    if GDeleteData then AddLine(Rest, 'Docker volume ' + Volume);
    if Rest = '' then Rest := 'n8n in Docker';
    NotRemoved(Rest, Why);
    if not GDeleteData and (Volume <> '') then NamePlace('Docker volume "' + Volume + '"');
    Exit;
  end;

  // What there really is. n8n comes first, then its container for Code nodes, then the sandbox, then what the person added.
  Lines := Usual;
  SetArrayLength(Volumes, 0);
  if Compose then
  begin
    Lines := ProjectParts('container', Project, Usual);
    Networks := ProjectParts('network', Project, Networks);
    Volumes := ProjectParts('volume', Project, UsualVolumes);
  end;
  N := 0;
  HasContainer := False;
  for J := 1 to 4 do
    for I := 0 to GetArrayLength(Lines) - 1 do
    begin
      C := ToContainer(Lines[I]);
      if (J = 1) and (C.Folder <> '') and not IsOwnFolder(C.Folder, Dir) then
        LogLine('The container ' + C.Name + ' was not removed because it belongs to the folder ' + C.Folder + '.');
      if (C.Folder <> '') and not IsOwnFolder(C.Folder, Dir) then Continue;
      if ((J = 1) and (C.Service = 'n8n')) or ((J = 2) and (C.Service = 'runners')) or ((J = 3) and IsSandboxService(C.Service)) or
         ((J = 4) and not IsOurs(C.Service)) then
      begin
        SetArrayLength(Containers, N + 1);
        Containers[N] := C;
        N := N + 1;
        if J = 1 then HasContainer := True;
      end;
    end;
  Removal := NameDockerData(D, Volume, HasContainer);

  // Volumes that the person added stay. Those without a name are only known from the containers that use them.
  SetArrayLength(SandboxParts, 0);
  for I := 0 to GetArrayLength(Volumes) - 1 do
    if IsSandboxVolume(Project, Volumes[I]) then AddTo(SandboxParts, Volumes[I])
    else if Volumes[I] <> Volume then NameOtherVolume(Volumes[I]);
  for I := 0 to N - 1 do
  begin
    Lines := StringSplit(Containers[I].Volumes, [','], stExcludeEmpty);
    for J := 0 to GetArrayLength(Lines) - 1 do
      if (Pos('/', Lines[J]) + Pos('\', Lines[J]) = 0) and (Lines[J] <> Volume) and
         not IsSandboxVolume(Project, Lines[J]) and not (IsOurs(Containers[I].Service) and IsUnnamedVolume(Lines[J])) then
        NameOtherVolume(Lines[J]);
    // An image that this n8n was started with, when .env has another version by now.
    Tag := Containers[I].Image;
    if IsOurs(Containers[I].Service) and ((Pos(DockerImage + ':', Tag) = 1) or (Pos(RunnersImage + ':', Tag) = 1) or IsSandboxImage(Tag)) and
       (Pos('|' + Tag + '|', '|' + StringJoin('|', Images) + '|') = 0) then
      AddTo(Images, Tag);
  end;

  // n8n waits up to 30 seconds for the workflows that run, and then closes its database.
  if not GDeleteData then
    for I := 0 to N - 1 do
      if Containers[I].Service = 'n8n' then
      begin
        UninstallStep('Stopping n8n...', '');
        RunCmd('docker stop -t 40 ' + Containers[I].Name, '');
      end;

  // Docker does not say which files it deletes. What it removes is one thing at a time, so the bar goes by those.
  GItemsDone := 0;
  GItems := N + GetArrayLength(Networks) + GetArrayLength(Images) + GetArrayLength(SandboxParts);
  if GDeleteData then GItems := GItems + 1;
  for I := 0 to N - 1 do
  begin
    if (Containers[I].Service = 'n8n') and (Removal = '') then
      LogLine('The container ' + Containers[I].Name + ' was not removed because it contains n8n data.')
    else if Containers[I].Service = 'n8n' then
      RemoveFromDocker('container', Removal, Containers[I].Name)
    else if IsOurs(Containers[I].Service) then
      RemoveFromDocker('container', 'rm -f -v', Containers[I].Name)
    else
    begin
      UninstallStep('Stopping container...', Containers[I].Name);
      RunCmd('docker stop ' + Containers[I].Name, '');
      RemoveFromDocker('container', 'rm -f', Containers[I].Name);
    end;
    DockerItemDone;
  end;
  for I := 0 to GetArrayLength(Networks) - 1 do
  begin
    RemoveUnlessUsed('network', 'network rm', Networks[I], 'network');
    DockerItemDone;
  end;
  for I := 0 to GetArrayLength(Images) - 1 do
  begin
    RemoveUnlessUsed('image', 'rmi', Images[I], 'ancestor');
    DockerItemDone;
  end;
  for I := 0 to GetArrayLength(SandboxParts) - 1 do
  begin
    RemoveFromDocker('volume', 'volume rm', SandboxParts[I]);
    DockerItemDone;
  end;
  if GDeleteData then
  begin
    if Volume <> '' then RemoveFromDocker('volume', 'volume rm', Volume);
    DockerItemDone;
  end;
end;

// The window looks like the installing page: what is being done, the file it is done with, the bar and the live log.
procedure BuildUninstallWindow;
var
  Status: TNewStaticText;
begin
  Status := UninstallProgressForm.StatusLabel;
  GFileBar := UninstallProgressForm.ProgressBar;
  GFileLabel := TNewStaticText.Create(UninstallProgressForm);
  GFileLabel.Parent := Status.Parent;
  GFileLabel.AutoSize := False;
  GFileLabel.ShowAccelChar := False;
  GFileLabel.Left := Status.Left;
  GFileLabel.Top := Status.Top + Status.Height;
  GFileLabel.Width := Status.Width;
  GFileLabel.Height := Status.Height;
  GFileLabel.Anchors := Status.Anchors;
  BuildLogMemo(UninstallProgressForm, UninstallProgressForm.InstallingPage, GFileBar);
  GLogMemo.Height := GLogMemo.Height - ScaleY(12);      // this page has no margin of its own at the bottom
end;

// Windows calls this twice a second while the uninstaller works. Docker and npm say nothing until they are done, so
// the dots behind the label move to show that the work goes on: "Removing image.", "..", "...".
procedure MoveDots(Wnd, Msg, Id, Time: Longword);
var
  S: String;
begin
  S := UninstallProgressForm.StatusLabel.Caption;
  if Copy(S, Length(S) - 2, 3) = '...' then
    Delete(S, Length(S) - 1, 2)
  else
    S := S + '.';
  UninstallProgressForm.StatusLabel.Caption := S;
end;

// These two are in move.iss: what earlier runs could not delete, and what an n8n with another install option has left that was in this folder
// before.
procedure RetryLeftovers(const Dir: String); forward;
procedure UninstallMoved(const Dir: String); forward;

procedure DoUninstall;
var
  Method, Status, Dir, Left: String;
  Timer: Longword;
begin
  Method := LoadState('method', '');
  Dir := CutBackslash(ExpandConstant('{app}'));
  Status := UninstallProgressForm.StatusLabel.Caption;
  OpenLogFile('uninstall');
  FileLog('Uninstalling n8n (install option: ' + MethodTitle(Method) + ') from ' + ExpandConstant('{app}'));
  BuildUninstallWindow;
  Timer := SetTimer(0, 0, 500, CreateCallback(@MoveDots));
  ReadPathAgain;
  FindDocker;
  try
    RemoveNetwork(Dir);
    ForgetCutOffMove(Dir);
    RetryLeftovers(Dir);
    if Method = MethodDocker then
      UninstallDockerInstall
    else if Method = MethodWsl then
      UninstallWslRun(GDeleteData, GYours)
    else if Method = MethodGlobal then
      UninstallGlobalInstall
    else
      UninstallFolderInstall;
    UninstallMoved(Dir);
    if GDeleteData and DirExists(Dir + '\backups') then
      UninstallFolders([Dir + '\backups']);
    // n8n on Windows has one folder for the files of workflows, for all the n8n of a user account.
    if ((Method = MethodFolder) or (Method = MethodGlobal)) and
       (GetArrayLength(OtherInstalls(MethodFolder)) + GetArrayLength(OtherInstalls(MethodGlobal)) = 0) then
      RemoveFilesFolder(GetEnv('USERPROFILE') + '\.n8n-files');
  finally
    KillTimer(0, Timer);
  end;

  // Abort ends the uninstaller here: n8n stays in the list of installed apps, with everything needed to try again. That
  // is also what a silent uninstall does, and it then ends with an error code.
  if GNotRemoved <> '' then
    if SuppressibleMsgBox(BreakLongWords('n8n could not be removed completely. The following items were not removed:' + #13#10#13#10 + GNotRemoved +
         'Log file:' + #13#10 + GLogFile + #13#10#13#10 +
         'Do you want to keep n8n in the list of installed apps?' + #13#10#13#10 +
         'Yes: Keep n8n in the list so that it can be uninstalled again.' + #13#10 +
         'No: Remove n8n from the list. The items above remain on this computer.'),
         mbError, MB_YESNO or MB_DEFBUTTON1, IDYES) = IDYES then
    begin
      FileLog('n8n was kept in the list of installed apps.');
      Abort;
    end;

  // The window of Start n8n waits for a key after n8n has stopped, and Windows does not delete the folder that it is in.
  CloseStartWindow(Dir);
  // The files the installer made on its own (the setup program only knows the ones it copied).
  DeleteFile(StartScript(Dir));
  DeleteFile(Dir + '\stop-n8n.cmd');
  DeleteFile(Dir + '\README.txt');
  DeleteFile(Dir + '\moved-to-docker.txt');
  if Method = MethodDocker then
  begin
    KeepOrDelete(EnvFile(Dir));
    RemoveOwnFile(Dir + '\compose.yml', 'compose_sha256');
    KeepOrDelete(Dir + '\compose.override.yml');
    RemoveOwnFile(Dir + '\n8n-task-runners.json', 'runners_sha256');
    RemoveOwnFile(Dir + '\searxng-settings.yml', 'searxng_sha256');
    DeleteFile(Dir + '\compose.new.yml');
    DeleteFile(Dir + '\n8n-task-runners.new.json');
    DeleteFile(Dir + '\searxng-settings.new.yml');
  end
  else
    // It can hold the key that opens the saved passwords.
    KeepOrDelete(SettingsFile(Dir));
  if not GDeleteData and DirExists(Dir + '\backups') then NamePlace(Dir + '\backups');
  RemoveDir(Dir + '\local-files');              // only when it is empty
  Left := DeleteKeptSetup(Dir);
  if Left <> '' then Remark('Could not be removed: ' + Left);
  NameWhatStays(Dir);

  // The setup program does the last bit, and moves the bar from 0 to Max for it. All the work is done by now, so the
  // bar has to stay full.
  UninstallProgressForm.StatusLabel.Caption := Status;
  GFileLabel.Caption := '';
  GFileBar.Position := GFileBar.Max;
  GFileBar.Min := -1000 * GFileBar.Max;
end;

procedure AskAboutData;
begin
  GDeleteData := False;
  GOtherGlobal := '';
  GOtherWithData := '';
  if LoadState('method', '') = MethodGlobal then
  begin
    GOtherGlobal := OtherWithGlobalN8n(OwnGlobalRoot(AppDir));
    GOtherWithData := OtherWithGlobalData;
  end;
  // The data can be the one of another install too, so it is not this uninstaller's to delete: do not ask.
  if (GOtherGlobal <> '') or (GOtherWithData <> '') then Exit;
  if UninstallSilent then
  begin
    GDeleteData := S2B(Switch('DELETEDATA', '0'));
    Exit;
  end;
  if MsgBox('Do you want to keep your workflows, credentials and settings?' + #13#10#13#10 +
            'Yes: Keep the data. It can be used again after n8n is reinstalled.' + #13#10 +
            'No: Permanently delete the data.', mbConfirmation, MB_YESNO or MB_DEFBUTTON1) = IDNO then
    GDeleteData := MsgBox('Workflows, credentials and settings will be permanently deleted. This action cannot be undone.' + #13#10#13#10 +
                          'Do you want to continue?', mbError, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Text: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    AskAboutData;
    DoUninstall;
  end
  else if CurUninstallStep = usDone then
  begin
    Text := LastWindowText;
    if Text = '' then Exit;
    FileLog('The last window: ' + Text);
    Text := BreakLongWords(Text);
    if not UninstallSilent then MsgBox(Text, mbInformation, MB_OK);
  end;
end;
