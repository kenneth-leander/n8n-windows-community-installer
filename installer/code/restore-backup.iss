// ---------------------------------------------------------------------------
// restore-backup.iss - "Restore a backup": n8n goes back to the way it was
// ---------------------------------------------------------------------------

// What the first page says about going back to a backup. When it cannot be chosen Why is the reason and Help what to do about it.
// Otherwise Why is ''.
procedure RestoreParts(const Install: TInstall; var Info, Why, Help: String);
var
  Backups: TBackups;
  Distro, Tip: String;
  Number: Integer;
begin
  Info := '';
  Why := '';
  Help := '';
  Backups := ListBackups(Install.Dir);
  Number := GetArrayLength(Backups);
  if Number = 0 then
  begin
    Why := WithTip('No backup available.', 'A backup is created before every update.');
    Exit;
  end;
  // The n8n of today is stopped and backed up first. What to do about what is missing stands at Update n8n already. When its Linux distribution is gone,
  // nothing is left of it, and Setup installs the distribution again.
  Tip := 'The current installation is backed up first.';
  Distro := InstallRecord(Install.Dir, 'wsl_distro');
  if (Install.Method = MethodWsl) and DistroIsGone(Distro) then
  begin
    Tip := NameForWsl(Distro) + ' is installed in WSL2 first.';
    UnfinishedParts(Install, Why, Help);
  end
  else
    MissingParts(Install, Why, Help);
  Help := '';
  if Why <> '' then Exit;
  if Number = 1 then
    Info := '1 backup available. Created: '
  else
    Info := IntToStr(Number) + ' backups available. Latest: ';
  Info := WithTip(Info + MadeInWords(Backups[0].Made) + '.', 'Restores n8n, its settings and data. ' + Tip);
  Info := WithFirstNote(Info, Install.Method);
end;

// ---------------------------------------------------------------------------
// Page: which backup
// ---------------------------------------------------------------------------

var
  GBackupsOf: TInstall;           // the n8n that is chosen on the first page
  GBackups: TBackups;             // the ones in the list, in the same order
  LstBackups: TList;
  LblRestoreWhy, LblRestoreHelp: TNewStaticText;    // why the one that is chosen cannot be restored, or what to do first
  LblReplaced, LblOther, LblToday: TNewStaticText;
  GCanRestore: Boolean;           // the one that is chosen can be restored, as far as the page can tell
  GRestoreTimer: Longword;        // looks whether another one is chosen, or 0

function BackupDir(const B: TBackup): String;
begin
  Result := BackupsDir(GBackupsOf.Dir) + '\' + B.Name;
end;

// The install option that the n8n in this backup had.
function MethodOf(const B: TBackup): String;
begin
  Result := B.Method;
  if Result = '' then Result := InstallRecord(BackupDir(B) + '\settings', 'method');
  if Result = '' then Result := GBackupsOf.Method;
end;

// The folder with the record that says which Node.js the n8n of a user account has. It keeps the one of today, and one that comes back from
// another install option gets the one from then.
function NodeRecordOf(const B: TBackup): String;
begin
  Result := GBackupsOf.Dir;
  if GBackupsOf.Method <> MethodGlobal then Result := BackupDir(B) + '\settings';
end;

// The folder with the record of the Linux distribution, in the same way.
function DistroRecordOf(const B: TBackup): String;
begin
  Result := GBackupsOf.Dir;
  if GBackupsOf.Method <> MethodWsl then Result := BackupDir(B) + '\settings';
end;

// The Linux distribution that this backup needs and that is not there, or ''. The one that has no Linux user yet counts too.
function MissingDistroOf(const B: TBackup): String;
var
  Distro: String;
begin
  Result := '';
  if (MethodOf(B) <> MethodWsl) or ((GWslProblem <> 'none') and (GWslProblem <> 'missing')) then Exit;
  Distro := InstallRecord(DistroRecordOf(B), 'wsl_distro');
  if (WslHas(Distro) or WslHas(NameForWsl(Distro))) and (NameForWsl(Distro) <> GHalfDistro) then Exit;
  Result := Distro;
end;

// The version that n8n gets with this backup. Without one in the backup it stays what it is: an older n8n can fail on data that a newer
// one has changed.
function VersionOf(const B: TBackup): String;
begin
  Result := B.Version;
  if Result = '' then Result := GBackupsOf.Have;
end;

// What this backup was made before: Update to version 2.50.17.
function BeforeWhat(const B: TBackup): String;
var
  Link: String;
