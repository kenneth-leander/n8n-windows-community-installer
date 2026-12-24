// ---------------------------------------------------------------------------
// backup.iss - a backup before every change of an n8n that is there
//
//   {app}\backups\n8n-2.46.6-2026-12-22_06-40\
//       data.tar      the whole .n8n folder: workflows, saved passwords, the key that opens them, run history
//       settings\     the settings files of that n8n, and the record of its install
//       backup.ini    is written last. A backup without it is not complete, and Setup does not offer it
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// What is in a data.tar?
//
// Windows' tar, the one of a Linux distribution and Docker each write it in their own way. To be sure that everything is in it,
// Setup reads the file itself. It has a header of 512 bytes for every file, then the file, filled up to a multiple of 512, and
// zeros at the end.
// ---------------------------------------------------------------------------

type
  TTarEntry = record
    Kind: AnsiChar;               // '0' a file, '1' another name of a file before it, '2' a link, '5' a folder
    Name, Target: String;         // Target is what a link points to
    Size: Int64;                  // of the file. In data.tar it can take less room than that
    Next: Int64;                  // where the next header begins
  end;

// The text at a place of a header. It ends at the first zero byte, or with the room that it has. (Names are in UTF-8 there.)
function TarText(const Block: AnsiString; const From, Count: Integer): String;
var
  I: Integer;
