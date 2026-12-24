// Putting the data of a backup back in its place.
//
// The file data.tar has the folder .n8n in it, in the same way for every install option. What it is unpacked with depends on where
// the data is. Afterwards the files are counted, and there have to be as many as in the backup.

[Code]
// Volumes and folders that are mounted inside the data folder are emptied and filled together with it. But Docker cannot put files into one
// that is read-only, and not in the place of a single file. So the data goes back while these are not mounted: this is D without them.
function WithoutFixed(const D: TData): TData;
var
  Mounts, Mount, Kept, Fixed, Kind, Source, Target, These: String;
begin
  Result := D;
  if D.Fixed = '' then Exit;
  These := #13#10;
  Fixed := D.Fixed;
  while Fixed <> '' do
  begin
    SplitOnce(Fixed, #13#10, Mount, Fixed);
    SplitOnce(Mount, '|', Kind, Mount);
    SplitOnce(Mount, '|', Target, Source);
    These := These + Source + ':' + Target + #13#10;
  end;
  Kept := '';
  Mounts := D.Mounts;
  while Mounts <> '' do
  begin
    SplitOnce(Mounts, #13#10, Mount, Mounts);
    if Pos(#13#10 + Mount + #13#10, These) = 0 then AddLine(Kept, Mount);
  end;
  Result.Mounts := Kept;
  Result.Container := '';                          // its container has them, so another one is made
end;

// Then the files of the backup lie where these are mounted, and nobody sees them there. n8n could not change what is read-only, so
// there they are deleted again. A single file gets the text that it has in the backup. Without is what WithoutFixed has returned.
function FillFixed(const D, Without: TData): String;
var
  Place: TData;
  Fixed, Mount, Kind, Source, Target, Script: String;
  Code: Integer;
begin
  Result := '';
  Fixed := D.Fixed;
  while (Fixed <> '') and (Result = '') do
  begin
    SplitOnce(Fixed, #13#10, Mount, Fixed);
    SplitOnce(Mount, '|', Kind, Mount);
    SplitOnce(Mount, '|', Target, Source);
    Place := Without;
    Target := LinuxQ(Target);
    if Kind = 'file' then
    begin
      Place.Mounts := Place.Mounts + #13#10 + Source + ':/n8n-file';
      Script := '[ ! -f ' + Target + ' ] || cat ' + Target + ' >/n8n-file';
    end
    else
      Script := '[ ! -d ' + Target + ' ] || find ' + Target + ' -mindepth 1 -delete';
    Code := RunTool('docker.exe', DockerRun(Place, '', Script), '');
    if Code <> 0 then Result := 'The data could not be restored to ' + Source + ItSaid(LastLines, Code);
  end;
end;

// Empties the folder in Docker, and fills it from the file. (docker cp gives the files the owners that they have in the file.)
function FillInDocker(const D: TData; const Tar: String): String;
var
  Lines: TArrayOfString;
  Id: String;
  Code: Integer;
begin
  Result := '';
  Code := RunTool('docker.exe', DockerRun(D, '', 'find ' + LinuxQ(D.Folder) + ' -mindepth 1 -delete'), '');
  if Code <> 0 then
    Result := 'The data folder could not be cleared' + ItSaid(LastLines, Code);
  if (Result <> '') or (Tar = '') then Exit;

  Id := ContainerForData(D, Result);
  if Result <> '' then Exit;
  Code := RunWithInput('docker.exe', 'cp - ' + Q(Id + ':' + AboveData(D)), ExpandConstant('{tmp}'), Tar);
  LogAmount;
  if Code <> 0 then
    Result := 'The backup could not be extracted' + ItSaid(LastLines, Code);
  if (Id <> D.Container) and not GDryRun then CaptureTool('docker.exe', 'rm -f ' + Id, Lines, Code);
end;

// A folder that is a link leads to another one. This is that one.
function GetFinalPath(F: THandle; Path: String; Size, Flags: DWORD): DWORD;
  external 'GetFinalPathNameByHandleW@kernel32.dll stdcall';
function RealFolder(const Dir: String): String;
var
  Any: TInherit;
  F: THandle;
  Size: DWORD;
begin
  Result := Dir;
  if GDryRun or IsPlainFolder(Dir) then Exit;
  Any.Size := SizeOf(Any);
  F := CreateInherited(Dir, 0, 7, Any, 3, $02000000, 0);                               // only to ask about a folder that is there
  if F = NoHandle then Exit;
  SetLength(Result, 32767);
  Size := GetFinalPath(F, Result, 32767, 0);
  CloseHandle(F);
  if (Size = 0) or (Size >= 32767) then
    Result := Dir
  else
  begin
    Result := WithoutLongPathMark(Copy(Result, 1, Size));
    if Copy(Result, 1, 4) = 'UNC\' then Result := '\\' + Copy(Result, 5, Length(Result));       // it is on another computer
  end;
end;

// The same in Linux. Linux has to have the room, and so does the drive of Windows where WSL keeps the disk of this Linux: that is a
// file which grows. Needed is in bytes. When Linux does not say how much is free, there is room.
function WslDrive(const Distro: String): String; forward;
function WslValue(const Lines: TArrayOfString; const Key, Default: String): String; forward;
function AsideInLinux(const D: TData; const Needed: Int64): String;
var
  Lines: TArrayOfString;
  Drive: String;
  Free, Total: Int64;
begin
  Result := D.Folder + '.old';
  if GDryRun then Exit;
  RunWhereDataIs(D, 'cd ' + LinuxQ(AboveData(D)) + ' && [ -w . ] && { N=; A=.n8n.old; while [ -e $A$N ] || [ -h $A$N ]; do N=$((${N:-1}+1)); done; ' +
    'set -- $(df -Pk . | tail -n 1); echo N8NASIDE=$A$N; echo N8NFREE=$4; }', Lines);
  Result := WslValue(Lines, 'N8NASIDE', '');
  if Result = '' then Exit;
  Result := AboveData(D) + '/' + Result;
  Free := StrToInt64Def(WslValue(Lines, 'N8NFREE', ''), Needed);
  if Free * 1024 < Needed then Result := '';
  Drive := WslDrive(D.Distro);
  if Drive <> '' then
    if GetSpaceOnDisk64(Drive, Free, Total) and (Free < Needed) then Result := '';
end;

// Where the data that is there now can stay until the n8n from before runs again: a folder with a free name next to it. '' when
// there is no room for both, or when it cannot be next to it.
function PlaceAside(const D: TData; const Backup: String): String;
var
  Dir: String;
  Free, Total, Needed: Int64;
begin
  Result := '';
  if D.Method = MethodDocker then Exit;
  // (Windows and Linux give out the room on a drive in parts of 4096 bytes.)
  Needed := 0;
  if Backup <> '' then
  begin
    Needed := GetIniInt('backup', 'files', 0, 0, 0, Backup + '\backup.ini');
    Needed := Needed * 4096 + StrToInt64Def(GetIniString('backup', 'bytes', '', Backup + '\backup.ini'), 0);
  end;
  if D.Method = MethodWsl then
  begin
    Result := AsideInLinux(D, Needed);
    Exit;
  end;
  Dir := RealFolder(D.Folder);
  if Length(Dir) < 4 then Exit;                                                         // a whole drive
  if not GDryRun and GetSpaceOnDisk64(ExtractFileDrive(Dir) + '\', Free, Total) and (Free < Needed) then Exit;
  Result := OldNameFor(Dir);
end;

var
  GEmptied: Boolean;                     // the folder that is filled now is empty: nothing of what was there before is in it any more

// Empties a folder on Windows. What is in it goes to Aside, or away. The folder itself stays, with its rights, also when it is a link. Returns '', or what is
// left in it and why, in the words of Windows.
function EmptyFolder(const Dir, Aside: String): String;
var
  Names, Paths: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Names := NamesIn(Dir);
  for I := 0 to GetArrayLength(Names) - 1 do AddTo(Paths, Dir + '\' + Names[I]);
  if GDryRun then
  begin
    for I := 0 to GetArrayLength(Paths) - 1 do
      if Result = '' then Result := HeldInTest(Paths[I]);
    if (Result = '') and (Aside <> '') then
      LogLine('(dry run) would move everything in ' + Dir + ' to ' + Aside)
    else if Result = '' then
      LogLine('(dry run) would delete everything in ' + Dir);
    Exit;
  end;
  if Aside <> '' then
  begin
    ForceDirectories(Aside);
    for I := 0 to GetArrayLength(Paths) - 1 do
      if Result = '' then Result := RenamePath(Paths[I], Aside + '\' + Names[I]);
  end
  else
    Result := DeletePaths(Paths);
  if Result = '' then ForceDirectories(Dir);
end;

// Empties the folder on Windows, and fills it from the file. What is in it goes to Aside, or away. State is the first line of the message when that does not
// work, and ToDo what the user can do then.
function FillOnWindows(const State: String; const D: TData; const Tar, Aside: String; var ToDo: String): String;
var
  Code: Integer;
begin
  repeat
    Result := EmptyFolder(D.Folder, Aside);
  until (Result = '') or not InUseTryAgain(State, [D.Folder], True, ToDo, Result);
  if Result <> '' then Exit;
  GEmptied := True;
  if Tar = '' then Exit;

  Code := RunWithInput(ExpandConstant('{sys}\tar.exe'), '-xf - --strip-components 1', D.Folder, Tar);
  LogAmount;
  if Code <> 0 then
    Result := 'The backup could not be extracted' + ItSaid(LastLines, Code);
end;

// The same in Linux. (Some have no find. So the shell lists what is in the folder, and with set -f and IFS= no name is read as anything
// else. A folder that nobody may write to can only be moved or deleted after its rights are changed. With umask 0 every file gets
// the rights that it has in the backup.)
function FillInLinux(const D: TData; const Tar, Aside: String): String;
var
  Away, Script, Wsl: String;
  Code: Integer;
begin
  Result := '';
  Wsl := ExpandConstant('{sys}\wsl.exe');
  Script := 'mkdir -p ' + LinuxQ(D.Folder);
  Away := '{ [ -h $F ] || chmod -R u+rwX ./$F 2>/dev/null; rm -rf ./$F; }';
  if Aside <> '' then
  begin
    Script := Script + ' ' + LinuxQ(Aside);
    Away := '{ [ -h $F ] || [ ! -d $F ] || chmod u+rwx ./$F 2>/dev/null; mv ./$F ' + LinuxQ(Aside + '/') + '; }';
  end;
  Code := RunTool(Wsl, WslCommand(D.Distro, Script + ' && cd ' + LinuxQ(D.Folder) + ' && IFS= && for F in .[!.]* ..?* *; do set -f; ' +
    'if [ -e $F ] || [ -h $F ]; then ' + Away + ' || exit 1; fi; done'), '');
  if Code <> 0 then
    Result := 'The data folder could not be cleared' + ItSaid(LastLines, Code);
  GEmptied := Result = '';
  if (Result <> '') or (Tar = '') then Exit;

  Code := RunWithInput(ExpandConstant('{sys}\wsl.exe'), WslCommand(D.Distro, 'cd ' + LinuxQ(D.Folder) +
    ' && umask 0 && exec tar -xf - --strip-components=1'), ExpandConstant('{tmp}'), Tar);
  LogAmount;
  if Code <> 0 then
    Result := 'The backup could not be extracted' + ItSaid(LastLines, Code);
end;

// Is all of the backup in that place now? Files and Bytes are how much is in the backup. Returns '' or what is there instead.
function WhatIsThereNow(There: TData; const Tar: String; Files: Integer; Bytes: Int64): String;
var
  HasDatabase: Boolean;
begin
  There.IsThere := True;
  Result := CountData(There);
  // With a link in the data, the file on Windows can have more in it than was counted (see CheckCopy).
  if (Result = '') and (There.Files <> Files) and (There.Method <> MethodDocker) and (Tar <> '') then
    Result := ReadTar(Tar, '.n8n/' + There.FileName, Files, Bytes, HasDatabase);
  if (Result = '') and ((There.Files <> Files) or (There.Bytes <> Bytes)) then
    Result := 'The restored data does not match the backup: ' + CountText(There.Files) + ', ' + IntToStr(There.Bytes) + ' bytes instead of ' +
      CountText(Files) + ', ' + IntToStr(Bytes) + ' bytes.';
end;

// Puts the data of the backup in this folder in the place where D says. What is there now goes to Aside, when there is one (see
// PlaceAside). Without a backup (Dir = '') there was no data, so nothing stays. Returns '' or why it did not work. State is the first line of the message
// about that, and ToDo what the user can do then, or ''.
function PutDataBack(const State: String; const D: TData; const Dir, Aside: String; var ToDo: String): String;
var
  There: TData;
  Tar, Where: String;
  Files: Integer;
  Bytes: Int64;
begin
  ToDo := '';
  Step('Restoring data...');
  Tar := '';
  Files := 0;
  Bytes := 0;
  if Dir <> '' then
  begin
    Tar := Dir + '\data.tar';
    Files := GetIniInt('backup', 'files', 0, 0, 0, Dir + '\backup.ini');
    Bytes := StrToInt64Def(GetIniString('backup', 'bytes', '', Dir + '\backup.ini'), 0);
  end;
  Where := '  ' + D.Folder;
  if D.Method = MethodWsl then Where := Where + ' (' + D.Distro + ')';
  LogLine(Where);
  There := WithoutFixed(D);
  if D.Method = MethodDocker then
    Result := FillInDocker(There, Tar)
  else if D.Method = MethodWsl then
    Result := FillInLinux(D, Tar, Aside)
  else
    Result := FillOnWindows(State, D, Tar, Aside, ToDo);
  if (Result = '') and not GDryRun then Result := WhatIsThereNow(There, Tar, Files, Bytes);
  if (Result = '') and (Tar <> '') then Result := FillFixed(D, There);
end;
