// ---------------------------------------------------------------------------
// replace.iss - "Restore a backup": another n8n is where the n8n of the backup belongs
//
// npm has room for one n8n for a user account, and Linux has room for one too. When a backup brings its n8n there, and another one is there
// already, Setup asks. Then it makes a backup of the other one, and npm replaces it. The other one is an install of Setup in another folder, or
// somebody has installed it with npm. When the restore does not work, the other one gets everything back.
// ---------------------------------------------------------------------------

type
  TReplaced = record
    Method: String;               // its install option, or '' when nothing is replaced
    Distro: String;               // WSL2: the Linux distribution that it is in
    Version: String;              // '' when nobody knows it
    Installs: TInstalls;          // the installs of Setup that it belongs to, newest first. None when somebody has installed it with npm
    Root: String;                 // npm global install: the global folder of npm that it is in
    Exe, BinPath: String;         // WSL2: its command, and the folders that its start script puts first on the PATH
    AsRoot: Boolean;              // WSL2: it was installed for all users
    Backup: String;               // the name of the backup that this run has made of it, or ''
    List: String;                 // what the record says about its folders, see SaveReplaced
    Ran: Boolean;                 // this run has stopped it
    InPlace: String;              // the version that npm has begun to replace, or ''
    Aside: String;                // where its data was put, or '' (see PlaceForRecord)
    Stays: String;                // where its data is when that is not the place where the data of the backup belongs, or ''
    Lost: String;                 // why npm could not bring it back, or ''
  end;

const
  DataWasMoved = 'Existing data at the restore location was moved to:';
  ReplacedIsLeft = 'The replaced installation could not be removed completely. It is no longer used. Setup retries the removal at the next update ' +
    'or repair. The following items were not removed:';

var
  GReplaced: TReplaced;
  GReplacedData: TData;
  GReplacedFor: String;           // for which choices of the person these two are

function NothingReplaced: TReplaced;
begin
  Result.Method := '';
  Result.Distro := '';
  Result.Version := '';
  SetArrayLength(Result.Installs, 0);
  Result.Root := '';
  Result.Exe := '';
  Result.BinPath := '';
  Result.AsRoot := False;
  Result.Backup := '';
  Result.List := '';
  Result.Ran := False;
  Result.InPlace := '';
  Result.Aside := '';
  Result.Stays := '';
  Result.Lost := '';
end;

// What would a backup with this install option replace when it is restored into this folder? Another install of Setup, or one that somebody has
// installed with npm for the user account. (What is in Linux only Linux can say, see LookUpReplaced. One that is left from before the n8n of today is
// not another one.)
function ReplacedBy(const Dir, Method, Distro: String): TReplaced;
var
  Its: TInstall;
  I, N: Integer;
begin
  Result := NothingReplaced;
  if ((Method <> MethodGlobal) and (Method <> MethodWsl)) or (InstallRecord(Dir, 'method') = Method) then Exit;
  // (Nothing is in a distribution that Setup installs for this backup, whatever the records say.)
  if (Method = MethodWsl) and (DistroIsGone(Distro) or ((GNewDistro <> '') and (CompareText(NameForWsl(Distro), GNewDistro) = 0))) then Exit;
  N := 0;
  for I := 0 to GetArrayLength(GInstalls) - 1 do
  begin
    Its := GInstalls[I];
    if (Its.Method <> Method) or IsSameFolder(Its.Dir, Dir) or
       ((Method = MethodWsl) and (CompareText(InstallRecord(Its.Dir, 'wsl_distro'), Distro) <> 0)) then Continue;
    N := N + 1;
    SetArrayLength(Result.Installs, N);
    Result.Installs[N - 1] := Its;
  end;
  if Method = MethodGlobal then
  begin
    if N > 0 then Result.Root := GlobalRootOf(Result.Installs[0].Dir) else Result.Root := GlobalRootOf(Dir);
    Result.Version := PackageVersion(Result.Root + '\n8n\package.json');
    if (N = 0) and ((Result.Version = '') or (InstallRecord(Dir, 'moved_from') = MethodGlobal)) then Exit;
  end
  else if N > 0 then
  begin
    Result.Distro := Distro;
    Result.Exe := InstallRecord(Result.Installs[0].Dir, 'wsl_n8n');
    Result.BinPath := InstallRecord(Result.Installs[0].Dir, 'wsl_binpath');
    Result.AsRoot := S2B(InstallRecord(Result.Installs[0].Dir, 'wsl_root'));
  end;
  if (Method = MethodWsl) and (N = 0) then Exit;
  if Result.Version = '' then Result.Version := InstallRecord(Result.Installs[0].Dir, 'n8n_version');
  Result.Method := Method;
