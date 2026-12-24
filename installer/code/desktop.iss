// ---------------------------------------------------------------------------
// desktop.iss - installs Docker Desktop, starts it and waits until Docker is
// ready. (The uninstaller only starts it.)
//
// docker-start.ps1 starts it. It has no time limit: before its first start is
// complete, Docker Desktop waits until its license agreement is accepted. So the
// user can cancel, and restart Docker Desktop with a button.
// ---------------------------------------------------------------------------

type
  TDesktopStart = record
    State: String;            // ready, closed, missing, unknown or failed (see docker-start.ps1), or canceled
    Problem: String;          // why Docker is not ready, in one sentence. '' when it is, and when the user has canceled
    Reason: String;           // the error message, or ''
  end;

var
  GMayCancel: Boolean;        // the user can cancel what Setup waits for
  GRestartAsked: Boolean;     // the user has chosen to restart it
  GRestartName: String;       // what the button restarts
  BtnRestart: TNewButton;

// The state of Docker Desktop on that page, see components.iss.
procedure ShowDesktopState(const State: String); forward;

function DesktopHint: String;
begin
  if DesktopWasStarted then
    Result := 'If Docker Desktop displays a message, respond to it in the Docker Desktop window.'
  else
    Result := 'Accept the license agreement in the Docker Desktop window to continue.';
end;

procedure CancelWaitClick(Sender: TObject);
begin
  GCancelWait := True;
end;

procedure RestartClick(Sender: TObject);
var
  Stops: String;
