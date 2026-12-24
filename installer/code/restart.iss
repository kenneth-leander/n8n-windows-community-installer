// ---------------------------------------------------------------------------
// restart.iss - goes on with the installation after Windows has been restarted
//
// WSL2 requires a restart after it has been installed. Setup writes down what was
// chosen, and Windows starts it again when the user signs in. Then it makes the same
// choices by itself, and goes on with the page "Required Components". (The Run key
// does that, because Windows does not carry out RunOnce for a standard account.)
// ---------------------------------------------------------------------------

const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  RunName = 'n8n Windows Community Installer';
  LongestRun = 260;           // Windows does not start a longer line

var
  GRestartNeeded: Boolean;    // Windows has to be restarted first: WSL2 has been installed, or it does not respond
  GWslStuck: String;          // why WSL2 could not be restarted, or '' when it has been installed
  GLastChoices: String;       // the file with the choices of the last time, or ''
  GGoOnTimer: Longword;       // makes them, or 0

procedure GetSystemTimeAsFileTime(var Now: TFileTime);
  external 'GetSystemTimeAsFileTime@kernel32.dll stdcall';

function ChoicesFile: String;
begin
  Result := ExpandConstant('{localappdata}\n8n-installer\continue.ini');
end;

// The time in seconds, for everywhere in the world and without daylight saving time.
function SecondsNow: Int64;
var
  Now: TFileTime;
begin
  GetSystemTimeAsFileTime(Now);
  Result := Now.dwHighDateTime;
  Result := (Result * 65536 * 65536 + Now.dwLowDateTime) div 10000000;
end;

function Remember(const Key, Value: String): Boolean;
begin
  Result := True;
  if GDryRun then
    FileLog('  (dry run) continue.ini: ' + Key + '=' + Value)
  else
    Result := SetIniString('choices', Key, PathForRecord(Value), ChoicesFile);
end;

function LastChoice(const Key: String): String;
begin
  Result := PathFromRecord(GetIniString('choices', Key, '', GLastChoices));
end;

// Nothing goes on any more: the choices are carried out now, or others are.
procedure ForgetChoices;
begin
  if GDryRun or WizardSilent then Exit;
  RegDeleteValue(HKCU, RunKey, RunName);
  DeleteFile(ChoicesFile);
end;

// Writes down what was chosen, and has Windows start Setup when the user signs in. False when the user has to do that.
function RememberChoices: Boolean;
var
  Line, P: String;
  I, N: Integer;
begin
  if not GDryRun then DeleteFile(ChoicesFile);
  Result := Remember('mode', ModeChoice) and Remember('method', ChosenMethod);
  if Result and (GWslStuck = '') then Result := Remember('installed', IntToStr(SecondsNow));
  if Result and ChangesExisting then Result := Remember('folder', GInstalls[CbxInstalls.ItemIndex].Dir);
  if Result and IsRestore then Result := Remember('backup', GRestored.Name);
  // The switches that Setup was started with. (/CONTINUE comes again.)
  N := 0;
  for I := 1 to SwitchCount do
  begin
    P := SwitchAt(I);
    if not Result or (Copy(P, 1, 1) <> '/') or IsOwnSwitch(P) then Continue;
    N := N + 1;
    Result := Remember('switch' + IntToStr(N), P);
  end;
  if not Result then FileLog('Warning: ' + ChoicesFile + ' could not be written.');

  Line := Q(ExpandConstant('{srcexe}')) + ' /CONTINUE';
  if GDryRun then
    FileLog('  (dry run) at the next sign-in: ' + Line)
  else if Result and (Length(Line) <= LongestRun) then
    Result := RegWriteStringValue(HKCU, RunKey, RunName, Line)
  else
    Result := False;
end;

// Asks for the restart. Setup closes then, also after No: it goes on after the next restart. Returns '' or why Windows could not be restarted.
function AskToRestart: String;
var
  Why, Later: String;
  Code: Integer;
