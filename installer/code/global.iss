// ---------------------------------------------------------------------------
// global.iss - npm global install: n8n as a global package of a Node.js on this computer
//
// Same as typing  npm install -g n8n@2  yourself. The launcher and notes live in the install folder; the n8n program lives in npm's global
// folder. The Node.js is the one on the PATH when n8n can run with it. Otherwise it is another one that is there, or one that Setup installs
// (see node.iss). When it is not the one on the PATH, the start script knows its folder.
// ---------------------------------------------------------------------------

// npm's global folder, as the npm says it that Setup finds now. '' when there is no npm.
function NpmGlobalRoot: String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  // Test mode: the folders of nvm for Windows are not on this computer.
  Result := GUsedNode + '\node_modules';
  if GPretendsNode and (GNvmDir <> '') and (PathInside(GNvmDir, GUsedNode) <> '') then Exit;
  Result := '';
  if CaptureCmd('npm root -g', Lines, Code) and (Code = 0) then
    Result := CutBackslash(FirstNonEmpty(Lines));
end;

// Where npm puts global packages unless it is told otherwise.
function UsualGlobalRoot: String;
begin
  Result := ExpandConstant('{userappdata}\npm\node_modules');
end;

function GlobalRootNow: String;
begin
  Result := NpmGlobalRoot;
  if Result = '' then Result := UsualGlobalRoot;
end;

// The PATH leads to nvm for Windows through a link, and that one leads to another version of Node.js after the next "nvm use". So what is
// written down is the folder behind it.
function RealRoot(const Root: String): String;
begin
  Result := RealFolder(ExtractFileDir(Root)) + '\' + ExtractFileName(Root);
end;

function HasGlobalN8n(const Root: String): Boolean;
begin
  Result := (Root <> '') and FileExists(Root + '\n8n\package.json');
end;

// npm's global folder that the n8n of this install was put in. The record of an older version of this installer does not say it.
function OwnGlobalRoot(const Dir: String): String;
begin
  Result := PathFromRecord(InstallRecord(Dir, 'npm_root'));
  if Result = '' then Result := GlobalRootNow;
end;

// Setup finds the npm of the Node.js that the record names, when that one is still there.
procedure UseNodeOf(const Dir: String);
var
  Node: String;
begin
  Node := PathFromRecord(InstallRecord(Dir, 'node_dir'));
  if (Node <> '') and FileExists(Node + '\npm.cmd') then UseNode(Node);
end;

// The one with the n8n that this install, or a new one in this folder, takes the place of. Somebody can have moved it with npm since then.
function GlobalRootOf(const Dir: String): String;
var
  Node: TNode;
begin
  Result := OwnGlobalRoot(Dir);
  if HasGlobalN8n(Result) then Exit;
  Result := GlobalRootNow;
  if HasGlobalN8n(Result) or (GNvmDir = '') then Exit;
  // The PATH leads to another version of Node.js now. The one that n8n is going to run with can have it.
  if FindNode(Dir, Node) and HasGlobalN8n(Node.Dir + '\node_modules') then Result := Node.Dir + '\node_modules';
end;

// The version of the n8n that is there for this install, or '' when there is none.
function GlobalN8nVersion(const Dir: String): String;
begin
  Result := PackageVersion(GlobalRootOf(Dir) + '\n8n\package.json');
end;

var
  GGlobalRoot: String;                 // where npm has the n8n that this is about, with every other global package
  GNodeDir: String;                    // the folder of the Node.js that the new n8n runs with, or '' for the one on the PATH
  GOldRoot, GOldNodeDir: String;       // the same two for the n8n from before
  GOldIsOurs: Boolean;                 // this installer has installed that one

// The folders that the program of this n8n can have been started from: also through the link of nvm for Windows.
function PathsOfGlobalN8n(const Root: String): TArrayOfString;
var
  Link: String;
