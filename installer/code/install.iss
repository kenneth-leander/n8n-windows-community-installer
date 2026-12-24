// ---------------------------------------------------------------------------
// install.iss - the installing itself: shared steps, and the common files
// every install gets (settings record, launcher scripts, readme)
// ---------------------------------------------------------------------------

var
  GN8nVersion: String;        // the n8n version that ended up installed, when known
  GAppDirExisted: Boolean;    // {app} was there before this run, so a failed run must not remove it
  GReplacing: Boolean;        // this run replaces an earlier install of this folder
  GN8nRan: Boolean;           // n8n was running, and this run has stopped it
  GDockerImage: String;       // the image of n8n, like docker.io/n8nio/n8n:3.6.8
  GRunnersImage: String;      // the one that runs its Code nodes, or '' when this version has none
  GInstallFailed: Boolean;
  GFailureText: String;       // why the install has failed
  GCanceled: Boolean;         // the answer to a question during the install was no
  GEndTitle: String;          // the heading of the last page, or '' for the usual texts, which are those of a new install
  GEndText: String;           // the text under it
  GEndNotes: String;          // and what the last page says below that, whichever texts it has

// Provided by the WSL module: the folder for files of a WSL install as Windows shows it, and the values that only its launchers and
// readme use. By backup.iss: where n8n keeps its data, what it has in other places, one on a line, how to copy the data out of Docker by
// hand, and where an n8n in Docker has the files of its workflows. And by container.iss: whether n8n runs the Code nodes itself, and
// whether it starts together with Docker Desktop.
function WslFilesFolder: String; forward;
function DataLocationText: String; forward;
function OtherDataText: String; forward;
function CopyFromDockerText: String; forward;
function FilesInDocker(var Source: String): String; forward;
function CodeNodesInside(const From: String): Boolean; forward;
function StartsWithDocker: Boolean; forward;
procedure SetWslVars; forward;
function SandboxNotes: String; forward;
// By forwarding.iss: whether other devices can connect to n8n.
function IsReached: Boolean; forward;

function AppDir: String;
begin
  Result := CutBackslash(ExpandConstant('{app}'));
end;

// The n8n that this run has installed, with its version when that is known.
function N8nNow: String;
begin
  Result := N8nOf(GN8nVersion);
end;

// The heading of a step, in the live log box and in the log file.
procedure LogStep(const Text: String);
begin
  // A blank line between steps, but not above the first one.
  if (GLogMemo <> nil) and (GLogMemo.Lines.Count = 0) then
    FileLog('')
  else
    LogLine('');
  LogLine('== ' + Text);
end;

var
  GStepStart: Int64;          // when the step began (GetTickCount64)
  GStepSeconds: Integer;      // for how long it has been running, as the window shows it

// Nothing is known any more about how far the step is.
procedure ClearProgress;
begin
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Position := WizardForm.ProgressGauge.Min;
  GStepAmount := '';
  GRealBar := False;
end;

// What the user sees while a step runs: its name, below it how far it is or what it is working on, and the bar.
procedure Step(const Text: String);
begin
  LogStep(Text);
  WizardForm.StatusLabel.Caption := Text;
  ClearProgress;
  GStepStart := GetTickCount64;
  GStepSeconds := 0;
  ReadMessages;
  DryRunPause;
end;

// The step has failed, and it can run again as it is. True when it should, and then it starts over: in the log, in the window, and its time.
function RepeatStep(const State, ToDo, Error: String): Boolean;
begin
  Result := AskTryAgain(State, ToDo, Error);
  if Result then Step(WizardForm.StatusLabel.Caption);
end;

function ElapsedTime: String;
begin
  Result := 'Elapsed time: ' + InMinutes(GStepSeconds);
end;

// Every second. The time is behind the amount, or it is there alone when the program that runs has had nothing new to say for a second. The bar
// only moves when nobody knows how much there is to do, also when an amount is complete and the step still goes on.
procedure ShowElapsedTime;
var
  Bar: TNewProgressBar;
  Seconds: Integer;
  Quiet: Boolean;
begin
  if not GBusy then Exit;
  Seconds := (GetTickCount64 - GStepStart) div 1000;
  if Seconds = GStepSeconds then Exit;
  GStepSeconds := Seconds;
  Quiet := GetTickCount64 - GNews >= 1000;
  Bar := WizardForm.ProgressGauge;
  if Quiet and (Bar.Position = Bar.Max) then GRealBar := False;
  if not GRealBar then Bar.Style := npbstMarquee;
  if GRealBar and (GStepAmount <> '') then
    WizardForm.FilenameLabel.Caption := GStepAmount + '   ' + ElapsedTime
  else if Quiet then
    WizardForm.FilenameLabel.Caption := ElapsedTime;
end;

// All steps are done. From here on Setup uses this label and the bar itself.
procedure EndSteps;
begin
  GBusy := False;
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Style := npbstNormal;
end;

// The same for the uninstaller's window: what it is doing, and with which file, container and so on. (Setup removes an n8n too, when it
// has moved to Docker or when another install option takes its folder.)
procedure UninstallStep(const Text, Name: String);
begin
  if not IsUninstaller then
  begin
    Step(Trim(Text + ' ' + Name));
    Exit;
  end;
  LogStep(Trim(Text + ' ' + Name));
  UninstallProgressForm.StatusLabel.Caption := Text;
  GFileLabel.Caption := MinimizePathName(Name, GFileLabel.Font, GFileLabel.Width);
end;

var
  GNotRemoved: String;        // what the uninstaller could not remove and why, shown when it is done