begin
  Result := '';
  Why := 'WSL2 has been installed. A restart of Windows is required to complete the installation.';
  if GWslStuck <> '' then
    Why := 'WSL2 could not be restarted. A restart of Windows is required to continue the installation.' + #13#10#13#10 + Labeled(GWslStuck);
  Later := 'After the restart, run Setup again to continue.';
  if RememberChoices then Later := 'After the restart, Setup continues when you sign in.';
  if AskYesNo(Why + #13#10#13#10 + 'Save your work and close all programs first. ' + Later + #13#10#13#10 + 'Do you want to restart Windows now?', False) then
  begin
    // Without /f, so that a program with unsaved work can hold it up.
    Code := RunTool(ExpandConstant('{sys}\shutdown.exe'), '/r /t 0', '');
    if Code <> 0 then Result := ErrorMessage('Windows could not be restarted.', 'Restart Windows to continue the installation.', ErrorOf('shutdown.exe', Code));
  end;
  if (Result <> '') or WizardSilent then Exit;
  GClosing := True;
  WizardForm.Close;
end;

// At the start of Setup: are there choices from before a restart? As long as Windows has not been restarted, they stay for later, and the page
// "Required Components" asks for the restart again. A silent install has choices of its own.
procedure ReadChoices;
var
  Text: String;
  Installed: Int64;
begin
  if WizardSilent or not FileExists(ChoicesFile) then Exit;
  Installed := StrToInt64Def(GetIniString('choices', 'installed', '', ChoicesFile), 0);
  GRestartNeeded := SecondsNow - GetTickCount64 div 1000 < Installed;
  if GRestartNeeded then
  begin
    FileLog('WSL2 has been installed. Windows has not been restarted since.');
    Exit;
  end;
  GLastChoices := ExpandConstant('{tmp}\continue.ini');
  if not FileCopy(ChoicesFile, GLastChoices, False) then GLastChoices := '';
  ForgetChoices;
  if GLastChoices = '' then Exit;
  FileLog('Setup continues with: ' + JoinText(LastChoice('mode'), JoinText(LastChoice('method'), LastChoice('folder'))));
  repeat
    Text := LastChoice('switch' + IntToStr(GetArrayLength(GSwitches) + 1));
    if Text <> '' then AddTo(GSwitches, Text);
  until Text = '';
  if SwitchGiven('DIR') then WizardForm.DirEdit.Text := Switch('DIR', '');
end;

function IsWindowEnabled(Wnd: HWND): BOOL;
  external 'IsWindowEnabled@user32.dll stdcall';

procedure StopGoingOn;
begin
  if GGoOnTimer <> 0 then KillTimer(0, GGoOnTimer);
  GGoOnTimer := 0;
  GLastChoices := '';
  GSkipsWelcome := False;
end;

function Choose(const Radio: TNewRadioButton): Boolean;
begin
  Result := Radio.Visible and Radio.Enabled;
  if Result then Radio.Checked := True;
end;

// Makes the choice of the last time on the first page. False when it is not there any more.
function ChooseMode(const Mode: String): Boolean;
var
  I: Integer;
begin
  I := InstallIndex(LastChoice('folder'));
  if I >= 0 then
  begin
    CbxInstalls.ItemIndex := I;
    InstallsChange(nil);
    if Mode = ModeRestore then GRestoreFrom := BackupsDir(GInstalls[I].Dir) + '\' + LastChoice('backup');
  end;
  if Mode = ModeCustom then Result := Choose(ChoiceCustom.Radio)
  else if Mode = ModeExpress then Result := (LastChoice('method') = MethodDocker) and Choose(ChoiceDocker.Radio)
  else if I < 0 then Result := False
  else if Mode = ModeUpdate then Result := Choose(ChoiceUpdate.Radio)
  else if Mode = ModeUpgrade then Result := Choose(ChoiceUpgrade.Radio)
  else if Mode = ModeMove then Result := Choose(ChoiceMove.Radio)
  else Result := (Mode = ModeRestore) and Choose(ChoiceRestore.Radio);
end;

function ChooseOption(const Method: String): Boolean;
begin
  if Method = MethodDocker then Result := Choose(RbDocker) else Result := (Method = MethodWsl) and Choose(RbWsl);
end;

// Makes the choice of the last time on the page that is open. False when Setup goes no further by itself: the user can go on from there.
function ChooseAsBefore(const PageID: Integer): Boolean;
begin
  if PageID = wpWelcome then Result := True
  else if GLastChoices = '' then Result := False            // "Update n8n" in the Start menu opens the first page
  else if PageID = PageMode.ID then Result := ChooseMode(LastChoice('mode'))
  else if PageID = PageMethod.ID then Result := ChooseOption(LastChoice('method'))
  else if PageID = PageRestore.ID then Result := ExtractFileName(GRestoreFrom) = LastChoice('backup')
  else Result := PageID = PageComponents.ID;
end;

// Windows calls this 10 times a second until the wizard is where it has to be. The first page has to know first what there is on this computer.
procedure OnGoOnTimer(Wnd, Msg, Id, Time: Longword);
var
  Page: Integer;
begin
  if (GGoOnTimer = 0) or GBusy then Exit;
  if not IsWindowEnabled(WizardForm.Handle) then Exit;         // a message box is open
  Page := WizardForm.CurPageID;
  if (Page = PageMode.ID) and (GLastChoices <> '') and not GAnswered then Exit;
  try
    if not ChooseAsBefore(Page) or not WizardForm.NextButton.Enabled then
      StopGoingOn
    else
    begin
      if Page = PageComponents.ID then StopGoingOn;
      WizardForm.NextButton.OnClick(WizardForm.NextButton);
      if WizardForm.CurPageID = Page then StopGoingOn;         // it is not possible any more, and the user knows why
    end;
  except
    StopGoingOn;
    ShowExceptionMessage;
  end;
end;

// After the restart of Windows, and when "Update n8n" in the Start menu has started Setup.
procedure GoOnByItself;
begin
  if ((GLastChoices <> '') or GSkipsWelcome) and (GGoOnTimer = 0) then GGoOnTimer := SetTimer(0, 0, 100, CreateCallback(@OnGoOnTimer));
end;