begin
  Link := CutBackslash(GetEnv('NVM_SYMLINK')) + '\node_modules';
  if (Link = '\node_modules') or not IsSameFolder(RealRoot(Link), RealRoot(Root)) then Link := Root;
  Result := [Root + '\n8n\', RealRoot(Root) + '\n8n\', Link + '\n8n\'];
end;

function StopGlobalN8n: String;
begin
  Result := StopN8n(AppDir, PathsOfGlobalN8n(GGlobalRoot), InstallPort(AppDir));
end;

// How this n8n is asked for its version: with the Node.js that Setup finds now, as Start n8n does it.
function AskGlobalN8n: String;
begin
  Result := '/S /C "node ' + Q(GGlobalRoot + '\n8n\bin\n8n') + ' --version"';
end;

// From here on it is about the n8n from before, with the Node.js that it had.
procedure UseOldGlobal;
begin
  if GOldRoot = '' then Exit;
  UseNode(GOldNodeDir);
  GGlobalRoot := GOldRoot;
end;

function GlobalVersionNow: String;
var
  Said: String;
begin
  UseOldGlobal;
  Result := AskVersion(ExpandConstant('{cmd}'), AskGlobalN8n, Said);
  if GDryRun then Result := PackageVersion(GGlobalRoot + '\n8n\package.json');         // in test mode it always starts
end;

// npm gives the n8n that it replaces another name, .n8n- and eight letters and digits, and deletes it when the new one is in. When another
// program holds on to a file in it, npm leaves it there, and only says so in its output. Root is npm's global folder.
function LeftByNpm(const Root: String): TArrayOfString;
var
  Names: TArrayOfString;
  I, N: Integer;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  Names := NamesIn(Root);
  N := 0;
  for I := 0 to GetArrayLength(Names) - 1 do
    if (Copy(Names[I], 1, 5) = '.n8n-') and (Length(Names[I]) = 13) and (Pos('-', Copy(Names[I], 6, 8)) = 0) then
    begin
      SetArrayLength(Result, N + 1);
      Result[N] := Root + '\' + Names[I];
      N := N + 1;
    end;
end;

// Has npm remove the n8n in this global folder of npm. Returns '', or what is left of it and why. (In move.iss.)
function RemoveGlobalN8n(const Root: String): String; forward;
// Another install that uses the n8n in this global folder of npm, or ''. (In uninstall.iss.)
function OtherWithGlobalN8n(const Root: String): String; forward;
// The other n8n that a restore replaces. (In replace.iss.)
function StopReplaced: String; forward;
procedure RememberInPlace(const Version: String); forward;

// The new n8n works, so what npm has left of the old one goes. With nvm for Windows every version of Node.js has global packages of its own, so
// there all of the old one can still be in its place.
procedure RemoveOldGlobal;
var
  Other, Left, ToDo: String;
begin
  if GetArrayLength(LeftByNpm(GGlobalRoot)) > 0 then
  begin
    Step('Removing the previous version...');
    repeat
      Left := DeletePaths(LeftByNpm(GGlobalRoot));
    until (Left = '') or not InUseTryAgain('', LeftByNpm(GGlobalRoot), False, ToDo, Left);
    SayOldFilesStay(Left, GGlobalRoot);
  end;
  if IsSameFolder(RealRoot(GOldRoot), RealRoot(GGlobalRoot)) or not HasGlobalN8n(GOldRoot) then Exit;
  Other := OtherWithGlobalN8n(GOldRoot);
  if not GOldIsOurs then
    LogLine('The n8n in ' + GOldRoot + ' was not removed because Setup did not install it.')
  else if Other <> '' then
    LogLine('The n8n in ' + GOldRoot + ' was not removed because the installation in ' + Other + ' also uses it.')
  else
  begin
    Step('Removing the previous version...');
    SayOldFilesStay(RemoveGlobalN8n(GOldRoot), GOldRoot);
  end;
end;

// The n8n from before is back, so what npm has left of the new one goes. Returns '', or what could not be deleted and why.
function RemoveNewGlobal: String;
begin
  Result := '';
  if GetArrayLength(LeftByNpm(GGlobalRoot)) = 0 then Exit;
  Step('Removing the new n8n files...');
  Result := DeletePaths(LeftByNpm(GGlobalRoot));
end;

// With nvm for Windows the new n8n does not get the place of the one from before. What is in its place now goes when Setup goes back to that
// one, unless it is somebody's own. After a cut-off, it is the new one of the first try.
procedure RememberGlobalPlace;
begin
  if IsRestore and (GOldOption <> '') then
  begin
    // The record is the one of this n8n already, and the uninstaller finds it with these.
    SaveMark('npm_root', PathForRecord(RealRoot(GGlobalRoot)));
    SaveMark('node_dir', PathForRecord(GNodeDir));
  end;
  if (GMark.Kind = '') or IsSameFolder(RealRoot(GGlobalRoot), RealRoot(GOldRoot)) then Exit;
  GMark.Place := RealRoot(GGlobalRoot);
  if GCutOff.Place = GMark.Place then
    GMark.Other := GCutOff.Other
  else
    GMark.Other := PackageVersion(GMark.Place + '\n8n\package.json');
  SaveMark('change_place', PathForRecord(GMark.Place));
  SaveMark('change_other', GMark.Other);
end;

// The new n8n goes from that place, and somebody's own one comes back.
procedure ClearNewPlace;
var
  Rest, Failed: String;
  Code: Integer;
begin
  if (GMark.Place <> '') and (GMark.Other = '') then
  begin
    Rest := RemoveGlobalN8n(GMark.Place);
    if Rest <> '' then GAlsoSay := 'The installed files were removed, except:' + #13#10 + Rest;
  end
  else if (GMark.Place <> '') and ((GNpmHas <> '') or (GCutOff.Place = GMark.Place)) then
  begin
    Failed := N8nOf(GMark.Other) + ' could not be reinstalled in ' + GMark.Place;
    Code := NpmInstall('n8n@' + GMark.Other, ' --prefer-offline', Failed);
    if Code <> 0 then GAlsoSay := Failed + ItSaid(NpmLines, Code);
  end;
  if GMark.Place <> '' then GNpmHas := '';                             // the one from before is still in its own place
  UseOldGlobal;
end;

// What the record says about the place of this n8n.
procedure SaveGlobalState;
begin
  SaveState('npm_root', PathForRecord(RealRoot(GGlobalRoot)));
  if GNodeDir <> '' then SaveState('node_dir', PathForRecord(GNodeDir)) else DeleteIniEntry('install', 'node_dir', StateFile);
end;

// The folder with the record that says which Node.js the n8n in this folder has. One that a backup brings back in the place of another install
// option gets the one from then.
function NodeRecord(const Dir: String): String;
begin
  Result := Dir;
  if SwitchesOption(Dir) then Result := GRestoreFrom + '\settings';
end;

// How a script names this folder. It has plain letters only, and the name of a user can have others, so the folders of the user are written with
// their variables. Returns '' when that is not enough.
function FolderInScript(const Dir: String): String;
var
  Names: TArrayOfString;
  Value: String;
  I, J: Integer;
begin
  Names := ['APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'NVM_HOME', ''];
  for I := 0 to GetArrayLength(Names) - 1 do
  begin
    Result := ReplaceAll(Dir, '%', '%%');
    if Names[I] <> '' then
    begin
      Value := CutBackslash(GetEnv(Names[I]));
      if (Value = '') or (PathInside(Value, Dir) = '') then Continue;
      Result := '%' + Names[I] + '%' + ReplaceAll(Copy(Dir, Length(Value) + 1, Length(Dir)), '%', '%%');
    end;
    J := 1;
    while (J <= Length(Result)) and (Ord(Result[J]) < 127) do J := J + 1;
    if J > Length(Result) then Exit;
  end;
  Result := '';
end;

procedure InstallGlobal;
var
  Node, Old: TNode;
  From, Root, Msi, Sha, Version, AppData, RunLine, NodeLine, Problem: String;
  Code: Integer;
begin
  From := NodeRecord(AppDir);
  if GlobalWhy(WhereSilent, From) <> '' then
    Fail(WithDetails(GlobalWhy(WhereSilent, From)));
  if not FindNode(From, Node) then
  begin
    ReadPathAgain;                     // somebody can have installed it since the last look
    DetectNode;
  end;
  // What takes a while comes before n8n is stopped. Nobody has to wait for it in vain.
  if not SwitchesOption(AppDir) then
  begin
    Root := GlobalRootOf(AppDir);
    if GReplacing or HasGlobalN8n(Root) then FailIf(MayNotStop(PathsOfGlobalN8n(Root), InstallPort(AppDir)));
  end;
  Msi := '';
  if not FindNode(From, Node) then
  begin
    if GNvmDir <> '' then
      InstallWithNvm(From, Node)
    else
    begin
      Step('Downloading ' + NewNode + '...');
      Msi := NodeFile('-x64.msi', Sha);
      Msi := Download(NodeDownloads + Msi, Msi, Sha);
    end;
  end;

  GOldIsOurs := (LoadState('method', '') = MethodGlobal) or (LoadState('moved_from', '') = MethodGlobal);
  GOldNodeDir := PathFromRecord(LoadState('node_dir', ''));
  Old := NodeAt(GOldNodeDir);
  if Old.Version = '' then GOldNodeDir := '';                          // that one is gone
  GOldRoot := GlobalRootOf(AppDir);
  GGlobalRoot := GOldRoot;
  Version := PackageVersion(GOldRoot + '\n8n\package.json');
  RememberPorts;
  // (An n8n that the person installed with npm is replaced too.)
  if (GReplacing or (Version <> '')) and not SwitchesOption(AppDir) then
    FailIf(StopGlobalN8n);
  // n8n has stopped, because it can run with the Node.js that goes.
  if Msi <> '' then
  begin
    FailIf(StopReplaced);
    InstallWithMsi(Msi, From, Node);
  end;

  GNodeDir := Node.Dir;
  UseNode(GNodeDir);
  NodeLine := '';
  if GNodeDir <> '' then NodeLine := 'set "PATH=' + FolderInScript(GNodeDir) + ';%PATH%"' + #13#10;
  if (GNodeDir <> '') and (FolderInScript(GNodeDir) = '') then
    Fail(ErrorMessage('The Node.js folder "' + GNodeDir + '" is not supported because its path contains special characters.',
      WithSpace('No changes were made.', StartAgain) + ' Run Setup again and select npm folder install, which includes ' + NewNode + '.', ''));
  GGlobalRoot := GlobalRootNow;
  // With nvm for Windows somebody can have an n8n of their own in the new place. It has the same data.
  if not SwitchesOption(AppDir) and not IsSameFolder(GGlobalRoot, GOldRoot) and HasGlobalN8n(GGlobalRoot) then
    FailIf(StopGlobalN8n);
  // When an update was cut off, there was an n8n, also when npm has left nothing of it.
  BeginChange(Version, '', (Version <> '') or (GCutOff.Kind <> ''));
  // (One that is there now is left from before the n8n of today.)
  if IsRestore and (GOldOption <> '') and HasGlobalN8n(GGlobalRoot) then FailIf(StopGlobalN8n);
  RememberGlobalPlace;

  Step(InstallingN8n);
  RememberInPlace(PackageVersion(GGlobalRoot + '\n8n\package.json'));
  Code := NpmInstall(NpmSpec, '', N8nNotInstalled);
  if Code <> 0 then
  begin
    Problem := NpmFailed(N8nNotInstalled, Code);
    // (After a change, GoBack finds out what is there now.)
    if (GMark.Kind = '') and not IsRestore and (GReplacing or HasGlobalN8n(GGlobalRoot)) then
      Problem := Trim(Problem) + #13#10#13#10 + AskWhatIsThere(ExpandConstant('{cmd}'), AskGlobalN8n);
    Fail(Problem);
  end;
  if not GDryRun and not FileExists(GGlobalRoot + '\n8n\bin\n8n') then
    Fail('n8n could not be installed. npm finished, but n8n was not found in the global npm folder.');
  GN8nVersion := BroughtVersion(GGlobalRoot + '\n8n\package.json');
  NpmBrought(GN8nVersion);
  LogLine(N8nNow + ' is installed in ' + GGlobalRoot);

  Step('Creating the start script and the settings file...');
  SetCommonVars;
  SetVar('USER_FOLDER', GlobalUserFolder);
  SetVar('PATH_LINE', '');
  SetVar('NODE_LINE', NodeLine);

  // Run n8n straight from npm's global folder, with the Node.js that the start script finds.
  AppData := CutBackslash(ExpandConstant('{userappdata}'));
  RunLine := 'call n8n start';
  if Copy(Lowercase(GGlobalRoot), 1, Length(AppData)) = Lowercase(AppData) then
    RunLine := 'call node "%APPDATA%' + Copy(GGlobalRoot, Length(AppData) + 1, Length(GGlobalRoot)) + '\n8n\bin\n8n" start';
  SetVar('RUN_LINE', RunLine);
  BeginRestoring;
  WriteSettingsFile('env-npm.cmd');
  WriteFromTemplate('start-npm.cmd', AppDir + '\start-n8n.cmd');
  RestoreData;
  CheckNewN8n;
end;
