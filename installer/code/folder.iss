// ---------------------------------------------------------------------------
// folder.iss - npm folder install: n8n and its own copy of Node.js in one folder
//
//   <folder>\node             Node.js (downloaded from nodejs.org, checked against its published hash)
//   <folder>\node_modules     n8n and everything it needs
//   <folder>\.n8n             your workflows, passwords and settings (made by n8n on first start)
//   <folder>\start-n8n.cmd    starts n8n
//
// Bringing its own Node.js is what lets this work on any computer, with or without Node.js
// installed, and whatever version of Node.js is there.
//
// Installing again into the same folder is an update. npm puts the new n8n into <folder>\n8n-update, and the old one can go on
// meanwhile. Then n8n is stopped and backed up, and the new one takes its place: node, node_modules, package-lock.json, package.json
// and .npmrc get .old behind their names. They are deleted when the new n8n has started, and when it cannot start they get their
// names back.
//
// The Node.js that is there stays when it is of the right line. When the line has changed (up to version 0.3.1 it was Node.js v22),
// a new one comes with the new n8n, because parts of n8n are built for one line of Node.js. So it does to repair n8n, when an update
// was cut off, and when a newer n8n needs a newer Node.js than the one that is there.
// ---------------------------------------------------------------------------

function NodeDir: String;
begin
  Result := AppDir + '\node';
end;

