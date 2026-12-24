// ---------------------------------------------------------------------------
// update-setup.iss - the newest Setup, and the one for "Update n8n" in the Start menu
//
// When there is a newer Setup, the button on the first page downloads it and verifies its checksum. Then this Setup closes, and the new one starts
// with the same switches.
// "Update n8n" in the Start menu starts a copy of Setup with /UPDATE="<folder of the n8n>". That n8n is selected on the first page then, and
// a newer Setup is downloaded without a click. The copy is not in the folder of n8n: a program that runs would hold up an update and the uninstaller.
// ---------------------------------------------------------------------------

function CopyFileW(Path, NewPath: String; FailIfExists: BOOL): BOOL;
  external 'CopyFileW@kernel32.dll stdcall';

const
  NotUpdated = 'The installer could not be updated.';

var
  GNewSetup: String;          // the newer Setup, which starts when this one has ended
  GSetupKept: Boolean;        // the copy is there

function SetupFolder: String;
begin
  Result := ExpandConstant('{localappdata}\n8n-installer');
end;

// The copy, one for all n8n of the user.
function KeptSetup(Param: String): String;
begin
  Result := SetupFolder + '\n8n-Windows-Community-Installer.exe';
end;

function SetupIsKept: Boolean;
begin
  Result := GSetupKept;
end;

// Returns '' or why the file could not be copied, in the words of Windows.
function CopySetup(const Source, Target: String): String;
begin
  Result := '';
  if GDryRun then
  begin
    LogLine('(dry run) would copy ' + Source + ' to ' + Target);
    Exit;
  end;
  ForceDirectories(ExtractFileDir(Target));
  if not CopyFileW(Source, Target, False) then
    Result := 'Could not write to ' + Target + '. ' + AsSentence(SysErrorMessage(DLLGetLastError));
end;

// The newer ones that were downloaded, but not the one that is running. (The uninstaller does not know this constant.)
function DownloadedSetups: TArrayOfString;
var
  Names: TArrayOfString;
  Own: String;
  I, N: Integer;