begin
  Result := 'Unknown';
  if B.Before = '' then Exit;
  Result := ChangeName(B.Before);
  Result := Uppercase(Copy(Result, 1, 1)) + Copy(Result, 2, Length(Result));
  Link := '';
  if (B.Before = 'update') or (B.Before = 'upgrade') then Link := ' to ';
  if (B.Before = 'install') or (B.Before = 'restore') then Link := ' of ';
  if (B.ToVersion <> '') and (Link <> '') then Result := Result + Link + VersionText(B.ToVersion);
  if B.Other then Result := Result + ' (replaced installation)';
end;

function CellsOf(const B: TBackup): TArrayOfString;
var
  Version: String;
begin
  Version := B.Version;
  if Version = '' then Version := 'Unknown';
  // (Less than one MB counts as one.)
  Result := [MadeInWords(B.Made), Version, IntToStr((B.Bytes + 1048575) div 1048576) + ' MB', BeforeWhat(B)];
end;

// The other n8n that this backup replaces when it is restored.
function ReplacedByBackup(const B: TBackup): TReplaced;
begin
  Result := ReplacedBy(GBackupsOf.Dir, MethodOf(B), InstallRecord(BackupDir(B) + '\settings', 'wsl_distro'));
end;

// A backup brings back the install option that its n8n had, so what that one needs has to be here. When something is missing Why says
// what, and Help what to do about it.
procedure NeedsParts(const B: TBackup; var Why, Help: String);
var
  Method, Distro: String;
  Cut: TMark;
  Other: TReplaced;
begin
  Why := '';
  Help := '';
  Method := MethodOf(B);
  if Method <> GBackupsOf.Method then
  begin
    // What is there now is half of each n8n, so that comes first.
    Cut := ReadMark(GBackupsOf.Dir);
    if (Cut.Kind <> '') and (Cut.Kind <> 'restore') and (Cut.Kind <> 'move') then
    begin
      Why := 'The last ' + ChangeName(Cut.Kind) + ' was interrupted and must be completed first.';
      Help := WithTip('Click Back to complete it.', 'This backup uses a different install option: ' + MethodTitle(Method) + '.');
      Exit;
    end;
  end;
  if Method = MethodDocker then
  begin
    DockerWhyParts(WhereRestore, Why, Help);
  end
  else if Method = MethodGlobal then
  begin
    GlobalWhyParts(WhereRestore, NodeRecordOf(B), Why, Help);
  end
  else if Method = MethodWsl then
  begin
    WslWhyParts(WhereRestore, Why, Help);
    Distro := MissingDistroOf(B);
    if (Why = '') and (Distro <> '') then
    begin
      if not GSystemKnown then
      begin
        ShowBusy(True);
        try
          DetectSystem;
        finally
          ShowBusy(False);
        end;
      end;
      if not CanInstallDistro then
      begin
        Why := NotInWsl(Distro);
        Help := UpdateForDistro;
        if WslObstacle <> '' then ObstacleParts(WslObstacle, 'WSL2', Why, Help);
      end;
    end;
  end;
  if Why <> '' then
  begin
    Why := 'This backup uses the install option "' + MethodTitle(Method) + '". ' + Why;
    Exit;
  end;
  // Another n8n can be in the place of this one. (In Linux, only CheckBeforeInstall sees one that somebody has installed with npm.)
  Other := ReplacedByBackup(B);
  ReplacedWhyParts(Other, Why, Help);
  if (Why = '') and (Other.Method = MethodGlobal) and not SomebodyIsThere then
  begin
    Why := 'Another npm global install exists for this user account and would be replaced by this backup.';
    Help := WithRecheck('Uninstall it first, then #RECHECK#.', WhereRestore);
  end;
end;

// What the page says about a backup. Can it be restored? When not, Why is the reason and Help what to do about it. Otherwise Replaced
// says what is going to change, and Why and Help can say what to do first.
function BackupParts(const B: TBackup; var Why, Help, Replaced: String): Boolean;
var
  Version, Line, Option: String;