// The version of the Node.js in a folder, like v24.11.0, or '' when none starts there.
function NodeVersionIn(const Dir: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if not FileExists(Dir + '\node.exe') then Exit;
  if CaptureTool(Dir + '\node.exe', '--version', Lines, Code) and (Code = 0) then
    Result := FirstNonEmpty(Lines);
end;

// The one that n8n in this folder has.
// Test hook: with /DRYRUN, /FAKEFOLDERNODE=22.24.0 pretends that this version is in the folder.
function FolderNodeVersion: String;
begin
  if GDryRun and SwitchGiven('FAKEFOLDERNODE') then
    Result := 'v' + Switch('FAKEFOLDERNODE', '')
  else
    Result := NodeVersionIn(NodeDir);
end;

// Stops an n8n that is running from this folder. Its Node.js keeps the files open, and open files cannot be
// replaced or removed. Returns what StopN8n does.
function StopFolderN8n: String;
begin
  Result := StopN8n(AppDir, [AppDir + '\node\', AppDir + '\node_modules\'], 0);
end;

// Folders of a Node.js that was unpacked here, and did not get the name "node" before the install was cut off.
function UnpackedNodes: TArrayOfString;
var
  Found: TFindRec;
  N: Integer;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  N := 0;
  if not FindFirst(AppDir + '\node-v*-win-x64', Found) then Exit;
  try
    repeat
      SetArrayLength(Result, N + 1);
      Result[N] := Found.Name;
      N := N + 1;
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// ---------------------------------------------------------------------------
// The files in this folder, and their names
// ---------------------------------------------------------------------------

var
  GPretended: String;                  // a dry run changes nothing: |+node.old| is a name it would have made, |-node| one that would be gone
  GMade: TArrayOfString;               // what this run has put into the folder, and what goes again when it fails
  GUnpacked: String;                   // the new Node.js, until it gets the name "node"
  GDownloading: Boolean;               // the new files are being brought, and the n8n that is there has not been touched yet
  GSwapped: Boolean;                   // the old files have been set aside for the new ones

procedure Pretend(const Name: String; const IsThere: Boolean);
begin
  if not GDryRun then Exit;
  GPretended := ReplaceAll(ReplaceAll(GPretended, '|+' + Name + '|', ''), '|-' + Name + '|', '');
  if IsThere then
    GPretended := GPretended + '|+' + Name + '|'
  else
    GPretended := GPretended + '|-' + Name + '|';
end;

function InFolder(const Name: String): Boolean;
begin
  Result := Pos('|+' + Name + '|', GPretended) > 0;
  if not Result and (Pos('|-' + Name + '|', GPretended) = 0) then
    Result := FileOrDirExists(AppDir + '\' + Name);
end;

procedure Made(const Name: String);
var
  N: Integer;
begin
  Pretend(Name, True);
  N := GetArrayLength(GMade);
  SetArrayLength(GMade, N + 1);
  GMade[N] := Name;
end;

function IsMade(const Name: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(GMade) - 1 do
    if GMade[I] = Name then Result := True;
end;

function AnyInFolder(const Names: TArrayOfString): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(Names) - 1 do
    if InFolder(Names[I]) then Result := True;
end;

// Gives a file or folder in this folder another name. Returns '', or what could not be renamed and why, in the words of Windows.
function RenameInFolder(const Name, NewName: String): String;
begin
  Result := RenamePath(AppDir + '\' + Name, AppDir + '\' + NewName);
  if Result <> '' then Exit;
  Pretend(Name, False);
  Pretend(NewName, True);
end;

// The paths of these files and folders in this folder, as far as they are there.
function PathsInFolder(const Names: TArrayOfString): TArrayOfString;
var
  I: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Names) - 1 do
    if InFolder(Names[I]) then AddTo(Result, AppDir + '\' + Names[I]);
end;

// Deletes files and folders in this folder, as far as they are there. Returns '', or what could not be deleted and why, in the
// words of Windows.
function DeleteInFolder(const Names: TArrayOfString): String;
var
  I: Integer;
begin
  Result := DeletePaths(PathsInFolder(Names));
  if Result <> '' then Exit;
  for I := 0 to GetArrayLength(Names) - 1 do
    if InFolder(Names[I]) then Pretend(Names[I], False);
end;

// Is there an n8n in this folder that can be started? (The rest of its files can still be damaged.)
function HasN8n: Boolean;
begin
  Result := FileExists(AppDir + '\node_modules\n8n\bin\n8n') or (GDryRun and (Pos('|+node_modules|', GPretended) > 0));
end;

// The line of the Node.js that the n8n in this folder was installed with, or '' when no install in it was finished.
// Up to version 0.3.1 the record of an install did not say it, and it was always 22.
function InstalledNodeLine: String;
begin
  Result := NodeLineOf(LoadState('node_version', ''));
  if (Result = '') and (LoadState('method', '') = MethodFolder) then
    Result := '22';
end;

// ---------------------------------------------------------------------------
// The old files make room, and come back
// ---------------------------------------------------------------------------

// The parts of n8n in this folder, in the order in which they make room. Its Node.js is not one of them, because that can stay.
function PartsOfN8n: TArrayOfString;
begin
  Result := ['node_modules', 'package-lock.json', 'package.json', '.npmrc'];
end;

// The names of everything that was set aside.
function OldNames: TArrayOfString;
var
  Parts: TArrayOfString;
  I: Integer;
begin
  Parts := PartsOfN8n;
  SetArrayLength(Result, GetArrayLength(Parts) + 1);
  Result[0] := 'node.old';
  for I := 0 to GetArrayLength(Parts) - 1 do
    Result[I + 1] := Parts[I] + '.old';
end;

// Makes room for a new one. When there is an .old one already, an update was cut off: that is the one that worked, and
// the one without .old is what the update had got to.
procedure SetAside(const Name: String);
var
  ToDo, Problem, State: String;
begin
  State := 'The existing n8n files could not be replaced.';
  if not InFolder(Name) then Exit;
  ToDo := CloseFolder;
  repeat
    if InFolder(Name + '.old') then
      Problem := DeleteInFolder([Name])
    else
      Problem := RenameInFolder(Name, Name + '.old');
  until (Problem = '') or not InUseTryAgain(State, [AppDir + '\' + Name], True, ToDo, Problem);
  if Problem <> '' then Fail(ErrorMessage(State, ToDo, Problem));
end;

// The new one goes, and the one from before gets its name back. When there was none before, the new one only goes. Returns '' or the message about it.
function PutBack(const Name: String): String;
var
  Path, ToDo, Problem, State: String;
  WasThere: Boolean;
begin
  State := 'The previous n8n files could not be restored.';
  Result := '';
  WasThere := InFolder(Name + '.old');
  if not WasThere and not IsMade(Name) then Exit;
  ToDo := CloseFolder;
  repeat
    Path := AppDir + '\' + Name;
    Problem := DeleteInFolder([Name]);
    if WasThere and (Problem = '') then
    begin
      Path := Path + '.old';
      Problem := RenameInFolder(Name + '.old', Name);
    end;
  until (Problem = '') or not InUseTryAgain(State, [Path], True, ToDo, Problem);
  if Problem <> '' then Result := ErrorMessage(State, ToDo, Problem);
end;

function SomethingIsAside: Boolean;
begin
  Result := AnyInFolder(OldNames);
end;

// Gives what was set aside its names back, so that the n8n from before is there again. Returns '' or what did not work.
function PutFolderBack: String;
var
  Parts: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Parts := PartsOfN8n;
  for I := GetArrayLength(Parts) - 1 downto 0 do
    if Result = '' then Result := PutBack(Parts[I]);
  if Result = '' then Result := PutBack('node');
end;

// The n8n from before is back, so what this run has brought goes, also what never got to its place. Returns '', or what could not be
// deleted and why.
function RemoveNewFiles: String;
begin
  Result := '';
  if not AnyInFolder(GMade) then Exit;
  Step('Removing the new n8n files...');
  Result := DeleteInFolder(GMade);
end;

// Left: what could not be deleted, and why. Where says where that is.
procedure SayOldFilesStay(const Left, Where: String);
var
  Text: String;
begin
  if Left = '' then Exit;
  Text := 'Some files of the previous version could not be deleted:' + #13#10#13#10 + Left;
  LogLine('Warning: ' + Text);
  SuppressibleMsgBox(BreakLongWords(Text + #13#10#13#10 + RetriesLater + '. Location:' + #13#10 + Where),
    mbInformation, MB_OK, IDOK);
end;

// The new n8n is in, so what was set aside goes. Some of it can be in use.
procedure RemoveOldFolder;
var
  ToDo, Left: String;
begin
  if not SomethingIsAside then Exit;
  Step('Removing the previous version...');
  repeat
    Left := DeleteInFolder(OldNames);
  until (Left = '') or not InUseTryAgain('', PathsInFolder(OldNames), False, ToDo, Left);
  SayOldFilesStay(Left, AppDir + ' (names ending in .old)');
end;

// What an earlier update has left, and this one needs the names of. The .old files of an update that was cut off are the n8n that
// worked, so they stay.
procedure RemoveLeftovers;
var
  Names, More: TArrayOfString;
  Left, Changed, ToDo, State: String;
  I, N: Integer;
begin
  State := 'Temporary files of a previous update could not be deleted.';
  Names := ['n8n-update'];
  if (InstalledNodeLine <> '') and (GCutOff.Kind = '') then
  begin
    More := OldNames;
    SetArrayLength(Names, 1 + GetArrayLength(More));
    for I := 0 to GetArrayLength(More) - 1 do
      Names[1 + I] := More[I];
  end;
  More := UnpackedNodes;
  N := GetArrayLength(Names);
  SetArrayLength(Names, N + GetArrayLength(More));
  for I := 0 to GetArrayLength(More) - 1 do
    Names[N + I] := More[I];
  if not AnyInFolder(Names) then Exit;

  Step('Removing temporary files of a previous update...');
  ToDo := CloseFolder;
  repeat
    Left := DeleteInFolder(Names);
  until (Left = '') or not InUseTryAgain(State, PathsInFolder(Names), True, ToDo, Left);
  if Left = '' then Exit;
  Changed := 'No other changes were made. ';
  if HasN8n and (GCutOff.Kind = '') then Changed := 'The existing n8n installation was not changed. ';
  Fail(ErrorMessage(State, Changed + ToDo, Left));
end;

// ---------------------------------------------------------------------------
// Node.js
// ---------------------------------------------------------------------------

const
  NodeDownloads = 'https://nodejs.org/dist/latest-v' + PrivateNodeLine + '.x/';
  PretendedRelease = PrivateNodeLine + '.24.0';                        // test mode: the newest release

// The file of the newest release whose name ends like this. Sha is its SHA-256 hash.
function NodeFile(const Ending: String; var Sha: String): String;
var
  Lines: TArrayOfString;
  Line, System: String;
  I: Integer;
begin
  Download(NodeDownloads + 'SHASUMS256.txt', 'node-shasums.txt', '');
  Sha := '';
  Result := 'node-v' + PretendedRelease + Ending;
  if GDryRun then Exit;

  // The list has one line per file: the SHA-256 hash, two spaces, then the file name.
  Result := '';
  if LoadStringsFromFile(ExpandConstant('{tmp}\node-shasums.txt'), Lines) then
    for I := 0 to GetArrayLength(Lines) - 1 do
    begin
      Line := Trim(Lines[I]);
      if (Length(Line) > 70) and (Copy(Line, Length(Line) - Length(Ending) + 1, Length(Ending)) = Ending) and (Copy(Line, 67, 6) = 'node-v') then
      begin
        Sha := Copy(Line, 1, 64);
        Result := Trim(Copy(Line, 65, Length(Line)));
        Break;
      end;
    end;
  System := 'Windows';
  if Pos('-linux', Ending) = 1 then System := 'Linux';
  if (Result = '') or (Length(Sha) <> 64) then
    Fail('The ' + NewNode + ' download for ' + System + ' was not found on nodejs.org.');
  LogLine('Node.js file: ' + Result);
end;

// Downloads Node.js and unpacks it next to the one that may be there. GUnpacked is the folder that it is in then.
procedure UnpackNewNode;
var
  Sha, FileName, Archive, Have: String;
begin
  FileName := NodeFile('-win-x64.7z', Sha);
  if GDryRun then
  begin
    GUnpacked := AppDir + '\node-v' + PrivateNodeLine + '.x-win-x64';
    Made(ExtractFileName(GUnpacked));
    Exit;
  end;
  Archive := Download(NodeDownloads + FileName, FileName, Sha);

  Step('Extracting Node.js...');
  GUnpacked := AppDir + '\' + Copy(FileName, 1, Length(FileName) - 3);
  Made(ExtractFileName(GUnpacked));
  ExtractArchive(Archive, AppDir, '', True, @OnUnpack);
  Have := NodeVersionIn(GUnpacked);
  if Have = '' then
    Fail('Node.js was extracted but does not start. It may have been blocked by antivirus software.');
  LogLine(NodeOf(Copy(Have, 2, Length(Have))) + ' is ready.');
end;

// ---------------------------------------------------------------------------
// n8n
// ---------------------------------------------------------------------------

// Reads the version number out of an installed package's package.json.
function PackageVersion(const PackageJson: String): String;
var
  Raw: AnsiString;
  Text, Rest: String;
  P: Integer;
begin
  Result := '';
  if not LoadStringFromFile(PackageJson, Raw) then Exit;
  Text := Raw;
  P := Pos('"version"', Text);
  if P = 0 then Exit;
  Rest := Copy(Text, P + 9, 80);
  P := Pos('"', Rest);
  if P = 0 then Exit;
  Rest := Copy(Rest, P + 1, 80);
  P := Pos('"', Rest);
  if P = 0 then Exit;
  Result := Copy(Rest, 1, P - 1);
end;

// The version that npm has brought. Test mode: /FAKENUMBER=2.50.17 says it.
function BroughtVersion(const PackageJson: String): String;
begin
  Result := PackageVersion(PackageJson);
  if GDryRun and SwitchGiven('FAKENUMBER') then Result := Switch('FAKENUMBER', '');
end;

procedure CopyInFolder(const Path, NewPath: String);
begin
  if GDryRun then
  begin
    LogLine('(dry run) would copy ' + Path + ' to ' + NewPath);
    NoteWouldWrite(NewPath);
  end
  else if not CopyFile(Path, NewPath, False) then
    Fail('Could not write to ' + NewPath + '.');
end;

// Lets npm put n8n and everything it needs into a folder. NodeIn is the folder of the Node.js that npm uses for that.
procedure InstallPackages(const Dir, NodeIn: String);
var
  FromBefore: String;
  Code: Integer;
  Works: Boolean;
begin
  Step(InstallingN8n);
  PutOnPath(NodeIn);
  if not GDryRun then ForceDirectories(Dir);

  // What the person has added to n8n in package.json is installed with it. An update that was cut off can have set it aside.
  FromBefore := AppDir + '\package.json';
  if not FileExists(FromBefore) then FromBefore := FromBefore + '.old';
  if FileExists(FromBefore) then
  begin
    if CompareText(Dir, AppDir) <> 0 then
      CopyInFolder(FromBefore, Dir + '\package.json');
  end
  else
    SaveAsciiFile(Dir + '\package.json',
      '{' + #13#10 +
      '  "name": "n8n-local-install",' + #13#10 +
      '  "version": "1.0.0",' + #13#10 +
      '  "private": true,' + #13#10 +
      '  "description": "n8n, installed by the n8n Windows Community Installer"' + #13#10 +
      '}' + #13#10);

  // Newer npm versions block the install script that gives n8n its database. This allows only that one.
  SaveAsciiFile(Dir + '\.npmrc',
    'allow-scripts=sqlite3' + #13#10 +
    'fund=false' + #13#10 +
    'audit=false' + #13#10 +
    'update-notifier=false' + #13#10);

  repeat
    GQuiet := True;
    Code := RunCmd(Q(NodeIn + '\npm.cmd') + ' install ' + NpmSpec + ' --no-fund --no-audit --loglevel=http', Dir);
    GQuiet := False;
    Works := (Code = 0) and (GDryRun or FileExists(Dir + '\node_modules\n8n\bin\n8n'));
    if not Works then
    begin
      if not AskTryAgain(NpmEnded(N8nNotInstalled, Code), ResolveError, NpmSaid) then
        Fail(NpmFailed(N8nNotInstalled, Code));
      if Code = 0 then
      begin
        // npm takes a package that is there for a complete one, and would bring nothing.
        Step('Removing the new n8n files...');
        FailIf(DeletePaths([Dir + '\node_modules']));
      end;
      Step(InstallingN8n);
    end;
  until Works;

  GN8nVersion := BroughtVersion(Dir + '\node_modules\n8n\package.json');
  LogLine(N8nNow + ' is installed.');
end;

procedure WriteFolderLaunchers;
var
  Problem: String;
begin
  Step('Creating the start script and the settings file...');
  SetCommonVars;
  SetVar('USER_FOLDER', '%N8N_HOME%');
  SetVar('PATH_LINE', 'set "PATH=%N8N_HOME%\node;%PATH%"');
  SetVar('NODE_LINE', '');
  SetVar('RUN_LINE', '"%N8N_HOME%\node\node.exe" "%N8N_HOME%\node_modules\n8n\bin\n8n" start');
  SetVar('SHIM_RUN_LINE', 'set "PATH=%N8N_HOME%\node;%PATH%"' + #13#10 + '"%N8N_HOME%\node\node.exe" "%N8N_HOME%\node_modules\n8n\bin\n8n" %*');
  WriteSettingsFile('env-npm.cmd');
  WriteFromTemplate('start-npm.cmd', AppDir + '\start-n8n.cmd');
  if Cfg.AddToPath then
  begin
    WriteFromTemplate('n8n-shim.cmd', AppDir + '\bin\n8n.cmd');
    AddToUserPath(AppDir + '\bin');
  end
  else if LoadState('path_added', '0') = '1' then
  begin
    RemoveFromUserPath(AppDir + '\bin');
    RememberFile(AppDir + '\bin\n8n.cmd', AppDir + '\bin\n8n.cmd');
    Problem := DeleteInFolder(['bin\n8n.cmd']);
    if GDryRun then NoteWouldWrite(AppDir + '\bin\n8n.cmd');
    if Problem <> '' then
      LogLine('Warning: The n8n command could not be deleted: ' + Problem);
  end;
end;

// The version of the n8n in this folder, or ''.
function VersionInFolder: String;
begin
  Result := PackageVersion(AppDir + '\node_modules\n8n\package.json');
  if Result = '' then Result := PackageVersion(AppDir + '\node_modules.old\n8n\package.json');
  if Result = '' then Result := LoadState('n8n_version', '');
end;

// Is there an n8n in this folder that was installed completely, with the line of Node.js that is right now?
function InstallIsComplete(const Have: String): Boolean;
begin
  Result := (NodeLineOf(Have) = PrivateNodeLine) and (InstalledNodeLine = PrivateNodeLine) and (LoadState('change', '') = '');
end;

// The version of Node.js that the newest n8n needs, when the one in this folder is older than that. Otherwise ''.
// npm would install an older n8n with that Node.js, without saying so. (The check for newer versions also names it when it could not find
// out which Node.js is here, and that does not have to be an older one.)
function NeedsNewerNode(const Have: String): String;
var
  I: Integer;
begin
  Result := '';
  I := InstallIndex(AppDir);
  if (I >= 0) and IsOlder(Copy(Have, 2, Length(Have)), GInstalls[I].Needs) then
    Result := GInstalls[I].Needs;
end;

// Why the Node.js and the n8n that are in this folder are not kept. '' when they are, or when there are none.
// A repair does not keep them either: npm says that n8n is up to date, and leaves what is damaged or missing as it is.
function WhyInstalledFresh(const Have: String): String;
begin
  Result := '';
  if InstallIsComplete(Have) then
  begin
    if IsRepair then
      Result := 'Repair selected.'
    else if not HasN8n then
      Result := 'The n8n installation is damaged.'
    else if IsRestore then
    begin
      if IsOlder(VersionInFolder, GRestored.Version) then
        Result := N8nOf(GRestored.Version) + ' is later than the installed version and may require a later version of Node.js.';
    end
    else if NeedsNewerNode(Have) <> '' then
      Result := N8nOf(GInstalls[InstallIndex(AppDir)].Newest) + ' requires ' + NodeOf(NeedsNewerNode(Have)) + ' or later (installed version: ' +
        Copy(Have, 2, Length(Have)) + ').';
  end
  else if (LoadState('change', '') <> '') or InFolder('node.old') or (NodeLineOf(Have) = PrivateNodeLine) then
    Result := 'A previous installation in this folder was interrupted.'
  else if Have <> '' then
    Result := NpmBrings + ' requires ' + NewNode + ' (installed version: ' + Copy(Have, 2, Length(Have)) + ').';
  if Result = '' then Exit;
  Result := Result + ' Node.js and n8n are reinstalled.';
  if not IsRestore then Result := Result + ' Workflows and settings are preserved.';
end;

// Do the Node.js and the n8n in this folder stay, so that npm only has to bring what is newer?
function StaysInFolder(const Have: String): Boolean;
begin
  Result := InstallIsComplete(Have) and (WhyInstalledFresh(Have) = '');
end;

// Gives a new one its name. What was not there before goes again when this run fails.
procedure MoveIn(const Name, NewName: String);
var
  ToDo, Problem, State: String;
begin
  State := 'The new n8n files could not be moved to the installation folder.';
  if not InFolder(Name) then Exit;
  ToDo := '';
  repeat
    Problem := RenameInFolder(Name, NewName);
  until (Problem = '') or not InUseTryAgain(State, [AppDir + '\' + Name], True, ToDo, Problem);
  if Problem <> '' then Fail(ErrorMessage(State, ToDo, Problem));
  if not InFolder(NewName + '.old') then Made(NewName);
end;

// n8n has stopped and is backed up, and the new one is ready. They change places.
procedure SwapInFolder;
var
  Parts: TArrayOfString;
  Left: String;
  I: Integer;
begin
  Step('Replacing the n8n files...');
  GSwapped := True;
  Parts := PartsOfN8n;
  if GUnpacked <> '' then SetAside('node');
  for I := 0 to GetArrayLength(Parts) - 1 do
    SetAside(Parts[I]);
  if GUnpacked <> '' then MoveIn(ExtractFileName(GUnpacked), 'node');
  for I := 0 to GetArrayLength(Parts) - 1 do
    MoveIn('n8n-update\' + Parts[I], Parts[I]);
  Left := DeleteInFolder(['n8n-update']);
  if Left <> '' then LogLine('Warning: ' + Left);                       // the next update deletes it
end;

// An update was cut off. Can its n8n have run already? Not when it did not have all its parts yet.
function CanHaveRun: Boolean;
begin
  Result := (GCutOff.DataFrom <> '') or
    (InFolder('node_modules.old') and InFolder('node_modules') and (InFolder('node') or not InFolder('node.old')));
end;

// This run has failed before it changed an install that is there. So what it has brought goes again, and what it has set aside comes
// back. Returns what could not be deleted.
function UndoInstallFolder: String;
var
  Problem, More, Said: String;
begin
  Result := '';
  if not GAppDirExisted then Exit;                                      // the whole folder goes
  Result := DeleteInFolder(GMade);
  if GetArrayLength(GFilesBefore) > 0 then PutFilesBack;
  Problem := '';
  if GSwapped then Problem := PutFolderBack;                            // after the others: package.json is one of both

  More := '';
  if GCutOff.Kind <> '' then
  begin
    if CanHaveRun or (GOldOption <> '') or SwitchesOption(AppDir) then
      More := StillNotFinished
    else
    begin
      // It never ran, so the n8n from before only needs its names back.
      Problem := PutFolderBack;
      if Problem = '' then
      begin
        More := DeleteAside(GCutOff.Aside, ChangedDataGoes);
        TakeMarkAway;
      end;
    end;
  end;
  if (More = '') and (Problem = '') and GDownloading and HasN8n and (InstalledNodeLine <> '') and
     (InstalledNodeLine = NodeLineOf(FolderNodeVersion)) then
  begin
    // This run has not touched it, but it can have been damaged before.
    More := 'The existing n8n installation was not changed.';
    if (AskVersion(AppDir + '\node\node.exe', Q(AppDir + '\node_modules\n8n\bin\n8n') + ' --version', Said) = '') and not GDryRun then
      More := StillThere('', Said);
  end;
  More := Trim(Problem + #13#10#13#10 + More);
  GFailureText := BeforeError(GFailureText, More);
end;

procedure InstallFolder;
var
  Have, NodeIn: String;
  Parts: TArrayOfString;
  HasFiles, HasRecord, Direct: Boolean;
  I: Integer;
begin
  Have := FolderNodeVersion;
  HasRecord := LoadState('method', '') = MethodFolder;
  HasFiles := InFolder('node') or InFolder('node_modules') or SomethingIsAside;
  Direct := not HasFiles and not HasRecord and not SwitchesOption(AppDir);
  FailIf(MayNotStop([AppDir + '\node\', AppDir + '\node_modules\'], 0));
  RemoveLeftovers;
  if not HasRecord then RememberInstall(AppDir);
  // A first install goes straight to its place.
  if Direct then
    BeginChange(VersionInFolder, '', False);

  GDownloading := True;
  NodeIn := NodeDir;
  if StaysInFolder(Have) then
    LogLine(NodeOf(Copy(Have, 2, Length(Have))) + ' is already installed in this folder.')
  else
  begin
    Step('Downloading ' + NewNode + '...');
    if WhyInstalledFresh(Have) <> '' then
      LogLine(WhyInstalledFresh(Have));
    UnpackNewNode;
    NodeIn := GUnpacked;
  end;

  if Direct then
  begin
    MoveIn(ExtractFileName(GUnpacked), 'node');
    Made('node_modules');
    if not InFolder('package-lock.json') then Made('package-lock.json');
    InstallPackages(AppDir, NodeDir);
  end
  else
  begin
    Made('n8n-update');
    InstallPackages(AppDir + '\n8n-update', NodeIn);
    Parts := PartsOfN8n;
    for I := 0 to GetArrayLength(Parts) - 1 do
      Pretend('n8n-update\' + Parts[I], True);
    GDownloading := False;
    RememberPorts;
    if not SwitchesOption(AppDir) then FailIf(StopFolderN8n);         // (that is another one, see SwitchOption)
    BeginChange(VersionInFolder, GN8nVersion, HasRecord);
    SwapInFolder;
  end;
  BeginRestoring;
  WriteFolderLaunchers;
  RestoreData;
  if (GOldOption <> '') and (GBackupToRestore = '') and not InFolder('.n8n') then Made('.n8n');      // when the new one does not start, its empty data goes too
  CheckNewN8n;
end;
