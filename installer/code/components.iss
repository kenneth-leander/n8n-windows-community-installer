// ---------------------------------------------------------------------------
// components.iss - the page "Required Components"
//
// It comes after the choice when something is missing that the choice requires,
// or is not running. It shows each component with its state, installs what is
// missing after a click on Install, starts what is not running, and goes on by
// itself when everything is there. After a failure it says why, and offers to
// try again. While it works, it has the status, the bar and the live log box of
// the installing page.
// ---------------------------------------------------------------------------

const
  DesktopName = 'Docker Desktop';
  Wsl2Name = 'WSL2';

var
  LblComponent, LblComponentState: array [0..2] of TNewStaticText;            // the name on the left, and the state on the right
  LblComponentNote: array [0..3] of TNewStaticText;                           // what the user should know before the click on Install
  LblComponentsWhy, LblComponentsHelp, LblComponentsToDo: TNewStaticText;     // what went wrong, the error message, and what the user can do
  GComponents: TArrayOfString;      // the names of the components on the page
  GWorksOn, GWorksOnState: String;  // the one that the page works on, and the state that it shows
  GWorksOnBefore: String;           // its state before it failed
  GComponentsTimer: Longword;       // the page is shown first, and then it starts to work
  GStatusTop: Integer;              // where the status is on the installing page
  GStatusIsHere: Boolean;           // it is on this page now
  GComponentsWait: Boolean;         // the page waits for a click on Install
  GAgreed: String;                  // what the user has agreed to since the page was opened: |switch|update| for the questions, |install| for the click
  GAnsweredNo: Boolean;             // the user has answered one with No, so the page before comes next
  GDistroComponent: String;         // the Linux distribution that Setup installs, as the page names it: Ubuntu (WSL2)
  GWantsWsl2: Boolean;              // all distributions use WSL1, and the user wants WSL2 to be installed for them

// Does the choice need Docker? Before a backup is restored, the n8n of today is stopped and backed up, and that one can be in Docker too.
function NeedsDocker: Boolean;
begin
  Result := (ChosenMethod = MethodDocker) or (IsRestore and (GBackupsOf.Method = MethodDocker));
end;

// Does it need a Linux distribution? The n8n of today can be in one too, when a backup is restored and when it moves to Docker. (Not when that one is gone.)
function NeedsLinux: Boolean;
begin
  Result := (ChosenMethod = MethodWsl) or
    (IsRestore and (GBackupsOf.Method = MethodWsl) and not DistroIsGone(InstallRecord(GBackupsOf.Dir, 'wsl_distro')));
  if IsMove then Result := GInstalls[CbxInstalls.ItemIndex].Method = MethodWsl;
end;

// Is the n8n of this record in a distribution that wsl.exe can be told by its ID only?
function IsInOddDistro(const Dir: String): Boolean;
begin
  Result := (InstallRecord(Dir, 'method') = MethodWsl) and WslHas(InstallRecord(Dir, 'wsl_distro')) and not IsWslName(InstallRecord(Dir, 'wsl_distro'));
end;

// Does Setup have to use such a one for the n8n that is there, or for its backup? (For a custom install, the page with the distributions asks. It is
// also the one that says what to do in a silent install.)
function NeedsWslIds: Boolean;
begin
  Result := False;
  if not SomebodyIsThere then Exit;
  if ChangesExisting then Result := IsInOddDistro(GInstalls[CbxInstalls.ItemIndex].Dir);
  if IsRestore and IsInOddDistro(BackupDir(GRestored) + '\settings') then Result := True;
end;

// The Linux distribution that Setup installs here, or ''. The one that has no Linux user yet counts too.
function DistroToInstall: String;
begin
  Result := '';
  if (ChosenMethod <> MethodWsl) or ((GWslProblem <> 'none') and (GWslProblem <> 'missing')) then Exit;
  if IsRestore then
    Result := MissingDistroOf(GRestored)
  else if ModeChoice = ModeCustom then
  begin
    Result := GHalfDistro;
    if GWslCount = 0 then Result := FirstDistro;
  end;
end;

// The oldest version of WSL2 that is new enough for what Setup installs here, or '' when it does not matter.
function NeededWsl: String;
begin
  Result := '';
  if NeedsDocker and (DockerFirst = 'desktop') then Result := DesktopNeedsWsl;
  if DistroToInstall <> '' then Result := WslForDistro;
  if NeedsWslIds then Result := WslWithIds;
end;

// All distributions use WSL1, and this computer has no WSL2 yet. Windows has to be restarted for it, so Setup cannot offer that together with the conversion of
// a distribution, and asks before. With No, n8n runs with WSL1.
procedure AskAboutWsl2;
var
  Fits: Boolean;
  I: Integer;
