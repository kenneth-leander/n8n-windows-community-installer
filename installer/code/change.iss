// Installing over an n8n that is there.
//
// The new n8n is downloaded while the old one runs, as far as that can be done. Then the old one is stopped, its data is backed up,
// and the new one takes its place and has to start. When it does not, everything goes back to how it was.
//
// While that goes on, n8n-installer.ini says so. When the computer goes off in the middle, the next run knows from it what was
// going on, and which backup is the one from before. The new n8n may have changed the data by then.

[Code]
type
  TMark = record
    Kind: String;                      // 'update', 'repair', 'upgrade', 'move', 'restore' or 'install' (Custom install over it). '' = nothing is being changed
    Method, Distro: String;            // the install option, and the Linux distribution when it is WSL2
    FromVersion, ToVersion: String;    // '' when that is not known. (npm looks up the new version itself, so there it is known when it is there)
    Backup: String;                    // the name of the backup from before that. '' when there is none
    Container: String;                 // what the container from before Docker Compose is called while the new n8n is tried
    Restart: String;                   // when Docker would start that one again: the restart rule that it had. Otherwise ''
    DataFrom: String;                  // the name of the backup from which the data is being put back. '' when it is not
    Aside: String;                     // the folder where the data that the new n8n has changed is meanwhile. '' when there is none
    Place: String;                     // the new n8n, when it is not where the one from before is: in Linux like /usr/bin/n8n, for npm global install npm's folder
    Other: String;                     // and the version of somebody's own n8n in that place, which npm replaces. '' when there was none
    Restores: String;                  // the name of the backup that the settings and the data come from. '' when they stay what they are
    FoundThere: String;                // with another install option: where Setup keeps the data that was in the place of this backup's data already
    DataVersion: String;               // with that: the n8n that the data is from. For a while it is another one than the program
    Name, Project, Volume: String;     // the move to Docker: the container, the Compose project and the volume that Setup makes for it
    Env: String;                       // and what the person's own file .env is called since then. '' when there was none
  end;

var
  GMark: TMark;                        // what this run changes
  GCutOff: TMark;                      // what an earlier run was changing when it was cut off
  GRecordBefore: TFileBefore;          // n8n-installer.ini from before the change
  GNewRan: Boolean;                    // the new n8n has been started, so it may have changed the data
  GNpmHas: String;                     // the version that npm has brought in this run. '' when npm did not finish
  GNothingBefore: Boolean;             // a backup is restored, and nothing is left of the n8n that was here, because its Linux distribution is gone
  GSince: String;                      // the folder with the backup of what was made after GMark.Backup, when a run was cut off
  GDataBefore: TData;                  // the data that n8n had when this run began to change it
  GKeptData: String;                   // which data Setup has set aside and kept, because it is in no backup, and where it is
  GOtherBackup: String;                // the backup from before a restore that was cut off, when it is from another install option than this n8n

// ---------------------------------------------------------------------------
// The mark in n8n-installer.ini
// ---------------------------------------------------------------------------

var
  GForgotten: String;                  // the folder of an n8n whose move to Docker was cut off, when this run has removed what was left of it

function ReadMark(const Dir: String): TMark;
var
  Moved: TArrayOfString;
begin
  Result.Kind := InstallRecord(Dir, 'change');
  // The move to Docker is done as soon as the record is the one of the n8n in Docker.
  if (Result.Kind = 'move') and ((InstallRecord(Dir, 'method') = MethodDocker) or (CompareText(Dir, GForgotten) = 0)) then Result.Kind := '';
  Result.Method := InstallRecord(Dir, 'change_method');
  // A backup that brings another install option back has changed nothing before the record has that option (see SwitchOption in move.iss).
  if (Result.Kind = 'restore') and (Result.Method <> '') and (Result.Method <> InstallRecord(Dir, 'method')) then Result.Kind := '';
  // A first install writes these two down when it makes a folder for Node.js in Linux.
  Result.Distro := InstallRecord(Dir, 'change_distro');
  Result.Place := PathFromRecord(InstallRecord(Dir, 'change_place'));
  if Result.Kind = '' then Exit;
  Moved := EarlierFolders(Dir);
  Result.FromVersion := InstallRecord(Dir, 'change_from');
  Result.ToVersion := InstallRecord(Dir, 'change_to');
  Result.Backup := InstallRecord(Dir, 'change_backup');
  Result.Container := InstallRecord(Dir, 'change_container');
  Result.Restart := InstallRecord(Dir, 'change_restart');
  Result.DataFrom := InstallRecord(Dir, 'change_data');
  Result.Aside := PathNow(Moved, Dir, InstallRecord(Dir, 'change_aside'));
  Result.Other := InstallRecord(Dir, 'change_other');
  Result.Restores := InstallRecord(Dir, 'change_restore');
  Result.FoundThere := PathNow(Moved, Dir, PathFromRecord(InstallRecord(Dir, 'moved_aside')));
  Result.DataVersion := InstallRecord(Dir, 'change_data_version');
  Result.Name := InstallRecord(Dir, 'change_name');
  Result.Project := InstallRecord(Dir, 'change_project');
  Result.Volume := InstallRecord(Dir, 'change_volume');
  Result.Env := InstallRecord(Dir, 'change_env');
end;

// Writes one key of it, or takes it away again.
procedure SaveMark(const Key, Value: String);
begin
  if Value <> '' then FileLog('n8n-installer.ini: ' + Key + '=' + Value);
  if GDryRun then
    NoteWouldWrite(StateFile)
  else if Value <> '' then
    SaveState(Key, Value)
  else
    DeleteIniEntry('install', Key, StateFile);
end;

procedure TakeMarkAway;
var
  Keys: TArrayOfString;
  I: Integer;
begin
  FileLog('n8n-installer.ini: the change is complete');
  Keys := ['change', 'change_method', 'change_distro', 'change_from', 'change_to', 'change_backup', 'change_container', 'change_restart', 'change_data',
    'change_aside', 'change_place', 'change_other', 'change_restore', 'change_data_version', 'change_name', 'change_project', 'change_volume',
    'change_env', 'change_paused', 'change_copied', 'moved_settings', 'moved_aside'];
  for I := 0 to GetArrayLength(Keys) - 1 do
    SaveMark(Keys[I], '');
end;

// When a change was cut off, what is there now is half of each n8n, and both that and the backup belong to one install option (in
// Linux to one distribution). So it has to be finished there before another one can have this folder. Returns '' or what to do.
// Distro is '' when it is not known yet. (A move to Docker changes nothing about the n8n that moves, see ForgetCutOffMove in move.iss.)
function UnfinishedChange(const Dir, Method, Distro: String): String;
var
  Cut: TMark;