begin
  Result := False;
  Replaced := '';
  Version := VersionOf(B);
  Line := ' the line "version=" in ' + BackupDir(B) + '\backup.ini.';
  NeedsParts(B, Why, Help);
  if not FileExists(BackupDir(B) + '\data.tar') then
  begin
    Why := 'The backup is incomplete: data.tar is missing.';
    Help := 'Select a different backup.';
  end
  else if Version = '' then
  begin
    Why := 'The n8n version of this backup is unknown, and the installed version could not be determined.';
    Help := 'Enter the version in' + Line;
  end
  else if not IsTagSafe(Version) then
  begin
    Why := 'The backup contains an invalid n8n version: "' + Version + '".';
    Help := 'Correct' + Line;
  end;
  if Why <> '' then Exit;

  Result := True;
  if B.Database <> '' then
  begin
    Why := 'The backup does not include the ' + B.Database + ' database.';
    Help := 'Stop n8n and restore the database separately first.';
  end;
  // A backup from before a move brings the install option from then back too.
  Option := '';
  if MethodOf(B) <> GBackupsOf.Method then Option := ' with the install option "' + MethodTitle(MethodOf(B)) + '"';
  Replaced := 'Installs ' + N8nOf(Version) + Option + '. ' + WhatIsIn(B) + ' are replaced.';
  if B.Version = '' then
    Replaced := Replaced + ' The backup does not specify the n8n version, so the installed version is used.';
  if B.Database = '' then
    Replaced := Replaced + ' Changes made after ' + MadeInWords(B.Made) + ' are not included.';
  if MethodOf(B) = MethodGlobal then Replaced := JoinText(Replaced, NodeChange(NodeRecordOf(B)));
  if MissingDistroOf(B) <> '' then Replaced := JoinText(Replaced, NameForWsl(MissingDistroOf(B)) + ' is installed in WSL2 first.');
  Replaced := WithFirstNote(Replaced, MethodOf(B));
end;

// The page in the log: (o) is the backup that is chosen.
procedure LogRestorePage;
var
  Mark: String;
  I: Integer;
begin
  FileLog('The page "' + PageRestore.Caption + '": ' + PageRestore.Description);
  FileLog('  ' + StringJoin(' | ', LstBackups.Heads));
  for I := 0 to GetArrayLength(GBackups) - 1 do
  begin
    Mark := '( ) ';
    if SelectedRow(LstBackups) = I then Mark := '(o) ';
    FileLog('  ' + Mark + StringJoin(' | ', CellsOf(GBackups[I])));
  end;
  if LblRestoreWhy.Visible then FileLog('  ' + JoinText(LblRestoreWhy.Caption, LblRestoreHelp.Caption));
  if LblRestoreWhy.Visible then LogTips(LblRestoreWhy, LblRestoreHelp);
  if LblReplaced.Visible then FileLog('  ' + LblReplaced.Caption);
  if LblReplaced.Visible then LogTips(LblReplaced, nil);
  if LblOther.Visible then FileLog('  ' + LblOther.Caption);
  if LblToday.Visible then FileLog('  ' + LblToday.Caption);
end;

// Fills in the texts below the list, about the backup that is chosen.
procedure RefreshRestorePage;
var
  Why, Help, Replaced, Other, Today: String;
  Row, Bottom: Integer;
begin
  Row := SelectedRow(LstBackups);
  GRestoreFrom := '';
  if Row >= 0 then
  begin
    GRestoreFrom := BackupDir(GBackups[Row]);
    GCanRestore := BackupParts(GBackups[Row], Why, Help, Replaced);
  end
  else
  begin
    // Somebody has deleted them since the first page was filled in.
    GCanRestore := False;
    RestoreParts(GBackupsOf, Today, Why, Help);
    Replaced := '';
  end;
  Other := '';
  if GCanRestore then Other := ReplacedLine(ReplacedByBackup(GBackups[Row]), True);
  Today := '';
  if GCanRestore and not ((GBackupsOf.Method = MethodWsl) and DistroIsGone(InstallRecord(GBackupsOf.Dir, 'wsl_distro'))) then
  begin
    Today := 'The current installation is backed up first.';
    if not S2B(Switch('BACKUP', '1')) then Today := 'The current installation is not backed up (/BACKUP=0).';
  end;

  SetReason(LblRestoreWhy, LblRestoreHelp, Why, Help);
  SetText(LblReplaced, Replaced);
  SetText(LblOther, Other);
  SetText(LblToday, Today);
  Bottom := Below(LstBackups.Box, 2);
  Bottom := PlaceText(LblRestoreWhy, True, 8, Bottom);
  Bottom := PlaceText(LblRestoreHelp, True, 0, Bottom);
  Bottom := PlaceText(LblReplaced, True, 8, Bottom);
  Bottom := PlaceText(LblOther, True, 8, Bottom);
  Bottom := PlaceText(LblToday, True, 8, Bottom);
  MakeRoom(PageRestore, Bottom);
  LogNoRoom(PageRestore, Bottom);
  PlaceTips;
  if not WizardSilent then WizardForm.NextButton.Enabled := GCanRestore;
  LogRestorePage;
end;