end;

function ReplacedName(const R: TReplaced): String;
begin
  if R.Method = MethodWsl then Result := N8nOf(R.Version) + ' in ' + R.Distro else Result := N8nOf(R.Version) + ' (npm global install)';
end;

// The folders of the installs that it belongs to.
function ReplacedFolders(const R: TReplaced): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(R.Installs) - 1 do
  begin
    if Result <> '' then Result := Result + ', ';
    Result := Result + R.Installs[I].Dir;
  end;
end;

// What the page with the backups and the summary say about it. '' when nothing is replaced.
function ReplacedLine(const R: TReplaced; const HasData: Boolean): String;
begin
  Result := '';
  if R.Method = '' then Exit;
  if R.Method = MethodWsl then Result := ReplacedName(R)
  else if R.Version = '' then Result := 'Another npm global install'
  else Result := 'Another npm global install (' + N8nOf(R.Version) + ')';
  if HasData then Result := Result + ' is backed up and replaced.' else Result := Result + ' is replaced.';
end;

// Can it be replaced now? When not, Why is the reason and Help what to do about it. (For the page with the backups.)
procedure ReplacedWhyParts(const R: TReplaced; var Why, Help: String);
var
  Cut: TMark;
  I: Integer;
begin
  for I := 0 to GetArrayLength(R.Installs) - 1 do
  begin
    // What is there now is half of each n8n, and only its own record knows how to go on.
    Cut := ReadMark(R.Installs[I].Dir);
    if Cut.Kind = '' then Continue;
    Why := 'The last ' + ChangeName(Cut.Kind) + ' of the installation in ' + R.Installs[I].Dir + ' was interrupted and must be completed first.';
    Help := WithTip('Click Back to complete it.', 'This backup replaces that installation.');
    Exit;
  end;
end;

// The folder with its settings. Without one its data is in the usual place.
function SettingsOfReplaced: String;
begin
  Result := ExpandConstant('{tmp}\none');
  if GetArrayLength(GReplaced.Installs) > 0 then Result := GReplaced.Installs[0].Dir;
end;

// Finds out what this run is going to replace, and counts the data of it. For the same choices it asks only once.
procedure LookUpReplaced;
var
  Dir, Choices: String;
begin
  Dir := CutBackslash(WizardDirValue);
  Choices := '';
  if SwitchesOption(Dir) then Choices := GRestoreFrom + '|' + Cfg.Method + '|' + Cfg.WslDistro + '|' + B2S(UpdatesWsl);
  if Choices = GReplacedFor then Exit;
  GReplacedFor := Choices;
  GReplaced := NothingReplaced;
  GReplacedData := NoData;
  if Choices = '' then Exit;
  ShowBusy(True);
  try
    GReplaced := ReplacedBy(Dir, Cfg.Method, Cfg.WslDistro);
    // Somebody can have installed one with npm in Linux.
    if (Cfg.Method = MethodWsl) and (GReplaced.Method = '') and (InstallRecord(Dir, 'moved_from') <> MethodWsl) and (WslExistingN8nText <> '') then
    begin
      GReplaced.Method := MethodWsl;
      GReplaced.Distro := Cfg.WslDistro;
      if GWslN8nVer <> 'none' then GReplaced.Version := GWslN8nVer;
      GReplaced.Exe := GWslN8nPath;
      GReplaced.BinPath := WslDirOf(GWslN8nPath);
    end;
    if GReplaced.Method <> '' then
    begin
      GReplacedData := DataOf(SettingsOfReplaced, Cfg.Method);
      if GReplacedData.Problem = '' then GReplacedData.Problem := CountData(GReplacedData);
    end;
  finally
    ShowBusy(False);
  end;
  if GReplaced.Method = '' then Exit;
  FileLog('This restore replaces ' + ReplacedName(GReplaced) + '. Its folder: ' + ReplacedFolders(GReplaced) + '. Its data: ' + GReplacedData.Folder + ', ' +
    CountText(GReplacedData.Files) + ', ' + IntToStr(GReplacedData.Bytes) + ' bytes');
  // With a problem it looks again the next time, as the person may have done something about it.
  if GReplacedData.Problem = '' then Exit;
  FileLog('Its data: ' + GReplacedData.Problem);
  GReplacedFor := 'problem';