begin
  Result := '';
  Cut := ReadMark(Dir);
  if (Cut.Kind = '') or (Cut.Kind = 'move') or (Cut.Method = '') then Exit;
  if (Cut.Kind = 'restore') and IsRestore then Exit;                   // another backup can be restored in the middle of that
  if (Cut.Method = Method) and ((Cut.Distro = '') or (Distro = '') or (CompareText(Cut.Distro, Distro) = 0)) then Exit;
  Result := 'The last ' + ChangeName(Cut.Kind) + ' in this folder was interrupted and must be completed first. Select the install option "' +
    MethodTitle(Cut.Method) + '"';
  if Cut.Distro <> '' then Result := Result + ' and the Linux distribution "' + Cut.Distro + '"';
  Result := Result + ', or select a different folder.';
end;

function StillNotFinished: String;
begin
  Result := 'The last ' + ChangeName(GCutOff.Kind) + ' is still incomplete. Run Setup again to complete it.';
end;

// ---------------------------------------------------------------------------
// What could not be deleted
//
// Something can be in use when Setup wants to delete it, or Docker does not run. The install record keeps it in its part [leftovers], and the
// next run on this n8n deletes it, see RetryLeftovers in move.iss. The lines have the numbers 1, 2, 3 and so on:
//   container|<ID>|<name>                       from before an update. The ID is the name when Docker did not say it
//   image|<ID>|<name>                           from before an update. The name is the ID when it has no other
//   project|<project>|<container>               the containers and the network of an n8n that another install option has replaced
//   migration|<project>|<container>|<volume>    what an interrupted migration to Docker has made there, or a restore that did not work
//   folder|<Linux distribution>|<stamp>|<path>  data that was set aside. On Windows there is no distribution
//   file|<stamp>|<name>|<other name>            a file of an interrupted migration in the install folder. When it is gone, the file with the
//                                               other name gets this one back. Without a stamp only that is left to do
// The ID or the stamp says which one it is, because another one can have its name by then.
// ---------------------------------------------------------------------------

const
  RetriesLater = 'Setup retries the deletion at the next update or repair';

var
  GLeftovers: TArrayOfString;
  GLeftoversIn: String;                // the folder of the install record that they are in
  GRetries: Boolean;                   // they are being deleted now

procedure ReadLeftovers(const Dir: String);
var
  Line: String;
  N: Integer;
begin
  if CompareText(GLeftoversIn, Dir) = 0 then Exit;
  GLeftoversIn := Dir;
  SetArrayLength(GLeftovers, 0);
  N := 1;
  repeat
    Line := GetIniString('leftovers', IntToStr(N), '', Dir + '\n8n-installer.ini');
    if Line <> '' then AddTo(GLeftovers, Line);
    N := N + 1;
  until Line = '';
end;

procedure SaveLeftovers;
var
  Path: String;
  I: Integer;
begin
  Path := GLeftoversIn + '\n8n-installer.ini';
  if GDryRun or not FileExists(Path) then Exit;
  if (GetArrayLength(GLeftovers) = 0) and (GetIniString('leftovers', '1', '', Path) = '') then Exit;
  DeleteIniSection('leftovers', Path);
  for I := 0 to GetArrayLength(GLeftovers) - 1 do
    SetIniString('leftovers', IntToStr(I + 1), GLeftovers[I], Path);
end;

// The name of a distribution in such a line. It can have any letter.
function DistroInLine(const Distro: String): String;
begin
  Result := ReplaceAll(PathForRecord(Distro), '|', '%u007c');
end;

procedure RememberLeftover(const Dir, Line: String);
var
  I: Integer;
begin
  ReadLeftovers(Dir);
  for I := 0 to GetArrayLength(GLeftovers) - 1 do
    if GLeftovers[I] = Line then Exit;
  FileLog('n8n-installer.ini: [leftovers] ' + Line);
  AddTo(GLeftovers, Line);
  SaveLeftovers;
end;

procedure LogForgotten(const Line: String);
begin
  FileLog('n8n-installer.ini: [leftovers] removed: ' + Line);
end;

// Data is set aside in a folder with a name that is free, so a folder with this name from an earlier run is gone. What is in this one can be in
// no backup.
procedure ForgetFolder(const Dir, Distro, Path: String);
var
  Others, Moved: TArrayOfString;
  Rest, Stamp, Its: String;
  I: Integer;
begin
  if Path = '' then Exit;
  Moved := EarlierFolders(Dir);
  ReadLeftovers(Dir);
  SetArrayLength(Others, 0);
  for I := 0 to GetArrayLength(GLeftovers) - 1 do
  begin
    Its := '';
    if Pos('folder|' + DistroInLine(Distro) + '|', GLeftovers[I]) = 1 then
    begin
      Rest := Copy(GLeftovers[I], Length('folder|' + DistroInLine(Distro) + '|') + 1, Length(GLeftovers[I]));
      SplitOnce(Rest, '|', Stamp, Its);
    end;
    if (Its <> '') and (CompareText(PathNow(Moved, Dir, PathFromRecord(Its)), Path) = 0) then
      LogForgotten(GLeftovers[I])
    else
      AddTo(Others, GLeftovers[I]);
  end;
  if GetArrayLength(Others) = GetArrayLength(GLeftovers) then Exit;
  GLeftovers := Others;
  SaveLeftovers;
end;

// The install record as it was before the change, with what this run could not delete.
procedure PutRecordBack;
begin
  PutFileBack(GRecordBefore);
  SaveLeftovers;
end;

// Will there be an install record after this run? When the first install into a folder fails, there is none.
function RecordStays: Boolean;
begin
  if not GInstallFailed then Result := True
  else if GRecordBefore.Path <> '' then Result := GRecordBefore.Existed
  else Result := GReplacing;
end;

// The log says it when something goes that an earlier run has left. Items has one on each line.
procedure SayDeleted(const Items: String);
var
  Item, Rest: String;