procedure StopRestoreTimer;
begin
  if GRestoreTimer <> 0 then KillTimer(0, GRestoreTimer);
  GRestoreTimer := 0;
end;

// Windows calls this 10 times a second while the page is open.
procedure OnRestoreTimer(Wnd, Msg, Id, Time: Longword);
begin
  if GRestoreTimer = 0 then Exit;
  try
    if WizardForm.CurPageID <> PageRestore.ID then
      StopRestoreTimer
    else if ListChanged(LstBackups) then
      RefreshRestorePage;
  except
    StopRestoreTimer;
    ShowExceptionMessage;
  end;
end;

procedure StartRestoreTimer;
begin
  if GRestoreTimer = 0 then GRestoreTimer := SetTimer(0, 0, 100, CreateCallback(@OnRestoreTimer));
end;

// Fills in the list. The backup that was chosen before stays chosen. The first time it is the one that the last run was cut off with, and
// otherwise the newest.
procedure RestorePageActivate(Sender: TWizardPage);
var
  Wanted: String;
  I, Row: Integer;
begin
  GBackupsOf := GInstalls[CbxInstalls.ItemIndex];
  Wanted := ExtractFileName(GRestoreFrom);
  if ExtractFileDir(GRestoreFrom) <> BackupsDir(GBackupsOf.Dir) then Wanted := InstallRecord(GBackupsOf.Dir, 'change_restore');
  GBackups := ListBackups(GBackupsOf.Dir);
  ClearRows(LstBackups);
  Row := 0;
  for I := 0 to GetArrayLength(GBackups) - 1 do
  begin
    AddRow(LstBackups, CellsOf(GBackups[I]));
    if CompareText(GBackups[I].Name, Wanted) = 0 then Row := I;
  end;
  // Test hook: with /DRYRUN, /FAKEROW=2 stands for a person who chooses the second one.
  if GDryRun then Row := StrToIntDef(Switch('FAKEROW', ''), Row + 1) - 1;
  if GetArrayLength(GBackups) > 0 then SelectRow(LstBackups, Row);
  RefreshRestorePage;
  if WizardSilent then Exit;
  WizardForm.ActiveControl := LstBackups.Box;
  StartRestoreTimer;
end;

// Reads the backup through before anything is done with it: it can have been copied from another computer, and not all of it. Then the
// pages that are not shown are filled in, as for an update (see SettingsFor).
function RestorePageNext(Sender: TWizardPage): Boolean;
var
  B: TBackup;
  Problem: String;
  Files: Integer;
  Bytes: Int64;
  HasDatabase: Boolean;
begin
  Result := False;
  if not GCanRestore then Exit;                          // a silent run comes here too
  B := GBackups[SelectedRow(LstBackups)];
  StopRestoreTimer;
  ShowBusy(True);
  try
    Problem := ReadTar(BackupDir(B) + '\data.tar', '', Files, Bytes, HasDatabase);
  except
    Problem := GetExceptionMessage;
  end;
  ShowBusy(False);
  if Problem <> '' then
  begin
    Complain(ErrorMessage('The backup cannot be restored. No changes were made.', 'Select a different backup.', Problem));
    if not WizardSilent then StartRestoreTimer;
    Exit;
  end;
  GRestored := B;
  GRestored.Version := VersionOf(B);
  GRestored.Method := MethodOf(B);
  PutBackPages;
  KeepPages;
  ChooseMethod(GRestored.Method);
  Result := (GetArrayLength(MissingComponents) > 0) or FinishChoice;
  if not Result and not WizardSilent then StartRestoreTimer;
end;

procedure BuildRestorePage;
var
  Page: TWizardPage;
begin
  Page := CreateCustomPage(PageMode.ID, 'Select Backup', 'n8n, its settings and data are restored from the selected backup.');
  PageRestore := Page;
  // There is room for four rows and a half, so that somebody who has copied more of them in sees that the list goes on.
  LstBackups := NewList(Page, 0, RowHeight * 11 div 2 + ScaleY(4), ['Date', 'n8n version', 'Size', 'Created before'], [165, 85, -80, 0]);
  LblRestoreWhy := NewWhy(Page, 0);
  LblRestoreHelp := NewHelp(Page, 0);
  LblReplaced := NewHelp(Page, 0);
  LblOther := NewHelp(Page, 0);
  LblToday := NewHelp(Page, 0);
  if WizardSilent then Exit;                             // SilentPreflight calls these two then
  Page.OnActivate := @RestorePageActivate;
  Page.OnNextButtonClick := @RestorePageNext;
end;