end;

// What the summary says about it, with an empty line behind it. '' when nothing is replaced.
function ReplacedInWords(const NewLine: String): String;
begin
  Result := '';
  if GReplaced.Method = '' then Exit;
  Result := ReplacedLine(GReplaced, GReplacedData.Files > 0) + NewLine;
  if GetArrayLength(GReplaced.Installs) > 0 then
    Result := Result + 'Its shortcuts and its entry in Windows Settings are removed. Its settings and backups are kept in ' +
      ReplacedFolders(GReplaced) + '.' + NewLine;
  Result := Result + NewLine;
end;

// The question whether the other n8n may be replaced. False: this run stops here, and nothing was changed.
function MayReplace: Boolean;
var
  There, Folder, What: String;
begin
  Result := True;
  LookUpReplaced;
  if GReplaced.Method = '' then Exit;
  Result := False;
  There := N8nOf(GReplaced.Version);
  if not SomebodyIsThere then
  begin
    // (About an npm global install the page with the backups has said so already.)
    if GReplaced.Exe <> '' then There := There + ' (' + GReplaced.Exe + ')';
    Complain(ErrorMessage(There + ' is already installed in ' + GReplaced.Distro + ' and would be replaced by this backup. No changes were made.',
      'Uninstall ' + N8nOf(GReplaced.Version) + ' first, or select a different backup.', ''));
    Exit;
  end;
  if GReplacedData.Problem <> '' then
  begin
    Complain(ErrorMessage('The backup could not be created.', 'No changes were made.', GReplacedData.Problem));
    Exit;
  end;

  if GReplaced.Method = MethodWsl then
    There := There + ' is already installed in ' + GReplaced.Distro + '.'
  else
  begin
    Folder := ReplacedFolders(GReplaced);
    if (Folder <> '') and (GReplaced.Version = '') then There := Folder
    else if Folder <> '' then There := There + ' (' + Folder + ')';
    There := 'Another npm global install exists for this user account: ' + There + '.';
  end;
  What := 'Setup creates a backup of it, then replaces it';
  if GReplacedData.Files = 0 then What := 'Setup replaces it';
  What := What + ' with ' + N8nOf(GRestored.Version) + ' from the selected backup. If n8n is running, it is stopped first.';
  if (GReplacedData.Files > 0) and (GReplacedData.Database <> '') then
    What := What + #13#10#13#10 + 'The ' + GReplacedData.Database + ' database is not included in the backup. ' +
      'Back up the database separately before you continue.';
  Result := AskYesNo(There + #13#10#13#10 + What + #13#10#13#10 + 'Do you want to continue?', False);
  // (BM_CLICK: it goes back to the page with the backups.)
  if not Result and not WizardSilent and (WizardForm.CurPageID = wpReady) then PostMessage(WizardForm.BackButton.Handle, $00F5, 0, 0);
end;

// The port of the other n8n, or 0 when somebody has installed it with npm.
function PortOfReplaced: Integer;
begin
  Result := 0;
  if GetArrayLength(GReplaced.Installs) > 0 then Result := InstallPort(GReplaced.Installs[0].Dir);
end;

// Stops the other n8n. Returns '' or why it still runs. (GN8nRan is about the n8n of this folder.)
function StopReplaced: String;
var
  Dir: String;
  Before: Boolean;
  I: Integer;
begin
  Result := '';
  if GReplaced.Method = '' then Exit;
  Before := GN8nRan;
  GN8nRan := False;
  Dir := AppDir;
  if GetArrayLength(GReplaced.Installs) > 0 then Dir := GReplaced.Installs[0].Dir;
  if GReplaced.Method = MethodGlobal then
    Result := StopN8n(Dir, PathsOfGlobalN8n(GReplaced.Root), PortOfReplaced)
  else if WslIsPath(GReplaced.Exe) and WslArePaths(GReplaced.BinPath) then
    Result := StopWslN8n(GReplaced.Distro, GReplaced.Exe, GReplaced.BinPath);
  if Result = '' then
  begin
    for I := 0 to GetArrayLength(GReplaced.Installs) - 1 do CloseStartWindow(GReplaced.Installs[I].Dir);
    if GN8nRan then GReplaced.Ran := True;
  end;
  GN8nRan := Before;
end;

// It always gets a backup, also with /BACKUP=0. That backup is with the ones of this folder, because the list that the person has used is there.
procedure BackUpReplaced;
var
  Own, OwnBefore, Ini, Problem: String;
begin
  if GReplaced.Method = '' then Exit;
  FailIf(StopReplaced);
  Own := GBackupDir;
  OwnBefore := GBackupBefore;
  if GReplacedData.Files > 0 then LogLine('Backing up ' + ReplacedName(GReplaced));
  Problem := MakeBackup(GReplacedData, SettingsOfReplaced, GReplaced.Version, GRestored.Version);
  GReplaced.Backup := ExtractFileName(GBackupDir);
  // Without a folder nothing else says where in Linux it was.
  if (Problem = '') and (GBackupDir <> '') and (GReplaced.Method = MethodWsl) and (GetArrayLength(GReplaced.Installs) = 0) and not GDryRun then
  begin
    Ini := GBackupDir + '\settings\n8n-installer.ini';
    SetIniString('install', 'method', MethodWsl, Ini);
    SetIniString('install', 'wsl_distro', PathForRecord(GWslDistro), Ini);
    SetIniString('install', 'wsl_user', PathForRecord(GWslUser), Ini);
    SetIniString('install', 'wsl_home', PathForRecord(GWslHome), Ini);
    if not SetIniString('install', 'wsl_data', PathForRecord(GReplacedData.Folder), Ini) then Problem := 'Could not write to ' + GBackupDir + '\settings.';
  end;
  GBackupDir := Own;
  GBackupBefore := OwnBefore;
  if Problem <> '' then Fail(ErrorMessage('The backup could not be created.', '', Problem));
end;

// What the record says about it, so that the next run can go on when this one is cut off:
//   change_replaced          <stamp>|<folder> of each install that goes when the new n8n works. The stamp of its record says that it is still the same
//   change_replaced_version  its version, or ? when nobody knows it. This is here as long as no last page has said that it was replaced
//   change_replaced_backup   the name of its backup
//   change_replaced_aside    <Linux distribution>|<folder>: where its data was put. On Windows there is no distribution
//   change_replaced_data     the same: where its data is when that is not the place where the data of the backup belongs
procedure SaveReplaced;
var
  One, Version: String;
  I: Integer;
begin
  if GReplaced.Method = '' then Exit;
  // (An earlier restore that was cut off can have replaced another one.)
  GReplaced.List := PathFromRecord(LoadState('change_replaced', ''));
  for I := 0 to GetArrayLength(GReplaced.Installs) - 1 do
  begin
    One := FileStamp(GReplaced.Installs[I].Dir + '\n8n-installer.ini') + '|' + GReplaced.Installs[I].Dir;
    if Pos('|' + One + '|', '|' + GReplaced.List + '|') > 0 then Continue;
    if GReplaced.List <> '' then One := '|' + One;
    GReplaced.List := GReplaced.List + One;
  end;
  if GReplaced.List <> '' then SaveMark('change_replaced', PathForRecord(GReplaced.List));
  Version := GReplaced.Version;
  if Version = '' then Version := '?';
  SaveMark('change_replaced_version', Version);
  SaveMark('change_replaced_backup', GReplaced.Backup);
end;

// Nothing was replaced in the end, or all is done.
procedure ForgetReplaced;
var
  Keys: TArrayOfString;
  I: Integer;
begin
  Keys := ['change_replaced', 'change_replaced_version', 'change_replaced_backup', 'change_replaced_aside', 'change_replaced_data'];
  for I := 0 to GetArrayLength(Keys) - 1 do
    if (LoadState(Keys[I], '') <> '') or (GDryRun and (GReplaced.Method <> '')) then SaveMark(Keys[I], '');
end;

// Which folders are those? In test mode the record does not have the ones of this run.
function ReplacedList: String;
begin
  Result := GReplaced.List;
  if Result = '' then Result := PathFromRecord(LoadState('change_replaced', ''));
end;

// An install whose n8n has been replaced does not use it any more. (The uninstaller leaves it alone: its shortcuts are still there then.)
function IsBeingReplaced(const Dir: String): Boolean;
var
  List, Stamp, Its: String;
begin
  Result := False;
  if IsUninstaller or GInstallFailed then Exit;
  List := ReplacedList;
  while List <> '' do
  begin
    SplitOnce(List, '|', Stamp, List);
    SplitOnce(List, '|', Its, List);
    if IsSameFolder(Its, Dir) and (FileStamp(Its + '\n8n-installer.ini') = Stamp) then Result := True;
  end;
end;

function PlaceForRecord(const Distro, Folder: String): String;
begin
  Result := DistroInLine(Distro) + '|' + PathForRecord(Folder);
end;

// The folder in such a line, and its Linux distribution.
function PlaceFromRecord(const Line: String; var Distro: String): String;
begin
  SplitOnce(Line, '|', Distro, Result);
  Distro := PathFromRecord(Distro);
  Result := PathFromRecord(Result);
  if Distro = '' then Result := PathNow(EarlierFolders(AppDir), AppDir, Result);
end;

function PlaceInWords(const Line: String): String;
var
  D: TData;
begin
  D := NoData;
  D.Folder := PlaceFromRecord(Line, D.Distro);
  if D.Distro <> '' then D.Method := MethodWsl;
  Result := DataName(D);
end;

// The data of the backup is going to be put into this place. What is there gets another name (Aside, '' when there is nothing). True when that is the
// data of the other n8n, and in its backup.
function TakesReplacedPlace(const There: TData; const Aside: String): Boolean;
var
  Same: Boolean;
begin
  Result := False;
  if (GReplaced.Method = '') or (GReplacedData.Files = 0) then Exit;
  if There.Method = MethodWsl then
    Same := (There.Folder = GReplacedData.Folder) and (CompareText(There.Distro, GReplacedData.Distro) = 0)
  else
    Same := IsSameFolder(There.Folder, GReplacedData.Folder);
  if not Same then
  begin
    GReplaced.Stays := PlaceForRecord(GReplacedData.Distro, GReplacedData.Folder);
    SaveMark('change_replaced_data', GReplaced.Stays);
  end
  else if (Aside <> '') and (GReplaced.Backup <> '') then
  begin
    GReplaced.Aside := PlaceForRecord(There.Distro, Aside);
    SaveMark('change_replaced_aside', GReplaced.Aside);
    Result := True;
  end;
end;

// Where an earlier run, which was cut off, has put the data of the other n8n. '' when it has not done that.
function ReplacedAside: String;
var
  Distro: String;
begin
  Result := PlaceFromRecord(LoadState('change_replaced_aside', ''), Distro);
end;

// npm begins to install the n8n of the backup, and this version is in the place of it.
procedure RememberInPlace(const Version: String);
begin
  if GReplaced.Method <> '' then GReplaced.InPlace := Version;
end;

// The one in Linux can have a command that is not on the PATH. Then only its own record knows it.
function WslInPlace: String;
begin
  Result := '';
  if GReplaced.Exe = WslNpmExe then Result := GReplaced.Version;
  if (GWslN8nPath = WslNpmExe) and (GWslN8nVer <> 'none') then Result := GWslN8nVer;
end;

// The restore did not work, so npm brings the other n8n back in the place of the new one. When that does not work either, the new one goes: it can be
// an older one, which cannot read this data. Returns what is left of it.
function BringReplacedBack: String;
var
  Has, What: String;
  Code: Integer;
begin
  Result := '';
  Has := '';
  if GNpmHas = '' then
  begin
    // npm leaves the old one there when it fails.
    if GReplaced.Method = MethodGlobal then Has := PackageVersion(GGlobalRoot + '\n8n\package.json')
    else if not WslCheckN8n(Has) then Has := '';
    if Has = GReplaced.InPlace then Exit;
  end;
  What := N8nOf(GReplaced.InPlace) + ' could not be reinstalled';
  Code := NpmInstall('n8n@' + GReplaced.InPlace, ' --prefer-offline', What);
  if Code = 0 then Exit;
  GReplaced.Lost := What + ItSaid(NpmLines, Code);
  if GReplaced.Backup <> '' then
    GReplaced.Lost := GReplaced.Lost + ' Its data is included in the backup:' + #13#10 + BackupsDir(AppDir) + '\' + GReplaced.Backup;
  if GNpmHas = '' then Exit;
  if GReplaced.Method = MethodGlobal then Result := RemoveGlobalN8n(GGlobalRoot) else WslRemoveN8n(GWslN8nExe, GWslBinPath, GWslAsRoot);
end;

// Starts the other n8n when this run has stopped it. Returns what to say about that.
function StartReplaced: String;
begin
  Result := '';
  if not GReplaced.Ran or (GReplaced.Lost <> '') then Exit;
  if GetArrayLength(GReplaced.Installs) > 0 then
    if OpenStartWindow(GReplaced.Installs[0].Dir) then
    begin
      Result := ReplacedName(GReplaced) + ' was restarted.';
      Exit;
    end;
  Result := ReplacedName(GReplaced) + ' was stopped. Start it manually.';
end;

// The other n8n is as it was, so nobody needs the backup that this run has made of it. Returns '' or why it is still there.
function DeleteReplacedBackup: String;
begin
  Result := '';
  if (GReplaced.Backup <> '') and (GReplaced.Lost = '') then Result := DeletePaths([BackupsDir(AppDir) + '\' + GReplaced.Backup]);
end;

// Its program is in another place than the new one, so npm has not replaced it. (With nvm, each version of Node.js has a global folder of its own.)
function RemoveReplacedProgram(const Dir: String): String;
var
  Root, Exe, BinPath, Distro, Before: String;
begin
  Result := '';
  if InstallRecord(Dir, 'method') = MethodGlobal then
  begin
    Root := OwnGlobalRoot(Dir);
    if HasGlobalN8n(Root) and not ((Cfg.Method = MethodGlobal) and IsSameFolder(RealRoot(Root), RealRoot(GGlobalRoot))) then Result := RemoveGlobalN8n(Root);
    Exit;
  end;
  Distro := InstallRecord(Dir, 'wsl_distro');
  Exe := InstallRecord(Dir, 'wsl_n8n');
  BinPath := InstallRecord(Dir, 'wsl_binpath');
  if not WslIsPath(Exe) or not WslArePaths(BinPath) or not WslHas(Distro) or (WslArg(Distro) = '') or
     ((Cfg.Method = MethodWsl) and (CompareText(Distro, GWslDistro) = 0) and (Exe = GWslN8nExe)) then Exit;
  Before := GWslDistro;
  GWslDistro := Distro;
  WslRemoveN8n(Exe, BinPath, S2B(InstallRecord(Dir, 'wsl_root')));
  GWslDistro := Before;
end;

// Provided by firewall.iss: removes the firewall rule of an n8n, unless another one has the same.
procedure RemoveNetwork(const Dir: String); forward;

// The other n8n was an install of Setup. Its firewall rule, its shortcuts, its entry in Windows Settings and its program files go. Its settings, its backups and what
// somebody else has put into the folder stay. Returns '' or what could not be removed. The record goes last, because without it the next run
// does not know this install.
function RemoveReplacedInstall(const Dir: String): String;
var
  Entries: TInstalls;
  Install: TInstall;
  Names, Paths: TArrayOfString;
  Before: String;
  I: Integer;
begin
  Before := GNotRemoved;
  GNotRemoved := '';
  RemoveNetwork(Dir);
  Result := Trim(GNotRemoved);
  GNotRemoved := Before;
  Install.Key := '';
  Install.Dir := Dir;
  Install.Title := '';
  Entries := InstallEntries;
  for I := 0 to GetArrayLength(Entries) - 1 do
    if IsSameFolder(Entries[I].Dir, Dir) then Install := Entries[I];
  ForgetInstall(Install);
  AddLine(Result, RemoveReplacedProgram(Dir));
  SetArrayLength(Paths, 0);
  Names := NamesIn(Dir);
  for I := 0 to GetArrayLength(Names) - 1 do
    if IsProgramPart(Names[I]) and (CompareText(Names[I], 'n8n-installer.ini') <> 0) then AddTo(Paths, Dir + '\' + Names[I]);
  AddLine(Result, DeletePaths(Paths));
  if Result = '' then Result := DeletePaths([Dir + '\n8n-installer.ini']);
  if Result <> '' then Exit;
  if not GDryRun and (GetArrayLength(NamesIn(Dir)) = 0) then
    DeleteEmptyFolder(Dir)
  else
    SayAtTheEnd('The settings and backups of the replaced installation were kept in ' + Dir + '.');
end;

// The restore has worked, in this run or in one that was cut off afterwards. The last page says what was replaced, and what is left of it goes.
procedure FinishReplacing;
var
  Version, Backup, Aside, Stays, List, Stamp, Dir, Rest, Problem, Problems, Text, Distro, Before: String;
begin
  Version := GReplaced.Version;
  if (GReplaced.Method <> '') and (Version = '') then Version := '?';
  Backup := GReplaced.Backup;
  Aside := GReplaced.Aside;
  Stays := GReplaced.Stays;
  if GReplaced.Method = '' then
  begin
    Version := LoadState('change_replaced_version', '');
    Backup := LoadState('change_replaced_backup', '');
    Aside := LoadState('change_replaced_aside', '');
    Stays := LoadState('change_replaced_data', '');
    if (Backup <> '') and not FileExists(BackupsDir(AppDir) + '\' + Backup + '\backup.ini') then Backup := '';
  end;
  List := ReplacedList;
  if (Version = '') and (List = '') then Exit;

  if Version <> '' then
  begin
    Text := 'The existing n8n installation was replaced.';
    if Version <> '?' then Text := N8nOf(Version) + ' was replaced.';
    if Backup <> '' then Text := Text + ' Its backup is available under Restore a backup.';
    SayAtTheEnd(Text);
  end;
  if Stays <> '' then SayAtTheEnd('The previous data was not changed: ' + PlaceInWords(Stays));
  // Its data goes when it is in the backup.
  if (Aside <> '') and (GNotSure or (Backup = '')) then
    SayAtTheEnd(DataWasMoved + #13#10 + PlaceInWords(Aside))
  else if Aside <> '' then
  begin
    Aside := PlaceFromRecord(Aside, Distro);
    if CompareText(GCutOff.FoundThere, Aside) = 0 then GCutOff.FoundThere := '';
    Before := GData.Distro;
    GData.Distro := Distro;
    SayAtTheEnd(DeleteAside(Aside, OldDataGoes));
    GData.Distro := Before;
  end;
  if GNotSure then Exit;                                               // the next run does the rest

  Rest := '';
  Problems := '';
  while List <> '' do
  begin
    SplitOnce(List, '|', Stamp, List);
    SplitOnce(List, '|', Dir, List);
    if (Stamp = '') or (FileStamp(Dir + '\n8n-installer.ini') <> Stamp) then
    begin
      LogLine('The installation in ' + Dir + ' was not removed because it has changed since it was replaced.');
      Continue;
    end;
    Step('Removing the replaced installation...');
    try
      Problem := RemoveReplacedInstall(Dir);
    except
      Problem := Dir + #13#10 + GetExceptionMessage;
    end;
    if Problem = '' then Continue;
    AddLine(Problems, Problem);
    if Rest <> '' then Rest := Rest + '|';
    Rest := Rest + Stamp + '|' + Dir;
  end;
  if Problems <> '' then SayAtTheEnd(ReplacedIsLeft + #13#10 + Problems);
  ForgetReplaced;
  if Rest <> '' then
    SaveMark('change_replaced', PathForRecord(Rest))
  else
    FileLog('n8n-installer.ini: the replacement is complete');
end;