procedure NotRemoved(const What, Why: String);
begin
  LogLine('Warning: Could not be removed: ' + What + #13#10 + Trim(Why));
  GNotRemoved := GNotRemoved + Trim(What + #13#10 + Trim(Why)) + #13#10#13#10;
end;

var
  GNothingToRemove: String;   // Docker or the Linux distribution is not there any more; said when the uninstaller is done

procedure NothingToRemove(const Why: String);
begin
  LogLine(Why);
  GNothingToRemove := Why;
end;

// The user has to know this when everything is done, so it goes on the last page.
procedure SayAtTheEnd(const Text: String);
begin
  if Text = '' then Exit;
  if GEndNotes <> '' then GEndNotes := GEndNotes + #13#10#13#10;
  GEndNotes := GEndNotes + Text;
end;

// ---------------------------------------------------------------------------
// How far a step is: "44%   212 of 480 MB   Elapsed time: 14 seconds" below its name, and the bar
// ---------------------------------------------------------------------------

var
  GUnpackingStep: String;     // the name of the step from the moment that docker-pull.ps1 says "Extracting: ..."
  GAmount: String;            // the last amount. It goes into the log when the step is done

procedure ShowShare(const Share: Extended; const Text, InLog: String);
var
  Bar: TNewProgressBar;
begin
  if Text = GStepAmount then Exit;
  GStepAmount := Text;
  GAmount := InLog;
  GNews := GetTickCount64;
  GRealBar := True;
  Bar := WizardForm.ProgressGauge;
  Bar.Style := npbstNormal;
  Bar.Position := Bar.Min + Round((Bar.Max - Bar.Min) * Share);
  if GStepSeconds > 0 then
    WizardForm.FilenameLabel.Caption := Text + '   ' + ElapsedTime
  else
    WizardForm.FilenameLabel.Caption := Text;
end;

procedure LogAmount;
begin
  if GAmount <> '' then LogLine('  ' + GAmount);
  GAmount := '';
end;

// Done and Total are bytes. One MB is 1024 * 1024 of them, as in Windows.
procedure ShowAmount(const Done, Total: Int64);
var
  Text: String;
begin
  // (Less than one MB counts as one.)
  Text := IntToStr((Total + 1048575) div 1048576);
  if Done < Total then
    Text := IntToStr(Done div 1048576) + ' of ' + Text + ' MB'
  else
    Text := Text + ' of ' + Text + ' MB';
  if Total > 0 then
    ShowShare(1.0 * Done / Total, IntToStr(Done * 100 div Total) + '%   ' + Text, Text);
end;

// The size of a file in MB with one digit behind the point.
function SizeInMB(const Bytes: Int64): String;
var
  Tenths: Int64;
begin
  Tenths := (Bytes * 10 + 524288) div 1048576;
  Result := IntToStr(Tenths div 10) + '.' + IntToStr(Tenths mod 10);
end;

// Shows how far a download or an unpacking has got. Setup does not read the window's messages by itself during these two. False ends them.
function OnProgress(const Url, FileName: String; const Progress, ProgressMax: Int64): Boolean;
begin
  if (GSetupDownload <> '') and (ProgressMax > 0) then
    ShowSetupDownload('Downloading... ' + SizeInMB(Progress) + ' of ' + SizeInMB(ProgressMax) + ' MB')
  else if GSetupDownload <> '' then
    ShowSetupDownload('Downloading... ' + SizeInMB(Progress) + ' MB')
  else if ProgressMax > 0 then
    ShowShare(1.0 * Progress / ProgressMax, IntToStr(Progress * 100 div ProgressMax) + '%   ' + ExtractFileName(FileName), '')
  else
    ShowWork(IntToStr(Progress div (1024 * 1024)) + ' MB   ' + ExtractFileName(FileName));
  ReadMessages;
  Result := not GCancelWait;
end;

function OnUnpack(const ArchiveName, FileName: String; const Progress, ProgressMax: Int64): Boolean;
begin
  Result := OnProgress(ArchiveName, FileName, Progress, ProgressMax);
end;

// Shows a line of docker-pull.ps1 or wait-sandbox.ps1: "212 of 457 MB", or "212 MB, layer 7 of 27", and "Extracting: " in front of the same.
// Returns False when it is another line.
function ShowAmountLine(const S: String): Boolean;
var
  Text, Done, Total: String;
  InMB: Boolean;
begin
  Text := Trim(S);
  if Copy(Text, 1, 12) = 'Extracting: ' then
    Text := Copy(Text, 13, Length(Text));
  SplitOnce(Text, ' of ', Done, Total);
  InMB := Copy(Total, Length(Total) - 2, 3) = ' MB';
  if InMB then
    Total := Copy(Total, 1, Length(Total) - 3)
  else
    Done := Copy(Done, Pos('layer ', Done) + 6, Length(Done));
  Result := IsAllDigits(Done) and IsAllDigits(Total) and (InMB or (Pos('layer ', Text) > 0)) and (StrToInt(Total) > 0);
  if not Result then Exit;
  if (Text <> Trim(S)) and (WizardForm.StatusLabel.Caption <> GUnpackingStep) then
  begin
    LogAmount;
    Step(GUnpackingStep);
  end;
  if InMB then
    ShowShare(1.0 * StrToInt(Done) / StrToInt(Total), IntToStr(StrToInt(Done) * 100 div StrToInt(Total)) + '%   ' + Text, Text)
  else
    ShowShare(1.0 * StrToInt(Done) / StrToInt(Total), Uppercase(Copy(Text, 1, 1)) + Copy(Text, 2, Length(Text)), Text);
end;

var
  GDownloadPage: TDownloadWizardPage;   // downloads for Setup, but nobody sees it

procedure DownloadTick(Wnd, Msg, Id, Time: Longword);
begin
  ShowNewLines;
  ShowElapsedTime;
end;

// Nothing that changes in the window from now on is drawn, until the end of it.
procedure HoldPicture(const Hold: Boolean);
begin
  if not WizardForm.Visible then Exit;                    // (this would show it)
  if Hold then
    SendMessageW(WizardForm.Handle, WM_SETREDRAW, 0, 0)
  else
  begin
    SendMessageW(WizardForm.Handle, WM_SETREDRAW, 1, 0);
    RedrawWindow(WizardForm.Handle, 0, 0, RDW_INVALIDATE or RDW_NOERASE or RDW_ALLCHILDREN);
  end;
end;

type
  // The buttons below a page, and what has the focus.
  TButtons = record
    BackShows, BackWorks, NextShows, NextWorks, CancelWorks: Boolean;
    NextText: String;
    Focus: TWinControl;
  end;

function ButtonsNow: TButtons;
begin
  Result.BackShows := WizardForm.BackButton.Visible;
  Result.BackWorks := WizardForm.BackButton.Enabled;
  Result.NextShows := WizardForm.NextButton.Visible;
  Result.NextWorks := WizardForm.NextButton.Enabled;
  Result.NextText := WizardForm.NextButton.Caption;
  Result.CancelWorks := WizardForm.CancelButton.Enabled;
  Result.Focus := WizardForm.ActiveControl;
end;

// Puts them back after Setup has gone to another page. (It gives every page its usual buttons, and the focus to one of them.)
procedure SetButtons(const Buttons: TButtons);
begin
  WizardForm.BackButton.Visible := Buttons.BackShows;
  WizardForm.BackButton.Enabled := Buttons.BackWorks;
  WizardForm.NextButton.Visible := Buttons.NextShows;
  WizardForm.NextButton.Enabled := Buttons.NextWorks;
  WizardForm.NextButton.Caption := Buttons.NextText;
  WizardForm.CancelButton.Enabled := Buttons.CancelWorks;
  if WizardSilent or (Buttons.Focus = nil) then Exit;
  if Buttons.Focus.CanFocus then WizardForm.ActiveControl := Buttons.Focus;
end;

// Setup only reads the window's messages while it waits for a server when its page for downloads is the current one. (With
// DownloadTemporaryFile the window stands still until the server answers.) So that page becomes the current one, and the page before it stays in
// view, with its button. Returns '' or why the download failed.
function DownloadBehindThisPage(const Url, Name, Sha256: String): String;
var
  Page: TNewNotebookPage;
  Buttons: TButtons;
  Timer: Longword;
begin
  Result := '';
  if GDownloadPage = nil then GDownloadPage := CreateDownloadPage('', '', @OnProgress);
  GDownloadPage.Caption := WizardForm.PageNameLabel.Caption;
  GDownloadPage.Description := WizardForm.PageDescriptionLabel.Caption;
  GDownloadPage.Clear;
  GDownloadPage.Add(Url, Name, Sha256);
  Page := WizardForm.InnerNotebook.ActivePage;
  Buttons := ButtonsNow;
  Timer := SetTimer(0, 0, 100, CreateCallback(@DownloadTick));
  HoldPicture(True);
  GDownloadPage.Show;
  WizardForm.InnerNotebook.ActivePage := Page;
  WizardForm.CancelButton.Visible := True;
  SetButtons(Buttons);
  HoldPicture(False);
  try
    GDownloadPage.Download;
  except
    Result := GetExceptionMessage;                         // (Hide calls CurPageChanged, and after that it is gone)
  end;
  KillTimer(0, Timer);
  HoldPicture(True);
  GDownloadPage.Hide;
  SetButtons(Buttons);
  HoldPicture(False);
end;

// One try. Returns '' or why it failed.
// Test mode: /FAKEDOWNLOAD="<error>|canceled|" is what happens to one try after the other: an error, or a click on Cancel. The empty one and all that
// follow succeed.
function TryDownload(const Url, Name, Sha256: String): String;
begin
  FileLog('Downloading ' + Url);
  if GDryRun then
  begin
    Result := NextFake('FAKEDOWNLOAD');
    if Result = '' then LogLine('(dry run) would download ' + Url);
    if Result = 'canceled' then GCancelWait := True;
    Exit;
  end;
  Result := DownloadBehindThisPage(Url, Name, Sha256);
  // Setup puts this in front of the reason when it got no answer at all, for example without internet.
  StringChangeEx(Result, 'Internal error: Worker thread terminated unexpectedly with exception: ', '', True);
end;

// Whether the same download can work a little later. The answer of a server counts, but for the ones that npm repeats too.
function CanWorkLater(const Problem: String): Boolean;
var
  Answer: Integer;
begin
  Result := True;
  if Copy(Problem, 1, 17) <> 'Download failed: ' then Exit;                  // like "Download failed: 404 Not Found"
  Answer := StrToIntDef(Copy(Problem, 18, 3), 500);
  Result := (Answer = 408) or (Answer = 420) or (Answer = 429) or (Answer >= 500);
end;

// Counts the seconds down until the next try, in the place of the step's name. False when the user has canceled meanwhile.
function WaitForNextTry(const Seconds: Integer; const Problem: String): Boolean;
var
  Name, Text: String;
  Next: Int64;
  Left: Integer;
begin
  Text := 'The download failed. Retrying in ' + InSeconds(Seconds) + '...';
  LogLine(ErrorLine(Text, Problem));
  Name := WizardForm.StatusLabel.Caption;
  ClearProgress;
  Next := GetTickCount64 + Seconds * 1000;
  Left := Seconds;
  while (Left > 0) and not GDryRun and not GCancelWait do
  begin
    Text := 'The download failed. Retrying in ' + InSeconds(Left) + '...';
    if WizardForm.StatusLabel.Caption <> Text then WizardForm.StatusLabel.Caption := Text;
    if (GSetupDownload <> '') and (GSetupDownload <> Text) then ShowSetupDownload(Text);
    Pause(100);
    Left := (Next - GetTickCount64 + 999) div 1000;
  end;
  WizardForm.StatusLabel.Caption := Name;
  Result := not GCancelWait;
end;

var
  GPageWorks: Boolean;        // the first page or "Required Components" does this. It says itself what went wrong, and offers to try again

// Downloads a file into the temporary folder of Setup and returns where it is. A download that fails is tried again after as many seconds as
// npm waits, 10 and 60. Then Setup asks. On a page where the user can cancel (GCancelWait), '' means canceled.
function Download(const Url, Name, Sha256: String): String;
var
  Problem: String;
  Tries: Integer;
  Again: Boolean;
begin
  Result := ExpandConstant('{tmp}\') + Name;
  Tries := 0;
  repeat
    Problem := TryDownload(Url, Name, Sha256);
    if Problem = '' then Exit;
    Tries := Tries + 1;
    Again := CanWorkLater(Problem) and (Tries < 3);
    if Copy(Problem, 1, 17) = 'Download failed: ' then Delete(Problem, 1, 17);
    if GCancelWait then
      Again := False
    else if Again and (Tries = 1) then
      Again := WaitForNextTry(10, Problem)
    else if Again then
      Again := WaitForNextTry(60, Problem)
    else if GPageWorks then
      RaiseException(ErrorMessage('The download failed: ' + Url, 'Check the internet connection, then click Try again.', Problem))
    else
    begin
      Again := RepeatStep('The download failed: ' + Url, 'Check the internet connection, then click Try again.', Problem);
      Tries := 0;
    end;
  until not Again;
  Result := '';
  if not GCancelWait then
    RaiseException(ErrorMessage('The download failed: ' + Url, 'Check the internet connection, then run Setup again.', Problem));
end;

const
  InstallingN8n = 'Downloading and installing n8n (this may take several minutes)...';
  N8nNotInstalled = 'n8n could not be installed';

procedure Fail(const Message: String);
begin
  RaiseException(Message);
end;

procedure FailIf(const Problem: String);
begin
  if Problem <> '' then Fail(Problem);
end;

// What the message about a failed update says about the n8n that was there. Version is what that n8n answers when it is asked for
// it, or '' when it does not start. Then Why is its error message.
function StillThere(const Version, Why: String): String;
begin
  if Version <> '' then
    Result := N8nOf(Version) + ' is still installed.'
  else
    Result := ErrorLine('The existing n8n installation does not start. Run Setup again to repair it.', Why);
end;

// Asks an n8n for its version, by running Exe with Params. '' when it does not start, and then Said is its error message.
function AskVersion(const Exe, Params: String; var Said: String): String;
var
  Lines: TArrayOfString;
  I, Code: Integer;
begin
  Result := '';
  Said := '';
  if GDryRun then
  begin
    LogLine('(dry run) would ask: ' + Q(Exe) + ' ' + Params);
    Exit;
  end;
  if CaptureTool(Exe, Params, Lines, Code) and (Code = 0) then Result := FirstNonEmpty(Lines);
  if Result <> '' then Exit;
  // Node.js starts with the place in the file. What is wrong comes some lines later.
  Said := FirstError;
  for I := GetArrayLength(GCaptureErrors) - 1 downto 0 do
    if Pos('Error: ', GCaptureErrors[I]) > 0 then
      Said := Trim(GCaptureErrors[I]);
  if Said = '' then
    Said := 'n8n --version failed with exit code ' + IntToStr(Code) + '.'
  else
    Said := EndOf(Said, 200);
end;

// npm puts everything back when it cannot update n8n. This asks the n8n that is there, and returns what the message about the
// failed update says about it.
function AskWhatIsThere(const Exe, Params: String): String;
var
  Version, Said: String;
begin
  Version := AskVersion(Exe, Params, Said);
  Result := '';
  if not GDryRun then Result := StillThere(Version, Said);
end;

// ---------------------------------------------------------------------------
// Fill a template: @@NAME@@ markers are replaced, the file is written to Target.
// ---------------------------------------------------------------------------

var
  GKeys, GValues: array of String;

procedure ClearVars;
begin
  SetArrayLength(GKeys, 0);
  SetArrayLength(GValues, 0);
end;

procedure SetVar(const Key, Value: String);
var
  N: Integer;
begin
  N := GetArrayLength(GKeys);
  SetArrayLength(GKeys, N + 1);
  SetArrayLength(GValues, N + 1);
  GKeys[N] := Key;
  GValues[N] := Value;
end;

function Fill(const Text: String): String;
var
  I: Integer;
begin
  Result := Text;
  for I := 0 to GetArrayLength(GKeys) - 1 do
    Result := ReplaceAll(Result, '@@' + GKeys[I] + '@@', GValues[I]);
end;

// Test mode: /SHOWFILES puts the text of every file that would be written into the log, so a test can read it.
procedure ShowFileInLog(const Name, Text: String);
begin
  if GDryRun and SwitchGiven('SHOWFILES') then
    LogLine('--- ' + Name + ' would contain:' + #13#10 + Text + #13#10 + '--- end of ' + Name);
end;

procedure WriteFromTemplate(const Template, Target: String);
var
  Text: String;
begin
  Text := Fill(LoadTemplate(Template));
  ShowFileInLog(ExtractFileName(Target), Text);
  if not GDryRun then
    ForceDirectories(ExtractFilePath(Target));
  SaveAsciiFile(Target, Utf8Encode(Text));               // only the scripts for WSL2 can have other letters, and they set this code page
  if not GDryRun then
    FileLog('Wrote ' + Target);
end;

// The readme is plain text for people, so it can hold any characters: write it as UTF-8.
procedure WriteReadme(const Text: String);
var
  Lines: TArrayOfString;
  Remaining, Line: String;
  N: Integer;
begin
  SetArrayLength(Lines, 0);
  Remaining := ReplaceAll(Text, #13#10, #10);
  while Remaining <> '' do
  begin
    SplitOnce(Remaining, #10, Line, Remaining);
    N := GetArrayLength(Lines);
    SetArrayLength(Lines, N + 1);
    Lines[N] := Line;
  end;
  if GDryRun then
  begin
    LogLine('(dry run) would write the readme');
    ShowFileInLog('README.txt', Text);
    Exit;
  end;
  SaveStringsToUTF8File(AppDir + '\README.txt', Lines, False);
end;

// ---------------------------------------------------------------------------
// Values every template can use
// ---------------------------------------------------------------------------

function ListenAddress: String;
begin
  if Cfg.Lan then Result := '0.0.0.0' else Result := '127.0.0.1';
end;

// Browsers do not keep a secure cookie for a page that comes from another computer over plain http, so signing in to n8n
// would not work there.
function SecureCookie: String;
begin
  Result := TrueOrFalse(not Cfg.Lan);
end;

// The folder for the files that workflows read and write. n8n v2 and n8n v3 let their nodes use only this one: .n8n-files in the
// home folder. An n8n in Docker has its own home folder, and there it is this folder of Windows.
function FilesFolder: String;
var
  Source: String;
begin
  if Cfg.Method = MethodDocker then
  begin
    Result := AppDir + '\local-files';
    // A container that a person made can have another folder of Windows for them.
    if (FilesInDocker(Source) = 'bind') and ((Copy(Source, 2, 1) = ':') or (Copy(Source, 1, 2) = '\\')) then Result := Source;
  end
  else if Cfg.Method = MethodWsl then
    Result := WslFilesFolder
  else
    Result := GetEnv('USERPROFILE') + '\.n8n-files';
end;

// It can also have a Docker volume for them, and Windows cannot open that one.
function HasFilesFolder: Boolean;
var
  Source: String;
begin
  Result := (Cfg.Method <> MethodDocker) or (FilesInDocker(Source) <> 'volume');
end;

// Makes the folder, so that the icon "n8n files" in the Start menu has something to open. (For Linux wsl.iss does it.)
procedure MakeFilesFolder;
begin
  if not HasFilesFolder then Exit;
  if GDryRun then
    LogLine('(dry run) would make the folder ' + FilesFolder)
  else if not ForceDirectories(FilesFolder) then
    LogLine('Warning: The folder ' + FilesFolder + ' could not be created. ' + SysErrorMessage(DLLGetLastError));
end;

// Takes a file or a folder with secrets in it away from other people who use this computer. Only this user, the administrators
// and Windows itself can open it then. Windows is told their numbers, as the names differ by language.
procedure ForOwnerOnly(const Path: String);
var
  Lines: TArrayOfString;
  User, Rest, Rights: String;
  Code: Integer;
begin
  if GDryRun then
  begin
    LogLine('(dry run) would let only this user open ' + Path);
    Exit;
  end;
  if DirExists(Path) then Rights := ':(OI)(CI)(F)"' else Rights := ':(F)"';
  // It prints the name and the number: "pc\name","S-1-5-21-..."
  CaptureTool(ExpandConstant('{sys}\whoami.exe'), '/user /fo csv /nh', Lines, Code);
  SplitOnce(FirstNonEmpty(Lines), '","', Rest, User);
  User := ReplaceAll(User, '"', '');
  if (Code = 0) and (Pos('S-1-', User) = 1) then
    if CaptureTool(ExpandConstant('{sys}\icacls.exe'), Q(Path) + ' /inheritance:r /grant:r "*' + User + Rights +
         ' "*S-1-5-18' + Rights + ' "*S-1-5-32-544' + Rights, Lines, Code) and (Code = 0) then Exit;
  LogLine('Warning: The permissions of ' + Path + ' could not be restricted. Other users of this computer may be able to read it. ' +
    FirstNonEmpty(GCaptureErrors) + ' ' + FirstNonEmpty(Lines));
end;

procedure SetCommonVars;
var
  Places: String;
begin
  ClearVars;
  SetVar('PROJECT_URL', '{#AppUrl}');
  SetVar('UPDATE_URL', '{#UpdateUrl}');
  SetVar('CHECK_UPDATES', B2S(Cfg.CheckUpdates));
  SetVar('STOP_SECONDS', IntToStr(N8nStopSeconds));
  // The Read me names all places with data twice: in a table, and in a list of its own.
  Places := Trim(DataLocationText + #13#10 + OtherDataText);
  SetVar('DATA_TABLE', ReplaceAll(Places, #13#10, #13#10 + StringOfChar(' ', 25)));
  SetVar('DATA_LIST', ReplaceAll(Places, #13#10, #13#10 + '   '));
  SetVar('DATA_PLACE', DataLocationText);
  SetVar('DOCKER_NAME', Cfg.DockerName);
  SetVar('DOCKER_VOLUME', Cfg.DockerVolume);
  SetVar('IMAGE', GDockerImage);
  SetVar('TZ', Cfg.DockerTz);
  SetVar('VERSION', '{#AppVersion}');
  SetVar('METHOD', MethodTitle(Cfg.Method));
  SetVar('PORT', IntToStr(Cfg.Port));
  SetVar('BROKER_PORT', IntToStr(Cfg.Port + 1));
  SetVar('URL', LocalUrl(Cfg.Port));
  SetVar('LISTEN', ListenAddress);
  SetVar('APP_DIR', AppDir);
  SetVar('DATE', GetDateTimeString('yyyy-mm-dd hh:nn', '-', ':'));
  SetVar('N8N_VERSION', GN8nVersion);
  SetVar('SECURE_COOKIE', SecureCookie);
  if Cfg.Method <> MethodDocker then                  // there it goes with the version, see EnvText
    SetVar('UNVERIFIED', TrueOrFalse(WantsUnverified('2')));
  if Cfg.Method = MethodWsl then
    SetWslVars;
end;

// ---------------------------------------------------------------------------
// The settings file, n8n-env.cmd
// ---------------------------------------------------------------------------

const
  // The two remarks of env-wsl.cmd about the address that n8n listens on.
  WslReachesThis = 'rem Listen address in Linux. This value makes n8n accessible from this computer only.';
  WslReachesAll = 'rem Listen address in Linux. This value makes n8n accessible from this computer and from other devices on the network.';
  CookieRemark = 'rem Secure cookie. Must be false if other devices access n8n over HTTP, because web browsers reject secure cookies over HTTP.';
  ZoneRemark = 'rem Disabled, because this installation used the n8n default (America/New_York) until now. To enable it, remove "rem".';

// The part of a settings file with this text in it, from one blank line to the next.
function PartWith(const Text, What: String): String;
var
  Rest: String;
begin
  Rest := Text;
  repeat
    SplitOnce(Rest, #13#10#13#10, Result, Rest);
  until (Pos(What, Result) > 0) or (Rest = '');
end;

// Text has the settings that an n8n in WSL2 had in its start script (see WslSettingsFromStartScript). They stay the bytes that
// they are. Above them goes the top of the new settings file, and below them what that has and the start script did not have:
// the time zone, the community nodes and the check for newer versions. The time zone is switched off, as it would move the times
// of the workflows.
procedure MakeSettingsFile(const NewFile: String; var Text: AnsiString);
var
  Top, Zone: String;
begin
  if Text[Length(Text)] <> #10 then
    Insert(#13#10, Text, Length(Text) + 1);
  if SwitchGiven('TZ') or (Pos('GENERIC_TIMEZONE', Text) = 0) then
  begin
    Zone := PartWith(NewFile, 'GENERIC_TIMEZONE');
    if not SwitchGiven('TZ') then
      Zone := ReplaceAll(Zone, 'set "', ZoneRemark + #13#10 + 'rem set "');
    Insert(Zone + #13#10#13#10, Text, Length(Text) + 1);
  end;
  if Pos(UnverifiedSetting, Text) = 0 then
    Insert(PartWith(NewFile, UnverifiedSetting) + #13#10#13#10, Text, Length(Text) + 1);
  Insert(PartWith(NewFile, 'N8N_CHECK_UPDATES') + #13#10, Text, Length(Text) + 1);
  SplitOnce(NewFile, #13#10#13#10, Top, Zone);
  Insert(Top + #13#10, Text, 1);
end;

// The files as they were before. When the install does not work out, they come back.
type
  TFileBefore = record
    Path: String;
    Existed: Boolean;
    Text: AnsiString;
  end;

var
  GFilesBefore: array of TFileBefore;

// What a file has in it, or that there is none. Source is where the file from before is, when the one at Path has been changed already.
function FileBefore(const Path, Source: String): TFileBefore;
begin
  Result.Path := Path;
  Result.Existed := FileExists(Source);
  if Result.Existed and not LoadStringFromFile(Source, Result.Text) then
    RaiseException('Could not read ' + Source + '.');
end;

// Remembers it for PutFilesBack. What is remembered first counts.
procedure RememberFile(const Path, Source: String);
var
  N, I: Integer;
begin
  N := GetArrayLength(GFilesBefore);
  for I := 0 to N - 1 do
    if CompareText(GFilesBefore[I].Path, Path) = 0 then Exit;
  SetArrayLength(GFilesBefore, N + 1);
  GFilesBefore[N] := FileBefore(Path, Source);
end;

procedure PutFileBack(const Before: TFileBefore);
var
  Same: Boolean;
begin
  if Before.Existed then
    Same := FileExists(Before.Path) and (GetSHA256OfFile(Before.Path) = GetSHA256OfString(Before.Text))
  else
    Same := not FileExists(Before.Path);
  if GDryRun and (Pos('|' + Lowercase(Before.Path) + '|', GWouldWrite) > 0) then Same := False;
  if Same then Exit;

  if Before.Existed then
  begin
    if GDryRun then
      LogLine('(dry run) would put back ' + Before.Path)
    else if not SaveStringToFile(Before.Path, Before.Text, False) then
      RaiseException('Could not write to ' + Before.Path + '.');
  end
  else if GDryRun then
    LogLine('(dry run) would delete ' + Before.Path)
  else if not DeleteFile(Before.Path) then
    RaiseException('Could not delete ' + Before.Path + '.');
end;

procedure PutFilesBack;
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(GFilesBefore) - 1 do
    PutFileBack(GFilesBefore[I]);
end;

// "Restore a backup": the folder of the backup that the settings and the data come from in this run, or ''. (See BackupFor in change.iss.)
var
  GBackupToRestore: String;

// The folder with the settings in that backup, or '' when those of today count.
function FilesOfBackup: String;
begin
  Result := SettingsOf(GBackupToRestore, AppDir);
  if Result = AppDir then Result := '';
end;

function BackupHas(const Name: String): Boolean;
begin
  Result := (FilesOfBackup <> '') and FileExists(FilesOfBackup + '\' + Name);
end;

function TextInBackup(const Name: String): AnsiString;
begin
  FailIf(ReadNeededFile('The backup file', FilesOfBackup + '\' + Name, Result));
  CorrectText(Result, Name, FilesOfBackup);
end;

function IsSetAside(const Path: String): Boolean; forward;

// Brings back a file that only the person writes. One that is there only today would still count, so it gets another name.
procedure RestoreOwnFile(const Name: String);
var
  Path, Aside, ToDo, Problem, State: String;
  Text: AnsiString;
begin
  State := 'A file that is not included in the backup could not be renamed.';
  if FilesOfBackup = '' then Exit;
  Path := AppDir + '\' + Name;
  if BackupHas(Name) then
  begin
    Text := TextInBackup(Name);
    ShowFileInLog(Name, Text);
    RememberFile(Path, Path);
    SaveAsciiFile(Path, Text);
    LogLine('Restored from the backup: ' + Name);
  end
  else if FileExists(Path) and not IsSetAside(Path) then
  begin
    Aside := OldNameFor(Path);
    RememberFile(Path, Path);
    RememberFile(Aside, Aside);
    ToDo := CloseFile;
    repeat
      Problem := RenamePath(Path, Aside);
    until (Problem = '') or not InUseTryAgain(State, [Path], True, ToDo, Problem);
    if Problem <> '' then Fail(ErrorMessage(State, ToDo, Problem));
    NoteWouldWrite(Path);
    NoteWouldWrite(Aside);
    SayAtTheEnd(Name + ' is not included in the backup and was renamed to ' + ExtractFileName(Aside) + '.');
  end;
end;

// A new install gets its settings file from the template. One that is there belongs to the user, so it stays as it is. Only
// what was chosen differently now is changed in it, each in its own line. A line that Setup does not find is no reason to add
// one: n8n can get the value from a line that Setup cannot read, and a new one at the end would count more. The one in a backup
// that is restored is written in the same way.
// The settings of another install option are not read any more. They can hold the key that opens the passwords which that n8n
// has saved, so they are not overwritten: these files get other names.
var
  GSettingsBefore, GSettingsNow: TArrayOfString;
  GOldSettings: String;                  // their names, until the last page says them

// Test mode: would this file have another name by now?
function IsSetAside(const Path: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  if not GDryRun then Exit;
  for I := 0 to GetArrayLength(GSettingsBefore) - 1 do
    if CompareText(GSettingsBefore[I], Path) = 0 then Result := True;
end;

procedure SetSettingsAside(const Paths: TArrayOfString);
var
  NewName, Names, State, ToDo, Problem: String;
  I, N: Integer;
begin
  Names := '';
  for I := 0 to GetArrayLength(Paths) - 1 do
    if FileExists(Paths[I]) then
    begin
      NewName := OldNameFor(Paths[I]);
      State := 'The settings file could not be renamed: ' + Paths[I];
      ToDo := CloseFile;
      repeat
        Problem := ReplaceAll(RenamePath(Paths[I], NewName), Paths[I] + #13#10, '');     // (State names the file already)
      until (Problem = '') or not InUseTryAgain(State, [Paths[I]], True, ToDo, Problem);
      if Problem <> '' then Fail(ErrorMessage(State, ToDo, Problem));
      N := GetArrayLength(GSettingsNow);
      SetArrayLength(GSettingsBefore, N + 1);
      SetArrayLength(GSettingsNow, N + 1);
      GSettingsBefore[N] := Paths[I];
      GSettingsNow[N] := NewName;
      if Names <> '' then Names := Names + ' and ';
      Names := Names + ExtractFileName(NewName);
    end;
  // A move to Docker sets some of them aside before the new n8n starts, and the others when it works.
  if (GOldSettings <> '') and (Names <> '') then Names := Names + ' and ';
  Names := Names + GOldSettings;
  GOldSettings := '';
  if Names = '' then Exit;
  if GMoved then
    SayAtTheEnd('The settings are now stored in .env. The previous settings were saved as ' + Names + '.')
  else if MovesToDocker(AppDir) then
    GOldSettings := Names
  else
    SayAtTheEnd('The settings of the previous installation were saved as ' + Names + '.');
end;

// After an install that failed.
procedure PutSettingsBack;
var
  I: Integer;
begin
  if GDryRun then Exit;
  for I := 0 to GetArrayLength(GSettingsNow) - 1 do
  begin
    DeleteFile(GSettingsBefore[I]);
    RenameFile(GSettingsNow[I], GSettingsBefore[I]);
  end;
end;

procedure WriteSettingsFile(const Template: String);
var
  Old, Text, Today: AnsiString;
  Path, From, Value, Address: String;
  Moved, Restored: Boolean;
begin
  Path := SettingsFile(AppDir);
  From := SettingsOf(GBackupToRestore, AppDir);
  Restored := From <> AppDir;
  Moved := WslSettingsFromStartScript(From, Text);
  if not Restored and
     (not (Moved or FileExists(Path)) or not ((LoadState('method', '') = Cfg.Method) or HasKeptSettings(AppDir))) then
  begin
    if Moved then SetSettingsAside([StartScript(AppDir)]) else SetSettingsAside([Path]);
    WriteFromTemplate(Template, Path);
    Exit;
  end;
  if Moved then
    MakeSettingsFile(Fill(LoadTemplate(Template)), Text)
  else
  begin
    FailIf(ReadNeededFile('The settings file', SettingsFile(From), Old));
    Text := Old;
  end;
  CorrectText(Text, 'n8n-env.cmd', From);
  if not Restored and not Moved then Old := Text;       // (That was done before, see CorrectPaths, but not in test mode.)
  if not Restored and (GBackupToRestore <> '') then
    SayAtTheEnd('The backup does not include ' + ExtractFileName(Path) + '. The existing file was kept.');
  // The data stays in the folder of today, also when somebody has moved it since that backup. (See KeepPlaceOfData.)
  if Restored and not IsSetAside(Path) and LoadStringFromFile(Path, Today) then
  begin
    CorrectText(Today, 'n8n-env.cmd', AppDir);
    Text := TakeSetting(Text, 'N8N_USER_FOLDER', Today);
  end;

  if (Cfg.Port <> InstallPort(From)) or (SwitchGiven('PORT') and not ReadSetting(Text, 'N8N_PORT', Value)) then
  begin
    Text := ChangeSetting(Text, 'N8N_PORT', IntToStr(Cfg.Port));
    if Cfg.Method <> MethodWsl then                     // there the start script works it out
      Text := ChangeSetting(Text, 'N8N_RUNNERS_BROKER_PORT', IntToStr(Cfg.Port + 1));
  end;
  if (Cfg.Lan <> InstallLan(From)) and (Cfg.Method <> MethodWsl) then
  begin
    Text := ChangeSetting(Text, 'N8N_LISTEN_ADDRESS', ListenAddress);
    // Up to version 0.3.1 the remark said how it was at that time, and the line was there only for other devices.
    if not ReadSetting(Text, 'N8N_SECURE_COOKIE', Value) then
      Text := ChangeLine(Text, 'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).',
        CookieRemark + #13#10 + 'set "N8N_SECURE_COOKIE=true"');
    Text := ChangeLine(Text, 'rem Other devices open n8n over plain http, so the login cookie cannot be marked secure.', CookieRemark);
    Text := ChangeSetting(Text, 'N8N_SECURE_COOKIE', SecureCookie);
  end;
  // At which address other devices connect to this computer belongs to this computer too, and a backup can be from another one.
  if Restored and (Cfg.Method <> MethodWsl) then
  begin
    Address := ListenAddress;
    if (Cfg.Lan = InstallLan(AppDir)) and InstallSetting(AppDir, 'N8N_LISTEN_ADDRESS', Value) then Address := Value;
    if not ReadSetting(Text, 'N8N_LISTEN_ADDRESS', Value) then Value := '0.0.0.0';            // that is what n8n does without the line
    if Value <> Address then Text := ChangeSetting(Text, 'N8N_LISTEN_ADDRESS', Address);
  end;
  // The address inside Linux goes with the distribution and its network, see WslChooseListen. (A line that is missing stays so when neither changes.)
  if Cfg.Method = MethodWsl then
  begin
    Address := Fill('@@WSL_LISTEN@@');
    if not ReadSetting(Text, 'N8N_LISTEN', Value) and (Cfg.Lan = InstallLan(From)) and (Address <> '::') and
       (CompareText(InstallRecord(From, 'wsl_distro'), Cfg.WslDistro) = 0) then Value := Address;
    if Value <> Address then Text := ChangeSetting(Text, 'N8N_LISTEN', Address);
    if IsReached then Text := ChangeLine(Text, WslReachesThis, WslReachesAll) else Text := ChangeLine(Text, WslReachesAll, WslReachesThis);
  end;
  if Cfg.CheckUpdates <> InstallChecksUpdates(From) then
    Text := ChangeSetting(Text, 'N8N_CHECK_UPDATES', B2S(Cfg.CheckUpdates));
  ReadSetting(Text, UnverifiedSetting, Value);
  if Cfg.UnverifiedChosen and (Cfg.Unverified <> AllowsUnverified(Value, '2')) then
    Text := ChangeSetting(Text, UnverifiedSetting, TrueOrFalse(Cfg.Unverified));
  if SwitchGiven('TZ') and (not ReadSetting(Text, 'GENERIC_TIMEZONE', Value) or (Value <> Cfg.DockerTz)) then
    Text := ChangeSetting(Text, 'GENERIC_TIMEZONE', Cfg.DockerTz);

  if (Text = Old) and not Restored then
    LogLine('Settings preserved. n8n-env.cmd was not changed.')
  else
  begin
    ShowFileInLog(ExtractFileName(Path), Text);
    SaveAsciiFile(Path, Text);
    if Restored and (Text = Old) then
      LogLine('Restored from the backup: n8n-env.cmd')
    else if Restored then
      LogLine('Restored from the backup: n8n-env.cmd. Settings of this computer and changed options were updated.')
    else if Moved then
      LogLine('Settings preserved. The settings in start-n8n.cmd were moved to n8n-env.cmd.')
    else
      LogLine('Settings preserved. Changed options were updated in n8n-env.cmd.');
  end;
  // On Windows n8n starts in this folder, so it reads a file .env here too.
  if Cfg.Method <> MethodWsl then RestoreOwnFile('.env');
end;

// ---------------------------------------------------------------------------
// The readme that sits next to the launcher
// ---------------------------------------------------------------------------

// Whether "Update n8n" in the Start menu starts a copy of Setup, see update-setup.iss.
function SetupIsKept: Boolean; forward;
// These are in firewall.iss.
function FirewallInReadme: String; forward;
function WslNetworkInReadme: String; forward;
procedure SetForwardingStep; forward;

procedure WriteReadmeFile;
var
  MethodText, Source, Copying, Next: String;
begin
  SetCommonVars;
  Copying := '';
  Next := '';
  if Cfg.Method = MethodDocker then
  begin
    Copying := CopyFromDockerText;
    if IsOlder(GN8nVersion, '3') then
      Next := #13#10#13#10 + '"Update n8n" installs the latest version of n8n v2. To install n8n v3, select' + #13#10 + '"Upgrade to n8n v3".';
    if CodeNodesInside(SettingsOf(GBackupToRestore, AppDir)) then
      SetVar('DOCKER_CODE', 'Code nodes run in the n8n container and support JavaScript only. Python is not' + #13#10 +
        'available, because N8N_RUNNERS_MODE is set to internal in the settings file.')
    else
      SetVar('DOCKER_CODE', 'Code nodes support JavaScript and Python and run in a separate container. The' + #13#10 +
        'Python modules available for import are specified in the settings file.');
    SetVar('SETTINGS_FILE', EnvFile(AppDir));
    SetVar('CHECK_OFF', 'N8N_CHECK_UPDATES=0');
    if StartsWithDocker then
      SetVar('DOCKER_RESTART', 'The container starts automatically with Docker Desktop.')
    else
      SetVar('DOCKER_RESTART', 'The container does not start automatically with Docker Desktop.');
    if FilesInDocker(Source) = 'volume' then
      SetVar('DOCKER_FILES', 'Workflows can read and write files in the Docker volume "' + Source + '".' + #13#10 +
        'Path in n8n: /home/node/.n8n-files' + #13#10 + 'To view the files, open Docker Desktop and select Volumes.')
    else
      SetVar('DOCKER_FILES', 'Workflows can read and write files in the folder "n8n files" (Start menu).' + #13#10 +
        'Path in n8n: /home/node/.n8n-files');
  end
  else
  begin
    SetVar('SETTINGS_FILE', SettingsFile(AppDir));
    SetVar('CHECK_OFF', 'set "N8N_CHECK_UPDATES=0"');
    SetVar('FILES_FOLDER', FilesFolder);
    Next := #13#10#13#10 + 'n8n v3 is available for Docker only. To install it, run the installer and select' + #13#10 + '"Move to Docker".';
    if Cfg.Method = MethodWsl then
      Copying := ' For the command, see "Data location" above.';
  end;
  SetVar('COPY_TEXT', Copying);
  SetVar('NEXT_VERSION', Next);
  if SetupIsKept then
    SetVar('HOW_TO_UPDATE', '   1. Select "Update n8n" in the Start menu. The installer opens and updates' + #13#10 +
      '      itself if a newer version is available.' + #13#10 +
      '   2. With "Update n8n" selected, click Next. The data is backed up first.')
  else
    SetVar('HOW_TO_UPDATE', '   1. Select "Update n8n" in the Start menu. The download page of the installer' + #13#10 +
      '      opens in the web browser. Download the installer and run it.' + #13#10 +
      '   2. Select "Update n8n". The data is backed up first.');
  SetVar('FIREWALL', FirewallInReadme);
  if (Cfg.Method = MethodDocker) and (GMoved or FileExists(AppDir + '\moved-to-docker.txt')) then
    SetVar('MOVED', #13#10 + 'This installation was migrated to Docker. The file moved-to-docker.txt in the' + #13#10 +
      'installation folder lists the workflows that require review and the location of' + #13#10 + 'the previous data.' + #13#10)
  else
    SetVar('MOVED', '');
  if Cfg.Method = MethodDocker then MethodText := LoadTemplate('readme-docker.txt') + '@@MOVED@@' + SandboxNotes
  else if Cfg.Method = MethodWsl then
  begin
    SetVar('WSL_NETWORK', WslNetworkInReadme);
    SetForwardingStep;
    MethodText := LoadTemplate('readme-wsl.txt');
  end
  else MethodText := LoadTemplate('readme-npm.txt');
  if Cfg.Method <> MethodDocker then
    MethodText := MethodText + #13#10#13#10 + LoadTemplate('readme-limits.txt');
  SetVar('METHOD_TEXT', Fill(MethodText));
  WriteReadme(Fill(LoadTemplate('README.txt')));
end;
