// An installation folder that was moved
//
// Somebody has moved the folder of an n8n to another place, or its drive has another letter now. The files in it do not mind. What still has the
// previous folder is the entry in Windows Settings, the shortcuts, the PATH, lines that the user has written into the settings files, the install
// record, and in Docker the label of the containers and of the volume. The next run on this n8n corrects all of that: CorrectPaths when it begins, and
// ForgetPreviousFolders and ForgetMovedInstalls when it is done. Docker keeps the label of a volume for good, and a backup the settings of its time, so
// the install record remembers the folders from before, as earlier_folders=C:\n8n|D:\n8n.
// Which entry in Windows Settings a folder belongs to says MovedHere in util.iss.

function PathInside(const Folder, Path: String): String; forward;
procedure ShowFileInLog(const Name, Text: String); forward;
procedure SayAtTheEnd(const Text: String); forward;
procedure SaveMark(const Key, Value: String); forward;
function AppDir: String; forward;

// ---------------------------------------------------------------------------
// The folders that an n8n was in before
// ---------------------------------------------------------------------------

procedure AddFolder(var Folders: TArrayOfString; const Folder: String);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(Folders) - 1 do
    if CompareText(Folders[I], Folder) = 0 then Exit;
  AddTo(Folders, Folder);
end;

// The ones that the install record in this folder has. The settings in a backup have the record of their time next to them.
function RecordedFolders(const Dir: String): TArrayOfString;
begin
  Result := StringSplit(PathFromRecord(InstallRecord(Dir, 'earlier_folders')), ['|'], stExcludeEmpty);
end;

// All of them, with the ones that no run on this n8n has seen yet.
function EarlierFolders(const Dir: String): TArrayOfString;
var
  Recorded: TArrayOfString;
  Moved: TInstalls;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  Recorded := RecordedFolders(Dir);
  for I := 0 to GetArrayLength(Recorded) - 1 do
    if not IsSameFolder(Recorded[I], Dir) then AddFolder(Result, Recorded[I]);
  Moved := MovedHere(Dir);
  for I := 0 to GetArrayLength(Moved) - 1 do AddFolder(Result, Moved[I].Dir);
end;

// The ones that the settings in the folder From do not know yet: Setup has corrected them in every run before that.
function FoldersSince(const Dir, From: String): TArrayOfString;
var
  All, Known: TArrayOfString;
  I, J: Integer;
begin
  SetArrayLength(Result, 0);
  All := EarlierFolders(Dir);
  Known := RecordedFolders(From);
  for I := 0 to GetArrayLength(All) - 1 do
  begin
    for J := 0 to GetArrayLength(Known) - 1 do
      if CompareText(Known[J], All[I]) = 0 then All[I] := '';
    if All[I] <> '' then AddTo(Result, All[I]);
  end;
end;

// Is it the folder of this n8n, or one that it was in before? When there is an n8n in that one again, a label in Docker with this folder can be of that.
function IsOwnFolder(const Folder, Dir: String): Boolean;
var
  Earlier: TArrayOfString;
  I: Integer;
begin
  Result := IsSameFolder(Folder, Dir);
  if Result then Exit;
  Earlier := EarlierFolders(Dir);
  for I := 0 to GetArrayLength(Earlier) - 1 do
    if IsSameFolder(Folder, Earlier[I]) and not HasInstall(Earlier[I]) then Result := True;
end;

// The same folders for the helper scripts, the one of today first: D:\n8n|C:\n8n
function WithEarlierFolders(const Dir: String): String;
var
  Earlier: TArrayOfString;
  I: Integer;
begin
  Result := Dir;
  Earlier := EarlierFolders(Dir);
  for I := 0 to GetArrayLength(Earlier) - 1 do
    if not HasInstall(Earlier[I]) then Result := Result + '|' + Earlier[I];
end;

// Has the user left this file or folder where it was? Rest is its path in the folder, with a \ in front.
function StayedBehind(const Folder, Dir, Rest: String): Boolean;
begin
  Result := (Length(Rest) > 1) and FileOrDirExists(Folder + Rest) and not FileOrDirExists(Dir + Rest);
end;