begin
  Rest := Items;
  while GRetries and (Rest <> '') do
  begin
    SplitOnce(Rest, #13#10, Item, Rest);
    LogLine('Deleted: ' + Item + ' (left from a previous update)');
  end;
end;

// The note about it on the last page.
function StaysForNow(const What, Error: String): String;
begin
  Result := ErrorLine(What + ' could not be deleted. ' + RetriesLater + '.', Error);
end;

function FolderName(const Distro, Path: String): String;
begin
  Result := Path;
  if Distro <> '' then Result := Path + ' (' + Distro + ')';
end;

function FolderStays(const Distro, Path: String): String;
begin
  Result := 'A folder that is no longer required could not be deleted: ' + FolderName(Distro, Path) + '. ' + RetriesLater + '.';
end;

// Windows gives the size and the times of a file in two halves.
function BothHalves(const High, Low: Longword): String;
var
  Number: Int64;
begin
  Number := High;
  Number := Number * 65536 * 65536 + Low;
  Result := IntToStr(Number);
end;

// Says which file it is: its size, and when it was written last. '' when there is none.
function FileStamp(const Path: String): String;
var
  Found: TFindRec;
begin
  Result := '';
  if not FindFirst(Path, Found) then Exit;
  FindClose(Found);
  Result := BothHalves(Found.SizeHigh, Found.SizeLow) + '-' + BothHalves(Found.LastWriteTime.dwHighDateTime, Found.LastWriteTime.dwLowDateTime);
end;

// Says which folder it is: when it was made, and in Linux its number too. '' when there is none. Problem is why nobody can say it.
function FolderStamp(const Distro, Path: String; var Problem: String): String;
var
  Found: TFindRec;
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  Problem := '';
  if Distro = '' then
  begin
    if not FindFirst(Path, Found) then Exit;
    FindClose(Found);
    Result := BothHalves(Found.CreationTime.dwHighDateTime, Found.CreationTime.dwLowDateTime);
  end
  else if not GDryRun then
  begin
    CaptureTool(ExpandConstant('{sys}\wsl.exe'),
      WslCommand(Distro, 'echo N8NFOLDER=$(stat -c %i-%W ' + LinuxQ(Path) + ' 2>/dev/null || echo none)'), Lines, Code);
    Result := WslValue(Lines, 'N8NFOLDER', '');
    if (Result = '') and (FirstNonEmpty(GCaptureErrors) <> '') then Lines := GCaptureErrors;
    if Result = '' then Problem := 'The folder could not be read' + ItSaid(Lines, Code);
    if Result = 'none' then Result := '';
  end;
end;

// Deletes a folder on Windows, or in this Linux distribution. Returns '', or why it is still there.
function DeleteDataFolder(const Distro, Path: String): String;
var
  Code: Integer;
begin
  Result := '';
  if Distro = '' then
  begin
    if GDryRun or DirExists(Path) then Result := DeletePaths([Path]);
    Exit;
  end;
  Code := RunTool(ExpandConstant('{sys}\wsl.exe'), WslCommand(Distro, 'chmod -R u+rwX ' + LinuxQ(Path) + ' 2>/dev/null; rm -rf ' + LinuxQ(Path)), '');
  if Code <> 0 then Result := ErrorOf('rm', Code);
end;

// While a backup is restored, the data can be from another n8n than the program is. The mark says from which one.
procedure DataIsFrom(const Version: String);
begin
  if (GMark.Restores = '') or (Version = '') or (Version = GMark.DataVersion) then Exit;
  GMark.DataVersion := Version;
  SaveMark('change_data_version', Version);
end;

// Puts the data of a backup back in the place where GData says. Until that is done, only a part of it can be there.
function PutBackupBack(const Backup: String): String;
var
  Version, State, ToDo: String;
begin
  State := 'The data could not be restored.';
  if Backup = GBackupToRestore then State := 'The backup could not be restored.';
  Version := GetIniString('backup', 'version', '', Backup + '\backup.ini');
  // An older n8n cannot open the data of a newer one, so until it is all there the newer one of the two counts.
  if IsOlder(GMark.DataVersion, Version) then DataIsFrom(Version);
  GMark.Aside := PlaceAside(GData, Backup);
  ForgetFolder(AppDir, GData.Distro, GMark.Aside);
  SaveMark('change_data', ExtractFileName(Backup));
  SaveMark('change_aside', GMark.Aside);
  Result := PutDataBack(State, GData, Backup, GMark.Aside, ToDo);
  if Result = '' then
  begin
    DataIsFrom(Version);
    SaveMark('change_data', '');
  end
  else
    Result := ErrorMessage(State, ToDo, Result);
end;

const
  ChangedDataGoes = 'Removing temporary data...';
  OldDataGoes = 'Removing the previous data (included in the backup)...';

// Deletes a folder where data was set aside, when what n8n needs is in its place. Title is what the window says meanwhile. Returns ''
// or what is left of it. The folder that a restore with another install option has in the record stays, see FinishMove.
function DeleteAside(const Dir, Title: String): String;
var
  Distro, ToDo, Problem, Stamp, Unknown: String;
begin
  Result := '';
  if (Dir = '') or (CompareText(Dir, GCutOff.FoundThere) = 0) then Exit;
  Distro := '';
  if Copy(Dir, 1, 1) = '/' then Distro := GData.Distro;
  if (Distro <> '') or GDryRun or DirExists(Dir) then Step(Title);
  repeat
    Problem := DeleteDataFolder(Distro, Dir);
  until (Problem = '') or (Distro <> '') or not InUseTryAgain('', [Dir], False, ToDo, Problem);
  SaveMark('change_aside', '');
  if Problem = '' then Exit;
  LogLine('Warning: ' + Problem);
  Stamp := FolderStamp(Distro, Dir, Unknown);
  if not RecordStays or ((Stamp = '') and not GDryRun) then
  begin
    // The next run could not know whether it is still this one.
    Result := 'A folder that is no longer required could not be deleted. Delete it manually: ' + FolderName(Distro, Dir);
    Exit;
  end;
  RememberLeftover(AppDir, 'folder|' + DistroInLine(Distro) + '|' + Stamp + '|' + PathForRecord(Dir));
  Result := FolderStays(Distro, Dir);
end;

// This data was set aside and is in no backup, so its folder stays. The last page says where it is, or the message when this run fails.
// Which is '' when it is only a part of the data.
procedure KeepAside(const Dir, Which: String);
var
  Note: String;
begin
  Note := Which + ' is not included in a backup and was kept in:';
  // (It can be the rest of the data from before, or the beginning of what was being put back.)
  if Which = '' then Note := 'The last restore was interrupted. The incomplete data was kept in:';
  Note := Note + #13#10 + PathInWords(GData, Dir);
  SayAtTheEnd(Note);
  if GKeptData <> '' then GKeptData := GKeptData + #13#10#13#10;
  GKeptData := GKeptData + Note;
end;

// The same for what was in the place of the data until now.
procedure KeepDataOfToday;
begin
  if GMark.Aside = '' then Exit;
  if GOnlyPart then KeepAside(GMark.Aside, '') else KeepAside(GMark.Aside, 'The previous data');
end;

// Has been set aside too: it goes when it is in a backup, or when there was nothing. Otherwise it stays. (Only a part of the data is in the
// backup from before the restore that was cut off.) Returns '' or what is left.
function RemoveDataOfToday: String;
begin
  Result := '';
  if (GBackupDir <> '') or (GOnlyPart and (GMark.Backup <> '')) or ((GDataBefore.Files = 0) and (GDataBefore.Problem = '')) then
    Result := DeleteAside(GMark.Aside, OldDataGoes)
  else
    KeepDataOfToday;
end;

// What an earlier run had set aside is in a backup, so it goes. Only a restore can have gone on without one.
procedure RemoveOldAside;
begin
  if GCutOff.Restores = '' then
    SayAtTheEnd(DeleteAside(GCutOff.Aside, ChangedDataGoes))
  else if (GCutOff.Backup <> '') and FileExists(BackupsDir(AppDir) + '\' + GCutOff.Backup + '\backup.ini') then
    SayAtTheEnd(DeleteAside(GCutOff.Aside, OldDataGoes))
  else if GCutOff.Aside <> '' then
    KeepAside(GCutOff.Aside, 'The data from before the last restore');
end;

procedure SayDataIsPutBack(const Backup: String);
begin
  SayAtTheEnd('The interrupted restore was completed first. The data is from the backup of ' + MadeOn(Backup) + '.');
end;

// The last run was cut off while it put the data back, so that is done first. Or it was cut off after that, and the changed data
// is still there. The result is True when the data is now as it is in the backup.
function FinishPuttingBack: Boolean;
var
  Backup, More: String;
begin
  Result := False;
  Backup := BackupsDir(AppDir) + '\' + GCutOff.DataFrom;
  if GCutOff.DataFrom = '' then
    RemoveOldAside
  else if FileExists(Backup + '\backup.ini') then
  begin
    RemoveOldAside;
    FailIf(PutBackupBack(Backup));
    SayDataIsPutBack(Backup);
    SayAtTheEnd(DeleteAside(GMark.Aside, ChangedDataGoes));
    GMark.Aside := '';
    Result := True;
  end
  else
  begin
    More := '';
    if GCutOff.Aside <> '' then More := ' Also check this folder: ' + GCutOff.Aside;
    SayAtTheEnd('The last restore was interrupted, and its backup no longer exists: ' + Backup + #13#10 + 'Data may be missing.' + More);
  end;
end;

// ---------------------------------------------------------------------------
// Restoring a backup
//
// Its n8n is brought first, then its settings, and its data comes last. So the data of today is not touched before the rest is there.
// Settings and data belong together: when a run is cut off between the two, the next one starts with both of them again, also when it
// is an update.
// ---------------------------------------------------------------------------

// The backup that the settings and the data of this install come from: the one that is chosen in the list. Or the one that was being
// restored when an earlier run was cut off, as what is there now can be half of each. '' when there is none, or when it is gone.
function BackupFor(const Dir: String): String;
var
  Cut: TMark;
begin
  Result := GRestoreFrom;
  if IsRestore then Exit;
  Result := '';
  Cut := ReadMark(Dir);
  if (Cut.Kind <> '') and (Cut.DataFrom <> '') and (Cut.Restores <> '') then Result := BackupsDir(Dir) + '\' + Cut.DataFrom;
  if (Result <> '') and not FileExists(Result + '\backup.ini') then Result := '';
end;

// Which n8n npm brings: the newest n8n v2, or the one of the backup.
function NpmSpec: String;
begin
  Result := N8nNpmSpec;
  if IsRestore then Result := 'n8n@' + GRestored.Version;
end;

// Its version: the number, or only "2" when the number is not known.
function NpmVersion: String;
begin
  Result := GNewestNpm;
  if Result = '' then Result := '2';
  if IsRestore then Result := GRestored.Version;
end;

// The same for the line "n8n version" of the summary.
function NpmVersionText: String;
begin
  Result := NpmVersion;
  if IsAllDigits(Result) then Result := VersionText(Result) + ' (the exact version could not be determined)';
end;

// The step before the settings of the backup are written.
procedure BeginRestoring;
begin
  if (GBackupToRestore <> '') and (GOldOption = '') then SaveMark('change_data', ExtractFileName(GBackupToRestore));
end;

function IsSamePlace(const A, B: TData): Boolean;
begin
  if A.Method = MethodDocker then
  begin
    Result := (A.Mount = B.Mount) and (PathInside(A.Target, A.Folder) = PathInside(B.Target, B.Folder));
    if A.Mount = 'bind' then Result := Result and IsSameFolder(A.Source, B.Source) else Result := Result and (A.Source = B.Source);
  end
  else if A.Method = MethodWsl then
    Result := A.Folder = B.Folder
  else
    Result := IsSameFolder(A.Folder, B.Folder);
end;

// Why a backup cannot be restored when its settings lead to another place, and what helps.
function InAnotherPlace(const There, Today: TData): String;
begin
  Result := 'The settings of this backup use a different data location: ' + AsSentence(DataInWords(There)) + ' Current location: ' +
    AsSentence(DataInWords(Today));
end;

function ChangeThatPlace(const From: String): String;
begin
  Result := 'Change the data location in the settings of the backup first:' + #13#10 + From;
end;

// Start n8n sets N8N_USER_FOLDER for the n8n in Linux itself, so somebody who moves the data does it in a line for N8N_EXTRA. The last
// one counts, so a line at the end brings the place of today back, whatever the settings of the backup say.
procedure KeepPlaceInLinux;
var
  Path, Line: String;
  Text: AnsiString;
begin
  Path := SettingsFile(AppDir);
  if not LoadStringFromFile(Path, Text) then Exit;
  Line := 'set "N8N_EXTRA=%N8N_EXTRA%export N8N_USER_FOLDER=' + LinuxQ(AboveData(GDataBefore)) + '; "';
  Insert('rem Added by Setup when a backup was restored. Keeps the data folder of this installation:', Text, NewLastLine(Text));
  Insert(Utf8Encode(Line), Text, NewLastLine(Text));
  SaveAsciiFile(Path, Text);
  LogLine('Added to n8n-env.cmd to keep the data folder: ' + Line);
end;

// Does n8n look for its data somewhere else now than before this run?
function IsMoved(const There: TData): Boolean;
begin
  Result := (GDataBefore.Folder <> '') and (There.Folder <> '') and not IsSamePlace(There, GDataBefore);
end;

// The settings are those of the backup now. With them n8n can look for its data in another folder than today, because somebody has moved
// it since that backup, or because the backup is from another computer. The data stays where it is today.
procedure KeepPlaceOfData;
var
  There: TData;
begin
  if GDryRun then
  begin
    // Test mode: the settings are not written, so what the backup says about itself has to do. /FAKEPLACE= is the folder that they name.
    There := GDataBefore;
    if (There.Folder = '') and (Cfg.Method = MethodWsl) then There := DataOf(AppDir, Cfg.Method);
    There.Database := GetIniString('backup', 'database', '', GBackupToRestore + '\backup.ini');
    There.Folder := Switch('FAKEPLACE', There.Folder);
    if HasPlain(AppDir) and not CopiesData(AppDir) then There.Container := GPlain.Name;             // it has been set aside
  end
  else
    There := DataOf(AppDir, Cfg.Method);
  if (Cfg.Method = MethodWsl) and IsMoved(There) then
  begin
    KeepPlaceInLinux;
    if GDryRun then There.Folder := GDataBefore.Folder else There := DataOf(AppDir, Cfg.Method);
  end;
  if There.Problem <> '' then
    Fail(ErrorMessage('The data location of this backup could not be determined.', '', There.Problem));
  if IsMoved(There) then
    Fail(InAnotherPlace(There, GDataBefore) + #13#10#13#10 + ChangeThatPlace(GBackupToRestore + '\settings'));
  GData := There;
end;

procedure RestoreElsewhere; forward;

// The step after that: the data of today makes room for the data of the backup.
procedure RestoreData;
begin
  if GBackupToRestore = '' then Exit;
  if GOldOption <> '' then
  begin
    RestoreElsewhere;
    Exit;
  end;
  KeepPlaceOfData;
  GNewRan := True;                     // from here on the n8n of today needs its own data back when something goes wrong
  FailIf(PutBackupBack(GBackupToRestore));
  SayAtTheEnd(RemoveDataOfToday);
  GMark.Aside := '';
  if not IsRestore then SayDataIsPutBack(GBackupToRestore);
end;

// ---------------------------------------------------------------------------
// The change begins
// ---------------------------------------------------------------------------

// Remembers every file of an install that can be changed. Settings is the folder where the ones from before are.
procedure RememberInstall(const Settings: String);
var
  Names: TArrayOfString;
  Found: TFindRec;
  I: Integer;
begin
  // The move to Docker can write a compose.override.yml.
  if KindOfChange = 'move' then RememberFile(AppDir + '\compose.override.yml', AppDir + '\compose.override.yml');
  // The first update of an n8n that Docker Compose did not make: none of these was there. After a cut-off they can be there already. One
  // that is taken over can come into a folder where an uninstall has left them.
  Names := ['.env', 'compose.yml', 'compose.override.yml', 'n8n-task-runners.json', 'searxng-settings.yml'];
  if HasPlain(AppDir) then
    for I := 0 to GetArrayLength(Names) - 1 do
      if GTakeOver then
        RememberFile(AppDir + '\' + Names[I], AppDir + '\' + Names[I])
      else
        RememberFile(AppDir + '\' + Names[I], '');
  Names := ['.env', 'compose.yml', 'n8n-task-runners.json', 'searxng-settings.yml', 'n8n-env.cmd', 'start-n8n.cmd', 'stop-n8n.cmd'];
  for I := 0 to GetArrayLength(Names) - 1 do
    RememberFile(AppDir + '\' + Names[I], Settings + '\' + Names[I]);
  Names := ['compose.new.yml', 'n8n-task-runners.new.json', 'searxng-settings.new.yml', 'README.txt', '.npmrc', 'package.json', 'bin\n8n.cmd'];
  for I := 0 to GetArrayLength(Names) - 1 do
    RememberFile(AppDir + '\' + Names[I], AppDir + '\' + Names[I]);
  // These are only the person's own, so nothing but a backup changes them.
  Names := OverrideNames;
  if GMark.Restores <> '' then
    for I := 0 to GetArrayLength(Names) - 1 do
      RememberFile(AppDir + '\' + Names[I], Settings + '\' + Names[I]);
  if FindFirst(AppDir + '\support\*.ps1', Found) then
    try
      repeat
        RememberFile(AppDir + '\support\' + Found.Name, AppDir + '\support\' + Found.Name);
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
  // The one that is there gets another name. When there is none, the new one goes again.
  if not FileExists(AppDir + '\package-lock.json') then
    RememberFile(AppDir + '\package-lock.json', AppDir + '\package-lock.json');
  // (When another install option takes this folder, it is remembered already. So it is when something of this run is in it by now.)
  if (GOldOption = '') and ((GRecordBefore.Path = '') or (CompareText(Settings, AppDir) <> 0)) then
    GRecordBefore := FileBefore(StateFile, Settings + '\n8n-installer.ini');
end;

// The install options where npm puts n8n for every program of the user, or of Linux.
function ByNpm: Boolean;
begin
  Result := (Cfg.Method = MethodGlobal) or (Cfg.Method = MethodWsl);
end;

// npm has brought the new n8n. From here on it can run and change the data.
procedure NpmBrought(const Version: String);
begin
  GNpmHas := Version;
  if GMark.Kind = '' then Exit;
  GMark.ToVersion := Version;
  SaveMark('change_to', Version);
end;

procedure SwitchOption; forward;

// The step in every install that comes when n8n has stopped. The data is backed up, and everything that is changed after that can go
// back. FromVersion is the n8n that is there, and ToVersion the one that comes. WasThere is False for a first install.
procedure BeginChange(const FromVersion, ToVersion: String; const WasThere: Boolean);
var
  Settings, OfData, OfOption: String;
  DataIsBack: Boolean;
begin
  if SwitchesOption(AppDir) then
  begin
    SwitchOption;
    Exit;
  end;
  // The backup is one of the version that the data is from. After a cut-off that is the new one, as soon as npm had brought it. (In the
  // middle of a restore it is written down.)
  OfData := FromVersion;
  if ByNpm and (GCutOff.ToVersion <> '') then OfData := GCutOff.ToVersion;
  if GCutOff.DataVersion <> '' then OfData := GCutOff.DataVersion;
  BackUpData(OfData, ToVersion);
  DataIsBack := False;
  if GBackupToRestore <> '' then
    RemoveOldAside                     // the data comes later, see RestoreData
  else
    DataIsBack := FinishPuttingBack;
  GDataBefore := GData;
  if not WasThere then Exit;
  GMark.Restores := ExtractFileName(GBackupToRestore);
  if GMark.Restores = '' then GMark.Restores := GCutOff.Restores;
  if GMark.Restores <> '' then GMark.DataVersion := OfData;
  GMark.FromVersion := FromVersion;
  GMark.ToVersion := ToVersion;
  GMark.Backup := ExtractFileName(GBackupDir);
  Settings := AppDir;
  if GCutOff.Kind <> '' then
  begin
    // What is there now is half of each. What has to come back is what was there before the first try.
    GMark.FromVersion := GCutOff.FromVersion;
    GMark.Backup := GCutOff.Backup;
    GMark.Container := GCutOff.Container;
    GMark.Restart := GCutOff.Restart;
    GSince := GBackupDir;
    GNewRan := not DataIsBack;
    if GNewRan and (ToVersion = '') then GMark.ToVersion := GCutOff.ToVersion;
    if (GMark.Backup <> '') and not FileExists(BackupsDir(AppDir) + '\' + GMark.Backup + '\backup.ini') then
    begin
      LogLine('Warning: The backup ' + GMark.Backup + ' no longer exists.');
      GMark.Backup := '';
    end;
    // The restore that was cut off had brought another install option back. So that backup does not belong in the place of this n8n.
    OfOption := '';
    if GMark.Backup <> '' then OfOption := OptionOfBackup(BackupsDir(AppDir) + '\' + GMark.Backup);
    if (OfOption <> '') and (OfOption <> Cfg.Method) then
    begin
      GOtherBackup := GMark.Backup;
      GMark.Backup := '';
    end;
    if GMark.Backup <> '' then Settings := BackupsDir(AppDir) + '\' + GMark.Backup + '\settings';
  end;
  RememberInstall(Settings);
  GMark.Kind := KindOfChange;
  GMark.Method := Cfg.Method;
  if Cfg.Method = MethodWsl then GMark.Distro := Cfg.WslDistro;
  // One that is taken over belongs to this folder from now on. When this run is cut off, the next one goes on with it.
  if GTakeOver then
  begin
    SaveMark('installer_version', '');
    SaveMark('method', Cfg.Method);
    SaveMark('docker_name', Cfg.DockerName);
    SaveMark('docker_volume', Cfg.DockerVolume);
    SaveMark('port', IntToStr(StrToIntDef(GPlain.Port, Cfg.Port)));
    SaveMark('lan', B2S(GPlain.Lan));
    SaveMark('n8n_version', FromVersion);
  end;
  SaveMark('change', GMark.Kind);
  SaveMark('change_method', GMark.Method);
  SaveMark('change_distro', GMark.Distro);
  SaveMark('change_from', GMark.FromVersion);
  SaveMark('change_to', GMark.ToVersion);
  if GOtherBackup <> '' then SaveMark('change_backup', GOtherBackup) else SaveMark('change_backup', GMark.Backup);
  SaveMark('change_restore', GMark.Restores);
  SaveMark('change_data_version', GMark.DataVersion);
end;

// The new n8n works, and everything about it is written down. What is left of the old one goes.
procedure RemoveOldDocker; forward;
procedure RemoveOldFolder; forward;
procedure RemoveOldGlobal; forward;
procedure WslRemoveCutOff; forward;
procedure EndChange;
var
  FirstTry: String;
begin
  WslRemoveCutOff;
  // (A container that was made with --rm cannot come back, so there is no mark for it. The copy of its data is written down.)
  if (GMark.Kind <> '') or (GCutOff.Kind <> '') or (GOldOption <> '') or (GMark.Place <> '') or CopiesData(AppDir) or
     (LoadState('change_place', '') + LoadState('change_volume', '') + LoadState('change_paused', '') <> '') then TakeMarkAway;
  if Cfg.Method = MethodDocker then RemoveOldDocker;
  if Cfg.Method = MethodFolder then RemoveOldFolder;                   // the files of an n8n that Setup did not install go too
  if Cfg.Method = MethodGlobal then RemoveOldGlobal;
  FirstTry := '';
  if GCutOff.Kind <> '' then FirstTry := GMark.Backup;
  if GOtherBackup <> '' then FirstTry := GOtherBackup;
  FinishBackup(FirstTry);
end;

// ---------------------------------------------------------------------------
// Why it goes back
// ---------------------------------------------------------------------------

type
  TWhyBack = record
    Known: Boolean;                    // the lines below say why. Otherwise something else went wrong, and GFailureText says what
    What: String;                      // what happened. '' when the person has chosen to roll back
    Said: String;                      // the rest of the message: what to do about it, and the error message of n8n or Docker
    AndThen: String;                   // what the person can do after the rollback
  end;

var
  GWhyBack: TWhyBack;
  GPortIsTaken: Boolean;               // another program has the port that n8n had, so the old n8n cannot start either

function N8nBefore: String;
begin
  Result := 'the previous version';
  if (GMark.FromVersion <> '') and (GMark.FromVersion <> GN8nVersion) then Result := N8nOf(GMark.FromVersion);
end;

// Does the new n8n take the place of another one? (One with another install option is not touched before the new one works.)
function TakesAPlace: Boolean;
begin
  Result := (GMark.Kind <> '') or (GOldOption <> '');
end;

// Does the old container still have all of its data? Then the new n8n has only worked with a copy of it.
function OldHasItsData: Boolean;
begin
  Result := CopiesData(AppDir) and (GDataBefore.DatabaseFile = '');
end;

// Can everything go back to how it was? Not when the new n8n may have changed the data, and there is no backup from before that.
function CanGoBack: Boolean;
begin
  Result := TakesAPlace and not GNothingBefore;
  if GMark.Kind = '' then Exit;
  if not Result or not GNewRan or (GMark.Kind = 'move') then Exit;                      // it has a copy of the data
  Result := OldHasItsData or (GMark.Backup <> '') or ((GCutOff.Kind = '') and (GDataBefore.Files = 0) and (GDataBefore.Problem = ''));
  // Another database is in no backup, and a newer n8n changes it when it starts. After an older one the n8n of today can still use it.
  if (GDataBefore.Database <> '') and (GData.Database <> '') and
     not (IsRestore and (IsOlder(GN8nVersion, GMark.FromVersion) or (GN8nVersion = GMark.FromVersion))) then
    Result := False;
end;

procedure FailToGoBack(const What, Said, AndThen: String);
begin
  GWhyBack.Known := True;
  GWhyBack.What := What;
  GWhyBack.Said := Said;
  GWhyBack.AndThen := AndThen;
  if What = '' then Fail('Rollback selected.');
  Fail(Trim(What + #13#10#13#10 + Said));
end;

// ---------------------------------------------------------------------------
// Going back
// ---------------------------------------------------------------------------

// What each install option brings for it. They return '' or what did not work.
function RemoveNewDocker: String; forward;
function StopFolderN8n: String; forward;
function StopGlobalN8n: String; forward;
function StopThisWslN8n: String; forward;
function PutDockerBack: String; forward;
function PutFolderBack: String; forward;
function RemoveNewFiles: String; forward;
function RemoveNewGlobal: String; forward;
function StartOldDocker: String; forward;
function StartOldHere: String; forward;
procedure StopNewDocker; forward;
procedure GoBackFromMove(var Title, Text: String); forward;

// Stops the new n8n.
function StopThisN8n: String;
var
  Ran: Boolean;
begin
  Ran := GN8nRan;                      // that is about the n8n from before
  if Cfg.Method = MethodDocker then
    Result := RemoveNewDocker
  else if Cfg.Method = MethodWsl then
    Result := StopThisWslN8n
  else if Cfg.Method = MethodGlobal then
    Result := StopGlobalN8n
  else
    Result := StopFolderN8n;
  GN8nRan := Ran;
end;

// Is there a Start n8n for the n8n from before? When somebody has installed it by hand there is none, and then its version has to do.
function HasStartBefore: Boolean;
begin
  Result := (Cfg.Method = MethodDocker) or ((LoadState('method', '') = Cfg.Method) and FileExists(StartScript(AppDir)));
end;

// For the user account and in Linux, npm puts the new n8n in the place of the old one. So npm has to bring the old one back too.
var
  GAlsoSay: String;                    // what the last message has to say too when Setup went back
  GOldStayed: Boolean;                 // npm has left the n8n from before where it was, and that one still tells its version

// Runs npm inside Linux.
function WslNpm(const Arguments: String): Integer; forward;
// The question about a step in Linux that needs the internet.
function WslRepeatStep(const State, ToDo, Error: String): Boolean; forward;
// The version that the n8n from before tells when it is asked now. '' when it does not start.
function GlobalVersionNow: String; forward;
function WslVersionNow: String; forward;
// nvm keeps an n8n for each version of Node.js. When the new one is in another place than the old one, it goes again.
procedure ClearNewPlace; forward;
procedure RemoveNewWsl; forward;

// npm installs this n8n, for every program of the user or of Linux. When that does not work, the person can let npm try it again: npm has
// repeated its downloads by itself by then. What is the start of the question about it. Returns the exit code of npm.
function NpmInstall(const Spec, More, What: String): Integer;
var
  Arguments: String;
  Again: Boolean;
begin
  // --allow-scripts lets npm run the one install script that gives n8n its database; npm 12 blocks it otherwise.
  Arguments := 'install -g ' + Spec + ' --allow-scripts=sqlite3' + More + ' --no-fund --no-audit --loglevel=http';
  repeat
    GQuiet := True;
    if Cfg.Method = MethodWsl then
      Result := WslNpm(Arguments)
    else
      Result := RunCmd('npm ' + Arguments, '');
    GQuiet := False;
    if Result = 0 then Exit;
    if Cfg.Method = MethodWsl then
      Again := WslRepeatStep(NpmEnded(What, Result), ResolveError, NpmSaid)
    else
      Again := RepeatStep(NpmEnded(What, Result), ResolveError, NpmSaid);
  until not Again;
end;

function VersionNow: String;
begin
  if Cfg.Method = MethodWsl then
    Result := WslVersionNow
  else
    Result := GlobalVersionNow;
end;

// It can still be in the files that npm keeps. Then it does not have to be downloaded again.
function NpmBringsOld: String;
var
  Code: Integer;
begin
  Result := 'The previous n8n version is unknown.';
  if GMark.FromVersion = '' then Exit;
  Code := NpmInstall('n8n@' + GMark.FromVersion, ' --prefer-offline', N8nOf(GMark.FromVersion) + ' could not be reinstalled');
  Result := '';
  if Code <> 0 then
    Result := 'npm could not reinstall ' + N8nOf(GMark.FromVersion) + ItSaid(NpmLines, Code);
end;

function PutNpmBack: String;
var
  Version: String;
begin
  Result := '';
  if Cfg.Method = MethodWsl then RemoveNewWsl;
  if Cfg.Method = MethodGlobal then ClearNewPlace;
  // When npm cannot install the new one, it puts the old one back itself. Whether it could do that, the old one says when it is asked.
  GOldStayed := False;
  if GNpmHas = '' then
  begin
    Version := VersionNow;
    GOldStayed := (Version <> '') and (Version = GMark.FromVersion);
  end;
  if GOldStayed or ((GNpmHas <> '') and (GNpmHas = GMark.FromVersion)) then Exit;
  Result := NpmBringsOld;
  if (Result = '') and not HasStartBefore and (VersionNow = '') then
    Result := N8nOf(GMark.FromVersion) + ' was reinstalled but does not start.';
end;

// After this the program of the n8n from before is there again. It does not run yet.
function PutProgramBack: String;
begin
  if Cfg.Method = MethodDocker then
    Result := PutDockerBack
  else if ByNpm then
    Result := PutNpmBack
  else
    Result := PutFolderBack;
end;

// Does the n8n from before start? In Docker it runs from then on.
function StartOld: String;
begin
  Step('Starting ' + N8nBefore + '...');
  if Cfg.Method = MethodDocker then
    Result := StartOldDocker
  else
    Result := StartOldHere;
  if (Result = '') or not GOldStayed then Exit;
  // It has told its version, but npm has left only a part of it, or it has got another Node.js. So npm installs it again.
  LogLine('Warning: ' + Result);
  GOldStayed := False;
  Step('Rolling back to ' + N8nBefore + '...');
  Result := NpmBringsOld;
  if Result = '' then Result := StartOld;
end;

// An update was cut off, and in this run npm could not bring the new n8n. When the one that is there works, all of it stays as it is, and
// the next run can finish it. Going back would take the data back to that day too. (When a restore was cut off, the one that is there can
// be older than the data, and then it cannot use that.)
function StaysUnfinished: Boolean;
var
  Version: String;
begin
  Result := ByNpm and (GCutOff.Kind <> '') and (GCutOff.DataFrom = '') and (GNpmHas = '');
  if not Result then Exit;
  Version := VersionNow;
  Result := (Version <> '') and not IsOlder(Version, GCutOff.DataVersion);
end;

// The title of the message after a failure.
function NotDone: String;
begin
  Result := 'Installation';
  if (GMark.Kind <> '') or HasInstall(AppDir) then
  begin
    if IsUpdate then Result := 'Update';
    if IsRepair then Result := 'Repair';
    if IsUpgrade then Result := 'Upgrade';
    if IsRestore then Result := 'Restore';
    if (GMark.Kind = 'move') or MovesToDocker(AppDir) then Result := 'Migration';
  end;
  if GCanceled then Result := Result + ' canceled' else Result := Result + ' failed';
end;

// Puts everything back as it was before this run. Title and Text are the message about it.
procedure GoBack(var Title, Text: String);
var
  Problem, Backup, Done, Complete, Again, Left, Kept: String;
begin
  if not GWhyBack.Known then
  begin
    // The first line says what went wrong. What to do about it and the error message come after it.
    SplitOnce(GFailureText, #13#10, GWhyBack.What, GWhyBack.Said);
    GWhyBack.What := Trim(GWhyBack.What);
    GWhyBack.Said := Trim(GWhyBack.Said);
  end;
  if GMark.Kind = 'move' then
  begin
    GoBackFromMove(Title, Text);
    Exit;
  end;
  Backup := '';
  Complete := '';
  if GMark.Backup <> '' then
  begin
    Backup := BackupsDir(AppDir) + '\' + GMark.Backup;
    Complete := #13#10#13#10 + 'All data is included in the backup:' + #13#10 + Backup;
  end;

  if Cfg.Method = MethodDocker then ConnectToDocker;
  if (Cfg.Method = MethodDocker) and not DockerReady then
  begin
    Title := NotDone;
    Text := 'Docker is no longer available. The rollback to ' + N8nBefore + ' could not be completed.' + #13#10#13#10 + DockerStatusText + Complete;
    Exit;
  end;
  if StaysUnfinished then
  begin
    Title := NotDone;
    Text := GWhyBack.What + #13#10#13#10 + WithSpace(WithSpace('The existing n8n installation was not changed.', StartAgain), StillNotFinished);
    if GWhyBack.Said <> '' then Text := Text + #13#10#13#10 + GWhyBack.Said;
    Exit;
  end;
  Title := NotDone;
  if not CanGoBack then
  begin
    if Cfg.Method = MethodDocker then StopNewDocker;
    KeepDataOfToday;                                                   // the backup is not all in its place
    Text := 'A rollback to ' + N8nBefore + ' is not possible because there is no backup of the data.';
    if (GCutOff.Kind <> '') and (GMark.Backup = '') and (GBackupDir <> '') then
      Text := 'A rollback to ' + N8nBefore + ' is not possible. The last ' + ChangeName(GCutOff.Kind) + ' was interrupted, and there is no backup from before it. ' +
        'The data from before this run is included in the backup:' + #13#10 + GBackupDir;
    // The one from before had another install option, and its backup brings that back too.
    if GOtherBackup <> '' then
      Text := 'An automatic rollback to ' + N8nBefore + ' is not possible because the last restore was interrupted. To roll back, run Setup again, ' +
        'select Restore a backup, then select the backup of ' + MadeOn(BackupsDir(AppDir) + '\' + GOtherBackup) + '.';
    if GNothingBefore then Text := 'The restore is incomplete. To complete it, run Setup again and select Restore a backup.';
    Text := Trim(GWhyBack.What + #13#10#13#10 + Text);
    if GKeptData <> '' then Text := Text + #13#10#13#10 + GKeptData;
    if GWhyBack.Said <> '' then Text := Text + #13#10#13#10 + GWhyBack.Said;
    Exit;
  end;

  Again := '';
  Left := '';
  Kept := '';
  GAlsoSay := '';
  Step('Rolling back to ' + N8nBefore + '...');
  try
    Problem := StopThisN8n;
    if Problem = '' then
    begin
      // From here on the settings are those of today again, and until their data is back too, the next run starts with both of them.
      if (GMark.Restores <> '') and GNewRan and not OldHasItsData then SaveMark('change_data', GMark.Backup);
      PutSettingsBack;
      PutFilesBack;
      if not GNewRan then SaveMark('change_data', '');
      Problem := PutProgramBack;
    end;
    if (Problem = '') and GNewRan and not OldHasItsData then
    begin
      // The old n8n is back, but its container can be another one than before.
      GData := GDataBefore;
      if Cfg.Method = MethodDocker then GData := DataOf(AppDir, Cfg.Method);
      // The backup did not get all in its place, so the data of today is still next to it.
      GAlsoSay := Trim(GAlsoSay + #13#10#13#10 + RemoveDataOfToday);
      if GData.Problem = '' then
        Problem := PutBackupBack(Backup)
      else
        Problem := ErrorMessage('The data could not be restored.', '', GData.Problem);
    end;
    if (Problem = '') and not GPortIsTaken and HasStartBefore then Problem := StartOld;
    if Problem = '' then
    begin
      Left := Trim(GAlsoSay + #13#10#13#10 + DeleteAside(GMark.Aside, ChangedDataGoes));
      Left := Trim(Left + #13#10#13#10 + GKeptData);
      PutRecordBack;
      PutPathBack;
      // The folder is a new one, so only the backup stays in it.
      if not GAppDirExisted and not GDryRun then Kept := EmptyNewFolder;
      // It was only tried. When it ran before, it runs again now.
      if (Cfg.Method <> MethodDocker) and not GPortIsTaken then Again := StartAgain;
      // That comes first, because deleting the new files takes a while.
      if Cfg.Method = MethodFolder then AddLine(Kept, RemoveNewFiles);
      if Cfg.Method = MethodGlobal then AddLine(Kept, RemoveNewGlobal);
      if Kept <> '' then
        Left := Trim(Left + #13#10#13#10 + 'The installed files were removed, except:' + #13#10 + Kept);
      if not GAppDirExisted and (GBackupDir <> '') then Left := Trim(Left + #13#10#13#10 + 'Backup: ' + GBackupDir);
    end;
  except
    Problem := AsSentence(GetExceptionMessage);
  end;

  if Problem <> '' then
  begin
    LogLine(Labeled(Problem));
    Text := Trim(GWhyBack.What + #13#10#13#10 + 'The rollback to ' + N8nBefore + ' failed.');
    if (Pos(#10, Problem) = 0) then Problem := Labeled(Problem);
    Text := Text + Complete + #13#10#13#10 + Problem;
    Exit;
  end;

  Done := WithSpace('Rolled back to ' + N8nBefore + '.', Again);
  if (GCutOff.Kind = '') or OldHasItsData then
    Done := Done + ' Settings and data are unchanged.'
  else
    Done := Done + ' The data was restored from the backup of ' + MadeOn(Backup) + '.';
  if (GCutOff.Kind <> '') and (GSince <> '') then Done := Done + ' Later changes are included in this backup:' + #13#10 + GSince;
  Text := Trim(GWhyBack.What + #13#10#13#10 + Done);
  if GWhyBack.AndThen <> '' then Text := Text + #13#10#13#10 + GWhyBack.AndThen;
  if GWhyBack.Said <> '' then Text := Text + #13#10#13#10 + GWhyBack.Said;
  Text := BeforeError(Text, Left);
  DeleteOldBackups(AppDir, 3);
end;
