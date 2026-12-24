// ---------------------------------------------------------------------------
// pages.iss - the screens of the installer
//
//   Welcome -> Express or Custom -> [install option -> folder -> network ->
//   Docker or WSL2 settings -> options] -> summary -> installing -> finish
//
// When there is an n8n already, the first page offers to update it, to go back
// to a backup of it (the next page asks which one), or Custom. Express and the
// ones for the n8n that is there skip everything in the brackets: the controls
// on those pages are filled with the usual settings, or with the ones of that
// n8n, so there is one code path for all.
//
// When Docker Desktop is not running, the page "Required Components" comes after
// the choice, before the folder or the summary, and starts it (components.iss).
// ---------------------------------------------------------------------------

type
  // Something to choose on the first page, with the texts below it. A text that is empty is not shown.
  TChoice = record
    Radio: TNewRadioButton;
    Head: TNewStaticText;         // one line in bold, for example which update there is
    Info: TNewStaticText;         // what it does
    Why, Help: TNewStaticText;    // the highlighted reason why it cannot be used, and what to do about that
  end;

var
  PageMode, PageMethod, PageNet, PageDocker, PageWsl, PageOptions: TWizardPage;
  PageRestore: TWizardPage;       // which backup to restore, see restore-backup.iss
  PageComponents: TWizardPage;    // what has to be started first, see components.iss

  // the first page: Express (ChoiceDocker, or ChoiceExpress without Docker) or Custom, or updating, upgrading or going back for the n8n
  // that is there
  LblNewer, LblNewerInfo, LblNotFound, LblNotFoundInfo, LblCutOff, LblCutOffInfo, LblChecking: TNewStaticText;
  BtnDownload, BtnBrowse, BtnModeRecheck: TNewButton;
  ChoiceDocker, ChoiceExpress, ChoiceUpdate, ChoiceUpgrade, ChoiceMove, ChoiceRestore, ChoiceCustom: TChoice;
  CbxInstalls: TNewComboBox;

  // the install options
  RbDocker, RbFolder, RbGlobal, RbWsl: TNewRadioButton;
  LblDockerInfo, LblFolderInfo, LblGlobalInfo, LblWslInfo: TNewStaticText;
  // Why an option is greyed out: Why is the reason in one highlighted line, Help says what was found and what to do
  LblDockerWhy, LblDockerHelp, LblGlobalWhy, LblGlobalHelp, LblWslWhy, LblWslHelp: TNewStaticText;
  BtnRecheck: TNewButton;

  // network
  EdPort: TNewEdit;
  CbLan: TNewCheckBox;
  LblPortStatus, LblLanNote: TNewStaticText;

  // Docker
  CbxDockerVersion: TNewComboBox;
  EdDockerTag, EdDockerName, EdDockerVolume, EdDockerTz: TNewEdit;
  LblNamesWhy: TNewStaticText;    // why the two names are greyed out
  CbSandbox: TNewCheckBox;        // the sandbox of the n8n Assistant (sandbox.iss)
  LblSandboxWhy, LblSandboxAbout, LblSandboxWarning, LblSandboxNeeds: TNewStaticText;

  // WSL
  CbxWslDistro: TNewComboBox;
  LblWslNote: TNewStaticText;

  // options
  CbDesktop, CbPath, CbCheckUpdates, CbUnverified: TNewCheckBox;
  LblPathWhy, LblCheckUpdates, LblUnverified: TNewStaticText;

  GAutoDir: String;          // the folder we suggested last; if the box still holds it, the user has not chosen
  GSwitchDir: String;        // /DIR= from the command line, which is then the only suggestion
  GUpdateDir: String;        // the folder of the n8n that is chosen in the list of the first page
  GAnswered: Boolean;        // the check for newer versions has ended, and the first page says what it found
  GClosing: Boolean;         // Setup closes without asking: the newest installer is being downloaded, or Windows has to be restarted
  GDownloadProblem: String;  // why Setup could not download it, or why the web browser did not open for that, and what to do about it
  GNotUpdated: Boolean;      // Setup could not download it
  GSetupDownload: String;    // how far that download is, or '' when there is none
  GUpdateAsked: Boolean;     // "Update n8n" in the Start menu has started Setup, and the newest installer has not been looked for yet
  GSkipsWelcome: Boolean;    // it goes on to the first page by itself then
  GWantDistro: String;       // /WSLDISTRO= from the command line
  GWantedMethod: String;     // /METHOD= from the command line
  GAutoExpress: String;      // the option of the Express install that Setup chose by itself on the first page
  GAutoChange: String;       // the same for the n8n that is there: what Setup chose by itself to do with it
  GAutoMethod: String;       // the option that Setup chose by itself on the page with the install options
  GUnverifiedClicked: Boolean;    // somebody clicked the box for community nodes, so it no longer goes along with the version
  GWantsSandbox: Boolean;    // the sandbox is wanted. Its box is without a tick all the same while it is greyed out
  GLineHeight: Integer;      // the height of one line of text on this screen, measured once

// ---------------------------------------------------------------------------
// Building blocks
// ---------------------------------------------------------------------------

// Setup scales what is on its own forms, but not the controls that code makes: their sizes have to go through
// ScaleX and ScaleY, and a line of text is measured with the font in use. Without that, a radio button or check box
// keeps its size for 100% display scaling and cuts its caption off at 150% or 250%.
function LineHeight: Integer;
var
  L: TNewStaticText;
begin
  if GLineHeight = 0 then
  begin
    L := TNewStaticText.Create(WizardForm);
    L.Parent := WizardForm;
    L.AutoSize := False;
    L.WordWrap := False;
    L.Caption := 'Wg';
    L.AdjustHeight;
    GLineHeight := L.Height;
    L.Free;
  end;
  Result := GLineHeight;
end;

// The height of a radio button or check box: a line of text with a little room, and never less than the usual 17.
function ControlHeight: Integer;
begin
  Result := LineHeight + ScaleY(4);
  if Result < ScaleY(17) then
    Result := ScaleY(17);
end;

// Shows Text, with its details as the tooltip (see TipMark).
// No letter is wider than a line is high. So a word of that many letters always fits, and only longer ones are measured.
procedure SetText(const L: TNewStaticText; const Text: String);
var
  Shown, Tip: String;
begin
  SplitOnce(Text, TipMark, Shown, Tip);
  L.Caption := BreakWords(Shown, L.Width div LineHeight, L);
  L.AdjustHeight;
  SetTip(L, Tip);
end;

function NewText(const Page: TWizardPage; const Text: String; const Indent: Integer; const Top: Integer; const Bold: Boolean): TNewStaticText;
begin
  Result := TNewStaticText.Create(Page);
  Result.Parent := Page.Surface;
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.ShowAccelChar := False;        // a folder can have a & in its name
  Result.Left := ScaleX(Indent);
  Result.Top := Top;
  Result.Width := Page.SurfaceWidth - Result.Left;
  if Bold then
    Result.Font.Style := [fsBold];
  SetText(Result, Text);
end;

function NewRadio(const Page: TWizardPage; const Caption: String; const Top: Integer): TNewRadioButton;
begin
  Result := TNewRadioButton.Create(Page);
  Result.Parent := Page.Surface;
  Result.Left := 0;
  Result.Top := Top;
  Result.Width := Page.SurfaceWidth;
  Result.Height := ControlHeight;
  Result.Caption := Caption;
end;

function NewCheck(const Page: TWizardPage; const Caption: String; const Top: Integer; const Checked: Boolean): TNewCheckBox;
begin
  Result := TNewCheckBox.Create(Page);
  Result.Parent := Page.Surface;
  Result.Left := 0;
  Result.Top := Top;
  Result.Width := Page.SurfaceWidth;
  Result.Height := ControlHeight;
  Result.Caption := Caption;
  Result.Checked := Checked;
end;

function NewEdit(const Page: TWizardPage; const Text: String; const Left, Top, Width: Integer): TNewEdit;
begin
  Result := TNewEdit.Create(Page);
  Result.Parent := Page.Surface;
  Result.Left := ScaleX(Left);
  Result.Top := Top;
  Result.Width := ScaleX(Width);
  Result.Text := Text;
end;

function NewCombo(const Page: TWizardPage; const Left, Top, Width: Integer): TNewComboBox;
begin
  Result := TNewComboBox.Create(Page);
  Result.Parent := Page.Surface;
  Result.Left := ScaleX(Left);
  Result.Top := Top;
  Result.Width := ScaleX(Width);
  Result.Style := csDropDownList;
end;

function Below(const Control: TControl; const Gap: Integer): Integer;
begin
  Result := Control.Top + Control.Height + ScaleY(Gap);
end;

// The colour of the line that says why something cannot be used: a warm one that reads on light and on dark backgrounds.
function WhyColor: TColor;
begin
  if IsDarkInstallMode then
    Result := $0054B4FF
  else
    Result := $00004EB0;
end;

// The background and the texts of a list in dark mode, as the dark style of the wizard has them.
function ListColor: TColor;
begin
  Result := $001F1F1F;
end;

function ListTextColor: TColor;
begin
  Result := $00FFFFFF;
end;

// The line that says why something cannot be used. It stands out (bold and coloured) and stays hidden until there is
// a reason to show.
function NewWhy(const Page: TWizardPage; const Indent: Integer): TNewStaticText;
begin
  Result := NewText(Page, '', Indent, 0, True);
  // The dark style of the wizard would paint over the colour; this control keeps its own.
  Result.StyleElements := [];
  Result.Font.Color := WhyColor;
  Result.Visible := False;
end;

// The text under it: what was found, what the program said, and what to do. Ordinary text, hidden until needed.
function NewHelp(const Page: TWizardPage; const Indent: Integer): TNewStaticText;
begin
  Result := NewText(Page, '', Indent, 0, False);
  Result.Visible := False;
end;

// The details of the two belong together, so both have the same tooltip.
procedure SetReason(const Why, Help: TNewStaticText; const WhyText, HelpText: String);
var
  Shown, Tip: String;
begin
  SetText(Why, WhyText);
  Why.Font.Color := WhyColor;
  SetText(Help, HelpText);
  SplitOnce(JoinText(WhyText, HelpText), TipMark, Shown, Tip);
  SetTip(Why, Tip);
  SetTip(Help, Tip);
end;

function NewButton(const Page: TWizardPage; const Caption: String): TNewButton;
begin
  Result := TNewButton.Create(Page);
  Result.Parent := Page.Surface;
  Result.Caption := Caption;
  Result.Width := WizardForm.CalculateButtonWidth([Caption]);
  Result.Height := ScaleY(23);
  if Result.Height < ControlHeight then
    Result.Height := ControlHeight;
end;

// Gives a button another name.
procedure NameButton(const Button: TNewButton; const Caption, Tip: String);
begin
  SetTip(Button, Tip);
  if Button.Caption = Caption then Exit;
  Button.Caption := Caption;
  Button.Width := WizardForm.CalculateButtonWidth([Caption]);
end;

// Puts a text on the page, Gap below Top, and returns where the next one starts. A text that is empty takes no room.
function PlaceText(const L: TNewStaticText; const Show: Boolean; const Gap, Top: Integer): Integer;
begin
  Result := Top;
  L.Visible := Show and (L.Caption <> '');
  if not L.Visible then Exit;
  L.Top := Top + ScaleY(Gap);
  Result := Below(L, 0);
end;

type
  TMonitorInfo = record
    Size, Left, Top, Right, Bottom, WorkLeft, WorkTop, WorkRight, WorkBottom, Flags: Integer;
  end;

function MonitorFromWindow(Wnd: HWND; Flags: Cardinal): THandle;
  external 'MonitorFromWindow@user32.dll stdcall';
function GetMonitorInfo(Monitor: THandle; var Info: TMonitorInfo): BOOL;
  external 'GetMonitorInfoW@user32.dll stdcall';

// Makes the window higher by what a page needs more than it has, as far as the screen allows, and keeps it on the screen.
// Bottom is where the last text of the page ends. Returns whether the page has the room now.
function MakeRoom(const Page: TWizardPage; const Bottom: Integer): Boolean;
var
  Info: TMonitorInfo;
  More, Place: Integer;
begin
  Result := Bottom <= Page.SurfaceHeight;
  if Result then Exit;
  Info.Size := 40;
  if GetMonitorInfo(MonitorFromWindow(WizardForm.Handle, 2), Info) then
  begin
    More := Bottom - Page.SurfaceHeight;
    if More > Info.WorkBottom - Info.WorkTop - WizardForm.Height then
      More := Info.WorkBottom - Info.WorkTop - WizardForm.Height;
    if More > 0 then
    begin
      Place := WizardForm.Top - More div 2;
      WizardForm.Height := WizardForm.Height + More;
      if Place + WizardForm.Height > Info.WorkBottom then Place := Info.WorkBottom - WizardForm.Height;
      if Place < Info.WorkTop then Place := Info.WorkTop;
      WizardForm.Top := Place;
      FileLog('Window height increased by ' + IntToStr(More) + ' pixels for the page "' + Page.Caption + '".');
    end;
  end;
  Result := Bottom <= Page.SurfaceHeight;
end;

// A page on which not everything has room says so in the log. Bottom is where its last text ends.
procedure LogNoRoom(const Page: TWizardPage; const Bottom: Integer);
begin
  if Bottom > Page.SurfaceHeight then
    FileLog('Insufficient space on the page "' + Page.Caption + '": ' + IntToStr(Bottom) + ' pixels required, ' + IntToStr(Page.SurfaceHeight) + ' available.');
end;

function NewChoice(const Page: TWizardPage): TChoice;
begin
  Result.Radio := NewRadio(Page, '', 0);
  Result.Head := NewText(Page, '', 22, 0, True);
  Result.Info := NewText(Page, '', 22, 0, False);
  Result.Why := NewWhy(Page, 22);
  Result.Help := NewHelp(Page, 22);
end;

// The tooltip of Info is the one of the whole choice, except for the reason why it cannot be used, which has its own.
procedure SetChoice(const Choice: TChoice; const Title: String; const CanUse: Boolean; const Head, Info, Why, Help: String);
begin
  Choice.Radio.Caption := Title;
  Choice.Radio.Enabled := CanUse;
  SetText(Choice.Head, Head);
  SetText(Choice.Info, Info);
  SetTip(Choice.Radio, TipOf(Choice.Info));
  SetTip(Choice.Head, TipOf(Choice.Info));
  SetReason(Choice.Why, Choice.Help, Why, Help);
end;

// Puts a choice on the page at Top, or hides it, and returns where the next one starts, Gap below it. List is a list that
// belongs to the choice and stands under its radio button when there is more than one thing in it, or nil.
function PlaceChoice(const Choice: TChoice; const List: TNewComboBox; const Show: Boolean; const Gap, Top: Integer): Integer;
begin
  Result := Top;
  Choice.Radio.Visible := Show;
  if Show then
  begin
    Choice.Radio.Top := Top;
    Result := Below(Choice.Radio, 1);
  end;
  if List <> nil then
  begin
    List.Visible := Show and (List.Items.Count > 1);
    if List.Visible then
    begin
      List.Top := Result + ScaleY(2);
      Result := Below(List, 5);
    end;
  end;
  Result := PlaceText(Choice.Head, Show, 0, Result);
  Result := PlaceText(Choice.Info, Show, 0, Result);
  Result := PlaceText(Choice.Why, Show, 3, Result);
  Result := PlaceText(Choice.Help, Show, 0, Result);
  if Show then
    Result := Result + ScaleY(Gap);
end;

// ---------------------------------------------------------------------------
// Where we are in the wizard
// ---------------------------------------------------------------------------

const
  ModeExpress = 'express';
  ModeUpdate = 'update';
  ModeUpgrade = 'upgrade';
  ModeMove = 'move';
  ModeRestore = 'restore';
  ModeCustom = 'custom';

// Test mode: /FAKECHOICE=update, upgrade, move, restore, custom, express, express-with-docker or express-without-docker stands for what a person
// would choose on the first page. '' without it.
function FakeChoice: String;
begin
  Result := '';
  if GDryRun then Result := Switch('FAKECHOICE', '');
end;

// What was chosen on the first page. A silent install shows no page: it is an Express install, or a Custom one when
// /METHOD= names an install option.
function ModeChoice: String;
begin
  Result := FakeChoice;
  if (Result = 'express-with-docker') or (Result = 'express-without-docker') then Result := ModeExpress;
  if Result <> '' then Exit;
  if WizardSilent then
  begin
    if GWantedMethod = '' then Result := ModeExpress else Result := ModeCustom;
  end
  else if ChoiceUpdate.Radio.Checked then Result := ModeUpdate
  else if ChoiceUpgrade.Radio.Checked then Result := ModeUpgrade
  else if ChoiceMove.Radio.Checked then Result := ModeMove
  else if ChoiceRestore.Radio.Checked then Result := ModeRestore
  else if ChoiceDocker.Radio.Checked or ChoiceExpress.Radio.Checked then Result := ModeExpress
  else Result := ModeCustom;
end;

function IsExpress: Boolean;
begin
  Result := ModeChoice = ModeExpress;
end;

function IsUpdate: Boolean;
begin
  Result := ModeChoice = ModeUpdate;
end;

function IsUpgrade: Boolean;
begin
  Result := ModeChoice = ModeUpgrade;
end;

// "Move to Docker" on the first page. (MovesToDocker also counts Custom install with Docker in the folder of such an n8n.)
function IsMove: Boolean;
begin
  Result := ModeChoice = ModeMove;
end;

// Going back to a backup.
function IsRestore: Boolean;
begin
  Result := ModeChoice = ModeRestore;
end;

// Is it about the n8n that is there? Then its folder and its settings stay as they are, and no page asks for them. (Or the settings are
// those of the backup.)
function ChangesExisting: Boolean;
begin
  Result := (ModeChoice <> ModeExpress) and (ModeChoice <> ModeCustom);
end;

function ChosenMethod: String;
begin
  if RbDocker.Checked then Result := MethodDocker
  else if RbGlobal.Checked then Result := MethodGlobal
  else if RbWsl.Checked then Result := MethodWsl
  else Result := MethodFolder;
end;

procedure ChooseMethod(const Method: String);
begin
  RbDocker.Checked := Method = MethodDocker;
  RbFolder.Checked := Method = MethodFolder;
  RbGlobal.Checked := Method = MethodGlobal;
  RbWsl.Checked := Method = MethodWsl;
end;

// A Custom install next to an n8n that is there needs a folder, a port and names of its own, so those are suggested. A
// silent install says itself what it wants, and is taken at its word.
function IsAnother: Boolean;
begin
  Result := (GetArrayLength(GInstalls) > 0) and (ModeChoice = ModeCustom) and
    (not WizardSilent or (FakeChoice <> ''));
end;

// The file of another Docker project in this folder, or ''. Docker Compose reads only one compose file in a folder, and the settings file of
// another project is not one to write in. Problem says why the settings file could not be read. Asks: when another program uses that file, Setup asks to close it.
function OtherProjectIn(const Dir: String; const Asks: Boolean; var Problem: String): String;
var
  Names: TArrayOfString;
  Text: AnsiString;
  I: Integer;
  Ours: Boolean;