begin
  N := 0;
  SetArrayLength(Result, 0);
  Own := '';
  if not IsUninstaller then Own := Lowercase(ExpandConstant('{srcexe}'));
  Names := NamesIn(SetupFolder);
  for I := 0 to GetArrayLength(Names) - 1 do
    if WildcardMatch(Lowercase(Names[I]), 'n8n-windows-community-installer-*.exe') and (Lowercase(SetupFolder + '\' + Names[I]) <> Own) then
    begin
      SetArrayLength(Result, N + 1);
      Result[N] := SetupFolder + '\' + Names[I];
      N := N + 1;
    end;
end;

// Whether there is another n8n of this installer than the one in this folder, also when it is on a drive that is not connected.
function HasN8nBut(const Dir: String): Boolean;
var
  Found, NotFound: TInstalls;
  I: Integer;
begin
  Result := False;
  Found := ListInstalls(NotFound);
  for I := 0 to GetArrayLength(Found) - 1 do
    if CompareText(Found[I].Dir, Dir) <> 0 then Result := True;
  for I := 0 to GetArrayLength(NotFound) - 1 do
    if CompareText(NotFound[I].Dir, Dir) <> 0 then Result := True;
end;

// Keeps a copy of this Setup, unless the one that is there is newer.
procedure KeepSetup;
var
  Own, Problem: String;
  Version, Kept: Int64;
begin
  Own := ExpandConstant('{srcexe}');
  Problem := '';
  if (CompareText(Own, KeptSetup('')) <> 0) and
     not (GetPackedVersion(KeptSetup(''), Kept) and GetPackedVersion(Own, Version) and (ComparePackedVersion(Kept, Version) > 0)) then
    Problem := CopySetup(Own, KeptSetup(''));
  GSetupKept := Problem = '';
  if not GSetupKept then
    LogLine('Warning: ' + ErrorLine('Setup could not be copied. "Update n8n" in the Start menu opens the instructions instead.', Problem));
end;

// Deletes it together with the last n8n, and also what was downloaded. Dir is the folder of the n8n that is removed. Returns '' or what is left.
function DeleteKeptSetup(const Dir: String): String;
var
  Paths: TArrayOfString;
  N: Integer;
begin
  Result := '';
  if HasN8nBut(Dir) then Exit;
  Paths := DownloadedSetups;
  N := GetArrayLength(Paths);
  if GDryRun or FileExists(KeptSetup('')) then
  begin
    SetArrayLength(Paths, N + 1);
    Paths[N] := KeptSetup('');
  end;
  Result := DeletePaths(Paths);
end;

// Whether an n8n was in this folder, and the folder is not there any more. The first page offers to select where it is now.
function IsMissing(const Dir: String): Boolean;
var
  Found, NotFound: TInstalls;
  I: Integer;
begin
  Result := False;
  Found := ListInstalls(NotFound);
  for I := 0 to GetArrayLength(NotFound) - 1 do
    if CompareText(NotFound[I].Dir, Dir) = 0 then Result := True;
end;

// At every start: deletes the ones that were downloaded, and reads which n8n "Update n8n" in the Start menu has asked for.
procedure ReadUpdateSwitch;
var
  Paths: TArrayOfString;
  Dir, Left: String;
begin
  Paths := DownloadedSetups;
  if not GDryRun and (GetArrayLength(Paths) > 0) then Left := DeletePaths(Paths);         // (what is left is in the log)
  Dir := CutBackslash(Switch('UPDATE', ''));
  if Dir = '' then Exit;
  if not HasInstall(Dir) then
  begin
    FileLog('There is no installation in ' + Dir + '.');
    if not IsMissing(Dir) then Exit;
  end;
  GUpdateDir := Dir;
  if GLastChoices <> '' then Exit;                         // Setup goes on where it was before Windows was restarted
  GUpdateAsked := True;
  GSkipsWelcome := True;
end;

// Whether the newer Setup is downloaded without a click: only once, and not by the one that has just been downloaded.
// Test mode: /FAKECLICK="Update installer" is a click on the button.
function UpdatesAtOnce: Boolean;
begin
  Result := GUpdateAsked and SomebodyIsThere and not SwitchGiven('WAITFOREXIT');
  if GDryRun and WizardSilent and (Switch('FAKECLICK', '') = 'Update installer') then Result := True;
  Result := Result and BtnDownload.Visible and (GInstallerAddress <> '');
  GUpdateAsked := False;
end;

// While Setup downloads, only Cancel works.
procedure LockModePage(const Lock: Boolean);
begin
  if WizardSilent then Exit;
  if Lock then WizardForm.ActiveControl := WizardForm.CancelButton;
  PageMode.Surface.Enabled := not Lock;
  BtnDownload.Enabled := not Lock;
  BtnModeRecheck.Enabled := not Lock;
  WizardForm.BackButton.Enabled := not Lock;
  SetNextButton;
  if WizardForm.NextButton.Enabled then WizardForm.ActiveControl := WizardForm.NextButton;
end;

// Downloads the newer Setup, and closes this one. When that fails or the user cancels it, the page works as before.
procedure UpdateSetup;
var
  Name, Source, Target, State, ToDo, Error: String;
  Canceled: Boolean;
begin
  Name := 'n8n-Windows-Community-Installer-' + GInstallerNewest + '.exe';
  Target := SetupFolder + '\' + Name;
  Error := '';
  GDownloadProblem := '';
  GNotUpdated := False;
  GSetupDownload := 'Downloading...';
  RefreshModePage;
  GCancelWait := False;
  GBusy := True;
  GPageWorks := True;
  OfferCancel(True, '');
  LockModePage(True);
  Step('Downloading the latest installer...');
  try
    Source := Download(GInstallerAddress, Name, GInstallerSha256);
    if Source <> '' then Error := CopySetup(Source, Target);
  except
    SplitMessage(GetExceptionMessage, State, ToDo, Error);
    if Error = '' then Error := State;
  end;
  Canceled := GCancelWait;
  GCancelWait := False;
  GSetupDownload := '';
  OfferCancel(False, '');
  GPageWorks := False;
  EndSteps;

  if (Error = '') and not Canceled then
  begin
    GNewSetup := Target;
    GClosing := True;
    if not WizardSilent then WizardForm.Close;
    Exit;
  end;
  if Canceled then
    FileLog('Canceled.')
  else
  begin
    GNotUpdated := True;
    GDownloadProblem := WithError('Click Update installer to try again, or download it from {#AppUrl}/releases/latest.', Error);
  end;
  LockModePage(False);
  RefreshModePage;
  LogModePage;
end;

// The last thing that Setup does. The new one waits until this one has ended, see InitializeSetup.
procedure StartNewSetup;
var
  Params, P: String;
  I, Code: Integer;
begin
  if GNewSetup = '' then Exit;
  Params := '';
  for I := 1 to SwitchCount do
  begin
    P := SwitchAt(I);
    if not IsOwnSwitch(P) then Params := Params + Q(P) + ' ';
  end;
  Params := Params + '/WAITFOREXIT';
  if GDryRun then
  begin
    FileLog('(dry run) would start ' + GNewSetup + ' ' + Params);
    Exit;
  end;
  FileLog('Starting ' + GNewSetup + ' ' + Params);
  if Exec(GNewSetup, Params, '', SW_SHOWNORMAL, ewNoWait, Code) then Exit;
  P := ErrorMessage(NotUpdated, 'Download it from {#AppUrl}/releases/latest.', AsSentence(ReplaceAll(SysErrorMessage(Code), '%1', GNewSetup)));
  FileLog('Message: ' + P);
  MsgBox(BreakLongWords(P), mbError, MB_OK);
end;