begin
  I := From;
  while (I < From + Count) and (Block[I] <> #0) do
    I := I + 1;
  Result := Utf8Decode(Copy(Block, From, I - From));
end;

// A number is written with the digits 0 to 7. When it is too big for its room, it is there as plain bytes after a first one
// above 127.
function TarNumber(const Block: AnsiString; const From, Count: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  if Ord(Block[From]) > 127 then
  begin
    for I := From + 1 to From + Count - 1 do
      Result := Result * 256 + Ord(Block[I]);
  end
  else
    for I := From to From + Count - 1 do
      if (Block[I] >= '0') and (Block[I] <= '7') then
        Result := Result * 8 + Ord(Block[I]) - 48;
end;

// What did not fit into a header stands in front of it, in lines like "25 path=a/long/name.txt". The number is the length of
// the whole line. Without such a line Value stays as it is.
procedure ReadPaxLine(const Lines: AnsiString; const Name: String; var Value: String);
var
  P, Start, Count: Integer;
begin
  P := 1;
  while P <= Length(Lines) do
  begin
    Start := P;
    Count := 0;
    while (P <= Length(Lines)) and (Lines[P] >= '0') and (Lines[P] <= '9') do
    begin
      Count := Count * 10 + Ord(Lines[P]) - 48;
      P := P + 1;
    end;
    if Count = 0 then Exit;
    if Copy(Lines, P, Length(Name) + 2) = ' ' + Name + '=' then
      Value := Utf8Decode(Copy(Lines, P + Length(Name) + 2, Start + Count - 1 - (P + Length(Name) + 2)));
    P := Start + Count;
  end;
end;

// Reads the entry whose header begins at At. Total is the size of data.tar. Kind is #0 at the end of data.tar.
// Returns '' or what is wrong with the file.
function ReadTarEntry(const F: TFileStream; At: Int64; const Total: Int64; var E: TTarEntry): String;
var
  Block, Lines: AnsiString;
  Name, Target, Size, RealSize: String;
  Room: Int64;
  More: Boolean;
begin
  Result := 'data.tar is incomplete.';
  Name := '';
  Target := '';
  Size := '';
  RealSize := '';
  while At + 512 <= Total do
  begin
    F.Seek(At, soFromBeginning);
    SetLength(Block, 512);
    F.ReadBuffer(Block, 512);
    At := At + 512;
    if (Block[1] = #0) and (TarText(Block, 258, 5) = '') then
    begin
      E.Kind := #0;
      Result := '';
      Exit;
    end;
    if TarText(Block, 258, 5) <> 'ustar' then
    begin
      Result := 'data.tar is not a valid tar archive.';
      Exit;
    end;
    E.Kind := Block[157];
    Room := StrToInt64Def(Size, TarNumber(Block, 125, 12));
    E.Next := At + (Room + 511) div 512 * 512;
    if E.Next > Total then Exit;

    if (E.Kind = 'x') or (E.Kind = 'L') or (E.Kind = 'K') then
    begin
      if Room > 1048576 then
      begin
        Result := 'data.tar is corrupted.';
        Exit;
      end;
      SetLength(Lines, Room);
      F.ReadBuffer(Lines, Room);
      if E.Kind = 'L' then Name := TarText(Lines, 1, Room)
      else if E.Kind = 'K' then Target := TarText(Lines, 1, Room)
      else
      begin
        ReadPaxLine(Lines, 'path', Name);
        ReadPaxLine(Lines, 'linkpath', Target);
        ReadPaxLine(Lines, 'size', Size);
        ReadPaxLine(Lines, 'GNU.sparse.name', Name);
        ReadPaxLine(Lines, 'GNU.sparse.size', RealSize);
        ReadPaxLine(Lines, 'GNU.sparse.realsize', RealSize);
      end;
    end
    else if E.Kind <> 'g' then
    begin
      // A file with big empty parts can be there without them.
      E.Size := StrToInt64Def(RealSize, Room);
      if E.Kind = 'S' then
      begin
        // Its header goes on in the next 512 bytes when the list of its parts is long.
        E.Size := TarNumber(Block, 484, 12);
        E.Kind := '0';
        More := Block[483] <> #0;
        SetLength(Lines, 512);
        while More do
        begin
          E.Next := E.Next + 512;
          if E.Next > Total then Exit;
          F.Seek(At, soFromBeginning);
          F.ReadBuffer(Lines, 512);
          At := At + 512;
          More := Lines[505] <> #0;
        end;
      end;
      if Name = '' then
      begin
        Name := TarText(Block, 1, 100);
        if (Copy(Block, 263, 1) = #0) and (TarText(Block, 346, 155) <> '') then
          Name := TarText(Block, 346, 155) + '/' + Name;
      end;
      if Target = '' then Target := TarText(Block, 158, 100);
      if (E.Kind = #0) or (E.Kind = '7') then E.Kind := '0';
      E.Name := Name;
      E.Target := Target;
      Result := '';
      Exit;
    end;
    At := E.Next;
  end;
end;

function CountText(const Files: Integer): String;
begin
  if Files = 1 then Result := '1 file' else Result := Format('%.0n', [1.0 * Files]) + ' files';
end;

// Counts what is in a data.tar, as CountData does it for the folder of n8n: everything that is not a folder. Database is the
// name that the file of the database has in there. Returns '' or what is wrong with the file.
function ReadTar(const Path, Database: String; var Files: Integer; var Bytes: Int64; var HasDatabase: Boolean): String;
var
  F: TFileStream;
  E: TTarEntry;
  Linked: TStringList;            // the files that have more than one name
  At, Total: Int64;
  I: Integer;
  Shown: DWORD;
begin
  Files := 0;
  Bytes := 0;
  HasDatabase := False;
  Shown := 0;
  Linked := TStringList.Create;
  F := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    Total := F.Seek(0, soFromEnd);
    if Total = 0 then Result := 'data.tar is empty.' else Result := '';
    At := 0;
    while Result = '' do
    begin
      Result := ReadTarEntry(F, At, Total, E);
      if (Result <> '') or (E.Kind = #0) then Break;
      At := E.Next;
      if (E.Kind = '5') or (Copy(E.Name, Length(E.Name), 1) = '/') then Continue;
      Files := Files + 1;
      if E.Kind = '0' then Bytes := Bytes + E.Size;
      if E.Kind = '1' then Linked.Add(E.Target);
      if CompareText(E.Name, Database) = 0 then HasDatabase := True;
      if GetTickCount - Shown >= 100 then
      begin
        Shown := GetTickCount;
        ShowShare(1.0 * At / Total, CountText(Files), '');
        ReadMessages;
      end;
    end;

    // A file with two names is there once. The folder of n8n has it twice, and there it counts for both.
    Linked.Sort;
    At := 0;
    while (Result = '') and (Linked.Count > 0) do
    begin
      Result := ReadTarEntry(F, At, Total, E);
      if (Result <> '') or (E.Kind = #0) then Break;
      At := E.Next;
      if E.Kind <> '0' then Continue;
      if Linked.Find(E.Name, I) then
        while I < Linked.Count do
        begin
          if Linked[I] <> E.Name then Break;
          Bytes := Bytes + E.Size;
          I := I + 1;
        end;
    end;
  finally
    F.Free;
    Linked.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Where does n8n keep its data?
//
// Its own settings say it, and Setup reads them the way that n8n does. What Start n8n sets comes first, then what Windows or
// Linux has, then the file .env in the folder that n8n starts in.
// ---------------------------------------------------------------------------

type
  TData = record
    Method: String;               // the install option
    Folder: String;               // the .n8n folder. For Linux and Docker as it is called in there
    FileName: String;             // the database of n8n in that folder
    Database: String;             // 'PostgreSQL' or another one that n8n uses in its place, otherwise ''
    UnknownDatabase: Boolean;     // which database n8n uses is in another file, that Setup does not read
    DatabaseFile: String;         // the whole path of n8n's database when it is not in that folder, otherwise ''
    Outside: String;              // folders in other places that n8n uses too, one on a line
    KeyInFolder: Boolean;         // the key that opens the saved passwords is in that folder, and not in a setting
    Problem: String;              // why Setup could not find it out
    Distro: String;               // WSL2: the Linux distribution
    NoTar: Boolean;               // WSL2: this Linux has no tar, which the backup needs. See WslAddTar
    Mount, Source, Target: String;  // Docker: 'volume' or 'bind', which volume or folder of this computer it is, and what that
                                  // is called in the container. Mount is '' when n8n keeps its data inside the container
    Mounts: String;               // Docker: the same as 'source:target', and one more line for each that is inside that folder
    Fixed: String;                // Docker: those of them that lie inside that folder and that Docker cannot put files into. One on a line,
                                  // as 'readonly|target|source' or, for a single file that n8n can change, 'file|target|source'
    AllMounts: String;            // Docker: every volume and folder that this n8n has, as 'volume|source|target', one on a line
    Container: String;            // Docker: the container that has this data, or '' when there is none yet
    Image: String;                // Docker: the image of that container, or '' when Docker does not have it here
    IsThere: Boolean;             // Docker: False when this volume or folder does not exist yet
    Estimate: Boolean;            // Docker: it is only inside the container, where Setup cannot count. Then it is at most this much
    Files: Integer;               // how many files it has, as CountData found them. Links count too
    NoDatabase: Boolean;          // there are files, but the database of n8n is not one of them
    Links: Integer;               // how many of them are links to another folder
    Bytes: Int64;                 // how much is in them
  end;

var
  GVolumeBytes: Int64;            // what Docker says about the size of the volume, when no container uses it. -1: it does not say
  GSettings: String;              // an .ini file with every variable that n8n starts with, in its part [env]
  GDotEnv: AnsiString;            // the file .env in the folder that n8n starts in

// A setting as n8n gets it, or '' when it has none.
function SettingOfN8n(const Name: String): String;
begin
  if GSettings = '' then
    Result := GetEnv(Name)
  else
    Result := GetIniString('env', Name, '', GSettings);
  if Result = '' then EnvValue(GDotEnv, Name, Result);
end;

// The same without blanks and quotes around it. n8n takes those away from most of its settings.
function PlainSetting(const Name: String): String;
var
  N: Integer;
begin
  Result := Trim(SettingOfN8n(Name));
  N := Length(Result);
  if (N > 1) and (Result[1] = Result[N]) and ((Result[1] = '"') or (Result[1] = #39)) then
    Result := Copy(Result, 2, N - 2);
end;

// The whole path of a folder or a file in a setting. One that is only a part of a path counts from the folder From.
function WholePath(const Path, From: String): String;
var
  Rest, Part: String;
begin
  if Copy(From, 1, 1) = '/' then
  begin
    Rest := Path;
    if Copy(Path, 1, 1) <> '/' then Rest := From + '/' + Path;
    Result := '';
    while Rest <> '' do
    begin
      SplitOnce(Rest, '/', Part, Rest);
      if Part = '..' then
      begin
        while (Result <> '') and (Result[Length(Result)] <> '/') do
          SetLength(Result, Length(Result) - 1);
        if Result <> '' then SetLength(Result, Length(Result) - 1);
      end
      else if (Part <> '') and (Part <> '.') then
        Result := Result + '/' + Part;
    end;
    if Result = '' then Result := '/';
  end
  else
  begin
    Result := ReplaceAll(Path, '/', '\');
    if (Copy(Result, 2, 1) <> ':') and (Copy(Result, 1, 2) <> '\\') then
      Result := From + '\' + Result;
    Result := CutBackslash(ExpandFileName(Result));
  end;
end;

// What comes after the folder in this path: 'db/flows.db'. '' when the path is somewhere else. Windows takes large and small
// letters for the same, Linux does not.
function PathInside(const Folder, Path: String): String;
var
  Start: String;
begin
  Result := '';
  Start := Copy(Path, 1, Length(Folder) + 1);
  if (Start = Folder + '/') or ((Copy(Folder, 1, 1) <> '/') and (CompareText(Start, Folder + '\') = 0)) then
    Result := ReplaceAll(Copy(Path, Length(Folder) + 2, Length(Path)), '\', '/');
end;

// Fills in the rest of D when the settings are there. Home is the folder that has the .n8n in it, and Start the one that n8n
// starts in.
procedure ReadDataSettings(const Home, Start: String; var D: TData); forward;

// What people call the database that n8n has under this name. '' for the one that comes with n8n.
function DatabaseName(const Kind: String): String;
begin
  Result := '';
  if Kind = 'postgresdb' then Result := 'PostgreSQL'
  else if Kind = 'mysqldb' then Result := 'MySQL'
  else if Kind = 'mariadb' then Result := 'MariaDB';
end;

procedure ReadDataSettings(const Home, Start: String; var D: TData);
var
  Kind, Path: String;
  Names, Folders: TArrayOfString;
  I, J: Integer;
begin
  D.Folder := WholePath(Home + '/.n8n', Start);

  Kind := PlainSetting('DB_TYPE');
  D.Database := DatabaseName(Kind);
  D.UnknownDatabase := (Kind = '') and (SettingOfN8n('DB_TYPE_FILE') <> '');
  if D.UnknownDatabase then
    D.Problem := 'The database type is set in a separate file (DB_TYPE_FILE) and could not be determined.';

  D.FileName := 'database.sqlite';
  Path := PlainSetting('DB_SQLITE_DATABASE');
  if Path <> '' then
  begin
    Path := WholePath(Path, D.Folder);
    D.FileName := PathInside(D.Folder, Path);
    if (D.FileName = '') and (D.Database = '') then
    begin
      D.DatabaseFile := Path;
      D.Problem := 'The n8n database is not in the data folder ' + D.Folder + '. Location: ' + Path;
    end;
  end;

  D.KeyInFolder := (SettingOfN8n('N8N_ENCRYPTION_KEY') = '') and (SettingOfN8n('N8N_ENCRYPTION_KEY_FILE') = '');

  Names := ['N8N_CUSTOM_EXTENSIONS', 'N8N_STORAGE_PATH', 'N8N_BINARY_DATA_STORAGE_PATH'];
  for I := 0 to 2 do
  begin
    Folders := StringSplit(SettingOfN8n(Names[I]), [';'], stExcludeEmpty);
    for J := 0 to GetArrayLength(Folders) - 1 do
    begin
      Path := WholePath(Folders[J], Start);
      if PathInside(D.Folder, Path) = '' then D.Outside := Trim(D.Outside + #13#10 + Path);
    end;
  end;
end;

// Begins an .ini file for the settings. The mark in front says that every letter in it has two bytes, so none can get lost.
// (The two bytes of the mark are set one by one: in a text, a Windows with other letters turns them into something else.)
procedure NewSettings;
var
  Start: AnsiString;
begin
  GSettings := GenerateUniqueName(ExpandConstant('{tmp}'), '.ini');
  Start := '..['#0'e'#0'n'#0'v'#0']'#0#13#0#10#0;
  Start[1] := #$FF;
  Start[2] := #$FE;
  SaveStringToFile(GSettings, Start, False);
end;

// Test mode: /FAKESETTINGS="NAME=value|NAME=value" is what an n8n in Docker or in Linux says about its settings.
procedure TakeFakeSettings;
var
  Lines: TArrayOfString;
  Name, Value: String;
  I: Integer;
begin
  NewSettings;
  Lines := StringSplit(Switch('FAKESETTINGS', ''), ['|'], stExcludeEmpty);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Lines[I], '=', Name, Value);
    SetIniString('env', Name, Value, GSettings);
  end;
end;

// n8n inside Linux is asked by wsl.iss, and Docker by docker.iss.
procedure FindWslData(const Dir: String; var D: TData); forward;
procedure FindDockerData(const Dir: String; var D: TData); forward;

// n8n on Windows: runs the settings file in this folder as Start n8n does, and keeps the variables that there are after it.
procedure FindWindowsData(const Dir: String; var D: TData);
var
  Moved, Names: TArrayOfString;
  Home, Value: String;
  I: Integer;
begin
  // (Before the installation begins, these files can still have the folder that this one was moved from.)
  Moved := FoldersSince(Dir, Dir);
  LoadStringFromFile(Dir + '\.env', GDotEnv);
  CorrectFolders(GDotEnv, 'env', Moved, Dir);
  // (In the uninstaller nobody chooses an install option. The settings file next to it is the one of its n8n.)
  if not FileExists(SettingsFile(Dir)) or
     not (IsUninstaller or (InstallRecord(Dir, 'method') = D.Method) or HasKeptSettings(Dir)) then
  begin
    // The settings file of a new install says the same.
    if D.Method = MethodFolder then Home := Dir else Home := ExtractFileDir(GlobalDataDir);
    ReadDataSettings(Home, Dir, D);
    Exit;
  end;
  NewSettings;
  // (cmd /U writes two bytes for every letter too.)
  RunHidden(ExpandConstant('{cmd}'), '/D /U /S /C "call .\n8n-env.cmd <nul >nul 2>&1 & set >>' + Q(GSettings) + '"', Dir);
  if GetArrayLength(Moved) > 0 then
  begin
    Names := ['N8N_HOME', 'N8N_USER_FOLDER', 'DB_SQLITE_DATABASE', 'N8N_CUSTOM_EXTENSIONS', 'N8N_STORAGE_PATH', 'N8N_BINARY_DATA_STORAGE_PATH'];
    for I := 0 to GetArrayLength(Names) - 1 do
    begin
      Value := GetIniString('env', Names[I], '', GSettings);
      if Value <> '' then SetIniString('env', Names[I], CorrectValue(Value, Moved, Dir), GSettings);
    end;
  end;
  if SettingOfN8n('USERPROFILE') = '' then
  begin
    D.Problem := 'The settings file could not be read: ' + SettingsFile(Dir);
    Exit;
  end;
  Home := SettingOfN8n('N8N_USER_FOLDER');
  if Home = '' then Home := SettingOfN8n('USERPROFILE');
  ReadDataSettings(Home, SettingOfN8n('N8N_HOME'), D);
end;

// Nothing is known yet.
function NoData: TData;
begin
  Result.Method := '';
  Result.Folder := '';
  Result.FileName := '';
  Result.Database := '';
  Result.UnknownDatabase := False;
  Result.DatabaseFile := '';
  Result.Outside := '';
  Result.KeyInFolder := True;
  Result.Problem := '';
  Result.Distro := '';
  Result.Mount := '';
  Result.Source := '';
  Result.Target := '';
  Result.Mounts := '';
  Result.Fixed := '';
  Result.AllMounts := '';
  Result.Container := '';
  Result.Image := '';
  Result.IsThere := True;
  Result.Estimate := False;
  Result.Files := 0;
  Result.Links := 0;
  Result.Bytes := 0;
end;

// The data that the n8n in this folder uses, or that a new one there is going to use.
function DataOf(const Dir, Method: String): TData;
begin
  Result := NoData;
  Result.Method := Method;
  GSettings := '';
  GDotEnv := '';
  if Method = MethodWsl then
    FindWslData(Dir, Result)
  else if Method = MethodDocker then
    FindDockerData(Dir, Result)
  else
    FindWindowsData(Dir, Result);
  if GSettings <> '' then DeleteFile(GSettings);          // there can be passwords in it
  // Test hook: with /DRYRUN, /FAKEPROBLEM="..." is why Setup could not find out where it is.
  if GDryRun and SwitchGiven('FAKEPROBLEM') then
  begin
    Result.Folder := '';
    Result.Problem := Switch('FAKEPROBLEM', '');
  end;
end;

// The data of an n8n that moves to Docker is where its own install option keeps it.
function DataToMove(const Dir: String): TData;
var
  Distro: String;
begin
  Distro := Cfg.WslDistro;
  Cfg.WslDistro := InstallRecord(Dir, 'wsl_distro');
  Result := DataOf(Dir, InstallRecord(Dir, 'method'));
  Cfg.WslDistro := Distro;
end;

// ---------------------------------------------------------------------------
// The same in words, for the person
// ---------------------------------------------------------------------------

// Which volume (Kind 'volume') or folder of this computer ('bind') a file or folder of a container is in, and what that is called in the
// container. False when it is only inside the container.
function MountAround(const D: TData; const Path: String; var Kind, Source, Target: String): Boolean;
var
  Mounts, Mount, ItsKind, ItsSource, ItsTarget, Rest: String;
begin
  Kind := '';
  Source := '';
  Target := '';
  Mounts := D.AllMounts;
  while Mounts <> '' do
  begin
    SplitOnce(Mounts, #13#10, Mount, Mounts);
    SplitOnce(Mount, '|', ItsKind, Rest);
    SplitOnce(Rest, '|', ItsSource, ItsTarget);
    // A volume or folder can also lie inside another one. The innermost one around the path has it.
    if ((Path = ItsTarget) or (PathInside(ItsTarget, Path) <> '')) and (Length(ItsTarget) > Length(Target)) then
    begin
      Kind := ItsKind;
      Source := ItsSource;
      Target := ItsTarget;
    end;
  end;
  Result := Target <> '';
end;

// Where a file or folder of a container really is. 'volume': in the volume Source. 'bind': on this computer, and Source is what it
// is called there. '': only inside the container.
function WhereInDocker(const D: TData; const Path: String; var Source: String): String;
var
  Target: String;
begin
  if MountAround(D, Path, Result, Source, Target) and (Result = 'bind') and (Path <> Target) then
    Source := WholePath(PathInside(Target, Path), Source);
end;

// Where a file or folder of this n8n is. (WslPathText and WslDataDisplay are in wsl.iss.)
function WslPathText(const Distro, Path: String): String; forward;
function WslDataDisplay: String; forward;
function PathInWords(const D: TData; const Path: String): String;
var
  Kind, Source: String;
begin
  Result := Path;
  if D.Method = MethodWsl then
    Result := WslPathText(D.Distro, Path)
  else if D.Method = MethodDocker then
  begin
    Kind := WhereInDocker(D, Path, Source);
    if Kind = 'volume' then
      Result := 'Docker volume "' + Source + '"'
    else if Kind = 'bind' then
      Result := Source
    else
      Result := 'Docker container "' + Cfg.DockerName + '"';
  end;
end;

function DataInWords(const D: TData): String;
begin
  Result := PathInWords(D, D.Folder);
end;

// Where this data is, as a part of a sentence.
function DataPlace(const D: TData): String;
begin
  if D.Method <> MethodDocker then Result := 'in the folder ' + D.Folder
  else if D.Mount = 'volume' then Result := 'in the Docker volume ' + D.Source
  else if D.Mount = 'bind' then Result := 'in the folder ' + D.Source
  else Result := 'in the Docker container ' + Cfg.DockerName;
  if D.Method = MethodWsl then Result := Result + ' in ' + D.Distro;
  if D.Database <> '' then Result := Result + ' and in the ' + D.Database + ' database';
end;

// The same as a name that stands alone.
function DataName(const D: TData): String;
begin
  if D.Method <> MethodDocker then Result := DataInWords(D)
  else if D.Mount = 'volume' then Result := 'Docker volume "' + D.Source + '"'
  else if D.Mount = 'bind' then Result := D.Source
  else Result := 'Docker container "' + Cfg.DockerName + '"';
  if D.Database <> '' then Result := Result + ', ' + D.Database + ' database';
end;

// What n8n has outside that folder: files and folders, one on a line, and another database.
function OtherPaths(const D: TData): String;
begin
  Result := Trim(D.DatabaseFile + #13#10 + D.Outside);
end;

function DatabaseInWords(const D: TData): String;
begin
  Result := '';
  if D.Database <> '' then
    Result := D.Database + ' database'
  else if D.UnknownDatabase then
    Result := 'Database configured in DB_TYPE_FILE';
end;

// ---------------------------------------------------------------------------
// How much is it?
// ---------------------------------------------------------------------------

// Counts the files in a folder of Windows. A folder that is only a link to another one counts as one file, and what is behind
// it does not count.
procedure CountWindowsFolder(const Dir: String; var D: TData);
var
  Found: TFindRec;
  Folders: TStringList;
  Size: Int64;
  I: Integer;
begin
  Folders := TStringList.Create;
  try
    if FindFirst(Dir + '\*', Found) then
      try
        repeat
          if (Found.Name = '.') or (Found.Name = '..') then
            Continue
          else if Found.Attributes and FolderOrLink = FILE_ATTRIBUTE_DIRECTORY then
            Folders.Add(Dir + '\' + Found.Name)
          else
          begin
            D.Files := D.Files + 1;
            if Found.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
              D.Links := D.Links + 1
            else
            begin
              Size := Found.SizeHigh;
              Size := Size * 65536 * 65536 + Found.SizeLow;
              D.Bytes := D.Bytes + Size;
            end;
          end;
        until not FindNext(Found);
      finally
        FindClose(Found);
      end;
    for I := 0 to Folders.Count - 1 do
      CountWindowsFolder(Folders[I], D);
  finally
    Folders.Free;
  end;
  ReadMessages;
end;

// The folder that .n8n is in.
function AboveData(const D: TData): String;
begin
  Result := Copy(D.Folder, 1, Length(D.Folder) - Length('/.n8n'));
end;

// The volumes and folders with this data, as docker run and docker create want them. Access is ':ro' or ''.
function MountsOf(const D: TData; const Access: String): String;
var
  Mounts, Mount: String;
begin
  Result := '';
  Mounts := D.Mounts;
  while Mounts <> '' do
  begin
    SplitOnce(Mounts, #13#10, Mount, Mounts);
    Result := Result + '-v ' + Q(Mount + Access) + ' ';
  end;
end;

function ImageFor(const D: TData): String;
begin
  Result := D.Image;
  if Result = '' then Result := GDockerImage;
end;

// The rest of a docker command that runs a line of sh in a container which is only there for that and has this data in it. With
// ':ro' it cannot change the data.
function DockerRun(const D: TData; const Access, Script: String): String;
begin
  Result := 'run --rm --network none --user 0 ';
  if D.Container <> '' then
    Result := Result + '--volumes-from ' + D.Container + Access + ' '
  else
    Result := Result + MountsOf(D, Access);
  Result := Result + '--entrypoint sh ' + ImageFor(D) + ' -c "' + Script + '"';
end;

// Runs a line of sh where this data is, in Linux or in such a container. (WslCommand is in wsl.iss.)
function WslCommand(const Distro, Script: String): String; forward;
function RunWhereDataIs(const D: TData; const Script: String; var Lines: TArrayOfString): Integer;
begin
  if D.Method = MethodWsl then
    CaptureTool(ExpandConstant('{sys}\wsl.exe'), WslCommand(D.Distro, Script), Lines, Result)
  else
    CaptureTool('docker.exe', DockerRun(D, ':ro', Script), Lines, Result);
end;

// The rest of a sentence about something that a program could not do: its error message, or else its exit code. The line with the message is
// not always the first or the last one.
function ItSaid(const Lines: TArrayOfString; const Code: Integer): String;
var
  I: Integer;
  Line: String;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    Line := Trim(ReplaceAll(Lines[I], #0, ''));
    // WSL's own remarks, and what tar says at its end when there was something before.
    if (Line = '') or (Pos('wsl: ', Line) = 1) or (Pos('due to previous errors', Line) > 0) or (Pos('from previous errors', Line) > 0) then
      Continue;
    Result := ': ' + Unlabeled(EndOf(Line, 200));
    Exit;
  end;
  Result := ' (exit code ' + IntToStr(Code) + ').';
end;

// The last lines of the program that ran, for ItSaid.
function LastLines: TArrayOfString;
var
  I: Integer;
begin
  SetArrayLength(Result, 10);
  for I := 0 to 9 do
    Result[I] := GLastLines[I];
end;

// The same when that program was npm. The first line then says why a download failed, or else it is the one with npm's code.
function NpmLines: TArrayOfString;
begin
  Result := LastLines;
  if GNpmReason <> '' then
    Result[0] := GNpmReason
  else if GNpmLines > 0 then
    Result[0] := GNpmError[0];
end;

function DatabaseIsMissing(var D: TData): String;
begin
  D.NoDatabase := True;
  Result := 'The n8n database ' + D.FileName + ' was not found in ' + D.Folder + '.';
end;

// The same for data that is only inside the container of n8n, or its database. That one may have been stopped, and no other container can look
// into it. Docker says how much was written into it, which is at least as much.
function CountData(var D: TData): String; forward;
function CountInside(var D: TData): String;
var
  InVolume: TData;
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  // (Volumes and folders that lie inside the data folder are copied too.)
  if D.Mounts <> '' then
  begin
    InVolume := D;
    InVolume.Estimate := False;
    InVolume.UnknownDatabase := True;                      // its database is not there
    Result := CountData(InVolume);
    D.Files := InVolume.Files;
    D.Bytes := InVolume.Bytes;
  end;
  if Result <> '' then Exit;
  CaptureTool('docker.exe', 'inspect --type container --size --format {{.SizeRw}} ' + D.Container, Lines, Code);
  if Code <> 0 then
  begin
    Result := 'The contents of the data folder could not be read' + ItSaid(GCaptureErrors, Code);
    Exit;
  end;
  D.Files := D.Files + 1;
  D.Bytes := D.Bytes + StrToInt64Def(FirstNonEmpty(Lines), 0);
end;

// Has this data n8n's own database in its folder?
function HasOwnDatabase(const D: TData): Boolean;
begin
  Result := (D.Database = '') and not D.UnknownDatabase and (D.DatabaseFile = '');
end;

// Counts the files of the data and their bytes. Returns '' or why it could not. Without files there is no data. Files without n8n's
// database are not what n8n works with, so that is a reason too.
function CountData(var D: TData): String;
var
  Lines: TArrayOfString;
  Folder, Answer, Files, Bytes: String;
  HasDatabase: Boolean;
  I, Code: Integer;
begin
  Result := '';
  D.Files := 0;
  D.Links := 0;
  D.Bytes := 0;
  D.NoDatabase := False;
  D.NoTar := GDryRun and SwitchGiven('FAKEWSLNOTAR');
  if not D.IsThere then Exit;
  if GDryRun and (SwitchGiven('FAKEDATASIZE') or (Copy(D.Folder, 1, 1) = '/')) then
  begin
    // Test mode: /FAKEDATASIZE= is how many MB there are. Without it an n8n in Docker or in Linux has no data, except when Docker
    // says how much is in its volume. /FAKENODATABASE: the database of n8n is not in it.
    D.Bytes := StrToInt64Def(Switch('FAKEDATASIZE', ''), 0) * 1048576;
    if (D.Bytes = 0) and (D.Method = MethodDocker) and (GVolumeBytes > 0) then D.Bytes := GVolumeBytes;
    if D.Bytes > 0 then D.Files := 1;
    if (D.Files > 0) and SwitchGiven('FAKENODATABASE') then Result := DatabaseIsMissing(D);
    Exit;
  end;
  if D.Estimate then
  begin
    Result := CountInside(D);
    Exit;
  end;
  if Copy(D.Folder, 1, 2) = '\\' then
  begin
    Result := 'Backup of network folders is not supported: ' + D.Folder;
    Exit;
  end;
  if Copy(D.Folder, 1, 1) <> '/' then
  begin
    CountWindowsFolder(LongPathMark + D.Folder, D);
    if (D.Files > 0) and (D.Database = '') and not FileExists(D.Folder + '\' + ReplaceAll(D.FileName, '/', '\')) then Result := DatabaseIsMissing(D);
    Exit;
  end;

  Folder := LinuxQ(D.Folder);
  // The last answer is one line: how many files, their bytes, and 0 when every one of them could be looked at.
  // Not every Linux has find and awk, but all have ls. Its lines begin with - for a file, and with l, p, c or b for a link and for
  // other things that tar takes along too. The size of a file is the fifth word. (q: a file name stays on one line. BusyBox has no q.)
  Code := RunWhereDataIs(D, 'command -v tar >/dev/null 2>&1 || echo N8NNOTAR; ' +
    '[ -e ' + LinuxQ(D.Folder + '/' + D.FileName) + ' ] && echo N8NDATABASE; ' +
    'if [ -h ' + Folder + ' ]; then echo N8NDATA=link; elif [ -d ' + Folder + ' ]; then ' +
    'Q=; ls -dq / >/dev/null 2>&1 && Q=q; { ls -lAnR$Q ' + Folder + '; echo end $?; } | tr -s '' '' | cut -d'' '' -f1,2,5 | ' +
    '{ N=0; B=0; while read -r M X S; do case $M in end) E=$X;; -*) N=$((N+1)); case $S in *[!0-9]*) ;; *) B=$((B+S));; esac;; ' +
    '[lpcb]*) N=$((N+1));; esac; done; echo N8NDATA=$N $B $E; }; ' +
    'else echo N8NDATA=0 0 0; fi', Lines);
  Answer := '';
  HasDatabase := not HasOwnDatabase(D);
  for I := 0 to GetArrayLength(Lines) - 1 do
    if Pos('N8NNOTAR', Lines[I]) = 1 then
      D.NoTar := D.Method = MethodWsl
    else if Pos('N8NDATABASE', Lines[I]) = 1 then
      HasDatabase := True
    else if Pos('N8NDATA=', Lines[I]) = 1 then
      Answer := Copy(Lines[I], 9, Length(Lines[I]));
  if Answer = 'link' then
    Result := 'Backup of symbolic links is not supported: ' + D.Folder
  else
  begin
    SplitOnce(Answer, ' ', Files, Answer);
    SplitOnce(Answer, ' ', Bytes, Answer);
    D.Files := StrToIntDef(Files, 0);
    D.Bytes := StrToInt64Def(Bytes, 0);
    if Trim(Answer) = '0' then
    begin
      if (D.Files > 0) and not HasDatabase then Result := DatabaseIsMissing(D);
      Exit;
    end;
    if FirstNonEmpty(GCaptureErrors) <> '' then Lines := GCaptureErrors;
    Result := 'The contents of the data folder could not be read' + ItSaid(Lines, Code);
  end;
end;

// ---------------------------------------------------------------------------
// The copy
// ---------------------------------------------------------------------------

var
  GWatched: TFileStream;          // the file that is being written
  GWatchedPath: String;
  GWatchedTotal: Int64;           // how many bytes come into it, about
  GWatchTimer: Longword;

procedure WatchTick(Wnd, Msg, Id, Time: Longword);
var
  Done: Int64;
begin
  try
    if GWatched = nil then GWatched := TFileStream.Create(GWatchedPath, fmOpenRead or fmShareDenyNone);
    Done := GWatched.Seek(0, soFromEnd);
    if Done > GWatchedTotal then Done := GWatchedTotal;
    ShowAmount(Done, GWatchedTotal);
  except
    // The program that writes it has not begun yet.
  end;
end;

// While another program writes this file, the window shows how much of it is there.
procedure WatchFile(const Path: String; const Total: Int64);
begin
  GWatched := nil;
  GWatchedPath := Path;
  GWatchedTotal := Total;
  GWatchTimer := SetTimer(0, 0, 250, CreateCallback(@WatchTick));
end;

procedure EndWatch;
begin
  KillTimer(0, GWatchTimer);
  if GWatched <> nil then GWatched.Free;
  GWatched := nil;
end;

// '' or why this file cannot be copied now. A database that another program has open can change at any moment. State is the first line of the message about it.
function WhoUses(const Path, State: String): String;
var
  F: THandle;
  ToDo, Why: String;
begin
  ToDo := CloseFile;
  repeat
    Result := '';
    if not FileExists(Path) then Exit;
    Why := '';
    if HeldInTest(Path) <> '' then
      Why := SysErrorMessage(32)
    else
    begin
      F := CreateFile(Path, ReadIt, 0, 0, 3, 0, 0);                    // nobody else may have it open
      if F = NoHandle then Why := SysErrorMessage(DLLGetLastError) else CloseHandle(F);
    end;
    if Why = SysErrorMessage(32) then
      Result := 'The file is ' + ByAnother + ': ' + Path
    else if Why <> '' then
      Result := Path + #13#10 + Why;
    if Result <> '' then FileLog('Warning: Cannot access ' + Path + ': ' + Why);
  until (Result = '') or not InUseTryAgain(State, [Path], True, ToDo, Result);
end;

// A container that has this data in it, for docker cp: the one of n8n, or a new one with the same volumes, which is never started
// and has to be removed again. Problem is '' or why there is none.
function ContainerForData(const D: TData; var Problem: String): String;
var
  Lines: TArrayOfString;
  Params: String;
  Code: Integer;
begin
  Problem := '';
  Result := D.Container;
  if Result <> '' then Exit;
  Params := 'create --network none --label com.docker.compose.project=' + GProject + ' --label com.docker.compose.oneoff=True ' +
    MountsOf(D, '') + ImageFor(D);
  if GDryRun then
  begin
    FileLog('(dry run) would run: docker ' + Params);
    Result := 'the-new-container';
    Exit;
  end;
  CaptureTool('docker.exe', Params, Lines, Code);
  Result := FirstNonEmpty(Lines);
  if (Code <> 0) or (Result = '') then
    Problem := 'The data could not be copied' + ItSaid(GCaptureErrors, Code);
end;

const
  CopyNotFound = 'could not find the file';                // what docker cp says when a file or folder is not in the container

// Makes one file of the whole .n8n folder. Returns '' or why it could not. State is the first line of the message about that.
function CopyData(const D: TData; const Target, State: String): String;
var
  Lines: TArrayOfString;
  Command, WorkDir, Id: String;
  I, Code: Integer;
begin
  Result := '';
  WorkDir := '';
  Id := '';
  if D.Method = MethodDocker then
  begin
    Id := ContainerForData(D, Result);
    if Result <> '' then Exit;
    Command := 'docker cp ' + Q(Id + ':' + D.Folder) + ' -';
  end
  else if D.Method = MethodWsl then
    Command := '"%SystemRoot%\System32\wsl.exe" ' + WslCommand(D.Distro,
      'cd ' + LinuxQ(AboveData(D)) + ' && exec tar -cf - .n8n')
  else
  begin
    if D.Database = '' then Result := WhoUses(D.Folder + '\' + ReplaceAll(D.FileName, '/', '\'), State);
    if Result <> '' then Exit;
    // (H: when .n8n itself is a link, then the folder behind it.)
    Command := '"%SystemRoot%\System32\tar.exe" -cHf - .n8n';
    WorkDir := ExtractFileDir(D.Folder);
  end;

  if GDryRun then
  begin
    FileLog('(dry run) would run: ' + Command + ' >' + Q(Target));
    ShowAmount(D.Bytes, D.Bytes);
    Result := Switch('FAKEBACKUP', '');                  // test mode: why it could not
    Exit;
  end;

  // Only cmd hands on every byte as it is, PowerShell does not. The name of the file is in a variable, because cmd would change
  // a % in it.
  SetEnv('N8N_SETUP_TAR', Target);
  WatchFile(Target, D.Bytes);
  try
    Code := RunCmd(Command + ' >"%N8N_SETUP_TAR%"', WorkDir);
  finally
    EndWatch;
    RemoveEnvironmentVariable('N8N_SETUP_TAR', 0);
    if (Id <> '') and (Id <> D.Container) then CaptureTool('docker.exe', 'rm -f ' + Id, Lines, I);
  end;
  if Code = 0 then
  begin
    ShowAmount(D.Bytes, D.Bytes);
    Exit;
  end;
  // A container that has never run can be without that folder. CheckCopy finds an empty file then.
  if D.Estimate and (Pos(CopyNotFound, Lowercase(LastLinesText)) > 0) then Exit;
  Result := 'The data could not be copied' + ItSaid(LastLines, Code);
end;

// Looks whether everything is in the copy. Returns '' or what is missing. Data that nobody could count before is counted in the copy.
function CheckCopy(var D: TData; const Path: String): String;
var
  Files, Least: Integer;
  Bytes, Size: Int64;
  HasIt, WasEstimate: Boolean;
  Needed, AtLeast: String;
begin
  Result := '';
  WasEstimate := D.Estimate;
  if WasEstimate and FileSize64(Path, Size) and (Size = 0) then
  begin
    D.Estimate := False;
    D.Files := 0;
    D.Bytes := 0;
    Exit;
  end;
  Needed := D.FileName;
  if not HasOwnDatabase(D) then Needed := 'config';
  Result := ReadTar(Path, '.n8n/' + Needed, Files, Bytes, HasIt);
  if Result <> '' then Exit;
  if WasEstimate then
  begin
    D.Estimate := False;
    D.Files := Files;
    D.Bytes := Bytes;
    if Files = 0 then Exit;
  end;
  // Windows' tar takes a folder that is a link for a folder, or for a link. So then there can be more than Setup has counted.
  Least := D.Files - D.Links;
  AtLeast := '';
  if D.Links > 0 then AtLeast := 'at least ';
  if (Files < Least) or ((D.Links = 0) and (Files > Least)) then
    Result := 'The backup does not match the data folder: ' + CountText(Files) + ' instead of ' + AtLeast + Format('%.0n', [1.0 * Least]) + '.'
  else if (Bytes < D.Bytes) or ((D.Links = 0) and (Bytes > D.Bytes)) then
    Result := 'The backup does not match the data folder: ' + IntToStr(Bytes) + ' bytes instead of ' + AtLeast + IntToStr(D.Bytes) + '.'
  else if not HasIt and HasOwnDatabase(D) then
    Result := 'The n8n database ' + D.FileName + ' is not included in the backup.'
  else if not HasIt and WasEstimate and D.KeyInFolder then
    Result := 'The encryption key (config) is not included in the backup.';
end;

// ---------------------------------------------------------------------------
// The backup
// ---------------------------------------------------------------------------

// What this run does with the n8n that is there.
function KindOfChange: String;
begin
  Result := 'install';
  if IsUpdate then Result := 'update';
  if IsRepair then Result := 'repair';
  if IsUpgrade then Result := 'upgrade';
  if IsRestore then Result := 'restore';
  if MovesToDocker(CutBackslash(WizardDirValue)) then Result := 'move';
end;

const
  NotComplete = '\not complete.txt';   // a backup has this file until everything is in it

type
  TBackup = record
    Name: String;                 // its folder
    Made: String;                 // 2026-12-22 06:40:12
    Before: String;               // before what it was made: 'update', 'repair', 'upgrade', 'install', ...
    Version, ToVersion: String;   // the n8n that it is from, and the one that came after it. '' when that is not known
    Method: String;               // the install option
    Database: String;             // 'PostgreSQL' or another one that n8n had its data in. That is not in the backup. Otherwise ''
    Other: Boolean;               // it is from another n8n, which a restore into this folder has replaced (see replace.iss)
    Files: Integer;
    Bytes: Int64;
  end;
  TBackups = array of TBackup;

var
  GData: TData;                   // the data of the n8n that this run installs or changes. In a move, the one that moves
  GDataDotEnv: AnsiString;        // the file .env that this n8n reads in the folder that it starts in
  GLookedUp: String;              // for which choices of the person that is
  GBackupDir: String;             // the backup that this run has made, or ''
  GBackupBefore: String;          // before what: 'update', 'repair', 'upgrade', 'move', 'restore' or 'install'
  GNoBackup: Boolean;             // this run goes on without one
  GDataIsBack: Boolean;           // a first install has failed, and the data that it went on with is as it was
  GRestoreFrom: String;           // "Restore a backup": the folder of the one that is chosen in the list
  GRestored: TBackup;             // and what is known about it. Its Version is the n8n that is going to be installed

function BackupsDir(const Dir: String): String;
begin
  Result := Dir + '\backups';
end;

// When a backup was made: December 22, 2026, 06:40.
function MadeInWords(const Made: String): String;
var
  Months: TArrayOfString;
  Month: Integer;
begin
  Months := ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  Month := StrToIntDef(Copy(Made, 6, 2), 0);
  Result := Made;
  if (Month >= 1) and (Month <= 12) then
    Result := Months[Month - 1] + ' ' + IntToStr(StrToIntDef(Copy(Made, 9, 2), 0)) + ', ' + Copy(Made, 1, 4) + ', ' + Copy(Made, 12, 5);
end;

function MadeOn(const Backup: String): String;
begin
  Result := MadeInWords(GetIniString('backup', 'made', '', Backup + '\backup.ini'));
end;

// What a backup includes, as the beginning of a sentence.
function WhatIsIn(const B: TBackup): String;
begin
  Result := 'Workflows, credentials, executions and settings';
  if B.Database <> '' then Result := 'Settings and the encryption key';
end;

// The complete backups in this folder, newest first.
function ListBackups(const Dir: String): TBackups;
var
  Found: TFindRec;
  B: TBackup;
  Ini: String;
  I, N: Integer;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  N := 0;
  if not FindFirst(BackupsDir(Dir) + '\*', Found) then Exit;
  try
    repeat
      Ini := BackupsDir(Dir) + '\' + Found.Name + '\backup.ini';
      if not FileExists(Ini) or FileExists(ExtractFileDir(Ini) + NotComplete) then Continue;
      B.Name := Found.Name;
      B.Made := GetIniString('backup', 'made', '', Ini);
      B.Before := GetIniString('backup', 'before', '', Ini);
      B.Version := GetIniString('backup', 'version', '', Ini);
      B.ToVersion := GetIniString('backup', 'to', '', Ini);
      B.Method := GetIniString('backup', 'method', '', Ini);
      B.Database := GetIniString('backup', 'database', '', Ini);
      B.Other := GetIniString('backup', 'other', '', Ini) = '1';
      B.Files := GetIniInt('backup', 'files', 0, 0, 0, Ini);
      B.Bytes := StrToInt64Def(GetIniString('backup', 'bytes', '', Ini), 0);
      N := N + 1;
      SetArrayLength(Result, N);
      I := N - 1;
      while I > 0 do
      begin
        if CompareStr(Result[I - 1].Made, B.Made) >= 0 then Break;
        Result[I] := Result[I - 1];
        I := I - 1;
      end;
      Result[I] := B;
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// Deletes all complete backups but the newest Keep, and what is there of one that never got complete. The one that is being restored
// stays, however old it is, and so do folders that are not from Setup. The backup of another n8n that was replaced is the only one there is of
// it, so it stays and does not count. Returns '', or what could not be deleted and why.
function DeleteOldBackups(const Dir: String; const Keep: Integer): String;
var
  Found: TFindRec;
  Complete: TBackups;
  Old: TArrayOfString;
  I, N, Newer: Integer;
begin
  Result := '';
  Complete := ListBackups(Dir);
  N := 0;
  Newer := 0;
  for I := 0 to GetArrayLength(Complete) - 1 do
  begin
    if Complete[I].Other then Continue;
    Newer := Newer + 1;
    if (Newer <= Keep) or IsSameFolder(BackupsDir(Dir) + '\' + Complete[I].Name, GBackupToRestore) then Continue;
    SetArrayLength(Old, N + 1);
    Old[N] := BackupsDir(Dir) + '\' + Complete[I].Name;
    N := N + 1;
  end;
  if FindFirst(BackupsDir(Dir) + '\*', Found) then
    try
      repeat
        if not FileExists(BackupsDir(Dir) + '\' + Found.Name + NotComplete) then Continue;
        SetArrayLength(Old, N + 1);
        Old[N] := BackupsDir(Dir) + '\' + Found.Name;
        N := N + 1;
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
  if N = 0 then Exit;
  Step('Deleting old backups...');
  for I := 0 to N - 1 do
    LogLine('  ' + ExtractFileName(Old[I]));
  Result := DeletePaths(Old);
end;

function InMB(const Bytes: Int64): String;
begin
  Result := IntToStr(Bytes div 1048576) + ' MB';
end;

// '' or that there is no room for so many bytes on this drive, like C:. What is already there of them (Written) gets free again.
function NoRoomOn(const Drive: String; const Needed, Written: Int64): String;
var
  Free, Total: Int64;
begin
  Result := '';
  if GetSpaceOnDisk64(Drive + '\', Free, Total) and (Free + Written < Needed) then
    Result := 'Not enough disk space on ' + Drive + ' (required: ' + InMB(Needed) + ', available: ' + InMB(Free + Written) + ').';
end;

// The same for the backup of this data.
function NoRoomFor(const D: TData; const Written: Int64): String;
var
  Needed: Int64;
begin
  // A .tar has up to 1023 bytes more for each file, and a little for the folders.
  Needed := D.Files;
  Needed := Needed * 1024 + D.Bytes + 1048576;
  Result := NoRoomOn(ExtractFileDrive(AppDir), Needed, Written);
end;

// Copies those of these files that are in the folder From. Returns '' or why it could not.
function CopyThese(const Names: TArrayOfString; const From, Target: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Names) - 1 do
    if FileExists(From + '\' + Names[I]) and not FileCopy(From + '\' + Names[I], Target + '\' + Names[I], False) then
      Result := 'The file could not be copied: ' + From + '\' + Names[I];
end;

// The settings file of an n8n that an older installer made, when somebody has deleted its container: its settings were in there, so
// these are the usual ones, with the address that n8n-installer.ini has. "Restore a backup" needs that file.
function UsualSettings(const Version: String): String;
var
  Chosen: TConfig;
begin
  Chosen := Cfg;
  try
    Cfg.Port := InstallPort(AppDir);
    Cfg.Lan := InstallLan(AppDir);
    Result := EnvText(Version, Version);
  finally
    Cfg := Chosen;
  end;
end;

// Copies the files with the settings of the install in the folder From next to its data. Version is the n8n that has them. Returns '' or why it
// could not.
function CopySettings(const From, Target, Version: String): String;
var
  IsHere: Boolean;
begin
  Result := '';
  IsHere := IsSameFolder(From, AppDir);
  // The files of another n8n that was in the folder do not belong to one that is taken over.
  if not IsHere or not GTakeOver then
    Result := CopyThese(['n8n-installer.ini', 'n8n-env.cmd', 'start-n8n.cmd', 'stop-n8n.cmd'], From, Target);
  if (Result <> '') or not IsHere then Exit;
  // A container that Docker Compose did not make has its settings in itself. Setup has written them into such files (container.iss).
  if HasPlain(AppDir) then
    Result := CopyThese(['.env', 'compose.override.yml'], ContainerFiles('before'), Target)
  else
  begin
    Result := CopyThese(OverrideNames, AppDir, Target);
    if Result = '' then Result := CopyThese(['.env', 'compose.yml', 'n8n-task-runners.json', 'searxng-settings.yml'], AppDir, Target);
    if (Result = '') and (GData.Method = MethodDocker) and (InstallRecord(AppDir, 'method') = MethodDocker) and not IsCompose(AppDir) and not FileExists(Target + '\.env') and
       not SaveStringToFile(Target + '\.env', UsualSettings(Version), False) then
      Result := 'Could not write to ' + Target + '.';
  end;
end;

// The first line of the message about a backup that could not be made.
function NoBackupState: String;
begin
  Result := 'The backup could not be created.';
  if IsRestore then Result := 'The current installation could not be backed up.';
end;

// Makes a backup of this data, when there is some. From is the folder with the settings of the n8n that it is from, and Version is its version. It
// does not run now. Returns '' or why it did not work, and then nothing stays behind. GBackupDir is the folder of the backup, or '' when there is no
// data.
function MakeBackup(var D: TData; const From, Version, ToVersion: String): String;
var
  Name, Copy_, Ini, Known: String;
  Written: Int64;
  I: Integer;
begin
  GBackupDir := '';
  Result := CountData(D);
  if (Result <> '') or (D.Files = 0) then Exit;

  Name := 'n8n-';
  if Version <> '' then Name := Name + Version + '-';
  Known := Version;
  if Known = '' then Known := ToVersion;
  Name := BackupsDir(AppDir) + '\' + Name + GetDateTimeString('yyyy-mm-dd_hh-nn', '-', ':');
  GBackupDir := Name;
  I := 1;
  while FileOrDirExists(GBackupDir) do
  begin
    I := I + 1;
    GBackupDir := Name + '-' + IntToStr(I);
  end;
  Copy_ := GBackupDir + '\data.tar';
  Step('Creating a backup...');
  LogLine('  ' + Copy_);

  Result := NoRoomFor(D, 0);
  if (Result = '') and not GDryRun then
  begin
    if ForceDirectories(GBackupDir + '\settings') and SaveStringToFile(GBackupDir + NotComplete, 'This backup is incomplete. ' +
         'Setup deletes this folder after the next update.'#13#10, False) then
      Result := CopySettings(From, GBackupDir + '\settings', Known)
    else
      Result := 'The folder could not be created: ' + GBackupDir;
  end;
  if Result = '' then
  begin
    ForOwnerOnly(BackupsDir(AppDir));
    Result := CopyData(D, Copy_, NoBackupState);
    LogAmount;
    // A drive that got full has its own words in every program, so Setup looks for itself.
    if (Result <> '') and FileSize64(Copy_, Written) and (NoRoomFor(D, Written) <> '') then Result := NoRoomFor(D, Written);
  end;
  if Result = '' then
  begin
    Step('Verifying the backup...');
    if not GDryRun then Result := CheckCopy(D, Copy_);
  end;
  if (Result = '') and (D.Files = 0) then
  begin
    LogLine('The container has no data.');
    RemoveFolders([GBackupDir]);
    RemoveDir(BackupsDir(AppDir));
    GBackupDir := '';
    Exit;
  end;

  if Result = '' then
  begin
    LogLine('  ' + CountText(D.Files));
    GBackupBefore := KindOfChange;
    if GDryRun then Exit;
    Ini := GBackupDir + '\backup.ini';
    SetIniString('backup', 'made', GetDateTimeString('yyyy-mm-dd hh:nn:ss', '-', ':'), Ini);
    SetIniString('backup', 'before', GBackupBefore, Ini);
    SetIniString('backup', 'to', ToVersion, Ini);
    SetIniString('backup', 'version', Version, Ini);
    SetIniString('backup', 'method', D.Method, Ini);
    if D.Database <> '' then SetIniString('backup', 'database', D.Database, Ini);
    if not IsSameFolder(From, AppDir) then SetIniString('backup', 'other', '1', Ini);
    SetIniString('backup', 'files', IntToStr(D.Files), Ini);
    if not SetIniString('backup', 'bytes', IntToStr(D.Bytes), Ini) or not DeleteFile(GBackupDir + NotComplete) then
      Result := 'Could not write to ' + GBackupDir + '.';
  end;
  if Result = '' then Exit;
  LogLine('Warning: The backup could not be created. ' + Result);
  if not GDryRun then
  begin
    RemoveFolders([GBackupDir]);
    RemoveDir(BackupsDir(AppDir));         // only when there is nothing else in it
  end;
  GBackupDir := '';
end;

// The install option that the n8n in this backup had. '' when the backup does not say it.
function OptionOfBackup(const Backup: String): String;
begin
  Result := GetIniString('backup', 'method', '', Backup + '\backup.ini');
  if Result = '' then Result := InstallRecord(Backup + '\settings', 'method');
end;

// Where the files are that the workflows of an n8n in Docker read and write: as WhereInDocker says it. (For install.iss.)
function FilesInDocker(var Source: String): String;
begin
  Result := WhereInDocker(GData, '/home/node/.n8n-files', Source);
end;

function HasSandbox(const Dir: String): Boolean; forward;
function AllButSandbox(const IsOn: Boolean): String; forward;
function StartOldSandbox: String; forward;

// Opens the Start n8n in this folder. Its window stays small, because it has nothing new to say. True when Windows has started it.
function OpenStartWindow(const Dir: String): Boolean;
var
  Code: Integer;
begin
  HearCtrlC;
  SetEnv('N8N_NO_BROWSER', '1');
  Result := FileExists(StartScript(Dir)) and (GDryRun or Exec(StartScript(Dir), '', Dir, SW_SHOWMINNOACTIVE, ewNoWait, Code));
  RemoveEnvironmentVariable('N8N_NO_BROWSER', 0);
end;

// The installation has failed: access from other devices becomes again what it was before. That comes before the previous n8n starts again, because Windows
// gives a port to the first one that wants it.
function NetworkAsBefore: String; forward;
var
  GNetworkIsBack: Boolean;
  GNetworkLeft: String;                  // what is missing, for the last message

procedure PutNetworkBack;
begin
  if GNetworkIsBack then Exit;
  GNetworkIsBack := True;
  GNetworkLeft := NetworkAsBefore;
end;

// Starts the n8n that this run has stopped. Returns what to say about that, or '' when it did not run.
function StartAgain: String;
var
  Method, Container, Volume, Sandbox: String;
  Ran, Works: Boolean;
begin
  PutNetworkBack;
  Result := '';
  Sandbox := '';
  Method := Cfg.Method;
  Ran := GN8nRan;
  if MovesToDocker(AppDir) then Method := InstallRecord(AppDir, 'method');
  if GOldOption <> '' then
  begin
    Method := GOldOption;
    Ran := GOldOptionRan;
  end;
  if not Ran then Exit;
  Works := False;
  // (Docker has deleted a container that was made with --rm as soon as it stopped.)
  if not HasPlain(AppDir) or not GPlain.Temporary then Step('Restarting n8n...');
  if Method = MethodDocker then
  begin
    if IsCompose(AppDir) and not GTakeOver then
    begin
      // (Docker Compose starts nothing at all when a part of the sandbox was never made, because it could not be downloaded.)
      Works := RunCompose(AppDir, 'start' + AllButSandbox(HasSandbox(AppDir))) = 0;
      if Works then Sandbox := StartOldSandbox;
    end
    else if GOldOption <> '' then
      Works := DockerNamesOf(AppDir, Container, Volume) and (RunCmd('docker start ' + Container, '') = 0)
    else if not GPlain.Temporary then
      Works := RunCmd('docker start ' + GPlain.Name, '') = 0;
  end
  else
    Works := OpenStartWindow(AppDir);
  if Works then
    Result := WithSpace('n8n was restarted.', Sandbox)
  else
    Result := 'n8n was stopped. Start it manually.';
end;

// The last run was cut off while it put the data back, and n8n's database is not in its place. So nobody has used n8n since then, and what is
// there is only a part of the data. That is nothing to back up. This run puts the whole data there, as long as it has the backup for that.
function IsOnlyPart(const Dir: String; const D: TData): Boolean;
var
  Name: String;
begin
  Name := InstallRecord(Dir, 'change_data');
  Result := D.NoDatabase and (Name <> '') and FileExists(BackupsDir(Dir) + '\' + Name + '\backup.ini');
end;

// Finds the data of the n8n that this run is going to install or change, and counts it. For the same choices it asks only once.
procedure LookInside(const Dir: String); forward;
procedure LookUpData;
var
  Dir, Choices: String;
  Moves: Boolean;
begin
  Dir := CutBackslash(WizardDirValue);
  Choices := Cfg.Method + '|' + Dir + '|' + Cfg.WslDistro + '|' + B2S(UpdatesWsl) + '|' + Cfg.DockerName + '|';
  // The container itself says which volume it has.
  if (Cfg.Method = MethodDocker) and HasPlain(Dir) then Choices := Choices + 'container ' + GPlain.Name else Choices := Choices + Cfg.DockerVolume;
  Moves := MovesToDocker(Dir) or SwitchesOption(Dir);       // what is backed up then is the data of the n8n that is there
  if Moves then Choices := 'move|' + Dir;
  if Choices = GLookedUp then Exit;
  ShowBusy(True);
  try
    if Moves then GData := DataToMove(Dir) else GData := DataOf(Dir, Cfg.Method);
    GDataDotEnv := GDotEnv;
    if not Moves and (Cfg.Method = MethodDocker) and HasPlain(Dir) then LookInside(Dir);
    if GData.Problem <> '' then
      FileLog('n8n data: ' + GData.Problem)
    else if (GData.Method = MethodDocker) and (GData.Image = '') and GData.IsThere and not GDryRun then
    begin
      // There is no image of n8n here yet to count with. Until it is, what Docker says about the volume has to do.
      if (GVolumeBytes <> 0) or SwitchesOption(Dir) then GData.Files := 1;
      if GVolumeBytes > 0 then GData.Bytes := GVolumeBytes;
    end
    else
    begin
      GData.Problem := CountData(GData);
      // (The move to Docker takes this data along, so a part of it is not enough there.)
      if IsOnlyPart(Dir, GData) and not MovesToDocker(Dir) then GData.Problem := '';
    end;
  finally
    ShowBusy(False);
  end;
  FileLog('n8n data: ' + GData.Folder + ', ' + CountText(GData.Files) + ', ' + IntToStr(GData.Bytes) + ' bytes');
  // With a problem it looks again the next time, as the person may have done something about it.
  GLookedUp := '';
  if GData.Problem = '' then GLookedUp := Choices;
end;

function HasBackups(const Dir: String): Boolean;
begin
  Result := GetArrayLength(ListBackups(Dir)) > 0;
end;

// The message about a backup that could not be made. ToDo is what comes after that.
function NoBackup(const ToDo, Why: String): String;
begin
  Result := ErrorMessage(NoBackupState, ToDo, Why);
end;

// Asks whether to go on when there will be no backup.
function GoOnWithout(const Why: String): Boolean;
var
  Question: String;
begin
  Question := 'No changes were made. Do you want to continue without a backup?';
  if IsRestore then
    Question := 'No changes were made. Without a backup, the current installation cannot be restored later.' + #13#10#13#10 + 'Do you want to continue anyway?';
  Result := AskYesNo(NoBackup(Question, Why), False);
  GNoBackup := Result;
end;

// Is the data gone of the n8n that is here? Docker Desktop takes all volumes with it when it is uninstalled, and so does a Linux distribution with what is in it.
// Test mode: /FAKEVOLUME=gone. Without it a trial install does not look, as it knows of no volume.
function DataIsGone: Boolean;
begin
  Result := ((Cfg.Method = MethodDocker) or ((Cfg.Method = MethodWsl) and not UpdatesWsl)) and
    (InstallRecord(CutBackslash(WizardDirValue), 'method') = Cfg.Method) and not IsRestore and (GData.Problem = '') and not GData.IsThere;
  if GDryRun and (Switch('FAKEVOLUME', '') <> 'gone') then Result := False;
end;

// n8n would start with a new volume or folder then, as if it was new. So the person decides.
function GoOnWithoutData: Boolean;
var
  Place, Backups: String;
begin
  Place := 'The Docker volume ' + GData.Source + ' does not exist.';
  if GData.Mount = 'bind' then Place := 'The folder ' + GData.Source + ' does not exist.';
  if GData.Method = MethodWsl then
    Place := 'The folder ' + InstallRecord(CutBackslash(WizardDirValue), 'wsl_data') + ' does not exist in ' + GData.Distro + '.';
  Backups := '';
  if HasBackups(CutBackslash(WizardDirValue)) then
    Backups := 'Backups are available. To restore one, click No, then select Restore a backup on the first page.' + #13#10#13#10;
  Result := AskYesNo('The data of this installation was not found. ' + Place + #13#10#13#10 + Backups +
    'If you continue, n8n starts without the existing workflows and credentials.' + #13#10#13#10 + 'Do you want to continue?', False);
end;

// Whether there can be a backup is found out before anything starts. When not, the person decides. False: this run stops here.
function CheckBackup: Boolean;
begin
  Result := True;
  GNoBackup := not S2B(Switch('BACKUP', '1'));
  LookUpData;
  if DataIsGone then Result := GoOnWithoutData;
  if GNoBackup or not Result then Exit;
  if GData.Problem <> '' then
    Result := GoOnWithout(GData.Problem)
  else if (GData.Database <> '') and (GData.Files > 0) then
    Result := AskYesNo('The ' + GData.Database + ' database is not included in the backup.' + #13#10#13#10 +
      'Back up the database separately before you continue.' + #13#10#13#10 + 'Do you want to continue?', False);
end;

// How many MB the backup needs.
function BackupMB: Integer;
begin
  Result := 0;
  if not GNoBackup then Result := GData.Bytes div 1048576;
end;

// Will the data of this n8n be in a backup, so that Setup can bring everything back?
function BringsBack: Boolean;
begin
  Result := not GNoBackup and (GData.Problem = '') and (GData.Database = '');
end;

// What the summary says about the backup, with an empty line behind it. '' when there is no data yet.
function BackupInWords(const Space, NewLine: String): String;
var
  Title, Others, One: String;
begin
  Result := '';
  Title := 'Backup:';
  if IsRestore then Title := 'Backup of the current installation:';
  Title := Title + NewLine + Space;
  if not S2B(Switch('BACKUP', '1')) then
  begin
    if GData.Files > 0 then Result := Title + 'None (/BACKUP=0)' + NewLine + NewLine;
    Exit;
  end;
  if GData.Problem <> '' then
  begin
    Result := Title + 'Not available. ' + AsSentence(GData.Problem) + NewLine + NewLine;
    Exit;
  end;
  if (GData.Files = 0) or GData.NoDatabase then Exit;
  Result := Title + BackupsDir(CutBackslash(WizardDirValue)) + NewLine + NewLine;
  Others := GData.Outside;
  AddLine(Others, DatabaseInWords(GData));
  if Others = '' then Exit;
  Result := Result + 'Not included in the backup:' + NewLine;
  while Others <> '' do
  begin
    SplitOnce(Others, #13#10, One, Others);
    Result := Result + Space + One + NewLine;
  end;
  Result := Result + NewLine;
end;

function HomeInWsl: String; forward;

// Where the data of the chosen backup belongs when it brings another install option back: its own settings say it. In Docker it gets a new volume. In Linux
// the usual folder is in the home folder that the Linux user has now, as the distribution can be a new one.
function PlaceOfBackup: TData;
var
  From, Home: String;
begin
  Result := NoData;
  Result.Method := Cfg.Method;
  From := GRestoreFrom + '\settings';
  if Cfg.Method = MethodDocker then
  begin
    Result.Folder := '/home/node/.n8n';
    Result.Target := Result.Folder;
    Result.Mount := 'volume';
    Result.Source := Cfg.DockerVolume;
    Result.Mounts := Cfg.DockerVolume + ':' + Result.Folder;
    Result.AllMounts := 'volume|' + Cfg.DockerVolume + '|' + Result.Folder;
  end
  else if Cfg.Method = MethodWsl then
  begin
    Result.Distro := Cfg.WslDistro;
    Home := InstallRecord(From, 'wsl_home');
    Result.Folder := InstallRecord(From, 'wsl_data');
    if (Result.Folder = '') and (Home <> '') then Result.Folder := Home + '/.n8n';
    if ((Result.Folder = '') or (Result.Folder = Home + '/.n8n')) and (HomeInWsl <> '') then Result.Folder := HomeInWsl + '/.n8n';
  end
  else
  begin
    if InstallSetting(From, 'N8N_USER_FOLDER', Home) and (Home <> '') then
    begin
      Home := ReplaceAll(Home, '%N8N_HOME%', CutBackslash(WizardDirValue));
      Home := ReplaceAll(Home, '%USERPROFILE%', GetEnv('USERPROFILE'));
      Result.Folder := CutBackslash(Home) + '\.n8n';
    end
    else if Cfg.Method = MethodGlobal then
      Result.Folder := GlobalDataDir
    else
      Result.Folder := CutBackslash(WizardDirValue) + '\.n8n';
  end;
end;

// Where the n8n that is installed now keeps its data. When Setup could not find that out, it is the usual place. (One that moves to
// Docker gets a new volume.)
function DataLocationText: String;
var
  Place: TData;
begin
  Place := NoData;
  if SwitchesOption(CutBackslash(WizardDirValue)) then Place := PlaceOfBackup;
  if Place.Folder <> '' then
    Result := DataInWords(Place)
  else if CopiesData(CutBackslash(WizardDirValue)) then
    Result := 'Docker volume "' + Cfg.DockerVolume + '"'
  else if (GData.Folder <> '') and not MovesToDocker(CutBackslash(WizardDirValue)) then
    Result := DataInWords(GData)
  else if Cfg.Method = MethodDocker then
    Result := 'Docker volume "' + Cfg.DockerVolume + '"'
  else if Cfg.Method = MethodGlobal then
    Result := GlobalDataDir
  else if Cfg.Method = MethodWsl then
    Result := WslDataDisplay
  else
    Result := AppDir + '\.n8n';
end;

// And what it has in other places, one on a line.
function OtherDataText: String;
var
  Paths, Path: String;
begin
  Result := '';
  Paths := OtherPaths(GData);
  while Paths <> '' do
  begin
    SplitOnce(Paths, #13#10, Path, Paths);
    AddLine(Result, PathInWords(GData, Path));
  end;
  AddLine(Result, DatabaseInWords(GData));
end;

// The command for the Read me that copies the data out of Docker. A folder of Windows can be copied without one.
function CopyFromDockerText: String;
var
  Dir, Source: String;
begin
  Result := '';
  Dir := '/home/node/.n8n';
  if (GData.Method = MethodDocker) and (GData.Folder <> '') then
  begin
    Dir := GData.Folder;
    if WhereInDocker(GData, Dir, Source) = 'bind' then Exit;
  end;
  Result := #13#10#13#10 + 'To copy the data to the folder n8n-copy in your user folder, stop n8n, then run' + #13#10 +
    'this command in a Command Prompt:' + #13#10#13#10 + '   docker cp ' + Cfg.DockerName + ':' + Dir + ' "%USERPROFILE%\n8n-copy"' + #13#10#13#10 +
    'Use a new folder name for each copy.';
end;

var
  GOnlyPart: Boolean;             // see IsOnlyPart

// The step in every install that comes when n8n has stopped, and before anything is changed: the backup. When it does not work,
// the person decides whether to go on without one. Version is the n8n that is there, and ToVersion the one that comes.
procedure BackUpData(const Version, ToVersion: String);
var
  Why: String;
begin
  GBackupDir := '';
  GOnlyPart := IsOnlyPart(AppDir, GData);
  if GNoBackup and not GOnlyPart then
  begin
    if (GData.Files > 0) or (GData.Problem <> '') then LogLine('Backup skipped.');
    Exit;
  end;
  Why := GData.Problem;
  if (Why = '') and not GOnlyPart then
  begin
    Why := MakeBackup(GData, AppDir, Version, ToVersion);
    GOnlyPart := IsOnlyPart(AppDir, GData);                  // (without an image of n8n, Docker could not count the files before)
  end;
  if GOnlyPart then
  begin
    LogLine('Backup skipped. The data in ' + GData.Folder + ' is incomplete because the last run was interrupted.');
    Exit;
  end;
  if Why = '' then Exit;
  if GoOnWithout(Why) then Exit;
  // (With another install option, GiveFolderBack says that the old one was not changed, and starts it again.)
  if GOldOption <> '' then Fail(NoBackup('', Why));
  Fail(NoBackup(WithSpace('No changes were made.', StartAgain), Why));
end;

// The install has worked. The backup gets the version that came after it, the oldest ones go, and the last page says where the one from
// before the change is. After a run that was cut off that is the one of the first try, and FirstTry is its name.
procedure FinishBackup(const FirstTry: String);
var
  Before, Left: String;
begin
  if (GBackupDir <> '') and not GDryRun then SetIniString('backup', 'to', GN8nVersion, GBackupDir + '\backup.ini');
  Left := DeleteOldBackups(AppDir, 3);
  Before := GBackupDir;
  if (FirstTry <> '') and DirExists(BackupsDir(AppDir) + '\' + FirstTry) then Before := BackupsDir(AppDir) + '\' + FirstTry;
  if GBackupDir <> '' then
    SayAtTheEnd('Backup created before the ' + ChangeName(GBackupBefore) + ': ' + Before + #13#10 +
      'It includes credentials and the encryption key. Do not share it.');
  if Left <> '' then
    SayAtTheEnd('Setup keeps the last three backups. Older backups could not be deleted:' + #13#10 + Left);
end;

// Deletes what a first install that failed has left in its new folder. A backup of data that was there before stays.
function EmptyNewFolder: String;
var
  Found: TFindRec;
  Folders: TArrayOfString;
  FilesStay, SettingsStay: Boolean;
  N: Integer;
begin
  // The files that were only inside a container which is gone are nowhere else now. And with its data in a new volume, its settings
  // are what the next install here goes on with.
  FilesStay := GTemporaryGone and GPlain.InnerFiles;
  SettingsStay := GTemporaryGone and GPlain.Inside;
  if not DirExists(BackupsDir(AppDir)) and not FilesStay and not SettingsStay and (LoadState('change_paused', '') = '') then
  begin
    Result := RemoveFolders([AppDir]);
    Exit;
  end;
  N := 0;
  if FindFirst(AppDir + '\*', Found) then
    try
      repeat
        if (Found.Name = '.') or (Found.Name = '..') or (CompareText(Found.Name, 'backups') = 0) then Continue;
        // It says that data is still missing in its place, and which backup it is in. The next install here goes on with that. Or it says
        // which container is still paused.
        if (CompareText(Found.Name, 'n8n-installer.ini') = 0) and (LoadState('change_data', '') + LoadState('change_paused', '') <> '') then Continue;
        if FilesStay and (CompareText(Found.Name, 'local-files') = 0) then Continue;
        if SettingsStay and ((CompareText(Found.Name, '.env') = 0) or (CompareText(Found.Name, 'compose.override.yml') = 0)) then Continue;
        SetArrayLength(Folders, N + 1);
        Folders[N] := AppDir + '\' + Found.Name;
        N := N + 1;
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
  for N := 0 to GetArrayLength(Folders) - 1 do
    if not DirExists(Folders[N]) then DeleteFile(Folders[N]);
  Result := RemoveFolders(Folders);
end;