// Where this file or folder is now, when one of these folders was moved to Dir and it was in it.
function PathNow(const Folders: TArrayOfString; const Dir, Path: String): String;
var
  Its, Inside: String;
  I: Integer;
begin
  Result := Path;
  Its := ReplaceAll(Path, '/', '\');
  if (Path = '') or IsSameFolder(Its, Dir) or (PathInside(Dir, Its) <> '') then Exit;
  for I := 0 to GetArrayLength(Folders) - 1 do
  begin
    Inside := ReplaceAll(PathInside(Folders[I], Its), '/', '\');
    if IsSameFolder(Its, Folders[I]) then
      Result := Dir
    else if (Inside <> '') and not StayedBehind(Folders[I], Dir, '\' + Inside) then
      Result := Dir + '\' + Inside;
    if Result <> Path then Exit;
  end;
end;

// ---------------------------------------------------------------------------
// Settings files
//
// n8n-env.cmd, .env and the files of Docker Compose belong to the user, and lines in them can have the whole path of the folder. Only that is
// changed in them, with Delete and Insert (see the settings files in util.iss).
// ---------------------------------------------------------------------------

function WideCharToMultiByte(CodePage, Flags: DWORD; Text: String; Count: Integer; Bytes: AnsiString; Size: Integer; Instead, Used: Longint): Integer;
  external 'WideCharToMultiByte@kernel32.dll stdcall';

const
  AsUtf8 = 65001;                      // code pages: .env and the files of Docker Compose are UTF-8
  AsConsole = 1;                       // a .cmd file has the letters of the console
  AsWindows = 0;                       // and an old editor saves the ones of Windows

function TextOf(const Bytes: AnsiString; const CodePage: DWORD): String;
var
  Size: Integer;
begin
  Size := MultiByteToWideChar(CodePage, 0, Bytes, Length(Bytes), '', 0);
  SetLength(Result, Size);
  MultiByteToWideChar(CodePage, 0, Bytes, Length(Bytes), Result, Size);
end;

// '' when this code page does not have all the letters.
function BytesOf(const Text: String; const CodePage: DWORD): AnsiString;
var
  Size: Integer;
begin
  Size := WideCharToMultiByte(CodePage, 0, Text, Length(Text), '', 0, 0, 0);
  SetLength(Result, Size);
  WideCharToMultiByte(CodePage, 0, Text, Length(Text), Result, Size, 0, 0);
  if TextOf(Result, CodePage) <> Text then Result := '';
end;

// The bytes of a text as letters, one for each. Windows' functions are quick with these, and no code page gets in the way.
function LettersOf(const Bytes: AnsiString): String;
begin
  Result := TextOf(Bytes, 28591);
end;

// Does a path end before place P of the text? C:\n8n is not a part of C:\n8n-files or of C:\n8n old. After a blank it has ended when a remark or
// another command follows, or nothing.
function EndsAt(const Letters: String; P: Integer): Boolean;
begin
  Result := (P > Length(Letters)) or (Pos(Letters[P], '\/"'';:,&]})|<>'#9#10#13) > 0);
  if Result or (Letters[P] <> ' ') then Exit;
  while (P <= Length(Letters)) and (Letters[P] = ' ') do P := P + 1;
  Result := (P > Length(Letters)) or (Pos(Letters[P], '#&|<>'#10#13) > 0);
end;

// Where the text has this path next, from place P on. Windows takes large and small letters for the same.
function NextPlace(const Part, Letters: String; const P: Integer): Integer;
begin
  Result := Pos(Lowercase(Part), Copy(Lowercase(Letters), P, Length(Letters)));
  if Result > 0 then Result := Result + P - 1;
end;

// Is it really the folder Part that stands at place P? In xC:\n8n and in C:\n8n-files it is not, and when that is a part of the new folder Same it was
// corrected before. (After a byte over 127 it can be the second half of a Japanese letter.)
function IsFolderAt(const Part, Same, Letters: String; const P: Integer): Boolean;
begin
  Result := EndsAt(Letters, P + Length(Part)) and ((P = 1) or
    ((Ord(Letters[P - 1]) < 128) and (Pos(Lowercase(Letters[P - 1]), 'abcdefghijklmnopqrstuvwxyz0123456789') = 0)));
  if Result and (Length(Same) > Length(Part)) then
    Result := (NextPlace(Same, Copy(Letters, P, Length(Same)), 1) = 0) or not EndsAt(Letters, P + Length(Same));
end;

// A folder in the four ways that a file can write it. '' when it cannot: \\server\n8n has no path in Linux.
//   1: C:\n8n    2: C:\\n8n    3: C:/n8n    4: /mnt/c/n8n
function PathAs(const Folder, Kind: String; const Way: Integer): String;
begin
  Result := Folder;
  if Way = 2 then Result := ReplaceAll(Folder, '\', '\\');
  if Way > 2 then Result := ReplaceAll(Folder, '\', '/');
  if (Way = 4) and (Copy(Folder, 2, 2) = ':\') then Result := '/mnt/' + Lowercase(Copy(Folder, 1, 1)) + Copy(Result, 3, Length(Result))
  else if Way = 4 then Result := '';
  // These two have a meaning of their own there.
  if Kind = 'cmd' then Result := ReplaceAll(Result, '%', '%%');
  if Kind = 'yml' then Result := ReplaceAll(Result, '$', '$$');
end;

// Where the line begins that has place P in it.
function LineStart(const Letters: String; const P: Integer): Integer;
begin
  Result := P;
  while (Result > 1) and (Letters[Result - 1] <> #10) do Result := Result - 1;
end;

// The kind of quotes that place P is in, " or ', or a blank. A .cmd file only has the first kind.
function QuoteAround(const Letters: String; const P: Integer; const Kind: String): Char;
var
  I: Integer;
begin
  Result := ' ';
  for I := LineStart(Letters, P) to P - 1 do
    if (Letters[I] = '"') or ((Letters[I] = '''') and (Kind <> 'cmd')) then
    begin
      if Result = ' ' then Result := Letters[I]
      else if Result = Letters[I] then Result := ' ';
    end;
end;

// The new folder as the file has to write it at place P. '' when it has a letter in it that cannot be there.
function WrittenAt(const Text: AnsiString; const Letters: String; const P: Integer; const Folder, Kind: String; const Way: Integer;
  const CodePage: DWORD): AnsiString;
var
  Home, S: String;
  Quote: Char;
  I: Integer;
begin
  Result := '';
  Quote := QuoteAround(Letters, P, Kind);
  S := PathAs(Folder, Kind, Way);
  if Kind = 'cmd' then
  begin
    if Quote = ' ' then
      for I := 1 to Length(S) do
        if Pos(S[I], '&|<>^') > 0 then Exit;
    // The settings file knows its own folder.
    if (Way = 1) and ReadSetting(Copy(Text, 1, LineStart(Letters, P) - 1), 'N8N_HOME', Home) and (Home = '%~dp0') then S := '%N8N_HOME%';
  end
  else if Kind <> '' then
  begin
    if (Kind = 'env') and (Quote <> '''') and (Pos('$', S) > 0) then Exit;
    if (Quote = ' ') and (Pos(' #', S) > 0) then Exit;
    if Quote = '''' then
    begin
      if (Kind = 'env') and (Pos('''', S) > 0) then Exit;
      S := ReplaceAll(S, '''', '''''');
    end;
    // In these quotes a \ begins a letter such as \n.
    if (Quote = '"') and (Way = 1) then S := PathAs(Folder, Kind, 2);
  end;
  Result := BytesOf(S, CodePage);
end;

// What stands behind the folder in the text, up to the end of the path, with a \ in front of every name.
function RestOfPath(const Text: AnsiString; const Letters: String; const P: Integer; const CodePage: DWORD): String;
var
  I: Integer;
begin
  I := P;
  while (I <= Length(Letters)) and (Pos(Letters[I], '"'';:,&]})|<>'#9#10#13) = 0) and (Copy(Letters, I, 2) <> ' #') do I := I + 1;
  Result := Trim(ReplaceAll(ReplaceAll(TextOf(Copy(Text, P, I - P), CodePage), '/', '\'), '\\', '\'));
  if Copy(Result, Length(Result), 1) = '\' then SetLength(Result, Length(Result) - 1);
end;

// Puts the folder Dir in the place of From in the text of a file. Kind is 'cmd', 'env', 'yml', or '' for a plain value. Returns False when From is still
// at a place where Dir cannot be written.
function CorrectFolder(var Text: AnsiString; const Kind, From, Dir: String): Boolean;
var
  Old, Instead, Before: AnsiString;
  Letters, Part, Same: String;
  CodePage: DWORD;
  Way, Turn, P: Integer;
begin
  Result := True;
  if (Length(From) < 4) or (CompareText(From, Dir) = 0) then Exit;
  Letters := LettersOf(Text);
  for Way := 1 to 4 do
  begin
    Before := '';
    for Turn := 1 to 3 do
    begin
      if Turn = 1 then CodePage := AsConsole else if Turn = 2 then CodePage := AsUtf8 else CodePage := AsWindows;
      if (Kind <> 'cmd') and (CodePage <> AsUtf8) then Continue;
      Old := BytesOf(PathAs(From, Kind, Way), CodePage);
      if (Old = '') or (Old = Before) then Continue;       // (With English letters only, they are the same bytes in every code page.)
      Before := Old;
      Part := LettersOf(Old);
      Same := LettersOf(BytesOf(PathAs(Dir, Kind, Way), CodePage));
      P := NextPlace(Part, Letters, 1);
      while P > 0 do
      begin
        if IsFolderAt(Part, Same, Letters, P) and not StayedBehind(From, Dir, RestOfPath(Text, Letters, P + Length(Old), CodePage)) then
        begin
          Instead := WrittenAt(Text, Letters, P, Dir, Kind, Way, CodePage);
          if Instead = '' then
            Result := False
          else
          begin
            Delete(Text, P, Length(Old));
            Insert(Instead, Text, P);
            Delete(Letters, P, Length(Old));
            Insert(LettersOf(Instead), Letters, P);
            P := P + Length(Instead) - 1;
          end;
        end;
        P := NextPlace(Part, Letters, P + 1);
      end;
    end;
  end;
end;

// The same with all of these folders. Returns the one that is still there, or ''.
function CorrectFolders(var Text: AnsiString; const Kind: String; const Folders: TArrayOfString; const Dir: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Folders) - 1 do
    if not CorrectFolder(Text, Kind, Folders[I], Dir) then Result := Folders[I];
end;

// A value that was already read out of a file, for example with n8n's settings.
function CorrectValue(const Value: String; const Folders: TArrayOfString; const Dir: String): String;
var
  Text: AnsiString;
begin
  Text := Utf8Encode(Value);
  CorrectFolders(Text, '', Folders, Dir);
  Result := Utf8Decode(Text);
end;

function KindOfFile(const Name: String): String;
begin
  Result := Copy(Lowercase(ExtractFileExt(Name)), 2, 3);
  if Result = 'yam' then Result := 'yml';
end;

procedure SayFolderStays(const Path, Folder: String);
begin
  if Folder <> '' then
    SayAtTheEnd('The file ' + Path + ' still contains the previous folder: ' + Folder + '. Correct the path in the file, then restart n8n.');
end;

// The text of a settings file that was just read from the folder From, which can be the one of a backup.
procedure CorrectText(var Text: AnsiString; const Name, From: String);
var
  Left: String;
begin
  Left := CorrectFolders(Text, KindOfFile(Name), FoldersSince(AppDir, From), AppDir);
  if From <> AppDir then SayFolderStays(AppDir + '\' + Name, Left);        // (CorrectPaths has said it for the one of today.)
end;

// The beginning of a run: the settings files in the installation folder. They stay corrected when the installation does not work out, because the
// n8n from before needs these paths too.
procedure CorrectPaths;
var
  Folders, Names: TArrayOfString;
  Path, Left: String;
  Old, Text: AnsiString;
  I: Integer;
begin
  Folders := FoldersSince(AppDir, AppDir);
  if GetArrayLength(Folders) = 0 then Exit;
  Names := OverrideNames;
  AddTo(Names, 'compose.yml');
  AddTo(Names, '.env');
  AddTo(Names, 'n8n-env.cmd');
  for I := 0 to GetArrayLength(Names) - 1 do
  begin
    Path := AppDir + '\' + Names[I];
    if not FileExists(Path) then Continue;
    if not LoadStringFromFile(Path, Old) then RaiseException('Could not read ' + Path + '.');
    Text := Old;
    Left := CorrectFolders(Text, KindOfFile(Names[I]), Folders, AppDir);
    if Text <> Old then
    begin
      ShowFileInLog(Names[I], Text);
      SaveAsciiFile(Path, Text);
      LogLine('Paths corrected: ' + Path);
    end;
    SayFolderStays(Path, Left);
  end;
end;

// ---------------------------------------------------------------------------
// The end of a run
// ---------------------------------------------------------------------------

var
  GForget: TInstalls;                  // the entries in Windows Settings that have this n8n in a previous folder

procedure DeleteEmptyFolder(const Dir: String);
begin
  if GDryRun then LogLine('(dry run) would delete ' + Dir)
  else if not RemoveDir(Dir) then LogLine('Warning: Could not be deleted: ' + Dir);
end;

// What is left at the place that the folder was moved from. Docker makes the folder for files there again when it starts the old container.
procedure RemovePreviousFolder(const Dir: String);
var
  Names: TArrayOfString;
  Files: String;
begin
  if not DirExists(Dir) or (PathInside(Dir, AppDir) <> '') then Exit;
  Files := Dir + '\local-files';
  Names := NamesIn(Dir);
  if DirExists(Files) and (GetArrayLength(NamesIn(Files)) = 0) then
  begin
    DeleteEmptyFolder(Files);
    if GetArrayLength(Names) = 1 then SetArrayLength(Names, 0);
  end;
  if GetArrayLength(Names) = 0 then
    DeleteEmptyFolder(Dir)
  else if (GetArrayLength(Names) = 1) and DirExists(Files) then
    SayAtTheEnd('The previous folder still contains files: ' + Files)
  else
    SayAtTheEnd('The previous folder still contains files: ' + Dir);
end;

// The uninstallers that came with the folder. They would remove another n8n, or the entry of a folder that is gone. The .dat file says which entry
// that is, so it goes last. Setup writes its own when the installation is done.
procedure DeleteOtherUninstallers;
var
  Uninstallers, Paths: TArrayOfString;
  All: TInstalls;
  Name, AppId, Own: String;
  I, J: Integer;
begin
  Own := AppIdStart + InstanceIdForDir(AppDir);
  Uninstallers := UninstallersIn(AppDir);
  All := InstallEntries;
  for I := 0 to GetArrayLength(Uninstallers) - 1 do
  begin
    SplitOnce(Uninstallers[I], '|', Name, AppId);
    if CompareText(AppId, Own) = 0 then Continue;
    for J := 0 to GetArrayLength(All) - 1 do
    begin
      if CompareText(All[J].Key, AppId + '_is1') <> 0 then Continue;
      if IsSameFolder(All[J].Dir, AppDir) then
        Name := ''                                         // the same folder, written in another way
      else if not DriveIsThere(All[J].Dir) and (ChosenFolder(All[J].Key) = '') then
      begin
        LogLine('Drive ' + ExtractFileDrive(All[J].Dir) + ' is not available. The entry of ' + All[J].Dir + ' in Windows Settings was not changed.');
        Name := '';
      end;
    end;
    if Name = '' then Continue;
    Paths := [AppDir + '\' + Name + '.exe'];
    if FileExists(AppDir + '\' + Name + '.msg') then AddTo(Paths, AppDir + '\' + Name + '.msg');
    if DeletePaths(Paths) = '' then DeletePaths([AppDir + '\' + Name + '.dat']);
  end;
end;

// After the change: the new n8n works.
procedure ForgetPreviousFolders;
var
  Earlier: TArrayOfString;
  Folders: String;
  I: Integer;
begin
  GForget := MovedHere(AppDir);
  if GetArrayLength(GForget) > 0 then
  begin
    Earlier := EarlierFolders(AppDir);
    Folders := '';
    for I := 0 to GetArrayLength(Earlier) - 1 do
    begin
      if Folders <> '' then Folders := Folders + '|';
      Folders := Folders + Earlier[I];
    end;
    SaveMark('earlier_folders', PathForRecord(Folders));
  end;
  DeleteOtherUninstallers;
  for I := 0 to GetArrayLength(GForget) - 1 do RemovePreviousFolder(GForget[I].Dir);
end;

function GroupNameOf(const Dir: String): String;
begin
  Result := ExtractFileName(CutBackslash(Dir));
  if Result = '' then Result := 'n8n';
end;

// Does this shortcut start the n8n in the folder? Another n8n can have one with the same name.
function ShortcutIsFor(const Path, Dir: String): Boolean;
begin
  Result := False;
  if not FileExists(Path) then Exit;
  try
    Result := IsSameFolder(ShortcutFolder(Path), Dir);
  except
    FileLog('Warning: Could not read ' + Path + '. The shortcut is not changed. ' + GetExceptionMessage);
  end;
end;

// The shortcuts of an n8n in the Start menu. The last two names are from version 0.3.1 and before.
procedure DeleteGroup(const Dir: String);
var
  Names, Paths: TArrayOfString;
  Group: String;
  I: Integer;
begin
  Group := ExpandConstant('{autoprograms}') + '\' + GroupNameOf(Dir);
  if not ShortcutIsFor(Group + '\Start n8n.lnk', Dir) then Exit;
  Names := ['Open n8n.url', 'Stop n8n.lnk', 'n8n settings.lnk', 'n8n files.lnk', 'Update n8n.url', 'Update n8n.lnk', 'Installation folder.lnk', 'Read me.lnk',
    'Uninstall n8n.lnk', 'Open n8n in my web browser.url', 'The n8n folder.lnk', 'Start n8n.lnk'];
  SetArrayLength(Paths, 0);
  for I := 0 to GetArrayLength(Names) - 1 do
    if FileExists(Group + '\' + Names[I]) then AddTo(Paths, Group + '\' + Names[I]);
  if DeletePaths(Paths) <> '' then Exit;
  I := GetArrayLength(NamesIn(Group));
  if GDryRun then I := I - GetArrayLength(Paths);
  if I = 0 then DeleteEmptyFolder(Group);
end;

// Takes an n8n that is not in its folder any more out of Windows: its shortcuts, its folder on the PATH, and at last its entry in Windows Settings.
procedure ForgetInstall(const Install: TInstall);
var
  Bin, Added, Desktop, Key: String;
begin
  Key := UninstallKey + '\' + Install.Key;
  Bin := Install.Dir + '\bin';
  // (The record of a folder that was moved is in its new place.)
  Added := InstallRecord(Install.Dir, 'path_added');
  if not FileExists(Install.Dir + '\n8n-installer.ini') then Added := LoadState('path_added', '0');
  Desktop := ExpandConstant('{autodesktop}\Start n8n.lnk');
  try
    DeleteGroup(Install.Dir);
    if ShortcutIsFor(Desktop, Install.Dir) then DeletePaths([Desktop]);
    if (Pos(';' + Lowercase(Bin) + ';', ';' + Lowercase(UserPathValue) + ';') > 0) or (GDryRun and S2B(Added)) then RemoveFromUserPath(Bin);
    if Install.Key = '' then Exit;                       // somebody has removed its entry already
    if GDryRun then
      LogLine('(dry run) would delete HKCU\' + Key)
    else if RegDeleteKeyIncludingSubkeys(HKCU, Key) then
      FileLog('Removed from Windows Settings: ' + Install.Title + ', ' + Install.Dir)
    else
      FileLog('Warning: Could not be removed from Windows Settings: ' + Install.Title + ', ' + Install.Dir);
  except
    FileLog('Warning: ' + Install.Dir + ' could not be removed from Windows Settings. ' + GetExceptionMessage);
  end;
end;

// When Setup is through with its own part, and this n8n has its new entry.
procedure ForgetMovedInstalls;
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(GForget) - 1 do ForgetInstall(GForget[I]);
end;