begin
  GWantsWsl2 := False;
  GRefusedWsl2 := False;
  if (ModeChoice <> ModeCustom) or (ChosenMethod <> MethodWsl) or HasDistroWithWsl('2') or (WslObstacle <> '') or not SomebodyIsThere then Exit;
  Fits := False;                                   // not one that Setup can convert
  for I := 0 to GWslCount - 1 do
    if IsWslName(GWslName[I]) then Fits := True;
  if not Fits or not (WslIsMissing or GRestartNeeded) then Exit;
  GWantsWsl2 := GRestartNeeded or AskYesNo('The installed Linux distributions use WSL1, which is slow and unreliable with n8n.' + #13#10#13#10 +
    'Installing WSL2 requires administrator rights and a restart of Windows.' + #13#10#13#10 + 'Do you want to install WSL2?', False);
  GRefusedWsl2 := not GWantsWsl2;
end;

// Does Setup install or use something that runs in WSL2?
function NeedsWsl: Boolean;
begin
  Result := (NeedsDocker and (DockerFirst = 'desktop')) or ((ChosenMethod = MethodWsl) and (GWslCount = 0)) or (DistroToInstall <> '') or NeedsWslIds or
    (GWantsWsl2 and (ModeChoice = ModeCustom) and (ChosenMethod = MethodWsl));
end;

// What Setup has to do before it can carry out the choice, in this order: wsl (install or update it), wsl-respond (wait until it responds), distribution
// (install it), desktop (install Docker Desktop), start (Docker Desktop), switch (it to Linux containers), update (it), respond (wait until it responds).
function MissingComponents: TArrayOfString;
begin
  SetArrayLength(Result, 0);
  if NeedsWsl and (GRestartNeeded or WslIsMissing or ((NeededWsl <> '') and WslIsOlder(NeededWsl))) then AddTo(Result, 'wsl');
  if NeedsLinux and WslFirstResponds then AddTo(Result, 'wsl-respond');
  if DistroToInstall <> '' then AddTo(Result, 'distribution');
  if NeedsDocker and (DockerFirst <> '') then AddTo(Result, DockerFirst);
end;

// Is everything there that the choice needs?
function IsAllThere: Boolean;
begin
  Result := (GetArrayLength(MissingComponents) = 0) and (DockerReady or not NeedsDocker) and ((GWslCount > 0) or not NeedsLinux);
end;

// Does the page wait for a click on Install? Starting something begins by itself, and so does what Setup asks about first.
function NeedsClick(const What: String): Boolean;
begin
  Result := (What = 'wsl') or (What = 'distribution') or (What = 'desktop');
end;

// (A distribution is still being downloaded as long as WSL does not have it in its list.)
function MayCancel: Boolean;
begin
  Result := GMayCancel;
  if Result and (GInstallsDistro <> '') then Result := WslKey(GInstallsDistro) = '';
end;

// Settles the rest of the choice. That is only possible when everything is there: it asks Docker about the n8n that is there and about names, and it
// fills in the pages that are skipped. False when the choice is not possible. The user knows why then.
function FinishChoice: Boolean;
var
  Install: TInstall;
  Distro, Why, Help: String;
begin
  Result := True;
  if ModeChoice = ModeCustom then Exit;            // the next pages do it
  if IsExpress then
  begin
    if not SwitchGiven('PORT') then
      EdPort.Text := IntToStr(FirstFreePort(StrToIntDef(Trim(EdPort.Text), DefaultPort)));
    if not SwitchGiven('LAN') then
      CbLan.Checked := False;
    ApplyExistingInstall(CutBackslash(WizardDirValue));
  end
  else if IsRestore then
  begin
    // The backup brings back the install option that its n8n had. (WSL2 may say only now which distributions there are.)
    NeedsParts(GRestored, Why, Help);
    if Why <> '' then Complain(ErrorMessage(Why, Help, ''));
    Install := GBackupsOf;
    Install.Method := GRestored.Method;
    Result := (Why = '') and PrepareUpdate(Install);
    // (Every version is on Docker Hub under its number. For the other install options, npm brings it: see NpmSpec.)
    if Result and (Install.Method = MethodDocker) then EdDockerTag.Text := GRestored.Version;
  end
  else
  begin
    Install := GInstalls[CbxInstalls.ItemIndex];
    Distro := InstallRecord(Install.Dir, 'wsl_distro');
    if (Install.Method = MethodWsl) and not IsMove and not WslHas(Distro) then
    begin
      Complain(ErrorMessage(NotInWsl(Distro), OtherDistro, ''));
      Result := False;
      Exit;
    end;
    Result := PrepareUpdate(Install);
  end;
  if Result then Result := CheckDockerChoices;
end;

// ---------------------------------------------------------------------------
// What the page shows
// ---------------------------------------------------------------------------

function WhatIsChosen: String;
begin
  Result := 'install option';
  if ChangesExisting then Result := 'operation';
end;

function DesktopStateText: String;
begin
  Result := 'Failed';
  if GDockerState = 'ready' then Result := 'Running'
  else if GDockerState = 'stopped' then Result := 'Not running'
  else if GDockerState = 'timeout' then Result := 'Not responding'
  else if GDockerState = 'windows' then Result := 'Windows containers'
  else if GDockerState = 'nocompose' then Result := 'Update required'
  else if GDockerState = 'missing' then Result := 'Not installed';
end;

function Wsl2StateText: String;
begin
  Result := 'Installed';
  if GRestartNeeded then Result := 'Restart required'
  else if WslIsMissing then Result := 'Not installed'
  else if WslIsOlder(NeededWsl) then Result := 'Update required';
end;

// The same for a WSL2 that has to respond.
function WslAnswerText: String;
begin
  Result := 'Running';
  if GRestartNeeded then Result := 'Restart required'
  else if GWslProblem = 'timeout' then Result := 'Not responding'
  else if GWslProblem = 'missing' then Result := 'Not installed'
  else if (GWslProblem = 'failed') or (GWslProblem = 'error') then Result := 'Failed';
end;

// Which component one of the MissingComponents is about, and its state when nothing is being done about it.
function ComponentName(const What: String): String;
begin
  Result := DesktopName;
  if (What = 'wsl') or (What = 'wsl-respond') then Result := Wsl2Name;
  if What <> 'distribution' then Exit;
  if DistroToInstall <> '' then GDistroComponent := NameForWsl(DistroToInstall) + ' (WSL2)';
  Result := GDistroComponent;
end;

function ComponentState(const What: String): String;
begin
  Result := DesktopStateText;
  if What = 'wsl' then Result := Wsl2StateText;
  if What = 'wsl-respond' then Result := WslAnswerText;
  if What = 'distribution' then Result := 'Not installed';
end;

procedure SetComponentState(const Name, State: String);
var
  I: Integer;
begin
  GWorksOn := Name;
  GWorksOnState := State;
  for I := 0 to GetArrayLength(GComponents) - 1 do
    if GComponents[I] = Name then SetText(LblComponentState[I], State);
end;

procedure ShowState(const Name, State: String);
begin
  FileLog('  ' + Name + ': ' + State);
  SetComponentState(Name, State);
end;

procedure ShowDesktopState(const State: String);
begin
  if GPageWorks then ShowState(DesktopName, State);
end;

// What Setup does now, for the message that it cannot be canceled. '' when the page installs nothing.
function InstallsComponent: String;
begin
  Result := '';
  if GWorksOnState = 'Installing' then Result := 'Setup is installing ' + ReplaceAll(GWorksOn, ' (WSL2)', '') + '. Wait until the installation is complete.';
  if GWorksOnState = 'Updating' then Result := 'Setup is updating ' + GWorksOn + '. Wait until the update is complete.';
end;

// Shows what the user should know before the click on Install, in the log too.
procedure ShowNotes(const Missing: TArrayOfString);
var
  Notes: TArrayOfString;
  Wsl, Distro, Desktop: Boolean;
  I: Integer;
begin
  Wsl := False;
  Distro := False;
  Desktop := False;
  for I := 0 to GetArrayLength(Missing) - 1 do
  begin
    if Missing[I] = 'wsl' then Wsl := True;
    if Missing[I] = 'distribution' then Distro := True;
    if Missing[I] = 'desktop' then Desktop := True;
  end;
  if Desktop and (GDesktopSize > 0) then AddTo(Notes, 'Download size: ' + IntToStr((GDesktopSize + 1048575) div 1048576) + ' MB');
  if Wsl and WslIsMissing then
    AddTo(Notes, 'Installing WSL2 requires administrator rights and a restart of Windows.')
  else if Wsl and DockerAnswers then
    AddTo(Notes, 'Updating WSL2 requires administrator rights. All running Linux programs and Docker containers are stopped.')
  else if Wsl then
    AddTo(Notes, 'Updating WSL2 requires administrator rights. All running Linux programs are closed.');
  if Distro and (NameForWsl(DistroToInstall) <> DistroToInstall) and IsRestore then AddTo(Notes, NoteAboutName(DistroToInstall));
  if Desktop then
    AddTo(Notes, WithTip('Docker Desktop displays its license agreement at the first start.', 'Docker Desktop is free for personal use, education, ' +
      'non-commercial open source projects and businesses with fewer than 250 employees and less than $10 million in annual revenue.'));
  for I := 0 to 3 do
  begin
    SetText(LblComponentNote[I], '');
    if I >= GetArrayLength(Notes) then Continue;
    SetText(LblComponentNote[I], Notes[I]);
    FileLog('  ' + LblComponentNote[I].Caption);
    LogTips(LblComponentNote[I], nil);
  end;
end;

// Puts the status, the bar and the log box of the installing page on a page.
procedure PlaceStatus(const Page: TNewNotebookPage; const Top: Integer);
var
  Down: Integer;
begin
  Down := Top - WizardForm.StatusLabel.Top;
  WizardForm.StatusLabel.Parent := Page;
  WizardForm.StatusLabel.Top := WizardForm.StatusLabel.Top + Down;
  WizardForm.FilenameLabel.Parent := Page;
  WizardForm.FilenameLabel.Top := WizardForm.FilenameLabel.Top + Down;
  WizardForm.ProgressGauge.Parent := Page;
  WizardForm.ProgressGauge.Top := WizardForm.ProgressGauge.Top + Down;
  GLogMemo.Parent := Page;
  GLogMemo.Top := GLogMemo.Top + Down;
  GLogMemo.Height := Page.ClientHeight - GLogMemo.Top;
end;

procedure ShowStatus(const Show: Boolean);
begin
  WizardForm.StatusLabel.Visible := Show;
  WizardForm.FilenameLabel.Visible := Show;
  WizardForm.ProgressGauge.Visible := Show;
end;

// Gives them back, before Setup shows the installing page.
procedure ReturnStatus;
begin
  if not GStatusIsHere or GBusy then Exit;
  GStatusIsHere := False;
  PlaceStatus(WizardForm.InstallingPage, GStatusTop);
  ShowStatus(True);
end;

// Lays the page out from the top: the components, then the notes, Why (highlighted), Help and ToDo, and below them the status and the log box. As long as
// the page waits for a click on Install, it has neither of those two.
procedure LayOutComponents(const Why, Help, ToDo: String);
var
  I, Gap, Top, Bottom: Integer;
  Shows: Boolean;
begin
  SetReason(LblComponentsWhy, LblComponentsHelp, Why, Help);
  SetText(LblComponentsToDo, ToDo);
  if WizardSilent then Exit;
  Top := 0;
  for I := 0 to 2 do
  begin
    Shows := I < GetArrayLength(GComponents);
    LblComponent[I].Visible := Shows;
    LblComponentState[I].Visible := Shows;
    if not Shows then Continue;
    LblComponent[I].Top := Top;
    LblComponentState[I].Top := Top;
    Top := Below(LblComponent[I], 4);
  end;
  Gap := 8;
  for I := 0 to 3 do
  begin
    Top := PlaceText(LblComponentNote[I], True, Gap, Top);
    Gap := 3;
  end;
  Top := PlaceText(LblComponentsWhy, True, 8, Top);
  Top := PlaceText(LblComponentsHelp, True, 3, Top);
  Top := PlaceText(LblComponentsToDo, True, 8, Top) + ScaleY(16);
  if GComponentsWait then
  begin
    MakeRoom(PageComponents, Top);
    LogNoRoom(PageComponents, Top);
    PlaceTips;
    Exit;
  end;
  // The log box has at least five lines.
  Bottom := Top + GLogMemo.Top - WizardForm.StatusLabel.Top + 5 * LineHeight;
  MakeRoom(PageComponents, Bottom);
  LogNoRoom(PageComponents, Bottom);
  GStatusIsHere := True;
  // After a failure there is no status, and the log box follows the text.
  if ToDo <> '' then Top := Top - (GLogMemo.Top - WizardForm.StatusLabel.Top);
  PlaceStatus(PageComponents.Surface, Top);
  ShowStatus(GPageWorks);
  PlaceTips;
end;

// While the page works, only Cancel, the log box and the button that restarts Docker Desktop can be used.
procedure LockComponents(const Lock: Boolean; const NextText: String);
begin
  if WizardSilent then Exit;
  WizardForm.NextButton.Caption := NextText;
  WizardForm.NextButton.Enabled := not Lock;
  WizardForm.BackButton.Enabled := not Lock;
  if Lock then WizardForm.ActiveControl := GLogMemo else WizardForm.ActiveControl := WizardForm.NextButton;
end;

// ---------------------------------------------------------------------------
// What the page does
// ---------------------------------------------------------------------------

// Installs WSL2, without a Linux distribution. The newest version comes from the Microsoft Store, or else from GitHub. The wsl.exe of an older Windows
// can do neither, and then dism turns on the two features of Windows. Returns '' or a message.
function InstallWsl2: String;
var
  Code: Integer;
begin
  Step('Installing WSL2...');
  Code := RunAsAdmin(['wsl.exe --install --no-distribution || wsl.exe --install --no-distribution --web-download || ' +
    '(dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart)']);
  Result := '';
  // 3010 is ERROR_SUCCESS_REBOOT_REQUIRED: it has worked, and Windows has to be restarted.
  if Code = AdminDeclined then
    Result := ErrorMessage('WSL2 was not installed because administrator rights were not granted.', 'Click Try again, then click Yes when Windows prompts for permission.', '')
  else if (Code <> 0) and (Code <> 3010) then
    Result := ErrorMessage('WSL2 could not be installed.', '', ErrorOf('wsl.exe', Code))
  else
    GRestartNeeded := True;
end;

// Updates WSL2 to this version or a later one. Returns '' or a message.
function UpdateWslTo(const Version: String): String;
begin
  Result := UpdateWsl2;
  if (Result = '') and WslIsOlder(Version) then
    Result := ErrorMessage('WSL2 could not be updated.', '', 'Version ' + Version + ' or later is required. The installed version is ' + GSystem.Wsl + '.');
end;

function PrepareWsl2: String;
begin
  Result := '';
  DetectSystem;                                   // somebody can have installed or updated it since
  if WslIsMissing then
  begin
    ShowState(Wsl2Name, 'Installing');
    Result := InstallWsl2;
  end
  else if WslIsOlder(NeededWsl) then
  begin
    ShowState(Wsl2Name, 'Updating');
    Result := UpdateWslTo(NeededWsl);
  end;
  if Result = '' then ShowState(Wsl2Name, Wsl2StateText);
end;

// Test mode: /FAKEWSLWAIT="restart|canceled|" is how one wait after the other ends: with a click on the button, or on Cancel. When the answer to the
// question behind the button is No, the next one is how the same wait goes on. With the empty one and all that follow, WSL2 responds.
procedure PretendWslWait;
var
  Fake: String;
begin
  repeat
    Fake := NextFake('FAKEWSLWAIT');
    if Fake = 'restart' then RestartClick(nil);
  until (Fake <> 'restart') or GCancelWait;
  if Fake = 'canceled' then GCancelWait := True;
  if not GCancelWait then GWslAwake := True;
end;

// Waits until WSL2 responds, and restarts it when the user wants that. Returns ''. When WSL2 could not be restarted, GRestartNeeded is True.
function PrepareWslAnswer: String;
begin
  Result := '';
  GWslStuck := '';
  repeat
    GRestartAsked := False;
    GCancelWait := False;
    OfferCancel(True, Wsl2Name);
    try
      Step('Waiting for WSL2...');
      if GDryRun then PretendWslWait;
      AskWsl(True);
    finally
      OfferCancel(False, '');
      if GRestartAsked then GCancelWait := False;
    end;
    // (When it responded before the question was answered, nothing is restarted.)
    if not GRestartAsked or (GWslProblem <> 'timeout') then Break;
    ShowState(Wsl2Name, 'Restarting');
    GWslStuck := RestartWsl;
    GRestartNeeded := GWslStuck <> '';
    if (GWslProblem = 'timeout') and not GRestartNeeded then ShowState(Wsl2Name, WslAnswerText);         // the user is against a forced shutdown
  until (GWslProblem <> 'timeout') or GRestartNeeded;
  if GCancelWait or GRestartNeeded then Exit;
  ShowState(Wsl2Name, WslAnswerText);
  DetectSystemIfNeeded;
  RefreshWslList;
end;

// While the distribution is being installed, the page says when it is not the one that the backup names.
procedure ShowDistroNote(const Text: String);
begin
  FileLog('  ' + Text);
  LayOutComponents('', Text, '');
end;

// Installs the Linux distribution, and creates the Linux user: the one of the backup, or one with the name of the Windows user.
function PrepareDistribution: String;
var
  Distro, User: String;
begin
  Distro := DistroToInstall;
  User := '';
  if IsRestore then User := LinuxNameOf(InstallRecord(DistroRecordOf(GRestored), 'wsl_user'));
  if User = '' then User := WindowsUserInLinux;
  ShowState(ComponentName('distribution'), 'Installing');
  Result := InstallDistribution(Distro, User);
  if (Result <> '') or GCancelWait then Exit;
  ShowState(GDistroComponent, 'Installed');
  RefreshWslList;
  ChooseDistro(NameForWsl(Distro));
end;

// Starts Docker Desktop, or waits until it responds.
function PrepareDesktop(const What: String): String;
var
  Start: TDesktopStart;
begin
  if What = 'start' then ShowDesktopState('Starting');
  if DesktopWasStarted then LayOutComponents('', DesktopHint, '') else LayOutComponents(DesktopHint, '', '');
  Start := StartDesktop(What = 'switch');
  Result := '';
  if Start.Problem <> '' then Result := ErrorMessage(Start.Problem, '', Start.Reason);
  GCancelWait := Start.State = 'canceled';
  // Then the next step is to update it.
  GCannotSwitch := Start.State = 'unknown';
  if GCannotSwitch then DetectSystem;
end;

// Asks before Setup changes something that other programs use too. After Yes the page does not ask again, and after No the page before comes next.
function Agrees(const What, Question: String): Boolean;
begin
  Result := Pos('|' + What + '|', GAgreed) > 0;
  if not Result then Result := AskYesNo(Question, False);
  if Result then GAgreed := GAgreed + '|' + What + '|' else GAnsweredNo := True;
end;

function PrepareLinuxContainers: String;
begin
  Result := '';
  if not Agrees('switch', 'Docker Desktop is using Windows containers. n8n requires Linux containers.' + #13#10#13#10 +
    'Windows containers cannot be used until you switch back in Docker Desktop.' + #13#10#13#10 + 'Do you want to switch to Linux containers?') then Exit;
  ShowDesktopState('Switching');
  Result := PrepareDesktop('switch');
end;

// Updates Docker Desktop to the newest version. That one requires a newer WSL2 than an old one does.
function PrepareDesktopUpdate: String;
var
  Why, Stops: String;
  OldWsl: Boolean;
begin
  Result := '';
  OldWsl := not WslIsMissing and WslIsOlder(DesktopNeedsWsl);
  Why := 'This version of Docker Desktop does not include Docker Compose, which n8n requires.';
  if GDockerState = 'windows' then Why := 'This version of Docker Desktop cannot be switched to Linux containers by Setup.';
  Stops := 'Running containers are stopped during the update.';
  if OldWsl then Stops := 'WSL2 is updated as well. Running containers and Linux programs are stopped during the update.';
  if OldWsl or DesktopIsForAll then Stops := Stops + ' Administrator rights are required.';
  if not Agrees('update', Why + #13#10#13#10 + Stops + #13#10#13#10 + 'Do you want to update Docker Desktop?') then Exit;
  if OldWsl then
  begin
    ShowDesktopState('Updating');
    Result := UpdateWslTo(DesktopNeedsWsl);
  end;
  if Result = '' then Result := InstallDockerDesktop(True);
end;

// Does one of the things that MissingComponents names. Returns '' or a message as ErrorMessage makes it: what did not work, what to do about it when that
// is more than to try again, and the error message. After a click on Cancel it returns '' and leaves GCancelWait on True.
function PrepareComponent(const What: String): String;
begin
  LayOutComponents('', '', '');
  if What = 'wsl' then Result := PrepareWsl2
  else if What = 'wsl-respond' then Result := PrepareWslAnswer
  else if What = 'distribution' then Result := PrepareDistribution
  else if What = 'desktop' then Result := InstallDockerDesktop(False)
  else if What = 'switch' then Result := PrepareLinuxContainers
  else if What = 'update' then Result := PrepareDesktopUpdate
  else Result := PrepareDesktop(What);
end;

// Takes such a message apart. Error comes without the word in front of it.
procedure SplitMessage(const Text: String; var State, ToDo, Error: String);
var
  Rest: String;
  P: Integer;
begin
  SplitOnce(Text, #13#10#13#10, State, Rest);
  Rest := #13#10#13#10 + Rest;
  P := Pos(#13#10#13#10 + 'Error', Rest);
  if P = 0 then P := Length(Rest) + 1;
  ToDo := Trim(Copy(Rest, 1, P - 1));
  Error := StartOf(Copy(Rest, P, Length(Rest)), Length(Rest));
  if Error <> '' then Error := Unlabeled(Error);
end;

procedure StopComponentsTimer;
begin
  if GComponentsTimer <> 0 then KillTimer(0, GComponentsTimer);
  GComponentsTimer := 0;
end;

// The two pages before this one say what is there now. (The second one takes the choice off an option that a new install cannot have, or that cannot be
// used any more.)
procedure RefreshPagesBefore;
var
  Method: String;
begin
  if WizardSilent then Exit;
  Method := ChosenMethod;
  RefreshModePage;
  RefreshMethodText;
  if (Method <> MethodDocker) or DockerUsable then ChooseMethod(Method);
end;

function ComponentsPageBack(Sender: TWizardPage): Boolean;
begin
  Result := True;
  StopComponentsTimer;
  RefreshPagesBefore;
end;

procedure ComponentsPageActivate(Sender: TWizardPage); forward;

// Does everything that is missing, one after the other, and each once for a click. True when everything is there and the choice is settled. The page
// starts this by itself when nothing has to be installed, and SilentPreflight in a silent install.
function ComponentsPageNext(Sender: TWizardPage): Boolean;
var
  Missing: TArrayOfString;
  What, Done, Problem, Why, Help, ToDo, Error: String;
  Canceled, NewlyMissing: Boolean;
begin
  Result := False;
  StopComponentsTimer;
  What := '';
  Done := '|';
  Problem := '';
  Canceled := False;
  NewlyMissing := False;
  GAnsweredNo := False;
  if GComponentsWait then GAgreed := GAgreed + '|install|';
  GBusy := True;
  GPageWorks := True;
  GComponentsWait := False;
  ShowNotes([]);
  if GWorksOnState = 'Failed' then SetComponentState(GWorksOn, GWorksOnBefore);
  LayOutComponents('', '', '');
  LockComponents(True, SetupMessage(msgButtonNext));
  try
    // The user can have resolved it since, and Setup asks no question about something that is not so any more.
    if NeedsDocker and not DockerReady and ((DockerNeeds = '') or (DockerNeeds = 'switch') or (DockerNeeds = 'update')) then
    begin
      Step('Checking Docker...');
      LookAtDockerAgain;
      ShowState(DesktopName, DesktopStateText);
    end;
    if NeedsLinux and ((GWslProblem = 'failed') or (GWslProblem = 'error')) then
    begin
      Step('Checking WSL2...');
      DetectWsl;
      DetectSystemIfNeeded;
      RefreshWslList;
      ShowState(Wsl2Name, WslAnswerText);
    end;
    repeat
      Missing := MissingComponents;
      if (GetArrayLength(Missing) = 0) or GRestartNeeded then Break;
      if Pos('|' + Missing[0] + '|', Done) > 0 then Break;
      // WSL2 can say only after it has responded that something has to be installed. That waits for a click.
      NewlyMissing := NeedsClick(Missing[0]) and (Pos('|install|', GAgreed) = 0) and SomebodyIsThere;
      if NewlyMissing then Break;
      What := Missing[0];
      Done := Done + What + '|';
      Problem := PrepareComponent(What);
      Canceled := GCancelWait;
      GCancelWait := False;
      if What = 'update' then Done := '|update|';          // the new one may have to be started and switched
    until (Problem <> '') or Canceled or GAnsweredNo;
  except
    Problem := AsSentence(GetExceptionMessage);
    GCancelWait := False;
  end;
  EndSteps;
  GPageWorks := False;

  if NewlyMissing then
  begin
    ComponentsPageActivate(nil);
    Exit;
  end;

  if (Problem = '') and not Canceled and IsAllThere then
  begin
    if NeedsDocker then ShowState(DesktopName, DesktopStateText);
    LayOutComponents('', '', '');
    LockComponents(False, SetupMessage(msgButtonNext));
    RefreshPagesBefore;
    Result := FinishChoice;
    if not Result and not WizardSilent then WizardForm.BackButton.OnClick(WizardForm.BackButton);
    Exit;
  end;

  if GAnsweredNo then
  begin
    ShowState(ComponentName(What), ComponentState(What));
    LayOutComponents('', '', '');
    LockComponents(False, SetupMessage(msgButtonNext));
    if not WizardSilent then WizardForm.BackButton.OnClick(WizardForm.BackButton);
    Exit;
  end;

  Why := '';
  Help := '';
  ToDo := 'Click Try again to continue, or click Back to select another ' + WhatIsChosen + '.';
  if Problem <> '' then
  begin
    GWorksOnBefore := ComponentState(What);
    ShowState(ComponentName(What), 'Failed');
    SplitMessage(Problem, Why, Help, Error);
    if Pos('Try again', Help) > 0 then ToDo := 'Click Back to select another ' + WhatIsChosen + '.';
    if Error <> '' then Help := JoinText(Help, ErrorText(Error, WhereComponents, False));
  end
  else if GRestartNeeded then
  begin
    ShowState(Wsl2Name, Wsl2StateText);
    LayOutComponents('', '', '');                // the question comes over the page
    if SomebodyIsThere then Problem := AskToRestart;
    if GClosing then Exit;
    ToDo := '';
    if (Problem = '') and (GWslStuck <> '') then Problem := ErrorMessage('WSL2 could not be restarted.', 'Restart Windows, then run Setup again.', GWslStuck);
    if Problem = '' then Problem := 'WSL2 has been installed. Restart Windows, then run Setup again.';
    if GWslStuck <> '' then GRestartNeeded := False;         // the next try waits for WSL2 again
    SplitMessage(Problem, Why, Help, Error);
    if Error <> '' then Help := JoinText(Help, ErrorText(Error, WhereComponents, False));
  end
  else if Canceled then
    ShowState(ComponentName(What), ComponentState(What))
  else if DockerReady or not NeedsDocker then
  begin
    // The same for WSL2: it responds, but there is no distribution to use.
    ShowState(Wsl2Name, WslAnswerText);
    WslWhyParts(WhereComponents, Why, Help);
    ToDo := 'Click Back to select another ' + WhatIsChosen + '.';
  end
  else
  begin
    // Docker Desktop is running, but n8n cannot use this Docker. The text says what to do before Try again.
    ShowState(DesktopName, DesktopStateText);
    DockerWhyParts(WhereComponents, Why, Help);
    ToDo := 'Click Back to select another ' + WhatIsChosen + '.';
  end;
  LayOutComponents(Why, Help, ToDo);
  if Why <> '' then FileLog('  ' + JoinText(LblComponentsWhy.Caption, LblComponentsHelp.Caption));
  LogTips(LblComponentsWhy, nil);
  if ToDo <> '' then FileLog('  ' + ToDo);
  LockComponents(False, 'Try again');
  if SomebodyIsThere then Exit;
  // In a silent install this is the last message, and there is no button to click.
  if Problem = '' then
    Problem := DockerStatusText
  else if What = 'start' then
    Problem := BeforeError(Problem, 'Start Docker Desktop, then run Setup again.')
  else
    Problem := ReplaceAll(ReplaceAll(Problem, 'Click Try again', 'Run Setup again'), 'click Try again', 'run Setup again');
  Complain(Problem);
end;

procedure OnComponentsTimer(Wnd, Msg, Id, Time: Longword);
begin
  if GComponentsTimer = 0 then Exit;
  if not IsWindowEnabled(WizardForm.Handle) then Exit;             // a message box is open: somebody has clicked Cancel already
  StopComponentsTimer;
  try
    if WizardForm.CurPageID = PageComponents.ID then WizardForm.NextButton.OnClick(WizardForm.NextButton);
  except
    ShowExceptionMessage;
  end;
end;

procedure ComponentsPageActivate(Sender: TWizardPage);
var
  Missing: TArrayOfString;
  Name, ToDo: String;
  I, N: Integer;
begin
  if GBusy then Exit;
  Missing := MissingComponents;
  GAgreed := '';
  SetArrayLength(GComponents, 0);
  GComponentsWait := False;
  PageComponents.Description := 'The selected ' + WhatIsChosen + ' requires the following components.';
  FileLog('');
  FileLog('The page "' + PageComponents.Caption + '": ' + PageComponents.Description);
  for I := 0 to GetArrayLength(Missing) - 1 do
  begin
    Name := ComponentName(Missing[I]);
    N := GetArrayLength(GComponents);
    if N = 0 then AddTo(GComponents, Name)
    else if GComponents[N - 1] <> Name then AddTo(GComponents, Name);
    SetText(LblComponent[GetArrayLength(GComponents) - 1], Name);
    ShowState(Name, ComponentState(Missing[I]));
    if NeedsClick(Missing[I]) then GComponentsWait := True;
  end;
  if not GComponentsWait then
  begin
    ShowNotes([]);
    LayOutComponents('', '', '');
    if not WizardSilent and (GComponentsTimer = 0) then GComponentsTimer := SetTimer(0, 0, 100, CreateCallback(@OnComponentsTimer));
    Exit;
  end;
  ShowNotes(Missing);
  ToDo := 'Click Install to install the components, or click Back to select another ' + WhatIsChosen + '.';
  FileLog('  ' + ToDo);
  LayOutComponents('', '', ToDo);
  LockComponents(False, SetupMessage(msgButtonInstall));
end;

procedure BuildComponentsPage;
var
  Page: TWizardPage;
  I: Integer;
begin
  Page := CreateCustomPage(PageMethod.ID, 'Required Components', 'The selected install option requires the following components.');
  PageComponents := Page;
  for I := 0 to 2 do
  begin
    LblComponent[I] := NewHelp(Page, 0);
    LblComponent[I].Width := Page.SurfaceWidth div 2;
    LblComponentState[I] := NewHelp(Page, 0);
    LblComponentState[I].Left := Page.SurfaceWidth div 2;
    LblComponentState[I].Width := Page.SurfaceWidth - LblComponentState[I].Left;
  end;
  for I := 0 to 3 do
    LblComponentNote[I] := NewHelp(Page, 0);
  LblComponentsWhy := NewWhy(Page, 0);
  LblComponentsHelp := NewHelp(Page, 0);
  LblComponentsToDo := NewHelp(Page, 0);
  GStatusTop := WizardForm.StatusLabel.Top;
  if WizardSilent then Exit;                             // SilentPreflight calls the first two then
  Page.OnActivate := @ComponentsPageActivate;
  Page.OnNextButtonClick := @ComponentsPageNext;
  Page.OnBackButtonClick := @ComponentsPageBack;
end;