begin
  Result := '';
  Problem := '';
  Ours := IsCompose(Dir);
  if FileExists(EnvFile(Dir)) then
  begin
    if Asks then Problem := ReadNeededFile('The settings file', EnvFile(Dir), Text)
    else if not LoadStringFromFile(EnvFile(Dir), Text) then Problem := CannotRead(EnvFile(Dir));
    if Problem <> '' then Exit;
    Ours := Ours or IsOurEnv(Text);
    // (One that an n8n without Docker reads there is its own, and it goes along when that one moves to Docker.)
    if not Ours and not MovesToDocker(Dir) and not SwitchesOption(Dir) then Result := '.env';
  end;
  if IsCompose(Dir) then Exit;
  if not Ours then
  begin
    Names := OverrideNames;
    for I := GetArrayLength(Names) - 1 downto 0 do
      if FileExists(Dir + '\' + Names[I]) then Result := Names[I];
    if FileExists(Dir + '\compose.yml') then Result := 'compose.yml';
  end;
  Names := ['docker-compose.yaml', 'docker-compose.yml', 'compose.yaml'];
  for I := 0 to GetArrayLength(Names) - 1 do
    if FileExists(Dir + '\' + Names[I]) then Result := Names[I];
end;

// The first folder where a new n8n can go: this one, or the same name with -2, -3 and so on behind it. One with an n8n is not free, and for
// Docker not one with another Docker project. Why has those projects, for the log.
function FreeDir(const Method, Usual: String; var Why: String): String;
var
  Other, Problem: String;
  I: Integer;
begin
  Result := Usual;
  Why := '';
  I := 2;
  while True do
  begin
    Other := '';
    if not HasInstall(Result) then
    begin
      if Method = MethodDocker then Other := OtherProjectIn(Result, False, Problem);
      if (Other = '') and (Problem = '') then Break;
      if Other = '' then Why := Why + 'The settings file ' + EnvFile(Result) + ' could not be read. '
      else Why := Why + 'The folder ' + Result + ' contains the file ' + Other + ' of another Docker project. ';
    end;
    Result := Usual + '-' + IntToStr(I);
    I := I + 1;
  end;
  if Why <> '' then Why := Why + 'Using ' + Result + '.';
end;

// The container that Setup paused in a run that was cut off (container.iss): its ID, or '' when there is none, its name, and the install folder.
var
  GPausedId, GPausedName, GPausedIn: String;

procedure FindPausedContainer; forward;

// The folder suggested for a method: %LOCALAPPDATA%\Programs\n8n, \n8n-docker, ... Next to an n8n that is there it is the
// next one without an n8n, like n8n-2. A user account has room for one n8n, so there it is the folder of that one.
function SuggestedDir(const Method: String; var Why: String): String;
var
  Usual: String;
  I: Integer;
begin
  Why := '';
  Result := GSwitchDir;
  if Result <> '' then Exit;
  Usual := ExpandConstant('{autopf}\') + DefaultFolderName(Method);
  Result := Usual;
  if IsAnother or not HasInstall(Usual) then Result := FreeDir(Method, Usual, Why);
  if not IsAnother then Exit;
  for I := GetArrayLength(GInstalls) - 1 downto 0 do
    if (Method = MethodGlobal) and (GInstalls[I].Method = MethodGlobal) then
      Result := GInstalls[I].Dir;
end;

// Keep the folder box in step with the chosen method, until the user has typed their own folder.
procedure UpdateSuggestedDir;
var
  Shown, Suggested, Why: String;
begin
  if ChangesExisting then Exit;
  Shown := WizardForm.DirEdit.Text;
  if (Shown = '') or (Shown = GAutoDir) then
  begin
    Suggested := SuggestedDir(ChosenMethod, Why);
    if (Why <> '') and (Suggested <> GAutoDir) then FileLog(Why);
    GAutoDir := Suggested;
    WizardForm.DirEdit.Text := GAutoDir;
  end;
end;

// ---------------------------------------------------------------------------
// Settings -> Cfg
// ---------------------------------------------------------------------------

const
  AfterDistro = ' (WSL';       // what comes after the name of a Linux distribution in the list of them

// The Linux distribution that is chosen in the list, or '' when there is none. (Its name can have that text in it too, so the last one counts.)
function ChosenDistro: String;
var
  I: Integer;
begin
  Result := '';
  if CbxWslDistro.ItemIndex < 0 then Exit;
  Result := CbxWslDistro.Items[CbxWslDistro.ItemIndex];
  I := Length(Result);
  while (I > 0) and (Copy(Result, I, Length(AfterDistro)) <> AfterDistro) do
    I := I - 1;
  Result := Copy(Result, 1, I - 1);
end;

// These are in sandbox.iss: why the n8n in this folder cannot have a sandbox, whether it had one until now, and whether the settings of
// an n8n switch it on.
function SandboxWhyNot(const Dir, Tag: String): String; forward;
function HadSandbox(const Dir: String): Boolean; forward;
function SandboxIsOn(const Text: AnsiString): Boolean; forward;

// Only a Custom install has the box for the sandbox. Everything else leaves an n8n with the sandbox that it has, or without one, unless a
// switch takes it away.
function WantsSandbox: Boolean;
var
  Dir: String;
begin
  Dir := CutBackslash(WizardDirValue);
  if ChosenMethod <> MethodDocker then
    Result := False
  else if ModeChoice = ModeCustom then
    Result := GWantsSandbox and (SandboxWhyNot(Dir, Trim(EdDockerTag.Text)) = '')
  else
    Result := S2B(Switch('SANDBOX', '1')) and HadSandbox(Dir);
end;

// Why a silent install with /SANDBOX=1 cannot add it, or ''.
function SandboxProblem: String;
var
  Why: String;
begin
  Result := '';
  if not WizardSilent or not S2B(Switch('SANDBOX', '0')) then Exit;
  if (ChosenMethod <> MethodDocker) or (ModeChoice <> ModeCustom) then
  begin
    Result := 'The n8n Assistant sandbox requires a Custom install with Docker. Add /METHOD=docker.';
    Exit;
  end;
  Why := SandboxWhyNot(CutBackslash(WizardDirValue), Trim(EdDockerTag.Text));
  if Why <> '' then Result := 'The n8n Assistant sandbox cannot be installed. ' + WithDetails(Why);
end;

procedure CollectConfig;
begin
  Cfg.Method := ChosenMethod;
  Cfg.Port := StrToIntDef(Trim(EdPort.Text), 0);
  Cfg.Lan := CbLan.Checked;
  Cfg.DockerName := Trim(EdDockerName.Text);
  Cfg.DockerVolume := Trim(EdDockerVolume.Text);
  Cfg.DockerChannel := CbxDockerVersion.ItemIndex;
  if Trim(EdDockerTag.Text) <> '' then
    Cfg.DockerChannel := ChannelCustom;
  Cfg.DockerCustomTag := Trim(EdDockerTag.Text);
  Cfg.DockerTz := Trim(EdDockerTz.Text);
  if (Cfg.DockerTz = '') and (Cfg.Method <> MethodDocker) then
    Cfg.DockerTz := IanaTimeZone;            // the page with that box is only shown for Docker
  Cfg.Sandbox := WantsSandbox;
  Cfg.WslDistro := ChosenDistro;
  Cfg.AddToPath := CbPath.Checked and (Cfg.Method = MethodFolder);
  Cfg.Desktop := CbDesktop.Checked;
  Cfg.CheckUpdates := CbCheckUpdates.Checked;
  Cfg.Unverified := CbUnverified.Checked;
  Cfg.UnverifiedChosen := GUnverifiedClicked or SwitchGiven('UNVERIFIEDNODES');
end;

// Can n8n be put on this port? Those below 1024 are meant for other programs, so they are not offered. An n8n that has one
// already keeps it.
function PortAllowed(const Port: Integer): Boolean;
var
  Dir: String;
begin
  Dir := CutBackslash(WizardDirValue);
  Result := ((Port >= 1024) and (Port <= 65534)) or ((Port > 0) and (Port = InstallPort(Dir))) or
    (HasPlain(Dir) and (IntToStr(Port) = GPlain.Port));
end;

// Returns an empty string when the settings are fine, otherwise a sentence saying what to fix.
function ProblemWithConfig: String;
begin
  Result := '';
  CollectConfig;
  if not PortAllowed(Cfg.Port) then
    Result := 'Enter a port number from 1024 to 65534. The default port is 5678.'
  else if (Cfg.Method = MethodDocker) and not IsSafeName(Cfg.DockerName) then
    Result := 'The container name is not valid. Use letters, numbers, periods, hyphens and underscores, starting with a letter or number.'
  else if (Cfg.Method = MethodDocker) and not IsSafeName(Cfg.DockerVolume) then
    Result := 'The data volume name is not valid. Use letters, numbers, periods, hyphens and underscores, starting with a letter or number.'
  else if (Cfg.Method = MethodDocker) and (Cfg.DockerChannel = ChannelCustom) and not IsTagSafe(Cfg.DockerCustomTag) then
    Result := 'The version is not a valid Docker image tag. Leave the box empty to use the selected version.'
  else if (Cfg.Method = MethodDocker) and (Cfg.DockerTz = '') then
    Result := 'Enter a time zone, for example Europe/London or UTC.'
  else if (Cfg.Method = MethodWsl) and (Cfg.WslDistro = '') then
    Result := 'Select a Linux distribution.'
  else if WizardSilent and (Cfg.Method = MethodWsl) and (GWantDistro <> '') and (CompareText(Cfg.WslDistro, GWantDistro) <> 0) then
    Result := NotInWsl(GWantDistro)
  else if (Cfg.Method = MethodWsl) and (WslArg(Cfg.WslDistro) = '') then
    Result := NotInWsl(Cfg.WslDistro)
  else
    Result := SandboxProblem;
end;

// What to do about a folder or a name that cannot be used. Express has no page where it can be changed.
function ChooseAnother(const What: String): String;
begin
  if IsExpress and not WizardSilent then
    Result := 'Select Custom install and use a different ' + What + '.'
  else
    Result := 'Use a different ' + What + '.';
end;

// Why an n8n in Docker cannot go into this folder, or ''. Other is the file of another Docker project that is in the way. Told: the user has seen it already, in
// a box with the button Try again.
function DockerFolderProblem(const Dir: String; var Other: String; var Told: Boolean): String;
begin
  Other := OtherProjectIn(Dir, True, Result);
  Told := SaysInUse(Result) and SomebodyIsThere;
  if Other = '' then Exit;
  Result := 'The folder contains the file ' + Other + ' of another Docker project. ';
  if HasInstall(Dir) then
    Result := Result + 'Move the file to another folder, then try again.'
  else
    Result := Result + ChooseAnother('folder');
end;

// Can an n8n in Docker go into this folder? Next to a folder with another Docker project there is a free one. Setup asks whether to use that, and then it is
// Dir. An n8n that is in the folder already stays there, and a silent install says itself what it wants. For both it is an error. Returns False when it cannot
// go there: Problem says why, or is '' when the user knows it already.
function UseFreeFolder(var Dir, Problem: String): Boolean;
var
  Other, Free, Why: String;
  Told: Boolean;
begin
  Problem := DockerFolderProblem(Dir, Other, Told);
  Result := Problem = '';
  if Result or ((Other <> '') and (HasInstall(Dir) or not SomebodyIsThere)) then Exit;
  if (Other <> '') or Told then Problem := '';
  if Other = '' then Exit;
  Free := FreeDir(MethodDocker, AddBackslash(ExtractFileDir(Dir)) + DefaultFolderName(MethodDocker), Why);
  Result := AskYesNo('The folder contains the file ' + Other + ' of another Docker project.' + #13#10#13#10 +
    'Setup can install n8n in this folder instead:' + #13#10 + Free + #13#10#13#10 +
    'Do you want to use this folder?', True);
  if not Result then Exit;
  Dir := Free;
  WizardForm.DirEdit.Text := Dir;
end;

// While another program is asked something, the window shows that Setup is busy, and a second click does not count.
procedure ShowBusy(const On: Boolean);
begin
  ShowBusyPointer(On);
  WizardForm.NextButton.Enabled := not On;
  WizardForm.BackButton.Enabled := not On;
end;

// ---------------------------------------------------------------------------
// Text that depends on what was found on this computer
//
// Every install option that cannot be used has a reason: its state in a highlighted line, and below it what to do.
// A state with an established name, like "not running", has the error message of the program (Docker, WSL, Node.js)
// as its tooltip. An error without such a name is on the page itself. Nothing is greyed out without a reason. A
// silent install gets the same texts, with the details, as its error message.
// ---------------------------------------------------------------------------

const
  WhereSilent = 0;     // the text is an error message, as nobody is looking at a page
  WherePage = 1;       // the first page and the one with the install options, which have a Check again button
  // About an n8n that is there. Another install option is no way out then, as the workflows are in this one.
  WhereUpdate = 2;     // the first page
  WhereRestore = 3;    // the page with the backups, which comes after it
  WhereComponents = 4; // the page "Required Components", which has a Try again button

  SupportedUntil = 'supported until at least December 1, 2027';

// Fills in what to do once the problem is solved, as that depends on where the text is shown.
function WithRecheck(const Text: String; const Where: Integer): String;
var
  Again: String;
begin
  Again := 'click Check again';
  if Where = WhereSilent then Again := 'run Setup again';
  if Where = WhereRestore then Again := 'go back and click Check again';
  if Where = WhereComponents then Again := 'click Try again';
  Result := ReplaceAll(Text, '#RECHECK#', Again);
  Result := ReplaceAll(Result, '#RETRY#', Uppercase(Copy(Again, 1, 1)) + Copy(Again, 2, Length(Again)));
end;

// An error message, made fit for where it is shown: all of it in a message of Setup, cut short on a page, with all of it in the
// tooltip. The end of the text is kept when that is where the cause is named (Docker), the beginning otherwise.
function ErrorText(const Error: String; const Where: Integer; const FromEnd: Boolean): String;
var
  Whole, Short: String;
begin
  Whole := StartOf(Error, Length(Error));
  Short := Whole;
  if (Where <> WhereSilent) and FromEnd then Short := EndOf(Whole, 180);
  if (Where <> WhereSilent) and not FromEnd then Short := StartOf(Whole, 180);
  Result := Labeled(Short);
  if Short <> Whole then Result := WithError(Result, Whole);
end;

// Why this computer cannot have Docker Desktop or WSL2 (see DesktopObstacle and WslObstacle), in words. Name is the one that is asked for.
procedure ObstacleParts(const Obstacle, Name: String; var Why, Help: String);
begin
  if Obstacle = 'server' then
  begin
    Why := Name + ' does not support Windows Server.';
    Help := '';
  end
  else if Obstacle = 'windows' then
  begin
    if Name = 'WSL2' then
      Why := 'WSL2 requires Windows 10 version 2004 or later.'
    else
      Why := Name + ' requires Windows 10 version 22H2 or Windows 11 version 23H2 or later.';
    Help := 'Install the latest Windows updates, then run Setup again.';
  end
  else if Obstacle = 'virtualization' then
  begin
    Why := WithTip('Virtualization is disabled.', 'Docker Desktop and WSL2 require virtualization. Instructions: support.microsoft.com, "Enable virtualization on Windows".');
    Help := 'Enable virtualization in the BIOS/UEFI settings, then run Setup again.';
  end
  else if Obstacle = 'slat' then
  begin
    Why := WithTip('The processor does not support ' + Name + '.', 'Second Level Address Translation (SLAT) is required.');
    Help := '';
  end;
end;

// Why Docker cannot be used: Why is its state, and Help what to do about it. Both are '' when Docker can be used, and on the pages with the choice
// also when Setup can make it ready.
procedure DockerWhyParts(const Where: Integer; var Why, Help: String);
var
  Newest: String;
begin
  Why := '';
  Help := '';
  if DockerReady then Exit;
  if (Where <> WhereSilent) and (Where <> WhereComponents) and DockerUsable then Exit;
  if GDockerState = 'windows' then
  begin
    Why := WithTip('Docker Desktop is using Windows containers.', 'n8n requires Linux containers.');
    Help := 'Switch to Linux containers, then #RECHECK#.';
  end
  else if GDockerState = 'nocompose' then
  begin
    Why := 'Docker Compose is not installed.';
    Help := 'Update Docker Desktop, then #RECHECK#.';
    if GDesktopUpdated then
    begin
      Why := 'Docker Compose is still missing.';
      Help := 'Uninstall Docker Desktop in Windows Settings, then #RECHECK#.';
    end
    else if HasDockerDesktop and (DesktopObstacle = 'windows') then
    begin
      ObstacleParts('windows', 'The latest version of Docker Desktop', Newest, Help);
      Help := JoinText(Newest, Help);
    end;
  end
  else if GDockerState = 'stopped' then
  begin
    Why := WithError('Docker Desktop is not running.', GDockerDetail);
    Help := 'Start Docker Desktop, then #RECHECK#.';
    if HasDockerDesktop and not DesktopWasStarted then
    begin
      Why := WithError('Docker Desktop has not been started yet.', GDockerDetail);
      Help := 'Start Docker Desktop and accept its license agreement, then #RECHECK#.';
    end;
  end
  else if GDockerState = 'timeout' then
  begin
    Why := 'Docker Desktop is not responding.';
    if Pos('No response', GDockerDetail) = 1 then Why := WithTip(Why, GDockerDetail) else Why := WithError(Why, GDockerDetail);
    Help := 'Wait until Docker Desktop is running, or restart it, then #RECHECK#.';
  end
  else if GDockerState = 'failed' then
  begin
    Why := 'Docker returned an error.';
    Help := JoinText(ErrorText(GDockerDetail, Where, True), 'Resolve the error, then #RECHECK#.');
  end
  else if GDockerState = 'error' then
  begin
    Why := 'The Docker status could not be determined.';
    Help := JoinText(ErrorText(GDockerDetail, Where, True), '#RETRY#.');
  end
  else if GDockerDetail = 'installed' then
  begin
    Why := WithTip('docker.exe was not found.', 'Docker Desktop is installed, but its command-line tool is missing.');
    Help := 'Reinstall Docker Desktop, then #RECHECK#.';
  end
  else if DesktopObstacle <> '' then
    ObstacleParts(DesktopObstacle, 'Docker Desktop', Why, Help)
  else
  begin
    // Setup installs it, except in a silent install.
    Why := WithTip('Docker Desktop is not installed.', 'Docker Desktop is free for personal use and small businesses.');
    Help := 'Install and start Docker Desktop from docker.com, then #RECHECK#.';
  end;
  Help := WithRecheck(Help, Where);
end;

// What a choice does, with what Setup does about Docker Desktop first. Text is without its period. Installs: it already says that something is
// installed.
function DockerLine(const Text: String; const Installs: Boolean): String;
var
  More: String;
begin
  Result := Text + '.';
  if DockerFirst = 'desktop' then
  begin
    More := 'Docker Desktop.';
    if WslIsMissing then More := 'Docker Desktop and WSL2. A restart is required.';
    if not Installs then Result := Text + ' and installs ' + More
    else if WslIsMissing then Result := Text + ', ' + More
    else Result := Text + ' and ' + More;
  end;
  if DockerFirst = 'start' then Result := Text + ' and starts Docker Desktop.';
  if DockerFirst = 'switch' then Result := Text + ' and switches Docker Desktop to Linux containers.';
  if DockerFirst = 'update' then Result := Text + ' and updates Docker Desktop.';
  if DockerFirst = 'respond' then Result := Text + '. Docker Desktop is not responding.';
end;

// The same for a tooltip, or ''.
function DockerNote: String;
begin
  Result := '';
  if DockerFirst = 'desktop' then Result := 'Docker Desktop is not installed. Setup installs it. It is free for personal use and small businesses.';
  if (DockerFirst = 'desktop') and WslIsMissing then
    Result := 'Docker Desktop and WSL2 are not installed. Setup installs them. Docker Desktop is free for personal use and small businesses.';
  if DockerFirst = 'start' then Result := 'Docker Desktop is not running. Setup starts it.';
  if DockerFirst = 'switch' then Result := 'Docker Desktop is using Windows containers. Setup switches it to Linux containers.';
  if DockerFirst = 'update' then Result := 'Docker Compose is not installed. Setup updates Docker Desktop.';
  if DockerFirst = 'respond' then Result := 'Docker Desktop is not responding. Setup waits until it responds.';
end;

// What stands below a choice that installs Docker Desktop on a computer with little memory, or ''.
function MemoryNote: String;
begin
  Result := '';
  if HasLittleMemory then Result := 'Docker Desktop requires ' + IntToStr(DesktopNeedsMemory) + ' GB of memory (installed: ' + IntToStr(GSystem.Memory) + ' GB).';
end;

// What Setup does about WSL2 first, for a tooltip, or ''.
function WslNote: String;
begin
  Result := '';
  if WslFirstResponds then Result := 'WSL2 is not responding. Setup waits until it responds.';
end;

// Adds to the text about an n8n what Setup does first about what runs it.
function WithFirstNote(const Text, Method: String): String;
var
  Note: String;
begin
  Note := '';
  if Method = MethodDocker then Note := DockerNote;
  if Method = MethodWsl then Note := WslNote;
  Result := Text;
  if Text <> '' then Result := JoinText(Text, WithTip('', Note));
end;

const
  NewNode = 'Node.js v' + PrivateNodeLine;
  NewestNode = 'latest ' + NewNode + ' release';

// The PATH leads to a Node.js that stays when Setup installs one.
function OtherNodeStays: Boolean;
begin
  Result := ((GNode.Version <> '') or (GNode.Detail <> '')) and not MsiNodeIsOnPath;
end;

// The version of the Node.js that Node.js' own installer is going to replace, or ''. It is the one that it has installed before, also when
// the PATH leads to another one.
function ReplacedNode: String;
begin
  Result := GMsiNode.Version;
  if (Result = '') and MsiNodeIsOnPath then Result := GNode.Version;
end;

// What Setup does about Node.js for an n8n of this user account, or '' when there is one that it can run with. Dir is the folder of that
// install, and '' for a new one.
function NodeChange(const Dir: String): String;
var
  Node: TNode;
  Old, Tip: String;
  OnlyNewest: Boolean;           // there is one of the right line, but it is too old, or something is wrong with it
begin
  Result := '';
  if FindNode(Dir, Node) then Exit;
  if GNvmDir <> '' then
  begin
    OnlyNewest := GetArrayLength(NvmNodes) > 0;
    Tip := 'Other Node.js versions are not changed.';
  end
  else
  begin
    Old := ReplacedNode;
    OnlyNewest := NodeLineOf(Old) = PrivateNodeLine;
    if Old <> '' then
    begin
      Result := NodeOf(Old) + ' will be replaced with ' + NewNode + '.';
      if OnlyNewest then Result := NodeOf(Old) + ' will be replaced with the ' + NewestNode + '.';
      Tip := 'Requires administrator rights. The change affects all programs that use this Node.js installation.';
      // (Node.js' own installer does not replace a later version, so that one is removed first.)
      if not HasAdminRights and IsOlder(PrivateNodeLine, NodeLineOf(Old)) then
        Tip := Tip + ' Windows prompts for permission twice: to remove ' + NodeOf(Old) + ' and to install ' + NewNode + '.';
      Result := WithTip(Result, Tip);
      Exit;
    end;
    OnlyNewest := NodeLineOf(GNode.Version) = PrivateNodeLine;
    Tip := 'Requires administrator rights. Node.js is installed for all users.';
    if OtherNodeStays and (GNode.Version <> '') then
      Tip := Tip + ' The existing ' + NodeOf(GNode.Version) + ' is not changed.'
    else if OtherNodeStays then
      Tip := Tip + ' The version of the existing Node.js could not be determined. ' + Labeled(GNode.Detail);
  end;
  if OnlyNewest then Result := 'The ' + NewestNode + ' will be installed' else Result := NewNode + ' will be installed';
  if GNvmDir <> '' then Result := Result + ' with nvm for Windows';
  Result := WithTip(Result + '.', Tip);
end;

// The Node.js of the page "Ready to Install", for the same n8n.
function NodeInSummary(const Dir: String): String;
var
  Node: TNode;
begin
  if FindNode(Dir, Node) then
    Result := Node.Version + ' (already installed)'
  else if GNvmDir <> '' then
    Result := 'v' + PrivateNodeLine + ' (installed with nvm for Windows)'
  else if ReplacedNode <> '' then
    Result := 'v' + PrivateNodeLine + ' (replaces ' + VersionText(ReplacedNode) + ')'
  else
    Result := 'v' + PrivateNodeLine + ' (installed for all users)';
end;

// n8n in this folder needs a later version of Node.js than this one.
function NodeIsTooOld(const Dir, Version: String): String;
begin
  Result := N8nOf(GInstalls[InstallIndex(Dir)].Newest) + ' requires ' + NodeOf(NodeNeeds(Dir)) + ' or later (installed version: ' + Version + ').';
end;

// Why there is no Node.js for an n8n of this user account, in the same two parts. Both are '' when there is one, or when Setup can install
// it. Only a silent install without administrator rights cannot do that.
procedure GlobalWhyParts(const Where: Integer; const Dir: String; var Why, Help: String);
var
  Node: TNode;
begin
  Why := '';
  Help := '';
  if CanInstallNode or FindNode(Dir, Node) then Exit;
  Help := 'Run Setup as administrator to install ' + NewNode + '.';
  if NodeLineOf(GNode.Version) = PrivateNodeLine then
  begin
    Why := NodeOf(GNode.Version) + ' is installed without npm.';
    if IsOlder(GNode.Version, NodeNeeds(Dir)) then Why := NodeIsTooOld(Dir, GNode.Version);
    Help := 'Run Setup as administrator to install the ' + NewestNode + '.';
  end
  else if GNode.Version <> '' then
    Why := NodeOf(GNode.Version) + ' is not supported. ' + NewNode + ' is required.'
  else if GNode.Detail <> '' then
  begin
    Why := 'The Node.js version could not be determined.';
    Help := JoinText(ErrorText(GNode.Detail, Where, False), Help);
  end
  else
    Why := 'Node.js is not installed.';
  if Where = WhereSilent then Help := JoinText(Help, 'Alternatively, use /METHOD=folder, which includes ' + NewNode + '.');
end;

const
  UpdateForDistro = 'Installing one requires WSL version ' + WslForDistro + ' or later. Run "wsl --update" as administrator, then run Setup again.';

// Why there is no Linux distribution to use in WSL2, in the same two parts. Both are '' when there is one, or when Setup can install one.
// (The beginning of WSL's message is the part that names the cause.)
procedure WslWhyParts(const Where: Integer; var Why, Help: String);
begin
  Why := '';
  Help := '';
  if GWslCount > 0 then Exit;
  if (CanInstallWsl or CanInstallDistro) and (Where <> WhereUpdate) then Exit;      // (an n8n that is here was in WSL2, and is gone with it)
  if WslFirstResponds and (Where <> WhereSilent) and (Where <> WhereComponents) then Exit;
  if ((GWslProblem = 'missing') or (GWslProblem = 'none')) and (WslObstacle <> '') then
    ObstacleParts(WslObstacle, 'WSL2', Why, Help)
  else if (GWslProblem = 'missing') or ((GWslProblem = 'none') and WslIsMissing) then
  begin
    Why := WithTip('WSL2 is not installed.', GWslDetail);
    Help := 'Run "wsl --install -d Ubuntu" as administrator, restart Windows, then run Setup again.';
  end
  else if GWslProblem = 'timeout' then
  begin
    Why := WithTip('WSL2 is not responding.', GWslDetail);
    Help := 'Run "wsl --shutdown", then #RECHECK#.';
  end
  else if GWslProblem = 'failed' then
  begin
    Why := 'WSL2 returned an error.';
    Help := JoinText(ErrorText(GWslDetail, Where, False), 'Resolve the error, then #RECHECK#.');
  end
  else if GWslProblem = 'error' then
  begin
    Why := 'The WSL2 status could not be determined.';
    Help := JoinText(ErrorText(GWslDetail, Where, False), '#RETRY#.');
  end
  else
  begin
    Why := WithTip('No Linux distribution is installed in WSL2.', GWslDetail);
    Help := 'Run "wsl --install -d Ubuntu" in a terminal, then #RECHECK#.';
    if WslIsOlder(WslForDistro) then Help := UpdateForDistro;
  end;
  Help := WithRecheck(Help, Where);
end;

function WslHas(const Distro: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GWslCount - 1 do
    if CompareText(GWslName[I], Distro) = 0 then
      Result := True;
end;

// Is the Linux distribution of that name no longer on this computer? (Not when WSL2 does not say which ones there are.)
function DistroIsGone(const Distro: String): Boolean;
begin
  Result := (Distro <> '') and ((GWslProblem = 'none') or (GWslProblem = 'missing')) and not WslHas(Distro) and (GDryRun or (WslKey(Distro) = ''));
end;

// The one that Setup installs when there is none.
function FirstDistro: String;
begin
  Result := GWantDistro;
  if Result = '' then Result := 'Ubuntu';
end;

// There is no newer n8n for this install, so all there is to do is to install the same one again.
function OnlyRepair(const Install: TInstall): Boolean;
begin
  Result := (Install.State = 'newest') or (Install.State = 'none');
end;

function IsRepair: Boolean;
begin
  Result := IsUpdate and OnlyRepair(GInstalls[CbxInstalls.ItemIndex]);
end;

// This one is in change.iss.
function UnfinishedChange(const Dir, Method, Distro: String): String; forward;

const
  NothingToUpdate = 'No update is available.';
  NotChecked = 'The update check failed.';
  CheckConnection = 'Check the internet connection, then click Check again.';

function NewerThanStable(const Have, Newest: String): String;
begin
  Result := N8nOf(Have) + ' is newer than ' + VersionText(Newest) + ', the latest stable version of ' + N8nOf(Copy(Newest, 1, Pos('.', Newest) - 1)) + '.';
end;

// n8n v3 is there for Docker only. An n8n v2 can go on to it, and an n8n v1 when it is an n8n v2: UpgradeParts says that.
function CanGoTo3(const Install: TInstall): Boolean;
begin
  Result := (Install.Method = MethodDocker) and IsVersion(Install.Have) and (CompareDotted(Install.Have, '1') >= 0) and
    (CompareDotted(Install.Have, '3') < 0);
end;

const
  OtherDistro = 'To install n8n in another distribution, select Custom install.';

// A change to another install option was cut off, and has to be finished before anything else is done with that n8n.
procedure UnfinishedParts(const Install: TInstall; var Why, Help: String);
begin
  if UnfinishedChange(Install.Dir, Install.Method, InstallRecord(Install.Dir, 'wsl_distro')) = '' then Exit;
  Why := 'The change to ' + MethodTitle(InstallRecord(Install.Dir, 'change_method')) + ' was interrupted.';
  Help := 'To complete it, select Custom install and the same folder.';
end;

function HasBackups(const Dir: String): Boolean; forward;

// Whatever is done with an n8n that is there, what runs it has to be there too. When something is missing Why says what, and Help what to do
// about it.
procedure MissingParts(const Install: TInstall; var Why, Help: String);
var
  Distro: String;
begin
  Why := '';
  Help := '';
  Distro := InstallRecord(Install.Dir, 'wsl_distro');
  if Install.Method = MethodDocker then DockerWhyParts(WhereUpdate, Why, Help)
  else if Install.Method = MethodGlobal then GlobalWhyParts(WhereUpdate, Install.Dir, Why, Help)
  else if Install.Method = MethodWsl then
  begin
    if not DistroIsGone(Distro) then WslWhyParts(WhereUpdate, Why, Help);
    if (Why = '') and not WslFirstResponds and not WslHas(Distro) then
    begin
      Why := WithTip(NotInWsl(Distro), 'This installation and its data are stored in that distribution.');
      Help := OtherDistro;
      if DistroIsGone(Distro) and HasBackups(Install.Dir) then Help := 'To restore a backup, select Restore a backup. ' + OtherDistro;
    end;
  end;
  if Why = '' then UnfinishedParts(Install, Why, Help);
end;

const
  // The first n8n v1 that has Settings > Migration Report. It says what to change for n8n v2. (n8n-editor-ui 1.121.0 on npm has the page, 1.120.2
  // does not.)
  FirstMigrationReport = '1.121.0';

// What the first page says about updating an n8n that is there. When it cannot be updated Why is the reason and Help
// what to do about it. Otherwise Why is '', Head says what there is to update, and Info what that changes.
procedure UpdateParts(const Install: TInstall; var Title, Head, Info, Why, Help: String);
var
  Port: String;
begin
  Title := 'Update n8n';
  Head := '';
  Info := '';
  MissingParts(Install, Why, Help);
  if Why <> '' then Exit;

  if Install.State = 'update' then
  begin
    Title := 'Update n8n (recommended)';
    Head := 'Update available: ' + N8nOf(Install.Newest) + ' (installed version: ' + Install.Have + ')';
    Port := 'port';
    if Install.Port > 0 then Port := Port + ' (' + IntToStr(Install.Port) + ')';
    Info := WithTip('Settings and data are preserved.', 'The install option, folder, ' + Port + ', settings, workflows and credentials are preserved.');
    if CompareDotted(Install.Have, FirstMigrationReport) < 0 then
      Info := WithTip('Updates n8n from version ' + Install.Have + ' to version ' + Install.Newest + '.', 'Settings and data are preserved.')
    else if CompareDotted(Install.Have, '2') < 0 then
      Info := WithTip('Updates n8n from version ' + Install.Have + ' to version ' + Install.Newest + '. Check Settings > Migration Report in n8n first.',
        'The Migration Report lists the workflows that must be changed for n8n v2. Settings and data are preserved.');
  end
  else if OnlyRepair(Install) then
  begin
    Title := 'Repair n8n';
    Head := N8nOf(Install.Have) + ' is the latest version for this install option.';
    if Install.Method = MethodDocker then Head := N8nOf(Install.Have) + ' is up to date.';
    if CanGoTo3(Install) then Head := N8nOf(Install.Have) + ' is the latest version of n8n v2.';
    Info := WithTip('Reinstalls n8n. Settings and data are preserved.',
      'Reinstalls n8n, the start scripts and the uninstaller. Settings, workflows and credentials are preserved.');
  end
  else if Install.State = 'ahead' then
  begin
    Why := NewerThanStable(Install.Have, Install.Newest);
    Help := 'No update is available.';
  end
  else if Install.State = 'special' then
  begin
    Why := 'The installed version "' + Install.Have + '" is not a stable release.';
    Help := 'To change the version, select Custom install.';
  end
  else if Install.State = 'other' then
  begin
    Why := N8nOf(Install.Have) + ' is not supported. Updates are available for n8n v2 and n8n v3 only.';
    Help := 'To change the version, select Custom install.';
  end
  else
  begin
    Why := NotChecked;
    Help := CheckConnection;
    if GCheckProblem <> '' then Help := 'Click Check again.';
    if Install.Problem <> '' then Help := Labeled(Install.Problem) + ' ' + Help;
  end;
  if (Info <> '') and (Install.Method = MethodGlobal) then Info := JoinText(Info, NodeChange(Install.Dir));
  Info := WithFirstNote(Info, Install.Method);
end;

// What the first page says when the last change of this n8n was cut off, because the computer went off, for example. Title is the choice
// that updates or repairs it. Only what can be chosen is named: where something is greyed out, its reason says what is missing.
procedure CutOffParts(const Install: TInstall; const CanUpdate, CanRestore: Boolean; const Title: String; var Why, Help: String);
var
  Kind, Finish: String;
begin
  Why := '';
  Help := '';
  Kind := InstallRecord(Install.Dir, 'change');
  if (Kind = '') or (Kind = ModeMove) then Exit;
  Why := 'The last ' + ChangeName(Kind) + ' was interrupted.';

  Finish := '';
  if CanUpdate then
  begin
    Finish := Title;
    StringChangeEx(Finish, ' (recommended)', '', True);
  end
  else if (Install.State = 'ahead') or (Install.State = 'special') or (Install.State = 'other') or
     (UnfinishedChange(Install.Dir, Install.Method, InstallRecord(Install.Dir, 'wsl_distro')) <> '') then
    Finish := 'Custom install';

  if (Kind = ModeRestore) and CanRestore then
    Help := 'Select Restore a backup to complete it or to roll back.'
  else if (Kind = ModeRestore) and (Finish <> '') then      // the backup is gone
    Help := 'Select ' + Finish + ' to reinstall n8n.'
  else if (Finish <> '') and CanRestore then
    Help := 'Select ' + Finish + ' to complete it, or Restore a backup to roll back.'
  else if Finish <> '' then
    Help := 'Select ' + Finish + ' to complete it.'
  else if CanRestore then
    Help := 'Select Restore a backup to roll back.';
end;

// What the first page says about going from n8n v2 to n8n v3. n8n's own order is: the newest n8n v2, its Migration Report, then
// n8n v3. When it cannot be chosen Why is the reason and Help what to do about it. Otherwise Why is ''.
procedure UpgradeParts(const Install: TInstall; var Info, Why, Help: String);
var
  Title, Head: String;
begin
  UpdateParts(Install, Title, Head, Info, Why, Help);
  Info := '';
  Help := '';
  // An n8n v2 that is newer than the newest stable one has nothing to update, and can go on to n8n v3.
  if Why = NewerThanStable(Install.Have, Install.Newest) then Why := '';
  // What else keeps it from being updated stands at Update n8n already, with what to do about it.
  if Why <> '' then Exit;

  if Install.State = 'update' then
  begin
    Why := WithTip(N8nOf(Install.Newest) + ' is required.', 'Its Migration Report lists the workflows that must be changed for n8n v3.');
    Help := 'Select Update n8n first.';
  end
  else if Install.Newest3 = '' then
  begin
    Why := 'The update check for n8n v3 failed.';
    Help := CheckConnection;
    if Install.Problem3 <> '' then Help := Labeled(Install.Problem3) + ' ' + Help;
  end
  else
    Info := WithTip('Upgrades n8n from version ' + Install.Have + ' to version ' + Install.Newest3 + '. Check Settings > Migration Report in n8n first.',
      'The Migration Report lists the workflows that must be changed for n8n v3.');
  Info := WithFirstNote(Info, Install.Method);
end;

// The same about going back to a backup. It is in restore-backup.iss, with everything else about that.
procedure RestoreParts(const Install: TInstall; var Info, Why, Help: String); forward;

function DockerWhy(const Where: Integer): String;
var
  Why, Help: String;
begin
  DockerWhyParts(Where, Why, Help);
  Result := JoinText(Why, Help);
end;

function GlobalWhy(const Where: Integer; const Dir: String): String;
var
  Why, Help: String;
begin
  GlobalWhyParts(Where, Dir, Why, Help);
  Result := JoinText(Why, Help);
end;

function WslWhy(const Where: Integer): String;
var
  Why, Help: String;
begin
  WslWhyParts(Where, Why, Help);
  Result := JoinText(Why, Help);
end;

// What the install code says when Docker is not ready, just before it starts.
function DockerStatusText: String;
begin
  if DockerReady then
    Result := 'Docker Desktop is running.'
  else
    Result := WithDetails(DockerWhy(WhereSilent));
end;

// Only its state, for a note about something that could not be done without it.
function WhyNoDocker: String;
var
  Why, Help, Tip: String;
begin
  DockerWhyParts(WhereSilent, Why, Help);
  SplitOnce(Why, TipMark, Result, Tip);
  if (GDockerState = 'failed') or (GDockerState = 'error') then Result := WithSpace(Result, GDockerDetail);
end;

// The tooltips of the install options, on the first page and on the page with all of them.
const
  AboutDocker = 'Runs n8n and its task runner with Docker Compose. Code nodes support JavaScript and Python.';
  AboutFolder = 'No prerequisites. Does not affect other Node.js installations.';

// Adds which Docker there is, or what Setup does about it first.
function WithDockerFound(const Text: String): String;
begin
  Result := WithSpace(Text, DockerNote);
  if DockerReady then
    Result := Result + ' Detected: Docker version ' + GDockerVersion + '.';
end;

// An n8n of the other install options can move to Docker.
function CanMove(const Install: TInstall): Boolean;
begin
  Result := Install.Method <> MethodDocker;
end;

// These two are in move.iss. Does something about this n8n keep it from moving to Docker? Why and Help say what. And what a move does about a port that
// Windows forwards to this n8n: Text goes behind the line on the page, and Tip in front of its tooltip.
function WhyNoMove(const I: TInstall; var Why, Help: String): Boolean; forward;
procedure ForwardingOnPage(const Dir: String; var Text, Tip: String); forward;

// What the first page says about that. When it cannot be chosen Why is the reason and Help what to do about it. Otherwise Why is ''.
procedure MoveParts(const Install: TInstall; var Info, Why, Help: String);
var
  Text, Tip: String;
begin
  Info := '';
  DockerWhyParts(WhereUpdate, Why, Help);
  if Why <> '' then Exit;
  if UnfinishedChange(Install.Dir, MethodDocker, '') <> '' then
  begin
    Why := 'The last ' + ChangeName(InstallRecord(Install.Dir, 'change')) + ' was interrupted and must be completed first.';
    Exit;
  end;
  if WhyNoMove(Install, Why, Help) then Exit;
  ForwardingOnPage(Install.Dir, Text, Tip);
  Info := WithTip(DockerLine('Migrates this installation to Docker', False) + Text,
    Tip + WithDockerFound('Workflows, credentials and settings are migrated. Docker is required for n8n v3 and for Python in Code nodes.'));
  Help := MemoryNote;
end;

// The n8n that an install option brings: with its number, or only "n8n v3" and "n8n v2" when the check for updates has not found it.
function DockerBrings: String;
begin
  Result := N8nOf(GNewestDocker3);
  if GNewestDocker3 = '' then Result := 'n8n v3';
end;

function NpmBrings: String;
begin
  Result := N8nOf(GNewestNpm);
  if GNewestNpm = '' then Result := 'n8n v2';
end;

// What the three install options without Docker have in common.
function OnN8n2(const Text: String): String;
begin
  Result := Text + ' n8n v2 is ' + SupportedUntil + '. Can be migrated to Docker later.';
end;

function GlobalInfo: String;
var
  Node: TNode;
  Found: Boolean;
  Tip: String;
begin
  Found := FindNode('', Node);
  Tip := 'The n8n command is available in every terminal';
  // The one that n8n runs with is not the one on the PATH, or will not be.
  if (Found and (Node.Dir <> '')) or (not Found and ((GNvmDir <> '') or OtherNodeStays)) then
    Tip := Tip + ' that uses ' + NewNode;
  Tip := Tip + '.';
  if Found then Tip := Tip + ' Detected: ' + NodeOf(Node.Version) + '.';
  Result := WithTip('Installs ' + NpmBrings + ' as a global npm package. Requires ' + NewNode + '.', OnN8n2(Tip));
end;

function WslInfo: String;
var
  I: Integer;
  Names, Tip: String;
begin
  Tip := 'n8n and its data are stored in the Linux file system, which is faster for WSL2 than Windows folders.';
  if GWslCount > 0 then
  begin
    Names := '';
    for I := 0 to GWslCount - 1 do
      if I < 3 then
        Names := Names + ', ' + GWslName[I];
    Delete(Names, 1, 2);
    if GWslCount > 3 then
      Names := Names + ' and more';
    Tip := Tip + ' Detected: ' + Names + '.';
  end;
  Names := 'Installs ' + NpmBrings + ' in an existing Linux distribution.';
  if (GWslCount = 0) and CanInstallDistro then Names := 'Installs ' + NpmBrings + ' and ' + FirstDistro + ' in WSL2.';
  if CanInstallWsl then Names := 'Installs ' + NpmBrings + ', WSL2 and ' + FirstDistro + '. A restart is required.';
  if WslFirstResponds then Names := Names + ' WSL2 is not responding.';
  Result := WithTip(Names, OnN8n2(WithSpace(Tip, WslNote)));
end;

// The option that Setup suggests: Docker, when it can be used and does not ask for more memory than there is.
function RecommendedMethod: String;
begin
  if DockerUsable and not HasLittleMemory then Result := MethodDocker else Result := MethodFolder;
end;

// What an Express install uses. On the first page people choose it with Docker or without.
function ExpressMethod: String;
begin
  Result := RecommendedMethod;
  if FakeChoice = 'express-with-docker' then Result := MethodDocker
  else if ChoiceExpress.Radio.Checked or (FakeChoice = 'express-without-docker') then Result := MethodFolder
  else if ChoiceDocker.Radio.Checked then Result := MethodDocker;
end;

// Puts one install option on the page at Top: its radio button, with the tooltip of its description, the description (unless
// ShowInfo is False) and, only when it cannot be used, the highlighted reason with the help under it (Why is nil for one that
// can always be used). Help without a reason is what Setup installs first. Returns where the next one starts.
function PlaceOption(const Radio: TNewRadioButton; const Info, Why, Help: TNewStaticText; const ShowInfo: Boolean; const Top: Integer): Integer;
begin
  Radio.Top := Top;
  SetTip(Radio, TipOf(Info));
  Result := Below(Radio, 1);
  Info.Visible := ShowInfo;
  if ShowInfo then
  begin
    Info.Top := Result;
    Result := Below(Info, 0);
  end;
  if Why <> nil then
  begin
    Why.Visible := Why.Caption <> '';
    Help.Visible := Help.Caption <> '';
    if Why.Visible then
    begin
      Why.Top := Result + ScaleY(3);
      Result := Below(Why, 0);
    end;
    if Help.Visible then
    begin
      Help.Top := Result;
      Result := Below(Help, 0);
    end;
  end;
  Result := Result + ScaleY(9);
end;

// Lays the four options out from the top and returns where the page ends. Less is for a page that would otherwise not fit: it leaves
// out descriptions. Those are only ever the ones of options that cannot be used, as their reasons say more: 1 the one with Node.js,
// 2 that one and the one with Linux, 3 all three, with Docker.
function LayoutMethodPage(const Less: Integer): Integer;
begin
  Result := PlaceOption(RbDocker, LblDockerInfo, LblDockerWhy, LblDockerHelp, DockerUsable or (Less < 3), 0);
  Result := PlaceOption(RbFolder, LblFolderInfo, nil, nil, True, Result);
  Result := PlaceOption(RbGlobal, LblGlobalInfo, LblGlobalWhy, LblGlobalHelp, RbGlobal.Enabled or (Less < 1), Result);
  Result := PlaceOption(RbWsl, LblWslInfo, LblWslWhy, LblWslHelp, WslUsable or (Less < 2), Result);
end;

// Next works as soon as the computer has been looked at and something is chosen. It belongs to the page that is shown.
// (A silent install presses it too, and would stop where it does not work. What it does is not chosen on the page.)
procedure SetNextButton;
begin
  if WizardForm.CurPageID <> PageMode.ID then Exit;
  WizardForm.NextButton.Enabled := WizardSilent or (GAnswered and (GSetupDownload = '') and
    (ChoiceDocker.Radio.Checked or ChoiceExpress.Radio.Checked or ChoiceUpdate.Radio.Checked or ChoiceUpgrade.Radio.Checked or
     ChoiceMove.Radio.Checked or ChoiceRestore.Radio.Checked or ChoiceCustom.Radio.Checked));
  if WizardForm.NextButton.Enabled and (WizardForm.ActiveControl = nil) then
    WizardForm.ActiveControl := WizardForm.NextButton;
end;

procedure ModeClick(Sender: TObject);
begin
  SetNextButton;
end;

// Names each n8n that is not where it was installed, and says why and what to do. Two on the same drive have one reason.
procedure NotFoundParts(var Why, Help: String);
var
  I: Integer;
begin
  Why := '';
  Help := '';
  for I := 0 to GetArrayLength(GNotFound) - 1 do
  begin
    if I = 0 then Why := 'Installation not found: '
    else if I = 1 then Why := 'Installations not found: ' + GNotFound[0].Title + ', '
    else Why := Why + ', ';
    Why := Why + GNotFound[I].Title;
    if Pos(GNotFound[I].Problem, Help) = 0 then
      Help := JoinText(Help, GNotFound[I].Problem);
  end;
  if Why = '' then Exit;
  Why := Why + '.';
  if GetArrayLength(GNotFound) = 1 then
    Help := JoinText(Help, 'Setup can continue without it.')
  else
    Help := JoinText(Help, 'Setup can continue without them.');
end;

// Lays the first page out from the top and returns where it ends. Less is for a page that would otherwise not fit:
// 1 puts its parts closer together, 2 also leaves out what Custom install does.
function LayoutModePage(const There: Boolean; const Less: Integer): Integer;
var
  Gap: Integer;
  First: Boolean;
begin
  First := GDetected and not There;
  Gap := 16;
  if Less > 0 then Gap := 8;
  if Less > 1 then SetText(ChoiceCustom.Info, '');

  Result := PlaceText(LblNewer, True, 0, 0);
  Result := PlaceText(LblNewerInfo, True, 0, Result);
  if BtnDownload.Visible then
  begin
    BtnDownload.Top := Result + ScaleY(7);
    Result := Below(BtnDownload, 0);
  end;
  if LblNewer.Visible then
    Result := Result + ScaleY(Gap + 2);
  Result := PlaceText(LblNotFound, True, 0, Result);
  Result := PlaceText(LblNotFoundInfo, True, 0, Result);
  if BtnBrowse.Visible then
  begin
    BtnBrowse.Top := Result + ScaleY(7);
    Result := Below(BtnBrowse, 0);
  end;
  if LblNotFound.Visible then
    Result := Result + ScaleY(Gap + 2);
  Result := PlaceText(LblCutOff, True, 0, Result);
  Result := PlaceText(LblCutOffInfo, True, 0, Result);
  if LblCutOff.Visible then
    Result := Result + ScaleY(Gap + 2);

  Result := PlaceChoice(ChoiceDocker, nil, First, Gap, Result);
  Result := PlaceChoice(ChoiceExpress, nil, First, Gap, Result);
  Result := PlaceChoice(ChoiceUpdate, CbxInstalls, There and GAnswered, Gap, Result);
  Result := PlaceChoice(ChoiceUpgrade, nil, There and GAnswered and CanGoTo3(GInstalls[CbxInstalls.ItemIndex]), Gap, Result);
  Result := PlaceChoice(ChoiceMove, nil, There and GAnswered and CanMove(GInstalls[CbxInstalls.ItemIndex]), Gap, Result);
  Result := PlaceChoice(ChoiceRestore, nil, There and GAnswered, Gap, Result);
  Result := PlaceChoice(ChoiceCustom, nil, First or (There and GAnswered), Gap, Result);
  LblChecking.Visible := not GAnswered;
  LblChecking.Top := Result + ScaleY(8);
  BtnModeRecheck.Visible := GAnswered;
  if There then
  begin
    // At the bottom of the page
    BtnModeRecheck.Left := 0;
    Result := Result + ScaleY(4);
    if Result + BtnModeRecheck.Height < PageMode.SurfaceHeight then
      Result := PageMode.SurfaceHeight - BtnModeRecheck.Height;
    BtnModeRecheck.Top := Result;
    Result := Below(BtnModeRecheck, 0);
  end
  else
  begin
    // Top right, on the line of the first choice, as on the page with the install options
    BtnModeRecheck.Left := PageMode.SurfaceWidth - BtnModeRecheck.Width;
    BtnModeRecheck.Top := ChoiceDocker.Radio.Top;
    if First then
      Result := Result - ScaleY(Gap);
  end;
end;

// Fills the first page: Express with Docker, Express without it and Custom, or, when n8n is there already, Update n8n, Upgrade to
// n8n v3 or Move to Docker, Restore a backup and Custom. A newer version of this installer and an n8n that is not found are said
// above them. While the computer is looked at, what is not known yet is left out.
procedure RefreshModePage;
var
  Title, Head, Info, Why, Help, CutWhy, CutHelp, Chosen: String;
  There, CanUpdate, CanUpgrade, CanMoveIt, CanRestore: Boolean;
  Install: TInstall;
  Less: Integer;
begin
  There := GetArrayLength(GInstalls) > 0;
  if There then
  begin
    PageMode.Caption := 'n8n Is Already Installed';
    PageMode.Description := 'Select an operation. Existing data is backed up first.';
  end
  else
  begin
    PageMode.Caption := 'Select Installation Type';
    PageMode.Description := 'Express install uses the default settings.';
  end;

  // Express or Custom
  DockerWhyParts(WherePage, Why, Help);
  SetChoice(ChoiceDocker, 'Express install: ' + MethodTitle(MethodDocker) + ' (recommended)', DockerUsable, '',
    WithTip(DockerLine('Installs ' + DockerBrings, True), WithDockerFound(AboutDocker)), Why, JoinText(MemoryNote, Help));
  SetChoice(ChoiceExpress, 'Express install: ' + MethodTitle(MethodFolder), True, '',
    WithTip('Installs ' + NpmBrings + '. n8n v2 is ' + SupportedUntil + '.', 'Includes ' + NewNode + '. ' + AboutFolder + ' Can be migrated to Docker later.'), '', '');
  Info := WithTip('Select the install option, folder, port and other settings.', 'Install options: ' + MethodTitle(MethodDocker) + ', ' +
    MethodTitle(MethodFolder) + ', ' + MethodTitle(MethodGlobal) + ', ' + MethodTitle(MethodWsl) + '.');
  if There then
    Info := WithTip('Installs an additional instance of n8n.', 'The existing installation is not changed. The install option, folder, port and other settings can be selected.');
  SetChoice(ChoiceCustom, 'Custom install', True, '', Info, '', '');

  // Restore a backup, Upgrade to n8n v3, and Update n8n
  Why := '';
  CanUpdate := False;
  CanUpgrade := False;
  CanMoveIt := False;
  CanRestore := False;
  SetReason(LblCutOff, LblCutOffInfo, '', '');
  if There and GAnswered then
  begin
    Install := GInstalls[CbxInstalls.ItemIndex];
    RestoreParts(Install, Info, Why, Help);
    CanRestore := Why = '';
    SetChoice(ChoiceRestore, 'Restore a backup', CanRestore, '', Info, Why, Help);
    UpgradeParts(Install, Info, Why, Help);
    CanUpgrade := (Why = '') and CanGoTo3(Install);
    SetChoice(ChoiceUpgrade, 'Upgrade to n8n v3', CanUpgrade, '', Info, Why, Help);
    MoveParts(Install, Info, Why, Help);
    CanMoveIt := (Why = '') and CanMove(Install);
    SetChoice(ChoiceMove, 'Move to Docker', CanMoveIt, '', Info, Why, Help);
    UpdateParts(Install, Title, Head, Info, Why, Help);
    CanUpdate := Why = '';
    SetChoice(ChoiceUpdate, Title, CanUpdate, Head, Info, Why, Help);
    if CanGoTo3(Install) and (InstallRecord(Install.Dir, 'change') = 'upgrade') then
      CutOffParts(Install, CanUpgrade, CanRestore, ChoiceUpgrade.Radio.Caption, CutWhy, CutHelp)
    else if CanMove(Install) and (InstallRecord(Install.Dir, 'change') = ModeMove) then
    begin
      CutWhy := 'The migration to Docker was interrupted. The existing installation is unchanged.';
      CutHelp := '';
      if CanMoveIt then CutHelp := 'Select Move to Docker to try again.';
    end
    else
      CutOffParts(Install, CanUpdate, CanRestore, Title, CutWhy, CutHelp);
    if (CutWhy = '') and (InstallRecord(Install.Dir, 'moved_from') <> '') then
    begin
      CutWhy := 'The previous installation was not removed after the migration to Docker.';
      CutHelp := Title;
      StringChangeEx(CutHelp, ' (recommended)', '', True);
      if CanUpdate then CutHelp := 'Select ' + CutHelp + ' to remove it.' else CutHelp := '';
    end;
    if GetArrayLength(MovedHere(Install.Dir)) > 0 then
    begin
      CutWhy := JoinText('The installation folder was moved to ' + Install.Dir + '.', CutWhy);
      if (CutHelp = '') and CanUpdate then
      begin
        CutHelp := 'Select ' + Title + ' to correct the paths.';
        StringChangeEx(CutHelp, ' (recommended)', '', True);
      end;
    end;
    SetReason(LblCutOff, LblCutOffInfo, CutWhy, CutHelp);
  end;
  if GPausedId <> '' then
    SetReason(LblCutOff, LblCutOffInfo, 'The last installation was interrupted. The container ' + GPausedName + ' is paused.', '');

  // A newer installer. Setup downloads it when it can verify the file, otherwise the web browser does. When Update n8n already says that the update
  // check failed, that is enough.
  SetReason(LblNewer, LblNewerInfo, '', '');
  BtnDownload.Visible := GAnswered and (GInstallerState = 'newer');
  if BtnDownload.Visible then
  begin
    if GInstallerAddress <> '' then
    begin
      Info := 'Setup restarts after the update.';
      NameButton(BtnDownload, 'Update installer', 'Downloads the new version, verifies its checksum (SHA-256) and starts it.');
    end
    else
    begin
      Info := 'Setup closes when the download starts.';
      NameButton(BtnDownload, 'Download', 'Opens the download in the default web browser.');
    end;
    if GSetupDownload <> '' then Info := GSetupDownload
    else if GDownloadProblem <> '' then Info := GDownloadProblem;
    if GNotUpdated then
      SetReason(LblNewer, LblNewerInfo, 'The installer could not be updated.', Info)
    else
      SetReason(LblNewer, LblNewerInfo, 'Installer update available: version ' + GInstallerNewest + ' (current version: {#AppVersion})', Info);
  end
  else if GAnswered and (GInstallerState <> 'same') and (Why <> NotChecked) then
  begin
    Info := 'Setup can continue.';
    Info := WithError(Info, GInstallerProblem);
    SetReason(LblNewer, LblNewerInfo, 'The check for installer updates failed.', Info);
  end;
  NotFoundParts(Why, Help);
  SetReason(LblNotFound, LblNotFoundInfo, Why, Help);
  BtnBrowse.Visible := GAnswered and (Why <> '');

  // The choice of the person stays, as long as it can be used. Without one it is Update n8n or Repair n8n, when that can be used:
  // going to n8n v3, or back to a backup, is for the person to choose. Only when going back was cut off it is chosen again.
  if There then
  begin
    ChoiceDocker.Radio.Checked := False;
    ChoiceExpress.Radio.Checked := False;
    if GAnswered then
    begin
      if not CanUpdate then ChoiceUpdate.Radio.Checked := False;
      if not CanUpgrade then ChoiceUpgrade.Radio.Checked := False;
      if not CanMoveIt then ChoiceMove.Radio.Checked := False;
      if not CanRestore then ChoiceRestore.Radio.Checked := False;
      Chosen := '';
      if ChoiceUpdate.Radio.Checked then Chosen := ModeUpdate
      else if ChoiceUpgrade.Radio.Checked then Chosen := ModeUpgrade
      else if ChoiceMove.Radio.Checked then Chosen := ModeMove
      else if ChoiceRestore.Radio.Checked then Chosen := ModeRestore
      else if ChoiceCustom.Radio.Checked then Chosen := ModeCustom;
      if (Chosen = '') or (Chosen = GAutoChange) then
      begin
        GAutoChange := '';
        if CanUpdate then GAutoChange := ModeUpdate;
        if CanRestore and (InstallRecord(Install.Dir, 'change') = ModeRestore) then GAutoChange := ModeRestore;
        ChoiceUpdate.Radio.Checked := GAutoChange = ModeUpdate;
        ChoiceRestore.Radio.Checked := GAutoChange = ModeRestore;
      end;
    end;
  end
  else if GDetected and not ChoiceCustom.Radio.Checked then
  begin
    Chosen := '';
    if ChoiceDocker.Radio.Checked then Chosen := MethodDocker
    else if ChoiceExpress.Radio.Checked then Chosen := MethodFolder;
    if (Chosen = '') or (Chosen = GAutoExpress) or ((Chosen = MethodDocker) and not DockerUsable) then
    begin
      GAutoExpress := RecommendedMethod;
      ChoiceDocker.Radio.Checked := GAutoExpress = MethodDocker;
      ChoiceExpress.Radio.Checked := GAutoExpress = MethodFolder;
    end;
  end;

  // Lay the page out again, as the heights of the texts have changed. When it is full everything moves closer together, and
  // then the window grows. Where the screen has no room for that, the last choice goes without its description.
  Less := 0;
  if LayoutModePage(There, Less) > PageMode.SurfaceHeight then Less := 1;
  if not MakeRoom(PageMode, LayoutModePage(There, Less)) then Less := 2;
  LogNoRoom(PageMode, LayoutModePage(There, Less));
  PlaceTips;
  SetNextButton;
end;

procedure InstallsChange(Sender: TObject);
begin
  GUpdateDir := GInstalls[CbxInstalls.ItemIndex].Dir;
  RefreshModePage;
end;

// Writes the tooltips of one or two controls in the log, below the line about what stands on the page.
procedure LogTips(const One, Other: TControl);
begin
  if TipOf(One) <> '' then FileLog('      Tooltip: ' + TipOf(One));
  if (Other <> nil) and (TipOf(Other) <> TipOf(One)) and (TipOf(Other) <> '') then FileLog('      Tooltip: ' + TipOf(Other));
end;

// Writes in the log what stands on a page about something to choose: (o) is chosen, ( ) can be chosen, (-) is greyed out. Info is its
// description, and Why the reason why it cannot be used, or nil.
procedure LogRadio(const Radio: TNewRadioButton; const Text: String; const Info, Why: TControl);
var
  Mark: String;
begin
  if Radio.Checked then Mark := '(o) '
  else if Radio.Enabled then Mark := '( ) '
  else Mark := '(-) ';
  FileLog('  ' + Mark + Radio.Caption + ': ' + Text);
  LogTips(Info, Why);
end;

procedure LogChoice(const Choice: TChoice);
begin
  if Choice.Radio.Visible then
    LogRadio(Choice.Radio, JoinText(JoinText(Choice.Head.Caption, Choice.Info.Caption), JoinText(Choice.Why.Caption, Choice.Help.Caption)), Choice.Info, Choice.Why);
end;

procedure LogModePage;
var
  List: String;
  I: Integer;
begin
  FileLog('The first page: ' + PageMode.Caption);
  FileLog('  ' + PageMode.Description);
  if LblNewer.Visible then
  begin
    List := LblNewer.Caption + ' ' + LblNewerInfo.Caption;
    if BtnDownload.Visible then List := List + ' [' + BtnDownload.Caption + ']';
    FileLog('  ' + List);
    LogTips(LblNewer, nil);
  end;
  if LblNotFound.Visible then
    FileLog('  ' + LblNotFound.Caption + ' ' + LblNotFoundInfo.Caption + ' [' + BtnBrowse.Caption + '] [' + BtnModeRecheck.Caption + ']');
  if LblCutOff.Visible then
    FileLog('  ' + JoinText(LblCutOff.Caption, LblCutOffInfo.Caption));
  LogChoice(ChoiceDocker);
  LogChoice(ChoiceExpress);
  LogChoice(ChoiceUpdate);
  if CbxInstalls.Visible then
  begin
    List := '';
    for I := 0 to CbxInstalls.Items.Count - 1 do
      if I = CbxInstalls.ItemIndex then List := List + ' [' + CbxInstalls.Items[I] + ']'
      else List := List + ' ' + CbxInstalls.Items[I];
    FileLog('  List:' + List);
  end;
  LogChoice(ChoiceUpgrade);
  LogChoice(ChoiceMove);
  LogChoice(ChoiceRestore);
  LogChoice(ChoiceCustom);
end;

// The page with the install options in the log, with all of its texts, also the ones that it has no room for.
procedure LogMethodPage;
begin
  FileLog('The page "' + PageMethod.Caption + '": ' + PageMethod.Description);
  LogRadio(RbDocker, JoinText(LblDockerInfo.Caption, JoinText(LblDockerWhy.Caption, LblDockerHelp.Caption)), LblDockerInfo, LblDockerWhy);
  LogRadio(RbFolder, LblFolderInfo.Caption, LblFolderInfo, nil);
  LogRadio(RbGlobal, JoinText(LblGlobalInfo.Caption, JoinText(LblGlobalWhy.Caption, LblGlobalHelp.Caption)), LblGlobalInfo, LblGlobalWhy);
  LogRadio(RbWsl, JoinText(LblWslInfo.Caption, JoinText(LblWslWhy.Caption, LblWslHelp.Caption)), LblWslInfo, LblWslWhy);
end;

procedure RefreshMethodText;
var
  Why, Help: String;
  Less: Integer;
begin
  if not GDetected then Exit;

  RbDocker.Enabled := DockerUsable;
  RbFolder.Enabled := True;
  RbWsl.Enabled := WslUsable;

  SetText(LblDockerInfo, WithTip(DockerLine('Installs ' + DockerBrings + ' with Docker Compose', True), WithDockerFound(AboutDocker)));
  DockerWhyParts(WherePage, Why, Help);
  SetReason(LblDockerWhy, LblDockerHelp, Why, JoinText(MemoryNote, Help));
  SetText(LblFolderInfo, WithTip('Installs ' + NpmBrings + ' and ' + NewNode + ' in one folder.', OnN8n2(AboutFolder)));
  SetText(LblGlobalInfo, GlobalInfo);
  GlobalWhyParts(WherePage, '', Why, Help);
  RbGlobal.Enabled := Why = '';
  if Why = '' then Help := NodeChange('');
  SetReason(LblGlobalWhy, LblGlobalHelp, Why, Help);
  SetText(LblWslInfo, WslInfo);
  WslWhyParts(WherePage, Why, Help);
  SetReason(LblWslWhy, LblWslHelp, Why, Help);

  // Lay the page out again, as the heights of the texts have changed. If it does not fit, leave out descriptions, and if that is
  // not enough, the window grows.
  Less := 0;
  while (LayoutMethodPage(Less) > PageMethod.SurfaceHeight) and (Less < 3) do
    Less := Less + 1;
  MakeRoom(PageMethod, LayoutMethodPage(Less));
  LogNoRoom(PageMethod, LayoutMethodPage(Less));
  PlaceTips;

  // Move the choice off an option that cannot be used.
  if (ChosenMethod = MethodDocker) and not DockerUsable then ChooseMethod(MethodFolder);
  if (ChosenMethod = MethodGlobal) and not RbGlobal.Enabled then ChooseMethod(MethodFolder);
  if (ChosenMethod = MethodWsl) and not WslUsable then ChooseMethod(MethodFolder);
end;

const
  Wsl1Locks = 'WSL1 does not fully support the file locking of the n8n database.';
  StaysWsl1 = 'This distribution cannot be converted because its name contains spaces or special characters.';      // wsl --set-version takes no ID

// Why this distribution stays with WSL1, or '' when Setup can convert it to WSL2. Help is the tooltip for both.
procedure WhyStaysWsl1(const Distro: String; var Why, Help: String);
begin
  Why := '';
  Help := Wsl1Locks;
  if WslObstacle = 'windows' then
    Why := 'WSL2 requires Windows 10 version 2004 or later.'
  else if WslObstacle = 'virtualization' then
  begin
    Why := 'WSL2 requires virtualization, which is disabled.';
    Help := 'Enable virtualization in the BIOS/UEFI settings, then run Setup again.';
  end
  else if not IsWslName(Distro) then
    Why := StaysWsl1
  else if WslIsMissing then
    Why := 'This distribution cannot be converted because WSL2 is not installed.';
end;

procedure WslChanged(Sender: TObject);
var
  Why, Help: String;
  I: Integer;
begin
  I := CbxWslDistro.ItemIndex;
  if (I >= 0) and (I < GWslCount) and (GWslVersion[I] = '1') then
  begin
    WhyStaysWsl1(GWslName[I], Why, Help);
    if Why = '' then Why := 'Setup can convert this distribution to WSL2.';
    SetText(LblWslNote, WithTip('WSL1 is slow and unreliable with n8n. ' + Why, Help));
  end
  else
    SetText(LblWslNote, WithTip(NewNode + ' is installed in the distribution if required.',
      'n8n, workflows and credentials are stored in the home folder of the default user.'));
  PlaceTips;
end;

// Chooses a Linux distribution in the list, when it is there.
procedure ChooseDistro(const Name: String);
var
  I: Integer;
begin
  for I := 0 to CbxWslDistro.Items.Count - 1 do
    if (Name <> '') and (CompareText(GWslName[I], Name) = 0) then
      CbxWslDistro.ItemIndex := I;
  WslChanged(nil);
end;

procedure RefreshWslList;
var
  I: Integer;
  Keep: String;
begin
  Keep := ChosenDistro;
  if Keep = '' then Keep := GWantDistro;
  CbxWslDistro.Items.Clear;
  for I := 0 to GWslCount - 1 do
    CbxWslDistro.Items.Add(GWslName[I] + AfterDistro + GWslVersion[I] + ', ' + GWslState[I] + ')');
  if CbxWslDistro.Items.Count > 0 then
    CbxWslDistro.ItemIndex := 0;
  ChooseDistro(Keep);
end;

// Is this the n8n in the selected folder, or the container that Setup takes over? It has the port itself, and Setup stops it before the new one starts.
// When Docker or Linux do not say who has the port, the record of that n8n does, and it also says which port forwarding is from Setup.
function IsOwn(const User: TUser; const Port: Integer): Boolean;
var
  Dir, Distro: String;
  Forwards: TForwardings;
  I: Integer;
begin
  Dir := CutBackslash(WizardDirValue);
  Distro := InstallRecord(Dir, 'wsl_distro');
  if User.Kind = 'n8n' then
    Result := CompareText(User.Folder, Dir) = 0
  else if User.Kind = 'forwarding' then
  begin
    Result := False;
    Forwards := ForwardingsIn(InstallRecord(Dir, 'forwarding'));
    for I := 0 to GetArrayLength(Forwards) - 1 do
      if (Forwards[I].ListenPort = Port) and (NameOfForwarding(Forwards[I]) = User.Name) then Result := True;
  end
  else if User.Kind = 'container' then
    Result := HasPlain(Dir) and (User.Container = GPlain.Name)
  else if User.Kind = 'docker' then
    Result := ((InstallRecord(Dir, 'method') = MethodDocker) and (Port = InstallPort(Dir))) or (HasPlain(Dir) and (IntToStr(Port) = GPlain.Port))
  else
    Result := ((User.Kind = 'wsl') or (User.Name = Distro + ' (WSL2)')) and (InstallRecord(Dir, 'method') = MethodWsl) and
      ((Port = InstallPort(Dir)) or (Port = InstallPort(Dir) + 1));
end;

// The first port that n8n needs and that another program has, or 0. Port is the one that was entered, and except in Docker n8n needs the next one too.
// Users are who has it, as far as Setup knows now, and Waits means that Docker or Linux is still being asked for a name. Own: the n8n in the selected
// folder has the port that was entered. Without WithForwardings, a port forwarding of Windows for that port does not count: Setup may still replace it.
function PortInTheWay(const Port: Integer; const WithForwardings: Boolean; var Users: TUsers; var Own, Waits: Boolean): Integer;
var
  All: TUsers;
  I, Last: Integer;
begin
  Own := False;
  Waits := False;
  LookAtPorts;
  Last := Port + 1;
  if ChosenMethod = MethodDocker then Last := Port;
  for Result := Port to Last do
  begin
    SetArrayLength(Users, 0);
    if ListenersOn(Result) = '' then Continue;
    All := UsersNow(Result, Waits);
    for I := 0 to GetArrayLength(All) - 1 do
    begin
      if All[I].One.Handle <> 0 then CloseHandle(All[I].One.Handle);                     // nothing is closed here
      All[I].One.Handle := 0;
      if (All[I].Kind = 'forwarding') and (Result = Port) and not WithForwardings then Continue;
      if not IsOwn(All[I], Result) then AddUser(Users, All[I])
      else if Result = Port then Own := True;
    end;
    if (GetArrayLength(Users) > 0) or (GetArrayLength(All) = 0) then Exit;               // (also when nobody knows who has it)
    if Waits then Break;                                                                 // only one port at a time can be asked about
  end;
  Result := 0;
end;

// "Port 5679 is already in use by Skype (Skype.exe). n8n requires ports 5678 and 5679." Port is the one that was entered.
function PortState(const Port, Taken: Integer; const Users: TUsers): String;
begin
  Result := PortInUse(Taken, Users);
  if Taken <> Port then Result := Result + ' n8n requires ports ' + IntToStr(Port) + ' and ' + IntToStr(Taken) + '.';
end;

// The first port from this one up that is free, and that no other n8n of this installer uses, or 0 when none of them is. n8n also uses the port after its
// own, except in Docker.
function NextFreePort(const From: Integer): Integer;
var
  I, Other: Integer;
  Taken: Boolean;
begin
  LookAtPorts;
  Result := From - 1;
  repeat
    Result := Result + 1;
    Taken := ListenersOn(Result) + ListenersOn(Result + 1) <> '';
    for I := 0 to GetArrayLength(GInstalls) - 1 do
    begin
      if CompareText(GInstalls[I].Dir, CutBackslash(WizardDirValue)) = 0 then Continue;
      Other := GInstalls[I].Port;
      if (Result = Other) or ((Result = Other + 1) and (GInstalls[I].Method <> MethodDocker)) or
         ((Result + 1 = Other) and (ChosenMethod <> MethodDocker)) then
        Taken := True;
    end;
  until not Taken or (Result = From + 40);
  if Taken or not PortAllowed(Result) then Result := 0;
end;

var
  GPortTimer: Longword;      // looks whether Docker or Linux has said who has the port, or 0
  GOnPortTimer: Longword;    // OnPortTimer, as Windows can call it
  GLanTop: Integer;          // where the box for other devices is, below a status of two lines

procedure StopPortTimer;
begin
  if GPortTimer <> 0 then KillTimer(0, GPortTimer);
  GPortTimer := 0;
end;

procedure PlaceLanBox;
begin
  CbLan.Top := GLanTop;
  if CbLan.Top < Below(LblPortStatus, 8) then CbLan.Top := Below(LblPortStatus, 8);      // a status with long names in it
  LblLanNote.Top := Below(CbLan, 2);
  PlaceTips;
end;

procedure OnPortTimer(Wnd, Msg, Id, Time: Longword); forward;

// Says on the page whether the port is free, or who has it.
procedure RefreshPortStatus;
var
  Users: TUsers;
  Port, Taken, Next: Integer;
  Text: String;
  Own, Waits: Boolean;
begin
  Waits := False;
  Port := StrToIntDef(Trim(EdPort.Text), 0);
  Text := 'Enter a port number from 1024 to 65534.';
  if PortAllowed(Port) then
  begin
    Text := 'Address: ' + LocalUrl(Port);
    Taken := PortInTheWay(Port, True, Users, Own, Waits);
    Next := 0;
    if Taken > 0 then Next := NextFreePort(Port + 1);
    if GPortProblem <> '' then Text := Text + #13#10 + ErrorLine('The port availability could not be checked.', GPortProblem)
    else if Next > 0 then Text := WithTip(PortState(Port, Taken, Users) + ' Next available port: ' + IntToStr(Next), ProcessesOf(Users))
    else if Taken > 0 then Text := WithTip(PortState(Port, Taken, Users) + ' Enter a different port.', ProcessesOf(Users))
    else if Own then Text := Text + ' (used by the current installation)'
    else Text := Text + ' (port available)';
  end;
  SetText(LblPortStatus, Text);
  PlaceLanBox;
  if GOnPortTimer = 0 then GOnPortTimer := CreateCallback(@OnPortTimer);
  if not Waits then StopPortTimer
  else if GPortTimer = 0 then GPortTimer := SetTimer(0, 0, 100, GOnPortTimer);
end;

procedure LogPortStatus;
begin
  FileLog('  ' + ReplaceAll(LblPortStatus.Caption, #13#10, ' '));
  LogTips(LblPortStatus, nil);
end;

// Windows calls this 10 times a second while Docker or Linux is being asked who has the port.
procedure OnPortTimer(Wnd, Msg, Id, Time: Longword);
begin
  if (GPortTimer = 0) or GAsking or HelperRuns(GAsk) then Exit;
  StopPortTimer;
  if WizardForm.CurPageID <> PageNet.ID then Exit;
  try
    RefreshPortStatus;
    LogPortStatus;
  except
    ShowExceptionMessage;
  end;
end;

// Somebody has changed the number in the box. (Setup fills it in too. The page looks at the port when it is shown.)
procedure PortChanged(Sender: TObject);
begin
  if WizardForm.CurPageID = PageNet.ID then RefreshPortStatus;
end;

// Looks at the computer again and updates every text that depends on what was found. The page with the install options goes to the
// one that Setup suggests now, unless somebody chose another one or asked for it.
procedure RunDetection;
var
  Follows: Boolean;
begin
  Follows := (GWantedMethod = '') and ((GAutoMethod = '') or (ChosenMethod = GAutoMethod));
  ShowBusyPointer(True);
  try
    GForwardingsKnown := False;
    DetectEverything;
    FindPausedContainer;
    RefreshModePage;
    RefreshMethodText;
    RefreshWslList;
  finally
    ShowBusyPointer(False);
  end;
  if Follows then
  begin
    GAutoMethod := RecommendedMethod;
    ChooseMethod(GAutoMethod);
  end;
  if GAnswered then LogMethodPage;
end;

var
  GCheckTimer: Longword;     // looks whether the check for newer versions has ended, or 0

procedure StopCheckTimer;
begin
  if GCheckTimer <> 0 then KillTimer(0, GCheckTimer);
  GCheckTimer := 0;
end;

// These are in update-setup.iss.
function UpdatesAtOnce: Boolean; forward;
procedure UpdateSetup; forward;

// Shows on the first page how far the download of the newer Setup is.
procedure ShowSetupDownload(const Text: String);
begin
  GSetupDownload := Text;
  LblNewerInfo.Caption := Text;
end;

// Fills the list of versions on the page "Docker Settings". The check for updates finds the numbers. Without them the list has only v3 and v2.
procedure ListDockerVersions;
var
  Chosen: Integer;
  Newest3, Newest2: String;
begin
  Newest3 := GNewestDocker3;
  if Newest3 = '' then Newest3 := 'v3';
  Newest2 := GNewestDocker2 + ' (v2, ';
  if GNewestDocker2 = '' then Newest2 := 'v2 (';
  Chosen := CbxDockerVersion.ItemIndex;
  CbxDockerVersion.Items.Clear;
  CbxDockerVersion.Items.Add(Newest3 + ' (recommended)');
  CbxDockerVersion.Items.Add(Newest2 + SupportedUntil + ')');
  CbxDockerVersion.ItemIndex := Chosen;
end;

// Puts what the check found on the pages. The n8n that was chosen in the list stays chosen.
procedure ShowUpdateCheck;
var
  I: Integer;
begin
  CollectUpdateCheck;
  ListDockerVersions;
  FileLog('  n8n versions: ' + CbxDockerVersion.Items[ChannelNewest3] + ', ' + CbxDockerVersion.Items[ChannelNewest2]);
  GAnswered := True;
  CbxInstalls.Items.Clear;
  for I := 0 to GetArrayLength(GInstalls) - 1 do
    CbxInstalls.Items.Add(GInstalls[I].Title);
  if CbxInstalls.Items.Count > 0 then
    CbxInstalls.ItemIndex := 0;
  for I := 0 to GetArrayLength(GInstalls) - 1 do
    if CompareText(GInstalls[I].Dir, GUpdateDir) = 0 then
      CbxInstalls.ItemIndex := I;
  RefreshModePage;
  LogModePage;
  // The install options name the versions that they install.
  RefreshMethodText;
  LogMethodPage;
  if UpdatesAtOnce then UpdateSetup;
end;

// Windows calls this 10 times a second while the check runs.
procedure OnCheckTimer(Wnd, Msg, Id, Time: Longword);
begin
  if (GCheckTimer = 0) or UpdateCheckRunning then Exit;
  StopCheckTimer;
  try
    ShowUpdateCheck;
  except
    ShowExceptionMessage;
  end;
end;

procedure PutBackPages; forward;

// Looks at this computer: which n8n are here already, what can run n8n, and whether there is something newer. The last
// one is asked in the background, as a website can take a while. The wizard can be used in the meantime, except for Next.
procedure LookAtThisComputer;
begin
  PutBackPages;
  GDetected := False;
  GAnswered := False;
  GDownloadProblem := '';
  GNotUpdated := False;
  StartUpdateCheck;
  if not WizardSilent then
  begin
    RefreshModePage;
    WizardForm.Refresh;
  end;
  RunDetection;
  if WizardSilent then
    while UpdateCheckRunning do Pause(50);
  if UpdateCheckRunning then
    GCheckTimer := SetTimer(0, 0, 100, CreateCallback(@OnCheckTimer))
  else
    ShowUpdateCheck;
end;

procedure RecheckClick(Sender: TObject);
begin
  // Asking Docker can take a while when it is starting up, so the button says that something is going on.
  BtnRecheck.Caption := 'Checking...';
  BtnRecheck.Enabled := False;
  WizardForm.Refresh;
  RunDetection;
  BtnRecheck.Caption := 'Check again';
  BtnRecheck.Enabled := True;
end;

// ---------------------------------------------------------------------------
// Page: Express or Custom
// ---------------------------------------------------------------------------

// Updates Setup, or opens the download in the web browser. Only one Setup can run at a time, so this one closes.
procedure DownloadClick(Sender: TObject);
var
  Code: Integer;
begin
  if GInstallerAddress <> '' then
  begin
    UpdateSetup;
    Exit;
  end;
  FileLog('Opening {#DownloadUrl}');
  if not ShellExec('open', '{#DownloadUrl}', '', '', SW_SHOWNORMAL, ewNoWait, Code) then
  begin
    GDownloadProblem := WithError('The web browser could not be opened. Download the latest installer from {#AppUrl}/releases/latest', SysErrorMessage(Code));
    FileLog('Warning: ' + GDownloadProblem);
    RefreshModePage;
    Exit;
  end;
  GClosing := True;
  WizardForm.Close;
end;

procedure ModeRecheckClick(Sender: TObject);
begin
  LookAtThisComputer;
end;

// Which of the installs that were not found is in this folder now? Returns its place in GNotFound, or -1. Then Problem is the reason, and ToDo what
// to do about it. Without an uninstaller in the folder it can only be the one that is missing.
function MovedInstall(const Dir: String; var Problem, ToDo: String): Integer;
var
  Uninstallers: TArrayOfString;
  Name, AppId, Titles: String;
  I, J: Integer;
begin
  Result := -1;
  Problem := '';
  ToDo := '';
  if not HasInstall(Dir) then
  begin
    Problem := 'The folder ' + Dir + ' does not contain an n8n installation.';
    ToDo := 'Select the folder that contains the file n8n-installer.ini.';
    Exit;
  end;
  Titles := '';
  Uninstallers := UninstallersIn(Dir);
  for I := 0 to GetArrayLength(GNotFound) - 1 do
  begin
    if I > 0 then Titles := Titles + ' or ';
    Titles := Titles + GNotFound[I].Title;
    for J := 0 to GetArrayLength(Uninstallers) - 1 do
    begin
      SplitOnce(Uninstallers[J], '|', Name, AppId);
      if CompareText(GNotFound[I].Key, AppId + '_is1') = 0 then Result := I;
    end;
  end;
  if Result >= 0 then Exit;
  if (GetArrayLength(Uninstallers) > 0) or (InstallIndex(Dir) >= 0) then
  begin
    Problem := 'The folder ' + Dir + ' belongs to a different installation.';
    ToDo := 'Select the new location of ' + Titles + '.';
  end
  else if GetArrayLength(GNotFound) = 1 then
    Result := 0
  else
    Problem := 'The installation in ' + Dir + ' could not be identified because the file unins000.dat is missing.';
end;

// The user selects where the folder of an install is now. Setup only remembers it: nothing is changed before the installation begins.
// Test mode opens no window: /FAKEBROWSE=<folder> is what is selected there, and without a folder the window was canceled.
procedure BrowseClick(Sender: TObject);
var
  Install: TInstall;
  Dir, Problem, ToDo: String;
  I: Integer;
begin
  if GetArrayLength(GNotFound) = 0 then Exit;
  if GDryRun and SwitchGiven('FAKEBROWSE') then
  begin
    Dir := Switch('FAKEBROWSE', '');
    if Dir = '' then Exit;
  end
  else
  begin
    Dir := GNotFound[0].Dir;
    if not BrowseForFolder('Select the new location of the installation folder.', Dir, False) then Exit;
  end;
  Dir := CutBackslash(Dir);
  I := MovedInstall(Dir, Problem, ToDo);
  if I < 0 then
  begin
    Complain(ErrorMessage(Problem, ToDo, ''));
    Exit;
  end;
  Install := GNotFound[I];
  Install.Dir := Dir;
  I := GetArrayLength(GChosen);
  SetArrayLength(GChosen, I + 1);
  GChosen[I] := Install;
  GUpdateDir := Dir;
  LookAtThisComputer;
end;

procedure BuildModePage;
begin
  PageMode := CreateCustomPage(wpWelcome, '', '');
  LblNewer := NewWhy(PageMode, 0);
  LblNewerInfo := NewHelp(PageMode, 0);
  BtnDownload := NewButton(PageMode, 'Download');
  BtnDownload.OnClick := @DownloadClick;
  LblNotFound := NewWhy(PageMode, 0);
  LblNotFoundInfo := NewHelp(PageMode, 0);
  BtnBrowse := NewButton(PageMode, 'Browse...');
  BtnBrowse.OnClick := @BrowseClick;
  LblCutOff := NewWhy(PageMode, 0);
  LblCutOffInfo := NewHelp(PageMode, 0);
  ChoiceDocker := NewChoice(PageMode);
  ChoiceExpress := NewChoice(PageMode);
  ChoiceUpdate := NewChoice(PageMode);
  CbxInstalls := NewCombo(PageMode, 22, 0, 0);
  CbxInstalls.Width := PageMode.SurfaceWidth - CbxInstalls.Left;
  CbxInstalls.OnChange := @InstallsChange;
  ChoiceUpgrade := NewChoice(PageMode);
  ChoiceMove := NewChoice(PageMode);
  ChoiceRestore := NewChoice(PageMode);
  ChoiceCustom := NewChoice(PageMode);
  BtnModeRecheck := NewButton(PageMode, 'Check again');
  BtnModeRecheck.OnClick := @ModeRecheckClick;
  ChoiceDocker.Radio.Width := PageMode.SurfaceWidth - BtnModeRecheck.Width - ScaleX(8);
  ChoiceDocker.Radio.Height := BtnModeRecheck.Height;
  LblChecking := NewText(PageMode, 'Checking system requirements...', 0, 0, False);
  ChoiceDocker.Radio.OnClick := @ModeClick;
  ChoiceExpress.Radio.OnClick := @ModeClick;
  ChoiceUpdate.Radio.OnClick := @ModeClick;
  ChoiceUpgrade.Radio.OnClick := @ModeClick;
  ChoiceMove.Radio.OnClick := @ModeClick;
  ChoiceRestore.Radio.OnClick := @ModeClick;
  ChoiceCustom.Radio.OnClick := @ModeClick;
  RefreshModePage;
end;

// ---------------------------------------------------------------------------
// Page: the install option
// ---------------------------------------------------------------------------

procedure MethodClick(Sender: TObject);
begin
  UpdateSuggestedDir;
end;

procedure BuildMethodPage;
begin
  PageMethod := CreateCustomPage(PageMode.ID, 'Select Install Option', 'n8n v3 requires Docker. The other install options install n8n v2.');

  // Everything is placed by RefreshMethodText once the computer has been looked at, as the texts decide the heights.
  RbDocker := NewRadio(PageMethod, MethodTitle(MethodDocker) + ' (recommended)', 0);
  LblDockerInfo := NewText(PageMethod, '', 22, 0, False);
  LblDockerWhy := NewWhy(PageMethod, 22);
  LblDockerHelp := NewHelp(PageMethod, 22);
  RbFolder := NewRadio(PageMethod, MethodTitle(MethodFolder), 0);
  RbFolder.Checked := True;
  LblFolderInfo := NewText(PageMethod, '', 22, 0, False);
  RbGlobal := NewRadio(PageMethod, MethodTitle(MethodGlobal), 0);
  LblGlobalInfo := NewText(PageMethod, '', 22, 0, False);
  LblGlobalWhy := NewWhy(PageMethod, 22);
  LblGlobalHelp := NewHelp(PageMethod, 22);
  RbWsl := NewRadio(PageMethod, MethodTitle(MethodWsl), 0);
  LblWslInfo := NewText(PageMethod, '', 22, 0, False);
  LblWslWhy := NewWhy(PageMethod, 22);
  LblWslHelp := NewHelp(PageMethod, 22);

  RbDocker.OnClick := @MethodClick;
  RbFolder.OnClick := @MethodClick;
  RbGlobal.OnClick := @MethodClick;
  RbWsl.OnClick := @MethodClick;

  // Top right, on the line of the first option, where it never gets in the way of the texts below.
  BtnRecheck := TNewButton.Create(PageMethod);
  BtnRecheck.Parent := PageMethod.Surface;
  BtnRecheck.Caption := 'Check again';
  BtnRecheck.Width := ScaleX(100);
  BtnRecheck.Height := ScaleY(23);
  if BtnRecheck.Height < ControlHeight then
    BtnRecheck.Height := ControlHeight;
  BtnRecheck.Left := PageMethod.SurfaceWidth - BtnRecheck.Width;
  BtnRecheck.Top := 0;
  BtnRecheck.OnClick := @RecheckClick;
  RbDocker.Width := BtnRecheck.Left - ScaleX(8);
  RbDocker.Height := BtnRecheck.Height;
end;

// Gives a box and the label above it the same tooltip.
procedure TipForBox(const L: TNewStaticText; const Box: TControl; const Text: String);
begin
  SetTip(L, Text);
  SetTip(Box, Text);
end;

// ---------------------------------------------------------------------------
// Page: network
// ---------------------------------------------------------------------------

const
  LanNote = 'Makes n8n accessible to all devices on the local network. Adds a rule to Windows Firewall (administrator rights required).';
  LanTip = 'Not required if n8n is used on this computer only. The rule allows incoming connections from the local network to the port of n8n.';
  LanNoteWsl = 'Makes n8n accessible to all devices on the local network. Configures port forwarding and Windows Firewall (administrator rights required).';

procedure BuildNetPage;
var
  L: TNewStaticText;
begin
  PageNet := CreateCustomPage(wpSelectDir, 'Network Settings', 'Configure the port and network access for n8n.');

  L := NewText(PageNet, 'Port', 0, 0, True);
  EdPort := NewEdit(PageNet, IntToStr(DefaultPort), 0, Below(L, 4), 80);
  EdPort.OnChange := @PortChanged;
  TipForBox(L, EdPort, 'Port of the n8n web interface. The default port is ' + IntToStr(DefaultPort) + '.');
  LblPortStatus := NewText(PageNet, '', 0, Below(EdPort, 6), False);

  CbLan := NewCheck(PageNet, 'Allow access from other devices on the network', Below(LblPortStatus, 28), False);
  LblLanNote := NewText(PageNet, WithTip(LanNote, LanTip), 22, Below(CbLan, 2), False);
  GLanTop := CbLan.Top;
end;

// ---------------------------------------------------------------------------
// Page: Docker settings
// ---------------------------------------------------------------------------

// Fills in what the page says about the sandbox. It is greyed out for an n8n that cannot have it, with the reason below it.
procedure RefreshSandbox;
var
  Why: String;
  Top: Integer;
begin
  Why := SandboxWhyNot(CutBackslash(WizardDirValue), Trim(EdDockerTag.Text));
  CbSandbox.Enabled := False;                 // what comes now is not a click
  CbSandbox.Checked := GWantsSandbox and (Why = '');
  CbSandbox.Enabled := Why = '';
  SetText(LblSandboxWhy, Why);
  if TipOf(LblSandboxWhy) <> '' then SetTip(CbSandbox, TipOf(LblSandboxWhy)) else SetTip(CbSandbox, TipOf(LblSandboxAbout));
  Top := PlaceText(LblSandboxWhy, True, 2, Below(CbSandbox, 0));
  LblSandboxAbout.Top := Top + ScaleY(2);
  LblSandboxWarning.Top := Below(LblSandboxAbout, 5);
  LblSandboxNeeds.Top := Below(LblSandboxWarning, 5);
  Top := Below(LblSandboxNeeds, 0);
  if not MakeRoom(PageDocker, Top) then LogNoRoom(PageDocker, Top);
  PlaceTips;
end;

procedure SandboxClick(Sender: TObject);
begin
  if CbSandbox.Enabled then GWantsSandbox := CbSandbox.Checked;
end;

procedure DockerTagChanged(Sender: TObject);
begin
  RefreshSandbox;
end;

// What n8n asks for, and what this Docker has. Docker counts its memory as Windows does, so with 4 GB it has a little less than that.
procedure ShowNeedsOfSandbox;
var
  Lines: TArrayOfString;
  Code: Integer;
  Memory, Cores, Has: String;
  Bytes: Int64;
  Tenths: Integer;
begin
  // Test mode: /FAKEDOCKERHAS=8160437862;8 is how many bytes of memory and how many processor cores Docker has.
  if GDryRun then
    SplitOnce(Switch('FAKEDOCKERHAS', '8160437862;8'), ';', Memory, Cores)
  else if CaptureTool('docker.exe', 'info --format "{{.MemTotal}} {{.NCPU}}"', Lines, Code) and (Code = 0) then
    SplitOnce(FirstNonEmpty(Lines), ' ', Memory, Cores);
  Bytes := StrToInt64Def(Memory, 0);
  Has := 'The resources of Docker could not be determined.';
  if Bytes > 0 then
  begin
    Tenths := (Bytes + 53687091) div 107374182;
    Has := 'Available to Docker: ' + IntToStr(Tenths div 10) + '.' + IntToStr(Tenths mod 10) + ' GB of memory, ' + Cores + ' CPU core';
    if Cores <> '1' then Has := Has + 's';
    Has := Has + '.';
  end;
  SetText(LblSandboxNeeds, WithTip('Requires 4 GB of memory, 2 CPU cores and 3 GB of disk space. ' + Has, 'Download size: about 620 MB.'));
  FileLog('  ' + LblSandboxNeeds.Caption);
  LogTips(LblSandboxNeeds, nil);
  if (Bytes = 0) or ((Bytes >= 4000000000) and (StrToIntDef(Cores, 0) >= 2)) then
  begin
    LblSandboxNeeds.StyleElements := [seFont, seClient, seBorder];
    LblSandboxNeeds.Font.Color := clWindowText;
    Exit;
  end;
  LblSandboxNeeds.StyleElements := [];
  LblSandboxNeeds.Font.Color := WhyColor;
  FileLog('  The requirements are not met.');
end;

procedure BuildDockerPage;
var
  L: TNewStaticText;
  Top: Integer;
begin
  PageDocker := CreateCustomPage(PageNet.ID, 'Docker Settings', 'The default values are recommended.');

  L := NewText(PageDocker, 'n8n version', 0, 0, True);
  CbxDockerVersion := NewCombo(PageDocker, 0, Below(L, 4), 360);
  ListDockerVersions;
  CbxDockerVersion.ItemIndex := ChannelNewest3;
  Top := Below(CbxDockerVersion, 6);

  L := NewText(PageDocker, 'Specific version (optional)', 0, Top, False);
  EdDockerTag := NewEdit(PageDocker, '', 0, Below(L, 4), 160);
  TipForBox(L, EdDockerTag, 'Installs this version instead of the selected one. Example: 2.46.6.');
  Top := Below(EdDockerTag, 14);

  L := NewText(PageDocker, 'Container name', 0, Top, True);
  EdDockerName := NewEdit(PageDocker, 'n8n', 0, Below(L, 4), 200);
  TipForBox(L, EdDockerName, 'Name of the Docker container that runs n8n.');
  LblNamesWhy := NewWhy(PageDocker, 214);
  LblNamesWhy.Top := EdDockerName.Top;
  SetText(LblNamesWhy, WithTip('The names of an existing installation cannot be changed.', 'With another volume, n8n would start without the existing workflows and credentials.'));
  Top := Below(EdDockerName, 12);

  L := NewText(PageDocker, 'Volume name', 0, Top, True);
  EdDockerVolume := NewEdit(PageDocker, 'n8n_data', 0, Below(L, 4), 200);
  TipForBox(L, EdDockerVolume, 'Name of the Docker volume for workflows, credentials and settings.');
  Top := Below(EdDockerVolume, 12);

  L := NewText(PageDocker, 'Time zone', 0, Top, True);
  EdDockerTz := NewEdit(PageDocker, IanaTimeZone, 0, Below(L, 4), 200);
  TipForBox(L, EdDockerTz, 'Time zone for scheduled workflows. Example: Europe/London.');

  CbSandbox := NewCheck(PageDocker, 'Install the n8n Assistant sandbox', Below(EdDockerTz, 14), False);
  CbSandbox.OnClick := @SandboxClick;
  LblSandboxWhy := NewWhy(PageDocker, 22);
  LblSandboxAbout := NewText(PageDocker, 'Required for the n8n Assistant. An AI model (API key or local model) is also required.', 22, 0, False);
  SetTip(LblSandboxAbout, 'The n8n Assistant creates workflows from prompts and runs AI-generated code in the sandbox. AI providers such as Anthropic or OpenAI usually charge for API usage.');
  LblSandboxWarning := NewText(PageDocker, 'Security warning: weak isolation. Code that escapes the sandbox can access this computer. n8n recommends a dedicated computer or virtual machine.', 22, 0, True);
  SetTip(LblSandboxWarning, 'From the n8n documentation: "That''s weak isolation: code that escapes the sandbox reaches the host. Run this setup on a dedicated host or VM with nothing else on it."');
  LblSandboxWarning.StyleElements := [];
  LblSandboxWarning.Font.Color := WhyColor;
  LblSandboxNeeds := NewText(PageDocker, '', 22, 0, False);
  EdDockerTag.OnChange := @DockerTagChanged;
end;

// ---------------------------------------------------------------------------
// Page: WSL2 settings
// ---------------------------------------------------------------------------

procedure BuildWslPage;
var
  L: TNewStaticText;
begin
  PageWsl := CreateCustomPage(PageDocker.ID, 'WSL2 Settings', 'Select the Linux distribution for n8n.');
  L := NewText(PageWsl, 'Linux distribution', 0, 0, True);
  CbxWslDistro := NewCombo(PageWsl, 0, Below(L, 4), 330);
  CbxWslDistro.OnChange := @WslChanged;
  LblWslNote := NewText(PageWsl, '', 0, Below(CbxWslDistro, 10), False);
end;

// ---------------------------------------------------------------------------
// Page: additional options
// ---------------------------------------------------------------------------

procedure UnverifiedClick(Sender: TObject);
begin
  GUnverifiedClicked := True;
end;

// Ticks the box for community nodes, or takes the tick away. That does not count as a click.
procedure CheckUnverified(const On: Boolean);
begin
  CbUnverified.OnClick := nil;
  CbUnverified.Checked := On;
  CbUnverified.OnClick := @UnverifiedClick;
end;

// OptionsPageActivate gives the controls below the second box their places.
procedure BuildOptionsPage;
begin
  PageOptions := CreateCustomPage(PageWsl.ID, 'Additional Options', 'Start menu shortcuts are always created.');
  CbDesktop := NewCheck(PageOptions, 'Create a desktop shortcut', 0, True);
  SetTip(CbDesktop, 'Creates the shortcut Start n8n on the desktop.');
  // Off unless asked for: it changes the PATH of the user account, which most people never need.
  CbPath := NewCheck(PageOptions, 'Add n8n to PATH', Below(CbDesktop, 8), False);
  LblPathWhy := NewWhy(PageOptions, 22);
  CbCheckUpdates := NewCheck(PageOptions, 'Check for updates when n8n starts', 0, True);
  LblCheckUpdates := NewText(PageOptions, 'Checks at most once a day. Updates are not installed automatically.', 22, 0, False);
  SetTip(CbCheckUpdates, 'Checks for new versions of n8n and of this installer.');
  SetTip(LblCheckUpdates, TipOf(CbCheckUpdates));
  CbUnverified := NewCheck(PageOptions, 'Allow unverified community nodes', 0, False);
  CbUnverified.OnClick := @UnverifiedClick;
  LblUnverified := NewText(PageOptions, 'Unverified nodes are not reviewed by n8n and have full access to the system that runs n8n.', 22, 0, False);
end;

// ---------------------------------------------------------------------------
// Page behaviour
// ---------------------------------------------------------------------------

procedure ModePageActivate(Sender: TWizardPage);
begin
  if GDetected then SetNextButton
  else LookAtThisComputer;
end;

// Why a method asked for on the command line cannot be used, or '' when it can.
function RequestedMethodProblem: String;
begin
  Result := '';
  if (GWantedMethod = '') or (ChosenMethod = GWantedMethod) then Exit;
  if GWantedMethod = MethodDocker then Result := DockerWhy(WhereSilent)
  else if GWantedMethod = MethodGlobal then Result := GlobalWhy(WhereSilent, '')
  else if GWantedMethod = MethodWsl then Result := WslWhy(WhereSilent);
end;

// The first names of a container and its volume that no other n8n has: n8n and n8n_data, n8n-2 and n8n_data_2, and so on.
procedure NextFreeNames(var Container, Volume: String);
var
  Names: TArrayOfString;
  OtherContainer, OtherVolume: String;
  I, N: Integer;
  Taken: Boolean;
begin
  Names := ContainerNames;
  N := 1;
  repeat
    Container := 'n8n';
    Volume := 'n8n_data';
    if N > 1 then
    begin
      Container := Container + '-' + IntToStr(N);
      Volume := Volume + '_' + IntToStr(N);
    end;
    N := N + 1;
    Taken := False;
    for I := 0 to GetArrayLength(Names) - 1 do
      if Names[I] = Container then
        Taken := True;
    for I := 0 to GetArrayLength(GInstalls) - 1 do
      if DockerNamesOf(GInstalls[I].Dir, OtherContainer, OtherVolume) then
        if (OtherContainer = Container) or (OtherVolume = Volume) then
          Taken := True;
  until not Taken;
end;

type
  // What is on the pages that come after the folder.
  TSettings = record
    Port, DockerName, DockerVolume, DockerTz, Distro: String;
    DockerVersion: Integer;
    Lan, Path, CheckUpdates, Sandbox: Boolean;
  end;

function ShownSettings: TSettings;
begin
  Result.Port := EdPort.Text;
  Result.Lan := CbLan.Checked;
  Result.DockerName := EdDockerName.Text;
  Result.DockerVolume := EdDockerVolume.Text;
  Result.DockerVersion := CbxDockerVersion.ItemIndex;
  Result.DockerTz := EdDockerTz.Text;
  Result.Distro := ChosenDistro;
  Result.Path := CbPath.Checked;
  Result.CheckUpdates := CbCheckUpdates.Checked;
  Result.Sandbox := GWantsSandbox;
end;

procedure ShowSettings(const Settings: TSettings);
begin
  EdPort.Text := Settings.Port;
  CbLan.Checked := Settings.Lan;
  EdDockerName.Text := Settings.DockerName;
  EdDockerVolume.Text := Settings.DockerVolume;
  CbxDockerVersion.ItemIndex := Settings.DockerVersion;
  EdDockerTz.Text := Settings.DockerTz;
  ChooseDistro(Settings.Distro);
  CbPath.Checked := Settings.Path;
  CbCheckUpdates.Checked := Settings.CheckUpdates;
  GWantsSandbox := Settings.Sandbox;
end;

// This one is in change.iss.
function BackupFor(const Dir: String): String; forward;

// The n8n that the data in this folder goes with. While a backup is restored that is the one of the backup, as its data comes back.
function VersionOfData(const Dir: String): String;
begin
  Result := '';
  if BackupFor(Dir) <> '' then Result := GetIniString('backup', 'version', '', BackupFor(Dir) + '\backup.ini');
  if Result = '' then Result := InstalledVersion(Dir);
end;

// The settings that go with a folder. A folder that has an n8n keeps the ones of that n8n: with other ones its address would
// change, or its workflows would seem to be gone. Another n8n next to one that is there gets the next free port and names.
// (When a backup is restored, what does not belong to this computer comes from there: the check for newer versions, and the time zone.)
function SettingsFor(const Dir: String): TSettings;
var
  Next: Integer;
  Kept: Boolean;
  Container, Volume, Version, From, Own: String;
  Text: AnsiString;
begin
  Result.Port := IntToStr(DefaultPort);
  Result.Lan := False;
  Result.DockerName := 'n8n';
  Result.DockerVolume := 'n8n_data';
  Result.DockerVersion := ChannelNewest3;
  Result.DockerTz := IanaTimeZone;
  Result.Distro := '';
  if GWslCount > 0 then Result.Distro := GWslName[0];
  Result.Path := False;
  Result.CheckUpdates := True;
  Result.Sandbox := False;
  if (IsAnother or IsMove) and (ChosenMethod = MethodDocker) then
    NextFreeNames(Result.DockerName, Result.DockerVolume);
  Kept := HasKeptSettings(Dir);
  Next := 0;
  if IsAnother and not HasInstall(Dir) and not Kept then Next := NextFreePort(DefaultPort);
  if Next > 0 then Result.Port := IntToStr(Next);
  if not HasInstall(Dir) and not Kept then Exit;

  if InstallPort(Dir) > 0 then
    Result.Port := IntToStr(InstallPort(Dir));
  Result.Lan := InstallLan(Dir);
  From := SettingsOf(BackupFor(Dir), Dir);
  Result.CheckUpdates := InstallChecksUpdates(From);
  // An n8n that moves to Docker keeps its port, who can connect to it, and the time zone that its schedules go by.
  if MovesToDocker(Dir) and (GOld.Dir = Dir) then
  begin
    Result.Port := IntToStr(GOld.Port);
    Result.Lan := GOld.Ip <> '127.0.0.1';
    Result.DockerTz := GOld.TimeZone;
    Result.DockerVersion := ChannelNewest2;
  end;
  // (A backup that brings another install option back has these too. The n8n of today has other ones, or none.)
  Own := Dir;
  if SwitchesOption(Dir) then
    Own := BackupFor(Dir) + '\settings'
  else if not Kept and (InstallRecord(Dir, 'method') <> ChosenMethod) then
    Exit;
  Result.Path := (ChosenMethod = MethodFolder) and S2B(InstallRecord(Own, 'path_added'));
  if WslHas(InstallRecord(Own, 'wsl_distro')) then
    Result.Distro := InstallRecord(Own, 'wsl_distro')
  else if WslHas(NameForWsl(InstallRecord(Own, 'wsl_distro'))) then
    Result.Distro := NameForWsl(InstallRecord(Own, 'wsl_distro'));
  if DockerNamesOf(Own, Container, Volume) then
  begin
    Result.DockerName := Container;
    Result.DockerVolume := Volume;
  end;
  if LoadEnvFile(From, Text) then
  begin
    Result.DockerTz := TimeZoneIn(Text);
    Result.Sandbox := SandboxIsOn(Text);
  end;
  // n8n v2 stays n8n v2, and n8n v3 stays n8n v3: there is no way back from 3 to 2.
  Version := VersionOfData(Dir);
  if CompareDotted(Version, '3') < 0 then
    Result.DockerVersion := ChannelNewest2;
end;

var
  GAuto: TSettings;          // what Setup filled in on these pages; a box that holds something else was changed by the user

// The same for an n8n in a container that Docker Compose did not make. Its record does not say how somebody has changed that by hand, and
// one that is taken over has no record.
procedure SettingsOfContainer(var Settings: TSettings);
begin
  if GPlain.Port <> '' then
  begin
    Settings.Port := GPlain.Port;
    Settings.Lan := GPlain.Lan;
  end;
  if (GPlain.TimeZone <> '') and (SettingsOf(BackupFor(GPlain.Dir), GPlain.Dir) = GPlain.Dir) then
    Settings.DockerTz := GPlain.TimeZone;              // (the settings of a backup have their own)
  if not GTakeOver then Exit;
  Settings.DockerName := GAuto.DockerName;             // the name in the box is the one that was taken over, whoever has chosen it
  if not IsVersion(GPlain.Version) then Exit;
  Settings.DockerVersion := ChannelNewest3;
  if CompareDotted(GPlain.Version, '3') < 0 then Settings.DockerVersion := ChannelNewest2;
end;

// Fills in the pages that come after the folder, once the folder is known. What a switch or the user has set stays.
procedure SuggestSettings;
var
  Dir: String;
  Found: TSettings;
begin
  Dir := CutBackslash(WizardDirValue);
  Found := SettingsFor(Dir);
  if (ChosenMethod = MethodDocker) and HasPlain(Dir) then SettingsOfContainer(Found);
  if not SwitchGiven('PORT') and (EdPort.Text = GAuto.Port) then EdPort.Text := Found.Port;
  if not SwitchGiven('LAN') and (CbLan.Checked = GAuto.Lan) then CbLan.Checked := Found.Lan;
  if not SwitchGiven('DOCKERNAME') and (EdDockerName.Text = GAuto.DockerName) then EdDockerName.Text := Found.DockerName;
  if not SwitchGiven('DOCKERVOLUME') and (EdDockerVolume.Text = GAuto.DockerVolume) then EdDockerVolume.Text := Found.DockerVolume;
  if not SwitchGiven('DOCKERVERSION') and (CbxDockerVersion.ItemIndex = GAuto.DockerVersion) then CbxDockerVersion.ItemIndex := Found.DockerVersion;
  if not SwitchGiven('TZ') and (EdDockerTz.Text = GAuto.DockerTz) then EdDockerTz.Text := Found.DockerTz;
  // (GAuto has no distribution until the list of them is filled.)
  if not SwitchGiven('WSLDISTRO') and ((GAuto.Distro = '') or (CompareText(ChosenDistro, GAuto.Distro) = 0)) then ChooseDistro(Found.Distro);
  if not SwitchGiven('ADDPATH') and (CbPath.Checked = GAuto.Path) then CbPath.Checked := Found.Path;
  if not SwitchGiven('CHECKUPDATES') and (CbCheckUpdates.Checked = GAuto.CheckUpdates) then CbCheckUpdates.Checked := Found.CheckUpdates;
  if not SwitchGiven('SANDBOX') and (GWantsSandbox = GAuto.Sandbox) then GWantsSandbox := Found.Sandbox;
  GAuto := Found;
  FileLog('Suggested: ' + Dir + ', port ' + EdPort.Text + ', container ' + EdDockerName.Text + ', volume ' + EdDockerVolume.Text);
end;

// Is the Start n8n shortcut on the desktop the one of the n8n in this folder? A desktop has only one of that name, so it can
// also belong to another n8n.
function DesktopShortcutIsFor(const Dir: String): Boolean;
var
  Path: String;
begin
  Result := False;
  Path := ExpandConstant('{autodesktop}\Start n8n.lnk');
  if not FileExists(Path) then Exit;
  try
    Result := IsOwnFolder(ShortcutFolder(Path), Dir);
  except
    FileLog('Warning: Could not read ' + Path + '. The desktop shortcut is not changed. ' + GetExceptionMessage);
  end;
end;

// Express on a folder that already holds an n8n of the same kind is an update too: that one keeps its settings. So does one
// whose settings were left behind by an uninstall.
procedure ApplyExistingInstall(const Dir: String);
var
  Kept: String;
begin
  if HasInstall(Dir) and (MovesToDocker(Dir) or SwitchesOption(Dir) or (InstallRecord(Dir, 'method') = ChosenMethod)) then
    FileLog('Updating the installation in ' + Dir)
  else if not HasKeptSettings(Dir) then
    Exit
  else if ChosenMethod = MethodDocker then
    FileLog('Using the existing settings in ' + EnvFile(Dir))
  else
    FileLog('Using the existing settings in ' + SettingsFile(Dir));
  GAuto := ShownSettings;
  SuggestSettings;
  if not SwitchGiven('DESKTOP') then
    CbDesktop.Checked := DesktopShortcutIsFor(Dir);
  Kept := 'port ' + EdPort.Text + ', all devices ' + B2S(CbLan.Checked) + ', check for updates ' + B2S(CbCheckUpdates.Checked) +
    ', n8n on the PATH ' + B2S(CbPath.Checked) + ', desktop shortcut ' + B2S(CbDesktop.Checked);
  if ChosenMethod = MethodWsl then Kept := Kept + ', Linux distribution ' + ChosenDistro;
  FileLog('Existing settings: ' + Kept);
end;

type
  // What is on the pages of a Custom install.
  TPages = record
    Method, Dir, AutoDir, DockerTag: String;
    Desktop, Unverified, UnverifiedClicked: Boolean;
    Settings, Auto: TSettings;
  end;

var
  GAtStart: TPages;          // the usual settings, with what the switches on the command line say
  GKept: TPages;             // what the pages held before Express or an update filled them in
  GFilledIn: Boolean;        // they are filled in now

function ShownPages: TPages;
begin
  Result.Method := ChosenMethod;
  Result.Dir := WizardForm.DirEdit.Text;
  Result.AutoDir := GAutoDir;
  Result.Settings := ShownSettings;
  Result.Auto := GAuto;
  Result.DockerTag := EdDockerTag.Text;
  Result.Desktop := CbDesktop.Checked;
  Result.Unverified := CbUnverified.Checked;
  Result.UnverifiedClicked := GUnverifiedClicked;
end;

procedure ShowPages(const Pages: TPages);
begin
  ChooseMethod(Pages.Method);
  WizardForm.DirEdit.Text := Pages.Dir;
  GAutoDir := Pages.AutoDir;
  ShowSettings(Pages.Settings);
  GAuto := Pages.Auto;
  EdDockerTag.Text := Pages.DockerTag;
  CbDesktop.Checked := Pages.Desktop;
  CheckUnverified(Pages.Unverified);
  GUnverifiedClicked := Pages.UnverifiedClicked;
end;

// Express and an update fill in the pages that they do not show, and nothing that somebody has set there before counts for them.
// It is kept, for a person who goes back and chooses Custom install after all.
procedure KeepPages;
begin
  GKept := ShownPages;
  GFilledIn := True;
  ShowPages(GAtStart);
end;

procedure PutBackPages;
begin
  if not GFilledIn then Exit;
  GFilledIn := False;
  ShowPages(GKept);
end;

// These two are in move.iss. The first one removes what a move that was cut off has left. The other one looks at the n8n that moves.
procedure ForgetCutOffMove(const Dir: String); forward;
function LookAtOldN8n(const Dir: String): Boolean; forward;

// Fills the pages in with the settings of the n8n that is there. False: it cannot be done, and a message has said why.
function PrepareUpdate(const Install: TInstall): Boolean;
begin
  Result := True;
  WizardForm.DirEdit.Text := Install.Dir;
  ForgetCutOffMove(Install.Dir);
  ChooseMethod(Install.Method);
  if IsMove then
  begin
    ChooseMethod(MethodDocker);
    Result := LookAtOldN8n(Install.Dir);
    if not Result then Exit;
    EdDockerTag.Text := '';
  end;
  ApplyExistingInstall(Install.Dir);
  if not IsUpgrade then Exit;
  EdDockerTag.Text := '';
  CbxDockerVersion.ItemIndex := ChannelNewest3;
end;

// Provided by docker.iss: makes sure that the container and the volume have names that are free, and asks about old data.
function SettleDockerNames: Boolean; forward;
// These are there too: the n8n that it will be, whether community nodes can be installed in it that n8n has not checked, and
// whether an n8n v2 becomes an n8n v3.
function ExpectedVersion: String; forward;
function WantsUnverified(const Number: String): Boolean; forward;
function GoesFrom2To3(const Number: String): Boolean; forward;

// Express, and everything that is done with an n8n that is there, show no page for the folder and for Docker. So what those pages check
// is checked here. (A silent install comes to that by itself, see SilentPreflight.)
function CheckDockerChoices: Boolean;
var
  Before, Dir, Problem: String;
begin
  Result := True;
  if (ChosenMethod <> MethodDocker) or WizardSilent then Exit;
  Before := CutBackslash(WizardDirValue);
  Dir := Before;
  Result := UseFreeFolder(Dir, Problem);
  if not Result and (Problem = '') then Exit;
  if Dir <> Before then ApplyExistingInstall(Dir);
  // With /DIR= an Express install can meet an n8n without Docker that Windows does not list. That one moves to Docker.
  if (Problem = '') and MovesToDocker(Dir) and (GOld.Dir <> Dir) then
  begin
    Result := LookAtOldN8n(Dir);
    if not Result then Exit;
    ApplyExistingInstall(Dir);
  end;
  if Problem = '' then Problem := ProblemWithConfig;
  if Problem <> '' then Complain(Problem);
  Result := (Problem = '') and SettleDockerNames;
end;

// These are in components.iss: the page with what is missing, what that is for the choice, the question about WSL2 for distributions that use WSL1, and the
// rest of the choice, which can only be settled when nothing is missing.
procedure BuildComponentsPage; forward;
function MissingComponents: TArrayOfString; forward;
procedure AskAboutWsl2; forward;
function FinishChoice: Boolean; forward;

function ModePageNext(Sender: TWizardPage): Boolean;
begin
  Result := True;
  if not GDetected then                          // a silent install comes here without having seen the page
  begin
    LookAtThisComputer;
    if GDryRun and SwitchGiven('FAKEBROWSE') then BrowseClick(nil);
  end;
  if GClosing then                               // (in the test mode)
  begin
    Result := False;
    Exit;
  end;
  // A silent install cannot show the method page, so it must stop here instead of quietly using another method.
  if WizardSilent and (RequestedMethodProblem <> '') then
  begin
    Complain('The install option "' + GWantedMethod + '" is not available. ' + RequestedMethodProblem);
    Result := False;
    Exit;
  end;
  PutBackPages;
  // What was found out about a container on the pages after this one does not count for another choice.
  GTakeOver := False;
  GPlain.Name := '';
  GOld.Dir := '';
  if IsRestore then Exit;                        // the next page fills them in, with the backup that is chosen there
  if ModeChoice <> ModeCustom then KeepPages;
  // The usual settings are with Docker when it can be used, otherwise with the npm folder install.
  if IsExpress then ChooseMethod(ExpressMethod)
  else if IsMove then ChooseMethod(MethodDocker)
  else if ChangesExisting then ChooseMethod(GInstalls[CbxInstalls.ItemIndex].Method);
  UpdateSuggestedDir;
  if GetArrayLength(MissingComponents) = 0 then Result := FinishChoice;
end;

function MethodPageNext(Sender: TWizardPage): Boolean;
begin
  Result := True;
  UpdateSuggestedDir;
  AskAboutWsl2;
end;

procedure LogCheck(const Box: TNewCheckBox; const Text: String); forward;

procedure NetPageActivate(Sender: TWizardPage);
begin
  if ChosenMethod = MethodWsl then SetText(LblLanNote, WithTip(LanNoteWsl, LanTip)) else SetText(LblLanNote, WithTip(LanNote, LanTip));
  SetTip(CbLan, TipOf(LblLanNote));
  if WizardSilent and not GDryRun then Exit;     // nobody sees the page
  ForgetAnswers;
  ReadForwardings;                               // now, because it takes a moment, and nobody types yet
  RefreshPortStatus;
  FileLog('The page "' + PageNet.Caption + '":');
  LogPortStatus;
  if GDryRun and (GPortTimer <> 0) then
  begin
    RefreshPortStatus;                           // a dry run has the answer at once
    LogPortStatus;
  end;
  LogCheck(CbLan, LblLanNote.Caption);
end;

// Somebody else has a port that n8n needs: Setup says who, and offers the next one that is free. Nothing is closed here. False: Setup stays on the page.
function PortIsSettled(const WithForwardings: Boolean): Boolean;
var
  Users: TUsers;
  Buttons: TArrayOfString;
  State, Instead: String;
  Taken, Next, Answer: Integer;
  Own, Waits: Boolean;
begin
  Result := True;
  repeat
    Taken := PortInTheWay(Cfg.Port, WithForwardings, Users, Own, Waits);
    if Waits then WaitForHelper(GAsk);
  until not Waits;
  StopPortTimer;
  if Taken = 0 then Exit;
  State := PortState(Cfg.Port, Taken, Users);
  if not SomebodyIsThere then
  begin
    FileLog(State + ' Continuing.');
    Exit;
  end;
  Next := NextFreePort(Cfg.Port + 1);
  if Next = 0 then
  begin
    Result := AskYesNo(State + #13#10#13#10 + 'Do you want to continue anyway?', False);
    Exit;
  end;
  Instead := 'n8n can use port ' + IntToStr(Next) + ' instead.';
  if Taken <> Cfg.Port then Instead := 'n8n can use ports ' + IntToStr(Next) + ' and ' + IntToStr(Next + 1) + ' instead.';
  Buttons := ['Use port ' + IntToStr(Next), 'Keep port ' + IntToStr(Cfg.Port), 'Cancel'];
  Answer := AskWithButtons(mbInformation, MB_YESNOCANCEL, State + #13#10#13#10 + Instead, Buttons, 1);
  Result := Answer <> 2;
  if Answer <> 0 then Exit;
  EdPort.Text := IntToStr(Next);
  CollectConfig;
end;

// (With WSL2 and access from other devices, a port forwarding of somebody else is a matter for the next page, because it depends on the distribution.)
function NetPageNext(Sender: TWizardPage): Boolean;
var
  Problem: String;
begin
  Problem := ProblemWithConfig;
  Result := PortAllowed(Cfg.Port);
  if Result then Result := PortIsSettled(not Cfg.Lan or (Cfg.Method <> MethodWsl)) else Complain(Problem);
end;

// An n8n that is there keeps its names in Docker (see KeepDockerNames), so there is nothing to type then.
procedure DockerPageActivate(Sender: TWizardPage);
var
  Dir, Container, Volume: String;
  Keeps: Boolean;
begin
  Dir := CutBackslash(WizardDirValue);
  Keeps := (InstallRecord(Dir, 'method') = MethodDocker) and DockerNamesOf(Dir, Container, Volume);
  EdDockerName.Enabled := not Keeps;
  EdDockerVolume.Enabled := not Keeps;
  LblNamesWhy.Visible := Keeps;
  FileLog('The page "' + PageDocker.Caption + '":');
  ShowNeedsOfSandbox;
  RefreshSandbox;
  LogCheck(CbSandbox, LblSandboxWhy.Caption);
  if not Keeps then Exit;
  EdDockerName.Text := Container;
  GAuto.DockerName := Container;
  // (Data that is copied out of the container has got a new volume already, see FindContainerData.)
  if not CopiesData(Dir) then
  begin
    EdDockerVolume.Text := Volume;
    GAuto.DockerVolume := Volume;
  end;
  FileLog('  The container and volume names are greyed out. ' + LblNamesWhy.Caption);
  LogTips(LblNamesWhy, nil);
end;

function DockerPageNext(Sender: TWizardPage): Boolean;
var
  Problem: String;
begin
  Result := True;
  Problem := ProblemWithConfig;
  if Problem <> '' then Complain(Problem);
  Result := (Problem = '') and SettleDockerNames;
end;

var
  GUpdatesWsl: Boolean;        // Setup is going to update WSL, because the chosen distribution can be used with a newer version only

// (Another install option can have been chosen since then.)
function UpdatesWsl: Boolean;
begin
  Result := GUpdatesWsl and (Cfg.Method = MethodWsl);
end;

// A distribution that wsl.exe can only be told by its ID needs a WSL that knows this ID. An older one is updated during the installation, when the
// person agrees. False: Setup stays on the page.
function CheckWslIds: Boolean;
var
  Version, Question: String;
begin
  Result := True;
  GUpdatesWsl := False;
  if IsWslName(Cfg.WslDistro) then Exit;
  ShowBusy(True);
  try
    Version := VersionOfWsl;
  finally
    ShowBusy(False);
  end;
  if not WslIsOlder(WslWithIds) then Exit;
  if SomebodyIsThere then
  begin
    Question := '"' + Cfg.WslDistro + '" requires WSL version ' + WslWithIds + ' or later because its name contains spaces or special characters';
    if Version <> 'inbox' then Question := Question + ' (installed version: ' + Version + ')';
    GUpdatesWsl := AskYesNo(Question + '.' + #13#10#13#10 +
      'Updating WSL2 requires administrator rights. All running Linux programs and Docker containers are stopped.' + #13#10#13#10 +
      'Do you want Setup to update WSL2 during the installation?', False);
  end
  else
    Complain('The distribution "' + Cfg.WslDistro + '" requires WSL version ' + WslWithIds + ' or later because its name contains spaces or special characters. ' +
      'Run "wsl --update" as administrator, then run Setup again.');
  Result := GUpdatesWsl;
end;

var
  GConverts: String;           // the distribution that uses WSL1 and that Setup converts to WSL2 after the click on Install
  GRefusedWsl2: Boolean;       // the user does not want WSL2 to be installed, so WSL1 stays

// (Another install option or distribution can have been chosen since the question.)
function ConvertsWsl1: Boolean;
begin
  Result := (GConverts <> '') and (ModeChoice = ModeCustom) and (Cfg.Method = MethodWsl) and (CompareText(GConverts, Cfg.WslDistro) = 0);
end;

function WslCloses: String; forward;

// WSL1 has trouble with the file locking of the n8n database, so Setup offers to convert the distribution (see ConvertDistribution). Nothing happens to it before
// the click on Install. False: Setup stays on the page.
function CheckWsl1: Boolean;
var
  State, Why, Help, Does: String;
  Answer: Integer;
begin
  Result := True;
  GConverts := '';
  if not WslDistroIsV1(Cfg.WslDistro) then Exit;
  State := Cfg.WslDistro + ' uses WSL1, which is slow and unreliable with n8n.';
  if not SomebodyIsThere then
  begin
    FileLog(State + ' Continuing.');
    Exit;
  end;
  WhyStaysWsl1(Cfg.WslDistro, Why, Help);
  if Why <> '' then
  begin
    if not GRefusedWsl2 then Result := AskYesNo(State + #13#10#13#10 + 'Do you want to continue with WSL1?', False);
    Exit;
  end;
  Does := 'Setup can convert ' + Cfg.WslDistro + ' to WSL2 during the installation. All programs in ' + Cfg.WslDistro + ' are closed';
  if GSystem.Wsl = 'inbox' then
    Does := 'Setup can update WSL2 (administrator rights required) and convert ' + Cfg.WslDistro + ' to WSL2 during the installation. ' +
      Copy(WslCloses, 1, Length(WslCloses) - 1);
  Does := State + #13#10#13#10 + Does + ', and a backup is created first. This may take several minutes.';
  Answer := AskWithButtons(mbConfirmation, MB_YESNOCANCEL, Does, ['Convert to WSL2', 'Continue with WSL1', 'Cancel'], 1);
  if Answer = 0 then GConverts := Cfg.WslDistro;
  Result := Answer <> 2;
end;

function ForwardingIsInTheWay: Boolean; forward;

function WslPageNext(Sender: TWizardPage): Boolean;
var
  Problem: String;
begin
  Problem := ProblemWithConfig;
  Result := Problem = '';
  if not Result then
  begin
    Complain(Problem);
    Exit;
  end;
  Result := CheckWsl1 and CheckWslIds;
  if Result and Cfg.Lan and not UpdatesWsl and ForwardingIsInTheWay then Result := PortIsSettled(True);
end;

// Writes in the log what stands on a page about a box: [x] is ticked, [ ] is not, [-] is greyed out.
procedure LogCheck(const Box: TNewCheckBox; const Text: String);
var
  Mark: String;
begin
  if not Box.Enabled then Mark := '[-] '
  else if Box.Checked then Mark := '[x] '
  else Mark := '[ ] ';
  if Text = '' then FileLog('  ' + Mark + Box.Caption) else FileLog('  ' + Mark + Box.Caption + ': ' + Text);
  LogTips(Box, nil);
end;

procedure OptionsPageActivate(Sender: TWizardPage);
var
  Why, Tip: String;
begin
  CollectConfig;
  Why := '';
  Tip := 'Makes the n8n command available in every terminal.';
  if Cfg.Method = MethodGlobal then Why := 'Already included in npm global install.';
  if (Cfg.Method = MethodDocker) or (Cfg.Method = MethodWsl) then
  begin
    Why := 'Not available with ' + MethodTitle(Cfg.Method) + '.';
    Tip := 'n8n is not installed as a Windows command with this install option.';
  end;
  CbPath.Enabled := Why = '';
  if not CbPath.Enabled then CbPath.Checked := False;
  // Until somebody has chosen, the box says what the n8n does that it will be.
  if not Cfg.UnverifiedChosen then CheckUnverified(WantsUnverified(ExpectedVersion));

  SetText(LblPathWhy, WithTip(Why, Tip));
  SetTip(CbPath, Tip);
  CbCheckUpdates.Top := PlaceText(LblPathWhy, True, 1, Below(CbPath, 0)) + ScaleY(8);
  LblCheckUpdates.Top := Below(CbCheckUpdates, 2);
  CbUnverified.Top := Below(LblCheckUpdates, 8);
  LblUnverified.Top := Below(CbUnverified, 2);
  PlaceTips;

  FileLog('The page "' + PageOptions.Caption + '":');
  LogCheck(CbDesktop, '');
  LogCheck(CbPath, Why);
  LogCheck(CbCheckUpdates, LblCheckUpdates.Caption);
  LogCheck(CbUnverified, LblUnverified.Caption);
end;

// Called by the wizard for every page, before it is shown.
function SkipThisPage(PageID: Integer): Boolean;
begin
  Result := False;
  if PageID = PageComponents.ID then
  begin
    Result := GetArrayLength(MissingComponents) = 0;
    Exit;
  end;
  if ModeChoice <> ModeCustom then
  begin
    Result := ((PageID = PageRestore.ID) and not IsRestore) or
              (PageID = PageMethod.ID) or (PageID = wpSelectDir) or (PageID = PageNet.ID) or
              (PageID = PageDocker.ID) or (PageID = PageWsl.ID) or (PageID = PageOptions.ID);
    Exit;
  end;
  if PageID = PageRestore.ID then Result := True
  else if PageID = PageDocker.ID then Result := ChosenMethod <> MethodDocker
  else if PageID = PageWsl.ID then Result := ChosenMethod <> MethodWsl;
end;

procedure BuildRestorePage; forward;

procedure BuildPages;
begin
  BuildModePage;
  BuildMethodPage;
  BuildComponentsPage;
  BuildRestorePage;
  BuildNetPage;
  BuildDockerPage;
  BuildWslPage;
  BuildOptionsPage;

  GAuto := ShownSettings;

  PageMode.OnActivate := @ModePageActivate;
  // (In a silent install SilentPreflight calls these, once. Setup would go through the pages by itself after that, ask
  // everything again and fill in the suggested names in place of the settled ones.)
  if not WizardSilent then
  begin
    PageMode.OnNextButtonClick := @ModePageNext;
    PageMethod.OnNextButtonClick := @MethodPageNext;
    PageNet.OnNextButtonClick := @NetPageNext;
    PageDocker.OnNextButtonClick := @DockerPageNext;
    PageWsl.OnNextButtonClick := @WslPageNext;
  end;
  PageNet.OnActivate := @NetPageActivate;
  PageDocker.OnActivate := @DockerPageActivate;
  PageOptions.OnActivate := @OptionsPageActivate;
end;