begin
  Stops := 'Running containers are stopped.';
  if GRestartName = 'WSL2' then Stops := WslCloses;
  if not AskYesNo(Stops + #13#10#13#10 + 'Do you want to restart ' + GRestartName + '?', False) then Exit;
  GRestartAsked := True;
  GCancelWait := True;
end;

// From now on the user can cancel what Setup waits for, and restart it with a button at the end of the status line. Restart is its name, or ''
// when it cannot be restarted. Offer = False ends both. (In Setup, the Cancel button asks MayCancel, see events.iss.)
procedure OfferCancel(const Offer: Boolean; const Restart: String);
var
  Form: TSetupForm;
  Status, Second: TNewStaticText;
  Cancel: TNewButton;
  Shows: Boolean;
  Room: Integer;
begin
  GMayCancel := Offer;
  if Restart <> '' then GRestartName := Restart;
  if IsSilent then Exit;
  if IsUninstaller then
  begin
    Form := UninstallProgressForm;
    Status := UninstallProgressForm.StatusLabel;
    Second := GFileLabel;
    Cancel := UninstallProgressForm.CancelButton;
    Cancel.OnClick := @CancelWaitClick;
    Cancel.Enabled := Offer;
  end
  else
  begin
    Form := WizardForm;
    Status := WizardForm.StatusLabel;
    Second := WizardForm.FilenameLabel;
    Cancel := WizardForm.CancelButton;
  end;
  if BtnRestart = nil then
  begin
    BtnRestart := TNewButton.Create(Form);
    BtnRestart.Visible := False;
    BtnRestart.Parent := Status.Parent;
    BtnRestart.OnClick := @RestartClick;
  end;
  Shows := Offer and (Restart <> '');
  if Shows = BtnRestart.Visible then Exit;
  if Shows then
  begin
    BtnRestart.Parent := Status.Parent;
    BtnRestart.Caption := 'Restart ' + Restart;
    BtnRestart.Width := Form.CalculateButtonWidth([BtnRestart.Caption]);
    BtnRestart.Height := Cancel.Height;
    BtnRestart.Left := Status.Left + Status.Width - BtnRestart.Width;
    BtnRestart.Top := Status.Top;
    BtnRestart.Anchors := [akTop, akRight];
  end;
  Room := BtnRestart.Width + ScaleX(12);
  if Shows then Room := -Room;
  Status.Width := Status.Width + Room;
  Second.Width := Second.Width + Room;
  BtnRestart.Visible := Shows;
end;

// Test mode: /FAKEDESKTOPSTART="closed|failed:<message>|" is how one start after the other goes: ready, closed, missing, unknown or failed, with the error
// message behind a colon, or canceled. With restart, the user clicks the button. The empty one and all that follow work.
function PretendStart(const Answer: String): Integer;
var
  Fake, State, Reason: String;
begin
  repeat
    Fake := NextFake('FAKEDESKTOPSTART');
    if Fake = 'restart' then RestartClick(nil);          // when the answer is No, the next one is how the same start goes
  until (Fake <> 'restart') or GCancelWait;
  Result := WaitCanceled;
  if GCancelWait or (Fake = 'canceled') then Exit;
  SplitOnce(Fake, ':', State, Reason);
  if State = '' then State := 'ready';
  Result := 1;
  if State = 'ready' then Result := 0;
  SetIniString('start', 'state', State, Answer);
  SetIniString('start', 'reason', Reason, Answer);
end;

// Starts Docker Desktop, or waits for one that does not respond, and asks Docker again when it is ready. (Docker can still be of no use then, for
// example with Windows containers. So look at DockerReady after this.) ToLinux: switches it to Linux containers. An older one has no command for that,
// and then State is unknown.
function StartDesktop(const ToLinux: Boolean): TDesktopStart;
var
  Answer, Args: String;
  Restarts: Boolean;
  Code: Integer;
begin
  Answer := ExpandConstant('{tmp}\desktop.ini');
  GRestartAsked := False;
  repeat
    Restarts := GRestartAsked;
    GRestartAsked := False;
    GCancelWait := False;
    if Restarts then ShowDesktopState('Restarting');
    OfferCancel(True, 'Docker Desktop');
    try
      if Restarts then UninstallStep('Restarting Docker Desktop...', '')
      else if ToLinux then UninstallStep('Switching Docker Desktop to Linux containers...', '')
      else if DockerNeeds = 'respond' then UninstallStep('Waiting for Docker Desktop...', '')
      else UninstallStep('Starting Docker Desktop...', '');
      if GPageWorks then FileLog('  ' + DesktopHint) else LogLine('  ' + DesktopHint);      // the page shows it itself
      DeleteFile(Answer);
      Args := '-Answer ' + Q(Answer);
      if Restarts then Args := Args + ' -Restart';
      if ToLinux then Args := Args + ' -Linux';
      UnpackScript('common.ps1');
      Code := RunHelperLive('docker-start.ps1', Args);
      if GDryRun then Code := PretendStart(Answer);
    finally
      OfferCancel(False, '');
      GCancelWait := False;
    end;
    Result.State := GetIniString('start', 'state', '', Answer);
    Result.Reason := GetIniString('start', 'reason', '', Answer);
    // (When it was ready before the question was answered, nothing is restarted.)
  until not GRestartAsked or (Result.State = 'ready');

  Result.Problem := '';
  if (Result.State = '') and (Code = WaitCanceled) then
    Result.State := 'canceled'
  else if Result.State = '' then
  begin
    Result.State := 'failed';
    Result.Reason := ErrorOf('docker-start.ps1', Code);
  end;
  if Result.State = 'ready' then
  begin
    if GDryRun then GDockerState := 'ready';
    LookAtDockerAgain;
  end;
  // After Cancel, and when it cannot be switched, what is known about Docker stays as it is.
  if (Result.State = 'ready') or (Result.State = 'canceled') or (Result.State = 'unknown') then Exit;

  if Result.State = 'closed' then
  begin
    Result.Problem := 'Docker Desktop was closed before it was ready.';
    GDockerState := 'stopped';
    GDockerDetail := Result.Reason;
    if GDockerDetail = '' then GDockerDetail := Result.Problem;
    Exit;
  end;
  Result.Problem := 'Docker Desktop could not be started.';
  if ToLinux then Result.Problem := 'Docker Desktop could not be switched to Linux containers.';
  if Restarts then Result.Problem := 'Docker Desktop could not be restarted.';
  if (Result.State = 'missing') and (Result.Reason = '') then Result.Reason := 'Docker Desktop was not found.';
  GDockerDetail := Result.Reason;
end;

// For the uninstaller, and for the way back to the n8n from before: asks Docker, and starts Docker Desktop when that helps. The uninstaller does
// it only once.
procedure ConnectToDocker;
var
  Start: TDesktopStart;
begin
  if IsUninstaller and (GDockerState <> '') then Exit;
  LookAtDockerAgain;
  if DesktopCanStart then Start := StartDesktop(False);
end;

// Can something be removed from Docker? Neither the kind of its containers nor Docker Compose matters for that.
function DockerAnswers: Boolean;
begin
  Result := DockerReady or (GDockerState = 'windows') or (GDockerState = 'nocompose');
end;

// Why it cannot: the error message, or else the state of Docker.
function DockerError: String;
var
  Why, Help, Tip: String;
begin
  DockerWhyParts(WhereSilent, Why, Help);
  SplitOnce(Why, TipMark, Result, Tip);
  if (GDockerDetail <> '') and (GDockerState <> 'missing') then Result := GDockerDetail;
end;

// ---------------------------------------------------------------------------
// Installing and updating it, on the page "Required Components"
//
// It is installed for the current user, as Docker recommends. That needs no
// administrator rights. Setup does not accept Docker's license agreement: Docker
// Desktop displays it at its first start. One that is installed for all users
// stays so when it is updated.
// ---------------------------------------------------------------------------

var
  GDesktopSetup: String;      // Docker's installer in the temporary folder of Setup. It stays there until Docker Desktop is installed, so that
                              // another try does not download it again

// Has Docker signed this file? Returns '' or why not, and with Checked = False why that could not be found out.
// Test mode: /FAKESIGNATURE="<message>|" is the answer for one file after the other. With the empty one and all that follow, Docker has.
function SignatureProblem(const Path: String; var Checked: Boolean): String;
var
  Lines: TArrayOfString;
  State: String;
  Code: Integer;
begin
  Checked := True;
  Code := RunHelperCapture('check-signature.ps1', '-File ' + Q(Path) + ' -Company Docker', Lines);
  if GDryRun then
  begin
    Result := NextFake('FAKESIGNATURE');
    Exit;
  end;
  SplitOnce(FirstNonEmpty(Lines), '|', State, Result);
  Checked := (State = 'valid') or (State = 'invalid');
  if State = 'valid' then Result := '';
  if Checked then Exit;
  Result := 'PowerShell could not be started.';
  if Code >= 0 then Result := OddAnswer(FirstNonEmpty(Lines), Code);
end;

// Downloads Docker's installer, when it is not there from an earlier try, and looks who has signed it. Returns '' or a message (see PrepareComponent).
function GetDesktopSetup: String;
var
  Path, Problem: String;
  Checked: Boolean;
begin
  Result := '';
  GCancelWait := False;
  OfferCancel(True, '');
  try
    if GDesktopSetup = '' then
    begin
      ShowDesktopState('Downloading');
      Step('Downloading Docker Desktop...');
      Path := Download(DesktopDownload, 'Docker Desktop Installer.exe', '');
      GDesktopSetup := Path;      // not directly: a global variable already has the path when the download fails
    end;
    if not GCancelWait then
    begin
      Step('Verifying the download...');
      Problem := SignatureProblem(GDesktopSetup, Checked);
    end;
  finally
    OfferCancel(False, '');
  end;
  if GCancelWait or (Problem = '') then Exit;
  if not Checked then
  begin
    Result := ErrorMessage('The digital signature of the downloaded file could not be verified.', '', Problem);
    Exit;
  end;
  DeleteFile(GDesktopSetup);
  GDesktopSetup := '';
  Result := ErrorMessage('The downloaded file is not signed by Docker.', 'Click Try again to download it again.', Problem);
end;

// Provided by change.iss: the size of a file and when it was written last, to compare them. '' when it is not there.
function FileStamp(const Path: String): String; forward;

// Installs Docker Desktop, or updates it. Returns '' or a message, as GetDesktopSetup does. Docker Desktop does not run after this.
// Test mode: /FAKEDESKTOPSETUP="5|listed|" is what happens to one run of Docker's installer after the other: an exit code and nothing is installed, or
// listed = Windows has it in its list, but the files are missing. The empty one and all that follow work.
function InstallDockerDesktop(const Updates: Boolean): String;
var
  LogFile, LogBefore, Fake, ToDo, Error: String;
  Code: Integer;
  ForAll, IsInstalled, OnlyListed: Boolean;
begin
  Result := '';
  ForAll := Updates and DesktopIsForAll;
  if not Updates and not GDryRun then
  begin
    // Somebody can have installed it since.
    ReadPathAgain;
    LookAtDockerAgain;
    if not DesktopIsMissing then Exit;
  end;
  Result := GetDesktopSetup;
  if GCancelWait or (Result <> '') then Exit;

  if Updates then ShowDesktopState('Updating') else ShowDesktopState('Installing');
  if Updates then Step('Updating Docker Desktop...') else Step('Installing Docker Desktop...');
  LogFile := ExpandConstant('{localappdata}\Docker\install-log.txt');
  if ForAll then LogFile := ExpandConstant('{commonappdata}\DockerDesktop\install-log-admin.txt');
  LogBefore := FileStamp(LogFile);
  if ForAll then
    Code := RunSignedAsAdmin(GDesktopSetup, 'install --quiet --disable-analytics')
  else
    Code := RunTool(GDesktopSetup, 'install --user --quiet --disable-analytics', '');
  if ForAll and (Code = AdminDeclined) then
  begin
    Result := ErrorMessage('Docker Desktop was not updated because administrator rights were not granted.', 'Click Try again, then click Yes when Windows prompts for permission.', '');
    Exit;
  end;
  if GDryRun then
  begin
    Fake := NextFake('FAKEDESKTOPSETUP');
    Code := StrToIntDef(Fake, 0);
    IsInstalled := Fake = '';
    OnlyListed := Fake = 'listed';
    GDesktopIsNew := IsInstalled and not Updates;
    if IsInstalled then GDockerState := 'stopped';
  end
  else
  begin
    ReadPathAgain;
    IsInstalled := (DockerDesktopFolder <> '') and FindDocker;
    OnlyListed := (DockerDesktopFolder = '') and (RegKeyExists(HKCU, DockerDesktopKey) or RegKeyExists(HKLM64, DockerDesktopKey));
    if IsInstalled then LookAtDockerAgain;
    // The one from before is still there when an update has failed.
    if Updates and (Code <> 0) then IsInstalled := False;
  end;
  if IsInstalled then
  begin
    GDesktopUpdated := Updates;
    GCannotSwitch := False;
    DeleteFile(GDesktopSetup);
    GDesktopSetup := '';
    ShowDesktopState('Installed');
    Exit;
  end;

  // As long as this entry exists, Docker's installer says that everything is up to date, and installs nothing.
  if OnlyListed then
  begin
    Result := ErrorMessage('Docker Desktop is listed as installed, but its files are missing.', 'Uninstall Docker Desktop in Windows Settings, then click Try again.', '');
    Exit;
  end;
  Error := ErrorOf('Docker Desktop Installer', Code);
  if (Code = 0) and (LastLinesText = '') then Error := 'Docker Desktop Installer finished, but the Docker Desktop files are missing.';
  ToDo := '';
  if (FileStamp(LogFile) <> LogBefore) or GDryRun then ToDo := 'Installer log: ' + LogFile;
  if Updates then
    Result := ErrorMessage('Docker Desktop could not be updated.', ToDo, Error)
  else
    Result := ErrorMessage('Docker Desktop could not be installed.', ToDo, Error);
end;
