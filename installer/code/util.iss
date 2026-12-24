// ---------------------------------------------------------------------------
// util.iss - small helpers shared by the rest of the installer code
// ---------------------------------------------------------------------------

function Q(const S: String): String;
begin
  Result := '"' + S + '"';
end;

function ReplaceAll(const S, FromText, ToText: String): String;
begin
  Result := S;
  StringChangeEx(Result, FromText, ToText, True);
end;

// Text for a command that Linux reads, as one word in single quotes. What cannot stand there, or not in a .cmd file, is written as the bytes of its
// UTF-8 text between them: '/home/J'$(printf '\303\266')'rg'. So neither the language of Windows nor cmd.exe can change it, and the word can stand
// wherever Linux takes one, also in an assignment or a pattern. (The sh of Debian and Ubuntu has no $'...'.)
function LinuxQ(const S: String): String;
var
  Bytes: AnsiString;
  I, N: Integer;
  Coded: Boolean;
begin
  Bytes := Utf8Encode(S);
  Result := #39;
  Coded := False;
  for I := 1 to Length(Bytes) do
  begin
    N := Ord(Bytes[I]);
    if ((N < 32) and (N <> 9)) or (N > 126) or (N = 34) or (N = 37) or (N = 39) then       // " % and '
    begin
      if not Coded and (Result = #39) then
        Result := '$(printf '#39
      else if not Coded then
        Result := Result + #39'$(printf '#39;
      Result := Result + '\' + IntToStr(N div 64) + IntToStr((N div 8) mod 8) + IntToStr(N mod 8);
      Coded := True;
    end
    else
    begin
      if Coded then Result := Result + #39')'#39;
      Result := Result + Chr(N);
      Coded := False;
    end;
  end;
  if Coded then Result := Result + #39')' else Result := Result + #39;
end;

function B2S(const B: Boolean): String;
begin
  if B then Result := '1' else Result := '0';
end;

function TrueOrFalse(const B: Boolean): String;
begin
  if B then Result := 'true' else Result := 'false';
end;

function S2B(const S: String): Boolean;
var
  T: String;
begin
  T := Lowercase(Trim(S));
  Result := (T = '1') or (T = 'true') or (T = 'yes') or (T = 'on');
end;

// A piece of text for a message: on one line, and no longer than Max characters. When it has to be cut, the end is kept
// (from the start of a word), as that is where a program says what is wrong.
function EndOf(const S: String; const Max: Integer): String;
var
  N, Limit: Integer;
begin
  Result := Trim(ReplaceAll(ReplaceAll(S, #13, ' '), #10, ' '));
  if Length(Result) <= Max then Exit;
  N := Length(Result) - Max + 4;
  Limit := N + Max div 3;
  while (N < Limit) and (Result[N - 1] <> ' ') do
    N := N + 1;
  Result := '...' + Copy(Result, N, Length(Result));
end;

// A piece of text for a message, cut to Max characters at the end of a word, with ... where something was left out.
// Used where the beginning says it best.
function StartOf(const S: String; const Max: Integer): String;
var
  N: Integer;
begin
  Result := Trim(ReplaceAll(ReplaceAll(S, #13, ' '), #10, ' '));
  if Length(Result) <= Max then Exit;
  N := Max - 3;
  while (N > Max div 2) and (Result[N + 1] <> ' ') do
    N := N - 1;
  Result := Copy(Result, 1, N) + '...';
end;

// Split S at the first occurrence of Sep: Head gets the text before it, Tail the rest.
procedure SplitOnce(const S, Sep: String; var Head, Tail: String);
var
  P: Integer;
begin
  P := Pos(Sep, S);
  if P = 0 then
  begin
    Head := S;
    Tail := '';
  end
  else
  begin
    Head := Copy(S, 1, P - 1);
    Tail := Copy(S, P + Length(Sep), Length(S));
  end;
end;

// The text with a full stop at the end, unless it already ends like a sentence.
function AsSentence(const S: String): String;
var
  C: Char;
begin
  Result := Trim(S);
  if Result = '' then Exit;
  C := Result[Length(Result)];
  if (C <> '.') and (C <> '!') and (C <> '?') then
    Result := Result + '.';
end;

// The message of a program or of Windows as it is shown, after a word that says what it is. When it begins with that word itself, as in
// Docker's "Error response from daemon", the word is not written twice.
function Labeled(const Error: String): String;
begin
  Result := AsSentence(Error);
  if (Pos('error ', Lowercase(Result)) = 1) or (Pos('error:', Lowercase(Result)) = 1) then
    Result := 'E' + Copy(Result, 2, Length(Result))
  else
    Result := 'Error: ' + Result;
end;

// The same message as a part of a sentence, where it needs no such word.
function Unlabeled(const Error: String): String;
begin
  Result := AsSentence(Error);
  if Pos('error: ', Lowercase(Result)) = 1 then Result := Copy(Result, 8, Length(Result));
end;

// Adds a paragraph to a message. The error message stays the last one.
function BeforeError(const Text, More: String): String;
var
  P: Integer;
begin
  Result := Text;
  if More = '' then Exit;
  P := Pos(#13#10#13#10 + 'Error', Text);
  if P = 0 then P := Length(Text) + 1;
  Result := Trim(Copy(Text, 1, P - 1) + #13#10#13#10 + More) + Copy(Text, P, Length(Text));
end;

// A text can have details behind this mark: a tooltip on a page, and the end of the text in a message and in the log.
const
  TipMark = '#TIP#';

function WithTip(const Text, Tip: String): String;
begin
  Result := Text;
  if Tip <> '' then Result := Text + TipMark + Tip;
end;

// The same for the message of a program or of Windows, or '' when there is none.
function WithError(const Text, Error: String): String;
begin
  Result := Text;
  if Error <> '' then Result := WithTip(Text, Labeled(Error));
end;

// A message about something that did not work: its first line is the state, then comes what to do about it, and then the message of the
// program or of Windows. The last two can be ''.
function ErrorMessage(const State, ToDo, Error: String): String;
begin
  Result := State;
  if ToDo <> '' then Result := Result + #13#10#13#10 + ToDo;
  if Error = '' then Exit;
  if Pos(#10, Error) = 0 then
    Result := Result + #13#10#13#10 + Labeled(Error)
  else
    Result := Result + #13#10#13#10 + 'Error:' + #13#10 + Trim(Error);
end;

// The same on one line, for the log and the last page.
function ErrorLine(const State, Error: String): String;
begin
  Result := State;
  if Error <> '' then Result := State + ' ' + Labeled(Error);
end;

// The same as a part of another error message. What has no full stop.
function WithCause(const What, Cause: String): String;
begin
  if Cause = '' then Result := What + '.'
  else if Pos(#10, Cause) = 0 then Result := What + ': ' + Unlabeled(Cause)
  else Result := What + ':' + #13#10 + Trim(Cause);
end;

// What a change of n8n is called in a text. Kind is the word that n8n-installer.ini has for it.
function ChangeName(const Kind: String): String;
begin
  Result := Kind;
  if Kind = 'install' then Result := 'installation';
  if Kind = 'move' then Result := 'migration to Docker';
end;

function WithSpace(const A, B: String): String;
begin
  Result := A + B;
  if (A <> '') and (B <> '') then Result := A + ' ' + B;
end;

// Two pieces of text with one space between them (none when one of them is empty). Their details stay behind both.
function JoinText(const A, B: String): String;
var
  TextA, TipA, TextB, TipB: String;
begin
  SplitOnce(A, TipMark, TextA, TipA);
  SplitOnce(B, TipMark, TextB, TipB);
  Result := WithTip(WithSpace(TextA, TextB), WithSpace(TipA, TipB));
end;

// The text with its details, for where there are no tooltips.
function WithDetails(const Text: String): String;
var
  Shown, Tip: String;
begin
  SplitOnce(Text, TipMark, Shown, Tip);
  Result := WithSpace(Shown, Tip);
end;

// "1 second", "14 seconds"
function InSeconds(const Number: Integer): String;
begin
  Result := IntToStr(Number) + ' seconds';
  if Number = 1 then Result := '1 second';
end;

// From one minute on: "1 minute 5 seconds", "12 minutes 40 seconds".
function InMinutes(const Seconds: Integer): String;
begin
  Result := InSeconds(Seconds mod 60);
  if Seconds >= 120 then
    Result := IntToStr(Seconds div 60) + ' minutes ' + Result
  else if Seconds >= 60 then
    Result := '1 minute ' + Result;
end;

// Remove one trailing backslash, unless the path is just a drive root like C:\
function CutBackslash(const S: String): String;
begin
  Result := Trim(S);
  while (Length(Result) > 3) and (Result[Length(Result)] = '\') do
    Delete(Result, Length(Result), 1);
end;

// Two names of one folder in Windows. Capital letters do not matter, and each folder can have a short name too: PROGRA~1.
function IsSameFolder(const A, B: String): Boolean;
begin
  Result := (CompareText(CutBackslash(A), CutBackslash(B)) = 0) or (CompareText(GetShortName(A), GetShortName(B)) = 0);
end;

// Adds a line at the end of Lines, unless it is empty or there already.
procedure AddLine(var Lines: String; const Line: String);
begin
  if (Line = '') or (Pos(#13#10 + Line + #13#10, #13#10 + Lines + #13#10) > 0) then Exit;
  if Lines <> '' then Lines := Lines + #13#10;
  Lines := Lines + Line;
end;

procedure AddTo(var List: TArrayOfString; const Name: String);
begin
  SetArrayLength(List, GetArrayLength(List) + 1);
  List[GetArrayLength(List) - 1] := Name;
end;

// Letters, digits, underscores, periods and hyphens, and at most Max of them.
function HasNameLetters(const S: String; const Max: Integer): Boolean;
var
  I: Integer;
  C: Char;
begin
  Result := (Length(S) > 0) and (Length(S) <= Max);
  if not Result then Exit;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if not (((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
            ((C >= '0') and (C <= '9')) or (C = '_') or (C = '.') or (C = '-')) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

// Characters that are safe in container and volume names.
function IsSafeName(const S: String): Boolean;
begin
  Result := HasNameLetters(S, 63) and (S[1] <> '-') and (S[1] <> '.') and (S[1] <> '_');
end;

// The rule of WSL for the name of a new Linux distribution. Names with spaces and other letters come from earlier versions of it.
function IsWslName(const S: String): Boolean;
begin
  Result := HasNameLetters(S, 256);
end;

function IsTagSafe(const S: String): Boolean;
begin
  // Docker image tags use the same characters as names, but may start with a letter, digit or underscore.
  Result := IsSafeName(S) or ((Length(S) > 0) and (S[1] = '_') and IsSafeName('x' + Copy(S, 2, 999)));
end;

function IsAllDigits(const S: String): Boolean;
var
  I: Integer;
begin
  Result := Length(S) > 0;
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then
    begin
      Result := False;
      Exit;
    end;
end;

// How a version is written in every text: "version 3.7.6", and "v3" when only the major version is known or meant. A tag of Docker can be a word, like "next".
function VersionText(const Version: String): String;
begin
  Result := Version;
  if Version = '' then Exit;
  if IsAllDigits(Version) then Result := 'v' + Version
  else if IsAllDigits(Copy(Version, 1, 1)) then Result := 'version ' + Version
  else Result := '(tag "' + Version + '")';
end;

// n8n version 3.7.6, n8n v3, or only n8n when nobody knows the version.
function N8nOf(const Version: String): String;
begin
  Result := WithSpace('n8n', VersionText(Version));
end;

function NodeOf(const Version: String): String;
begin
  Result := WithSpace('Node.js', VersionText(Version));
end;

// A short, stable code for an install folder. Two different folders get two
// different codes, so each one is its own entry in Apps & features.
function InstanceIdForDir(const Dir: String): String;
var
  I: Integer;
  H: Int64;
  S: String;
begin
  S := Lowercase(CutBackslash(Dir));
  if S = '' then
  begin
    // Nothing chosen yet. The AppId only matters for real once the folder is known.
    Result := '';
    Exit;
  end;
  H := 2166136261;                       // FNV-1a, 32 bit
  for I := 1 to Length(S) do
  begin
    H := H xor Ord(S[I]);
    H := (H * 16777619) mod 4294967296;
  end;
  Result := Lowercase(Format('%.8x', [H]));
end;

// ---------------------------------------------------------------------------
// Command line switches, for silent installs:  n8n-Windows-Community-Installer.exe /VERYSILENT /METHOD=folder
// ---------------------------------------------------------------------------

var
  GSwitches: TArrayOfString;      // the switches that Setup was started with before Windows was restarted, see restart.iss

function SwitchCount: Integer;
begin
  Result := ParamCount + GetArrayLength(GSwitches);
end;

function SwitchAt(const I: Integer): String;
begin
  if I <= ParamCount then Result := ParamStr(I) else Result := GSwitches[I - ParamCount - 1];
end;

// The ones that Setup gives itself. They are not for the next start.
function IsOwnSwitch(const P: String): Boolean;
begin
  Result := (Pos('/SL5=', P) = 1) or (P = '/CONTINUE') or (P = '/WAITFOREXIT');
end;

// Reads /NAME=value from the command line. A bare /NAME counts as '1'.
function Switch(const Name, Default: String): String;
var
  I: Integer;
  P, Key: String;
begin
  Result := Default;
  Key := '/' + Uppercase(Name);
  for I := 1 to SwitchCount do
  begin
    P := SwitchAt(I);
    if Uppercase(Copy(P, 1, Length(Key) + 1)) = Key + '=' then
    begin
      Result := Copy(P, Length(Key) + 2, Length(P));
      Exit;
    end;
    if Uppercase(P) = Key then
    begin
      Result := '1';
      Exit;
    end;
  end;
end;

function SwitchGiven(const Name: String): Boolean;
var
  I: Integer;
  P, Key: String;
begin
  Result := False;
  Key := '/' + Uppercase(Name);
  for I := 1 to SwitchCount do
  begin
    P := Uppercase(SwitchAt(I));
    if (P = Key) or (Copy(P, 1, Length(Key) + 1) = Key + '=') then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

var
  GFakesTaken: TArrayOfString;

// Test mode: a switch like /FAKEDOWNLOAD="<error>|<error>|" has a result for each time that something is tried. This gives the next one, and
// behind the last one ''.
function NextFake(const Name: String): String;
var
  All: TArrayOfString;
  I, Count: Integer;
begin
  Result := '';
  Count := 0;
  for I := 0 to GetArrayLength(GFakesTaken) - 1 do
    if GFakesTaken[I] = Name then Count := Count + 1;
  SetArrayLength(GFakesTaken, GetArrayLength(GFakesTaken) + 1);
  GFakesTaken[GetArrayLength(GFakesTaken) - 1] := Name;
  All := StringSplit(Switch(Name, ''), ['|'], stAll);
  if Count < GetArrayLength(All) then Result := All[Count];
end;

// Simple version compare of dotted numbers: returns -1, 0 or 1.
function CompareDotted(const A, B: String): Integer;
var
  RestA, RestB, HeadA, HeadB: String;
  NA, NB: Integer;
begin
  RestA := A;
  RestB := B;
  Result := 0;
  while (Result = 0) and ((RestA <> '') or (RestB <> '')) do
  begin
    SplitOnce(RestA, '.', HeadA, RestA);
    SplitOnce(RestB, '.', HeadB, RestB);
    NA := StrToIntDef(HeadA, 0);
    NB := StrToIntDef(HeadB, 0);
    if NA < NB then Result := -1
    else if NA > NB then Result := 1;
  end;
end;

var
  GWizardReady: Boolean;     // the wizard exists; before that its controls cannot be asked
  GDryRun: Boolean;          // /DRYRUN: walk through everything, change nothing (for tests)

// ---------------------------------------------------------------------------
// Logging. Every line goes to Setup's own log (the /LOG= switch), to our own
// log file, and to the live log box on the Installing page when it exists.
// ---------------------------------------------------------------------------

type
  TScrollInfo = record                 // SCROLLINFO
    Size, What: DWORD;
    First, Last, Page, Place, Dragged: Integer;
  end;

const
  // Messages for an edit control and its scroll bar, as winuser.h names them
  WM_SETREDRAW = $B;
  WM_VSCROLL = $115;
  EM_GETSEL = $B0;
  EM_SETSEL = $B1;
  EM_LINESCROLL = $B6;
  EM_GETFIRSTVISIBLELINE = $CE;
  SB_BOTTOM = 7;
  SB_VERT = 1;
  SIF_RANGE = 1;
  SIF_PAGE = 2;
  SIF_POS = 4;
  RDW_INVALIDATE = 1;
  RDW_NOERASE = $20;
  RDW_ALLCHILDREN = $80;
  RDW_FRAME = $400;

function SendMessageW(hWnd: HWND; Msg: UINT; wParam: Longint; lParam: Longint): Longint;
  external 'SendMessageW@user32.dll stdcall';
function GetMarked(Wnd: HWND; Msg: UINT; var First, Last: Longint): Longint;
  external 'SendMessageW@user32.dll stdcall';
function GetScrollInfo(Wnd: HWND; Bar: Integer; var Info: TScrollInfo): BOOL;
  external 'GetScrollInfo@user32.dll stdcall';
function RedrawWindow(Wnd: HWND; Rect, Region: Longint; Flags: UINT): BOOL;
  external 'RedrawWindow@user32.dll stdcall';
function GetCapture: HWND;
  external 'GetCapture@user32.dll stdcall';

var
  GLogFile: String;
  GLogMemo: TNewMemo;
  GNewLines: String;         // the lines that are not in the live log box yet

function LogDir: String;
begin
  Result := ExpandConstant('{localappdata}\n8n-installer\logs');
end;

procedure OpenLogFile(const Kind: String);
begin
  ForceDirectories(LogDir);
  GLogFile := LogDir + '\' + Kind + '-' + GetDateTimeString('yyyymmdd-hhnnss', '-', ':') + '.log';
end;

procedure FileLog(const S: String);
begin
  Log(S);
  if GLogFile <> '' then
    SaveStringToFile(GLogFile, S + #13#10, True);
end;

var
  GSaidOnce: String;        // the lines of FileLogOnce that are in the log already

// The same for a line that would be there several times, as what it is about is looked up again and again.
procedure FileLogOnce(const S: String);
begin
  if Pos(S + #10, GSaidOnce) > 0 then Exit;
  GSaidOnce := GSaidOnce + S + #10;
  FileLog(S);
end;

// Makes the live log box, on the free space under the progress bar and as wide as the bar.
procedure BuildLogMemo(const Form: TSetupForm; const Page: TNewNotebookPage; const Bar: TNewProgressBar);
var
  Top: Integer;
begin
  GLogMemo := TNewMemo.Create(Form);
  GLogMemo.Parent := Page;
  Top := Bar.Top + Bar.Height + ScaleY(12);
  GLogMemo.Left := Bar.Left;
  GLogMemo.Top := Top;
  GLogMemo.Width := Bar.Width;
  GLogMemo.Height := Page.ClientHeight - Top;
  GLogMemo.Anchors := [akLeft, akTop, akRight, akBottom];
  GLogMemo.ReadOnly := True;
  GLogMemo.WantReturns := False;                   // so that Escape reaches the Cancel button
  GLogMemo.ScrollBars := ssVertical;
  GLogMemo.WordWrap := True;
  GLogMemo.Font.Name := 'Consolas';
  GLogMemo.Font.Size := 8;
end;

// Is the last line of the live log box in view? It is, as long as nobody scrolls up in it.
function MemoAtEnd: Boolean;
var
  Info: TScrollInfo;
begin
  Info.Size := SizeOf(Info);
  Info.What := SIF_RANGE or SIF_PAGE or SIF_POS;
  Result := True;
  if GetScrollInfo(GLogMemo.Handle, SB_VERT, Info) then
    Result := (Info.Last = 0) or (Info.Place + Info.Page > Info.Last);
end;

// Puts the new lines into the live log box. The box follows them. But when somebody has scrolled up in it to read, or has marked something in it,
// it stays where it is, and what is marked stays marked. While the mouse button is held down in it, the lines wait.
procedure ShowNewLines;
var
  Memo: HWND;
  Top, First, Last: Longint;
  AtEnd: Boolean;
begin
  if (GNewLines = '') or (GetCapture = GLogMemo.Handle) then Exit;
  Memo := GLogMemo.Handle;
  Top := SendMessageW(Memo, EM_GETFIRSTVISIBLELINE, 0, 0);
  GetMarked(Memo, EM_GETSEL, First, Last);
  AtEnd := MemoAtEnd and (First = Last);
  // (Windows scrolls to a line that is added. The box is not drawn until that is undone.)
  if not AtEnd then SendMessageW(Memo, WM_SETREDRAW, 0, 0);
  GLogMemo.Lines.Add(Copy(GNewLines, 1, Length(GNewLines) - 2));
  GNewLines := '';
  if AtEnd then
    SendMessageW(Memo, WM_VSCROLL, SB_BOTTOM, 0)
  else
  begin
    SendMessageW(Memo, EM_SETSEL, First, Last);
    SendMessageW(Memo, EM_LINESCROLL, 0, Top - SendMessageW(Memo, EM_GETFIRSTVISIBLELINE, 0, 0));
    SendMessageW(Memo, WM_SETREDRAW, 1, 0);
    RedrawWindow(Memo, 0, 0, RDW_INVALIDATE or RDW_NOERASE or RDW_FRAME);
  end;
end;

procedure ShowInMemo(const S: String);
begin
  if GLogMemo = nil then Exit;
  GNewLines := GNewLines + S + #13#10;
  ShowNewLines;
end;

// A line the user should see in the live log box (and in the files).
procedure LogLine(const S: String);
begin
  FileLog(S);
  ShowInMemo(S);
end;

// How wide Text is in a label with the letters of L.
function WidthIn(const L: TNewStaticText; const Text: String): Integer;
var
  Line: TNewStaticText;
begin
  Line := TNewStaticText.Create(WizardForm);
  Line.Parent := WizardForm;
  Line.Font.Style := L.Font.Style;
  Line.ShowAccelChar := False;
  Line.WordWrap := False;
  Line.AutoSize := True;
  Line.Caption := Text;
  Result := Line.Width;
  Line.Free;
end;

// A message box and a page start a new line between two words only. What is longer than a line, like the path of a file or a web address,
// is cut off there, or Windows puts dots in it. So a long word gets a line break, after a \ or / when it has one. A word of Most letters
// always fits. A longer one fits on a page as long as it is not wider than its label L; how wide a message box is, is not known (nil).
function BreakWords(const Text: String; const Most: Integer; const L: TNewStaticText): String;
var
  I, First, Cut: Integer;    // places in Result: where the word begins on this line, and its last \ or /
  Full: Boolean;
begin
  Result := '';
  First := 1;
  Cut := 0;
  for I := 1 to Length(Text) do
  begin
    Full := (Text[I] > ' ') and (Length(Result) - First + 1 >= Most);
    if Full and (L <> nil) then Full := WidthIn(L, Copy(Result, First, Length(Result)) + Text[I]) > L.Width;
    if Full then
    begin
      if Cut < First then Cut := Length(Result);
      Insert(#13#10, Result, Cut + 1);
      First := Cut + 3;
    end;
    Result := Result + Text[I];
    if Text[I] <= ' ' then First := Length(Result) + 1;
    if (Text[I] = '\') or (Text[I] = '/') then Cut := Length(Result);
  end;
end;

// This is for message boxes and the last page. It is only for what is shown: the log has the word in one piece.
// Test mode: /SHOWMESSAGES puts what is shown in the log too.
function BreakLongWords(const Text: String): String;
var
  Most: Integer;
begin
  // A message box is wider when its text has a path like C:\ in it. Then it has room for about 65 letters, else for about 45.
  Most := 40;
  if Pos(':\', Text) > 0 then Most := 60;
  Result := BreakWords(Text, Most, nil);
  if GDryRun and SwitchGiven('SHOWMESSAGES') then
    FileLog('--- This is shown:' + #13#10 + Result + #13#10 + '--- end of what is shown');
end;

// A problem the user has to fix before going on. It is also written to the log, so a silent install leaves a trace.
// (MsgBox would ignore /SUPPRESSMSGBOXES and leave an unattended install waiting for a click.)
procedure Complain(const Text: String);
begin
  FileLog('Message: ' + WithDetails(Text));
  SuppressibleMsgBox(BreakLongWords(WithDetails(Text)), mbError, MB_OK, IDOK);
end;

// WizardSilent is only for Setup, and UninstallSilent only for the uninstaller.
function IsSilent: Boolean;
begin
  if IsUninstaller then Result := UninstallSilent else Result := WizardSilent;
end;

// A yes/no question. The default is the button that Enter presses. A silent run does not ask: it answers with the default,
// and the log says so.
// Test mode: /FAKEANSWER=yes or no answers every question. With a list, like yes;no, each question gets its own answer, and the last one
// goes for all that follow.
var
  GAnswersGiven: Integer;

function AskYesNo(const Text: String; const DefaultYes: Boolean): Boolean;
var
  Default, Buttons: Integer;
  Answers: TArrayOfString;
begin
  Default := IDYES;
  Buttons := MB_YESNO;
  if not DefaultYes then
  begin
    Default := IDNO;
    Buttons := MB_YESNO or MB_DEFBUTTON2;
  end;
  if GDryRun and SwitchGiven('FAKEANSWER') then
  begin
    Answers := StringSplit(Switch('FAKEANSWER', ''), [';'], stAll);
    if GAnswersGiven >= GetArrayLength(Answers) then GAnswersGiven := GetArrayLength(Answers) - 1;
    Result := Answers[GAnswersGiven] = 'yes';
    GAnswersGiven := GAnswersGiven + 1;
  end
  else
    Result := SuppressibleMsgBox(BreakLongWords(Text), mbConfirmation, Buttons, Default) = IDYES;
  if IsSilent then
    FileLog('? ' + Text + '  -> ' + B2S(Result));
end;

// ---------------------------------------------------------------------------
// Text files
// ---------------------------------------------------------------------------

// Read a small ASCII text file from the setup package (see [Files], dontcopy).
function LoadTemplate(const Name: String): String;
var
  Raw: AnsiString;
begin
  ExtractTemporaryFile(Name);
  if not LoadStringFromFile(ExpandConstant('{tmp}\' + Name), Raw) then
    RaiseException('Setup file not found: ' + Name);
  Result := Raw;
  // The templates may have been checked out with either kind of line ending.
  Result := ReplaceAll(Result, #13#10, #10);
  Result := ReplaceAll(Result, #10, #13#10);
end;

// A question with its own buttons. The buttons say it in words, and the first one is what Enter does. Returns the number of the button,
// from 0. Silent is the answer in a silent install, where nobody is asked.
// Kind is MB_YESNO for two buttons, or MB_ABORTRETRYIGNORE for three (their labels come in the order Retry, Ignore, Abort). Esc does nothing then.
// With MB_OKCANCEL for two and MB_YESNOCANCEL for three, Esc is the last button.
// Test mode: /FAKEBUTTONS="Try again;Continue waiting" presses these buttons, one for each question, and then the silent answer counts.
var
  GButtonsPressed: String;

function AskWithButtons(const Icon: TMsgBoxType; const Kind: Integer; const Text: String; const Buttons: TArrayOfString; const Silent: Integer): Integer;
var
  Ids: array [0..2] of Integer;
  Answer, I: Integer;
  Pressed: String;
begin
  Ids[0] := IDYES;
  Ids[1] := IDNO;
  Ids[2] := 0;
  if Kind = MB_OKCANCEL then
  begin
    Ids[0] := IDOK;
    Ids[1] := IDCANCEL;
  end;
  if Kind = MB_YESNOCANCEL then Ids[2] := IDCANCEL;
  if Kind = MB_ABORTRETRYIGNORE then
  begin
    Ids[0] := IDRETRY;
    Ids[1] := IDIGNORE;
    Ids[2] := IDABORT;
  end;
  Result := Silent;
  if GDryRun and SwitchGiven('FAKEBUTTONS') then
  begin
    if GButtonsPressed = '' then GButtonsPressed := Switch('FAKEBUTTONS', '');
    SplitOnce(GButtonsPressed, ';', Pressed, GButtonsPressed);
    if GButtonsPressed = '' then GButtonsPressed := ';';
    for I := 0 to GetArrayLength(Buttons) - 1 do
      if Buttons[I] = Pressed then Result := I;
  end
  else
  begin
    Answer := SuppressibleTaskDialogMsgBox('', BreakLongWords(Text), Icon, Kind, Buttons, 0, Ids[Silent]);
    for I := 0 to 2 do
      if Answer = Ids[I] then Result := I;
  end;
  FileLog('? ' + Text + '  -> ' + Buttons[Result]);
end;

// Asks which of two or three things to do next.
function AskWhich(const Text: String; const Buttons: TArrayOfString; const Silent: Integer): Integer;
var
  Kind: Integer;
begin
  Kind := MB_YESNO;
  if GetArrayLength(Buttons) = 3 then Kind := MB_ABORTRETRYIGNORE;
  Result := AskWithButtons(mbInformation, Kind, Text, Buttons, Silent);
end;

const
  ResolveError = 'Resolve the error, then click Try again.';

// A step has failed that can run again as it is, such as a download. True: it should run again. A silent install does not ask, and
// then it is False.
function AskTryAgain(const State, ToDo, Error: String): Boolean;
begin
  Result := AskWithButtons(mbError, MB_OKCANCEL, ErrorMessage(State, ToDo, Error), ['Try again', 'Cancel'], 1) = 0;
end;

// The files that a dry run would have written by now.
var
  GWouldWrite: String;

procedure NoteWouldWrite(const Path: String);
begin
  GWouldWrite := GWouldWrite + '|' + Lowercase(Path) + '|';
end;

// Writes the text as the bytes it is made of. (A String that is given to it should have plain letters only.)
procedure SaveAsciiFile(const Path: String; const Text: AnsiString);
begin
  if GDryRun then
  begin
    LogLine('(dry run) would write ' + Path);
    NoteWouldWrite(Path);
    Exit;
  end;
  if not SaveStringToFile(Path, Text, False) then
    RaiseException('Could not write to ' + Path + '.');
end;

// ---------------------------------------------------------------------------
// Settings files: n8n-env.cmd, which people change with Notepad
//
// Setup reads them the way Windows does, and changes nothing in them but the one command that it is about. A file can have
// letters of any code page, so it stays the bytes that it is made of. Only Delete and Insert keep those: adding text to an
// AnsiString with + turns some of them into other ones when Windows runs in Japanese, for example.
// ---------------------------------------------------------------------------

// The line that starts at place P, one character for every byte, with the #13 at its end. P goes on to the next line.
function NextLine(const Text: AnsiString; var P: Integer): String;
begin
  Result := '';
  while (P <= Length(Text)) and (Text[P] <> #10) do
  begin
    Result := Result + Text[P];
    P := P + 1;
  end;
  P := P + 1;
end;

// Does this line of a .cmd file give Name a value? From and Count say where the command is in the line.
// Windows takes  set NAME=value  and  set "NAME=value", in small or capital letters, with spaces, tabs or a @ in front.
// What comes after a & is another command. The line of another command, such as rem or if, does not count.
function SettingIn(const Line, Name: String; var Value: String; var From, Count: Integer): Boolean;
var
  S, Key: String;
  I: Integer;
  Quoted: Boolean;
begin
  Result := False;
  From := 1;
  while (From < Length(Line)) and (Pos(Line[From], ' @' + #9) > 0) do
    From := From + 1;
  if (CompareText(Copy(Line, From, 3), 'set') <> 0) or (Trim(Copy(Line, From + 3, 1)) <> '') then Exit;

  Quoted := False;
  I := From;
  while (I <= Length(Line)) and (Quoted or (Pos(Line[I], '&|<>') = 0)) do
  begin
    if Line[I] = '"' then Quoted := not Quoted;
    I := I + 1;
  end;
  S := Copy(Line, From, I - From);
  Count := Length(TrimRight(S));

  S := Trim(Copy(S, 4, Length(S)));
  if Copy(S, 1, 1) = '"' then
  begin
    // The value ends at the last quote.
    Delete(S, 1, 1);
    I := Length(S);
    while (I > 0) and (S[I] <> '"') do
      I := I - 1;
    if I > 0 then S := Copy(S, 1, I - 1);
  end;
  if Pos('=', S) = 0 then Exit;
  SplitOnce(S, '=', Key, Value);
  Value := Trim(Value);
  Result := CompareText(Key, Name) = 0;
end;

// The value a settings file gives to Name. False when it has no line for it. Of several lines the last one counts.
function ReadSetting(const Text: AnsiString; const Name: String; var Value: String): Boolean;
var
  Found: String;
  P, From, Count: Integer;
begin
  Result := False;
  Value := '';
  P := 1;
  while P <= Length(Text) do
    if SettingIn(NextLine(Text, P), Name, Found, From, Count) then
    begin
      Value := Found;
      Result := True;
    end;
end;

// Where the command is that gives Name its value in the text of a settings file, and how many characters it has. False when there is none.
function FindSetting(const Text: AnsiString; const Name: String; var Place, Count: Integer): Boolean;
var
  Found: String;
  P, Start, From, N: Integer;
begin
  Result := False;
  P := 1;
  while P <= Length(Text) do
  begin
    Start := P;
    if SettingIn(NextLine(Text, P), Name, Found, From, N) then
    begin
      Place := Start + From - 1;
      Count := N;
      Result := True;
    end;
  end;
end;

// Adds an empty line at the end of the text of a settings file, and says where it begins.
function NewLastLine(var Text: AnsiString): Integer;
begin
  if (Length(Text) > 0) and (Text[Length(Text)] <> #10) then
    Insert(#13#10, Text, Length(Text) + 1);
  Result := Length(Text) + 1;
  Insert(#13#10, Text, Result);
end;

// Gives Name the value that it has in another settings file, byte for byte. When that one has no such command, the one in Text becomes
// a remark. (With another command behind it on its line it stays, as a remark takes the whole line.)
function TakeSetting(const Text: AnsiString; const Name: String; const Source: AnsiString): AnsiString;
var
  Command: AnsiString;
  Place, Count, SourcePlace, SourceCount, P: Integer;
begin
  Result := Text;
  if FindSetting(Source, Name, SourcePlace, SourceCount) then
  begin
    if FindSetting(Text, Name, Place, Count) then Delete(Result, Place, Count) else Place := NewLastLine(Result);
    Command := Copy(Source, SourcePlace, SourceCount);
    Insert(Command, Result, Place);
  end
  else
    while FindSetting(Result, Name, Place, Count) do
    begin
      P := Place + Count;
      if Trim(NextLine(Result, P)) <> '' then Exit;
      Insert('rem ', Result, Place);
    end;
end;

// Gives Name another value in the text of a settings file: in the line that counts, or in a new one at the end.
function ChangeSetting(const Text: AnsiString; const Name, Value: String): AnsiString;
var
  Place, Count: Integer;
begin
  Result := Text;
  if FindSetting(Text, Name, Place, Count) then Delete(Result, Place, Count) else Place := NewLastLine(Result);
  Insert('set "' + Name + '=' + Value + '"', Result, Place);
end;

// Puts other text in the place of a whole line, as far as the file has that line.
function ChangeLine(const Text: AnsiString; const Line, NewText: String): AnsiString;
var
  P, Start: Integer;
begin
  Result := Text;
  P := 1;
  while P <= Length(Text) do
  begin
    Start := P;
    if TrimRight(NextLine(Text, P)) = Line then
    begin
      Delete(Result, Start, Length(Line));
      Insert(NewText, Result, Start);
      Exit;
    end;
  end;
end;

// ---------------------------------------------------------------------------
// .env, the settings file of an n8n in Docker
//
// Docker Compose reads it too, and people change it with Notepad. Setup reads it the way Docker Compose does, and changes
// nothing in it but the one setting that it is about.
// ---------------------------------------------------------------------------

type
  TEnvLine = record
    Found: Boolean;
    Value: String;                // what Docker Compose gets out of the line
    From, Count: Integer;         // where that stands in the text, without the quotes around it
    Begins, Ends: Integer;        // where the whole setting begins, with its name, and what comes after it
  end;

// Where Part begins in Text. Pos counts letters, and in the code page of some languages a letter has more than one byte.
function BytePos(const Part, Text: AnsiString; const From: Integer): Integer;
var
  I: Integer;
begin
  Result := From;
  while Result <= Length(Text) - Length(Part) + 1 do
  begin
    I := 1;
    while (I <= Length(Part)) and (Text[Result + I - 1] = Part[I]) do
      I := I + 1;
    if I > Length(Part) then Exit;
    Result := Result + 1;
  end;
  Result := 0;
end;

// Finds a setting in an .env file the way Docker Compose reads it (compose-go, dotenv/parser.go): blanks around the name and
// the value do not count, "export" can stand in front, a value can be in quotes and then go on over several lines, and
// the last line with that name counts.
function FindEnvLine(const Text: AnsiString; const Name: String): TEnvLine;
var
  P, LineEnd, Start, Last, Begins, Ends: Integer;
  Key: String;
  Quote: AnsiChar;
begin
  Result.Found := False;
  P := 1;
  if Length(Text) > 2 then
    if (Ord(Text[1]) = $EF) and (Ord(Text[2]) = $BB) and (Ord(Text[3]) = $BF) then
      P := 4;                                            // the mark that Notepad can put in front of a file
  while P <= Length(Text) do
  begin
    if Text[P] <= ' ' then
    begin
      P := P + 1;
      Continue;
    end;
    LineEnd := P;
    while (LineEnd <= Length(Text)) and (Text[LineEnd] <> #10) do
      LineEnd := LineEnd + 1;
    Begins := P;
    Start := P;
    while (P < LineEnd) and (Text[P] <> '#') and (Text[P] <> '=') and (Text[P] <> ':') do
      P := P + 1;
    if (P = LineEnd) or (Text[P] = '#') then
    begin
      P := LineEnd;                                      // a remark, or a name without a value
      Continue;
    end;
    Key := Trim(Copy(Text, Start, P - Start));
    if (Copy(Key, 1, 6) = 'export') and (Copy(Key, 7, 1) <= ' ') then
      Key := Trim(Copy(Key, 7, Length(Key)));
    P := P + 1;
    while (P < LineEnd) and ((Text[P] = ' ') or (Text[P] = #9)) do
      P := P + 1;
    Start := P;
    if (P < LineEnd) and ((Text[P] = '"') or (Text[P] = '''')) then
    begin
      Quote := Text[P];
      P := P + 1;
      Start := P;
      while (P <= Length(Text)) and (Text[P] <> Quote) do
      begin
        if Text[P] = '\' then P := P + 1;                // the character after it does not end the value
        P := P + 1;
      end;
      Last := P;
      P := P + 1;
      Ends := P;
    end
    else
    begin
      while (P < LineEnd) and not ((Text[P] = ' ') and (P + 1 < LineEnd) and (Text[P + 1] = '#')) do
        P := P + 1;                                      // a # after a blank begins a remark
      Last := P;
      while (Last > Start) and (Text[Last - 1] <= ' ') do
        Last := Last - 1;
      Ends := Last;
      P := LineEnd;
    end;
    if Key = Name then
    begin
      Result.Found := True;
      Result.From := Start;
      Result.Count := Last - Start;
      Result.Begins := Begins;
      Result.Ends := Ends;
      Result.Value := Utf8Decode(Copy(Text, Start, Last - Start));
    end;
  end;
end;

function EnvValue(const Text: AnsiString; const Name: String; var Value: String): Boolean;
var
  Line: TEnvLine;
begin
  Line := FindEnvLine(Text, Name);
  Result := Line.Found;
  if Result then Value := Line.Value else Value := '';
end;

// Changes one setting in an .env file and leaves everything else as it is. When the file does not have it yet, it takes the
// place of the line that shows it with a # in front, or goes to the end.
function ChangeEnvValue(const Text: AnsiString; const Name, Value: String): AnsiString;
var
  Line: TEnvLine;
  NewValue, NewLine, LineEnd: AnsiString;    // not String: that would change letters outside English on the way
  P, N: Integer;
begin
  Line := FindEnvLine(Text, Name);
  if Line.Found then
  begin
    NewValue := Value;
    Result := Copy(Text, 1, Line.From - 1) + NewValue + Copy(Text, Line.From + Line.Count, Length(Text));
    Exit;
  end;
  if (Pos(#13#10, Text) > 0) or (Pos(#10, Text) = 0) then LineEnd := #13#10 else LineEnd := #10;
  NewLine := Name + '=' + Value;
  P := BytePos(#10 + '#' + Name + '=', Text, 1);
  if P > 0 then
  begin
    N := BytePos(LineEnd, Text, P + 1);
    if N = 0 then N := Length(Text) + 1;
    Result := Copy(Text, 1, P) + NewLine + Copy(Text, N, Length(Text));
    Exit;
  end;
  Result := Text;
  if (Result <> '') and (Result[Length(Result)] <> #10) then Result := Result + LineEnd;
  Result := Result + NewLine + LineEnd;
end;

// Gives Name the value that it has in another .env file, byte for byte. When that one has no such setting, the one in Text becomes a
// remark.
function TakeEnvLine(const Text: AnsiString; const Name: String; const Source: AnsiString): AnsiString;
var
  Line, Other: TEnvLine;
  Setting: AnsiString;
begin
  Result := Text;
  Other := FindEnvLine(Source, Name);
  if Other.Found then Result := ChangeEnvValue(Text, Name, '');      // so there is a place for it
  Line := FindEnvLine(Result, Name);
  if Other.Found then
  begin
    Delete(Result, Line.Begins, Line.Ends - Line.Begins);
    Setting := Copy(Source, Other.Begins, Other.Ends - Other.Begins);
    Insert(Setting, Result, Line.Begins);
  end
  else
    while Line.Found do
    begin
      Insert('#', Result, Line.Begins);
      Line := FindEnvLine(Result, Name);
    end;
end;

// ---------------------------------------------------------------------------
// The record each install keeps about itself: {app}\n8n-installer.ini
// ---------------------------------------------------------------------------

function StateFile: String;
begin
  Result := ExpandConstant('{app}\n8n-installer.ini');
end;

procedure CopyLetter(var Letter: Char; var Number: Word; Size: Cardinal);
  external 'RtlMoveMemory@kernel32.dll stdcall';

// Windows writes the record in the letters of its own language, and a path can have others. Those stand in it as %uXXXX. So does what Windows
// would leave out when it reads the record: quotation marks, and spaces at the beginning or the end.
function PathForRecord(const Path: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Path) do
    if (Ord(Path[I]) > 126) or (Path[I] = '%') or (Path[I] = '"') or ((Path[I] = ' ') and ((I = 1) or (I = Length(Path)))) then
      Result := Result + '%u' + Format('%.4x', [Ord(Path[I])])
    else
      Result := Result + Path[I];
end;

function PathFromRecord(const Text: String): String;
var
  I: Integer;
  Number: Word;
  Letter: Char;
begin
  Result := '';
  I := 1;
  while I <= Length(Text) do
  begin
    Number := 0;
    if Copy(Text, I, 2) = '%u' then Number := StrToIntDef('$' + Copy(Text, I + 2, 4), 0);
    if Number > 0 then
    begin
      Letter := ' ';
      CopyLetter(Letter, Number, 2);                       // (Chr only takes numbers up to 255.)
      Result := Result + Letter;
      I := I + 6;
    end
    else
    begin
      Result := Result + Text[I];
      I := I + 1;
    end;
  end;
end;

// What is in the record like that: the names and folders of Linux, which can have any letter, and the folder where a change has set data aside.
function IsPathInRecord(const Key: String): Boolean;
begin
  Result := Pos(';' + Key + ';', ';wsl_distro;wsl_user;wsl_home;wsl_data;wsl_binpath;wsl_n8n;change_distro;change_aside;moved_distro;') > 0;
end;

procedure SaveState(const Key, Value: String);
begin
  if IsPathInRecord(Key) then
    SetIniString('install', Key, PathForRecord(Value), StateFile)
  else
    SetIniString('install', Key, Value, StateFile);
end;

function LoadState(const Key, Default: String): String;
begin
  Result := GetIniString('install', Key, Default, StateFile);
  if IsPathInRecord(Key) then Result := PathFromRecord(Result);
end;

// What an install wrote down about itself.
function InstallRecord(const Dir, Key: String): String;
begin
  Result := GetIniString('install', Key, '', Dir + '\n8n-installer.ini');
  if IsPathInRecord(Key) then Result := PathFromRecord(Result);
end;

// Is there an n8n of this installer in the folder? While the first one is being installed, or when that was cut short, there can be
// a record already, but without an install option in it.
function HasInstall(const Dir: String): Boolean;
begin
  Result := InstallRecord(Dir, 'method') <> '';
end;

const
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall';
  AppIdStart = '{3E8EFF73-81C1-46E7-B2C0-1D0164C986A5}-';      // every install has an AppId of its own, with the code of its folder after this

type
  TInstall = record
    Key: String;                  // the name of its entry in Windows Settings
    Dir: String;                  // its folder
    Title: String;                // its name in Windows Settings
    Date: String;                 // the day of the install or the last update, like 20261222
    Method: String;               // how it was installed, from its own record
    Port: Integer;                // from its settings, or 0 when they do not say (filled in by detect.iss)
    // The rest is filled in by the check for newer versions (detect.iss). What the words mean is at the top of
    // check-updates.ps1.
    State, Have, Newest, Needs, Node, Problem: String;
    Newest3, Problem3: String;    // the newest n8n v3 for an n8n v2 in Docker, or why it is not known
  end;
  TInstalls = array of TInstall;

// The name of an install in Windows Settings has the name of this installer and the install option in it. On the pages it is only n8n, and the install options
// had other names in earlier versions.
function WithNewNames(Title: String): String;
begin
  StringChangeEx(Title, 'n8n Windows Community Installer (', 'n8n (', True);
  StringChangeEx(Title, '(Windows, in its own folder,', '(npm folder install,', True);
  StringChangeEx(Title, '(Windows, in a folder of its own,', '(npm folder install,', True);
  StringChangeEx(Title, '(Windows, for this user account,', '(npm global install,', True);
  StringChangeEx(Title, '(WSL2 (Linux inside Windows),', '(WSL2,', True);
  StringChangeEx(Title, '(Linux inside Windows (WSL2),', '(WSL2,', True);
  Result := Title;
end;

// All entries of this installer in Windows Settings. Each install has its own, named after its AppId with "_is1" added.
function InstallEntries: TInstalls;
var
  Keys: TArrayOfString;
  Key: String;
  Found: TInstall;
  I, N: Integer;
begin
  N := 0;
  SetArrayLength(Result, 0);
  if not RegGetSubkeyNames(HKCU, UninstallKey, Keys) then Exit;
  for I := 0 to GetArrayLength(Keys) - 1 do
  begin
    Key := UninstallKey + '\' + Keys[I];
    if (CompareText(Copy(Keys[I], 1, Length(AppIdStart)), AppIdStart) <> 0) or
       not RegQueryStringValue(HKCU, Key, 'InstallLocation', Found.Dir) then Continue;
    Found.Key := Keys[I];
    Found.Dir := CutBackslash(Found.Dir);
    Found.Title := '';
    Found.Date := '';
    RegQueryStringValue(HKCU, Key, 'DisplayName', Found.Title);
    RegQueryStringValue(HKCU, Key, 'InstallDate', Found.Date);
    if Found.Title = '' then Found.Title := Found.Dir else Found.Title := WithNewNames(Found.Title);
    SetArrayLength(Result, N + 1);
    Result[N] := Found;
    N := N + 1;
  end;
end;

// The AppId in an uninstaller's list of files (unins000.dat). First comes a text of 64 bytes, then the AppId in 128 bytes. '' when it is not
// the uninstaller of an install of ours.
function AppIdIn(const Path: String): String;
var
  Bytes: AnsiString;
  I: Integer;
begin
  Result := '';
  if not LoadStringFromFile(Path, Bytes) or (Length(Bytes) < 192) or (Copy(Bytes, 1, 24) <> 'Inno Setup Uninstall Log') then Exit;
  I := 65;
  while (I <= 192) and (Bytes[I] <> #0) do
  begin
    Result := Result + Bytes[I];
    I := I + 1;
  end;
  if CompareText(Copy(Result, 1, Length(AppIdStart)), AppIdStart) <> 0 then Result := '';
end;

// The uninstallers of our installs in this folder, as "name|AppId": unins000|{3E8EFF73-...}-1a2b3c4d. There is more than one when somebody has
// moved or copied a folder to this place.
function UninstallersIn(const Dir: String): TArrayOfString;
var
  Found: TFindRec;
  AppId: String;
begin
  SetArrayLength(Result, 0);
  if not FindFirst(Dir + '\unins*.dat', Found) then Exit;
  try
    repeat
      AppId := AppIdIn(Dir + '\' + Found.Name);
      if AppId <> '' then AddTo(Result, ChangeFileExt(Found.Name, '') + '|' + AppId);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// Has this folder an entry of its own in Windows Settings? Then Setup has installed n8n there itself.
function HasOwnEntry(const Dir: String): Boolean;
begin
  Result := RegKeyExists(HKCU, UninstallKey + '\' + AppIdStart + InstanceIdForDir(Dir) + '_is1');
end;

function DriveIsThere(const Dir: String): Boolean;
begin
  Result := DirExists(ExtractFileDrive(Dir) + '\');
end;

var
  GChosen: TInstalls;             // the installs whose new location the user has selected on the first page: the entry, and its folder now

// The folder that the user has selected for this entry, or ''.
function ChosenFolder(const Key: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(GChosen) - 1 do
    if (GChosen[I].Key = Key) and HasInstall(GChosen[I].Dir) then Result := GChosen[I].Dir;
end;

// The entries in Windows Settings whose folder was moved, and is this one now. An entry keeps the folder that n8n was installed in, but its
// AppId is in the uninstaller that has moved with the folder. When that other folder still has its n8n, this one is a copy of it. When its
// drive is not there, only the user can know that it is the same one.
function MovedHere(const Dir: String): TInstalls;
var
  All: TInstalls;
  Uninstallers: TArrayOfString;
  Name, AppId, Chosen: String;
  I, J, N: Integer;
  Here: Boolean;
begin
  N := 0;
  SetArrayLength(Result, 0);
  Uninstallers := UninstallersIn(Dir);
  if GetArrayLength(Uninstallers) + GetArrayLength(GChosen) = 0 then Exit;
  All := InstallEntries;
  for I := 0 to GetArrayLength(All) - 1 do
  begin
    if IsSameFolder(All[I].Dir, Dir) or HasInstall(All[I].Dir) then Continue;
    Chosen := ChosenFolder(All[I].Key);
    Here := (Chosen <> '') and IsSameFolder(Chosen, Dir);
    if (Chosen = '') and DriveIsThere(All[I].Dir) then
      for J := 0 to GetArrayLength(Uninstallers) - 1 do
      begin
        SplitOnce(Uninstallers[J], '|', Name, AppId);
        if CompareText(AppId + '_is1', All[I].Key) = 0 then Here := True;
      end;
    if not Here then Continue;
    SetArrayLength(Result, N + 1);
    Result[N] := All[I];
    N := N + 1;
  end;
end;

function HasEntry(const Entries: TInstalls; const Key: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(Entries) - 1 do
    if Entries[I].Key = Key then Result := True;
end;

// All installs on this computer, the last one first, each with its own record. NotFound gets the entries without a record, for example because
// they are on a drive that is not plugged in. The entry of a folder that was moved gets the new one as soon as the user has selected that. (An
// earlier version of Setup could make a second entry for the new folder, and then this one counts.)
function ListInstalls(var NotFound: TInstalls): TInstalls;
var
  All, Missing, Moved: TInstalls;
  Found: TInstall;
  Chosen: String;
  I, J, N, M: Integer;
begin
  N := 0;
  M := 0;
  SetArrayLength(NotFound, 0);
  SetArrayLength(Result, 0);
  All := InstallEntries;
  for I := 0 to GetArrayLength(All) - 1 do
  begin
    Found := All[I];
    if not HasInstall(Found.Dir) then
    begin
      Chosen := ChosenFolder(Found.Key);
      if Chosen = '' then
      begin
        SetArrayLength(Missing, M + 1);
        Missing[M] := Found;
        M := M + 1;
        Continue;
      end;
      Found.Dir := Chosen;
      if HasOwnEntry(Chosen) then Continue;
    end;
    for J := 0 to N - 1 do
      if IsSameFolder(Result[J].Dir, Found.Dir) then Found.Dir := '';
    if Found.Dir = '' then Continue;
    Found.Method := InstallRecord(Found.Dir, 'method');
    SetArrayLength(Result, N + 1);
    J := N;
    while (J > 0) and (CompareStr(Result[J - 1].Date, Found.Date) < 0) do
    begin
      Result[J] := Result[J - 1];
      J := J - 1;
    end;
    Result[J] := Found;
    N := N + 1;
  end;
  // What was moved is not missing when it is in the list already.
  for J := 0 to N - 1 do
  begin
    if M = 0 then Break;
    Moved := MovedHere(Result[J].Dir);
    for I := 0 to M - 1 do
      if HasEntry(Moved, Missing[I].Key) then Missing[I].Key := '';
  end;
  N := 0;
  for I := 0 to M - 1 do
  begin
    if Missing[I].Key = '' then Continue;
    SetArrayLength(NotFound, N + 1);
    NotFound[N] := Missing[I];
    N := N + 1;
  end;
end;

// Why there is no record in the folder of an install, and what to do about it.
function WhyNotFound(const Dir: String): String;
begin
  if not DriveIsThere(Dir) then
    Result := 'Drive ' + ExtractFileDrive(Dir) + ' is not available. Connect or unlock the drive, then click Check again. If the drive letter has ' +
      'changed, select the new location.'
  else if not DirExists(Dir) then
    Result := 'The folder ' + Dir + ' does not exist. If it was moved, select its new location.'
  else
    Result := 'The file ' + Dir + '\n8n-installer.ini does not exist. If the folder was moved, select its new location.';
end;

// Has a restore just replaced the n8n of this install? (In replace.iss.)
function IsBeingReplaced(const Dir: String): Boolean; forward;

// The folders of the other installs of the given method on this computer.
function OtherInstalls(const Method: String): TArrayOfString;
var
  All, NotFound: TInstalls;
  Own: String;
  I, N: Integer;
begin
  N := 0;
  SetArrayLength(Result, 0);
  Own := CutBackslash(ExpandConstant('{app}'));
  All := ListInstalls(NotFound);
  for I := 0 to GetArrayLength(All) - 1 do
    if (CompareText(All[I].Dir, Own) <> 0) and (All[I].Method = Method) and not IsBeingReplaced(All[I].Dir) then
    begin
      SetArrayLength(Result, N + 1);
      Result[N] := All[I].Dir;
      N := N + 1;
    end;
end;

// ---------------------------------------------------------------------------
// Folders
// ---------------------------------------------------------------------------

// Is this the name of an uninstaller, or of one of its files? They have numbers, because there can be more than one in a folder.
function IsPartOfUninstaller(const Name: String): Boolean;
begin
  Result := (Pos('unins', Lowercase(Name)) = 1) and (Length(Name) = 12) and IsAllDigits(Copy(Name, 6, 3)) and
    (Pos('|' + Lowercase(Copy(Name, 9, 4)) + '|', '|.exe|.dat|.msg|') > 0);
end;

// Is this the name of something that the installer puts into an install folder, or that n8n makes there next to its data?
function IsProgramPart(const Name: String): Boolean;
begin
  Result := (Pos('|' + Lowercase(Name) + '|', '|.cache|node|node.old|node_modules|node_modules.old|n8n-update|bin|support|package.json|package.json.old|' +
    'package-lock.json|package-lock.json.old|.npmrc|.npmrc.old|start-n8n.cmd|stop-n8n.cmd|readme.txt|n8n.ico|n8n-installer.ini|' +
    'compose.new.yml|n8n-task-runners.new.json|searxng-settings.new.yml|moved-to-docker.txt|') > 0) or IsPartOfUninstaller(Name) or
    (Pos('node-v', Lowercase(Name)) = 1);        // Node.js unpacked by an install that was interrupted
end;

// The names that a file with somebody's own additions to compose.yml can have. Docker Compose reads the first one that is there.
function OverrideNames: TArrayOfString;
begin
  Result := ['compose.override.yml', 'compose.override.yaml', 'docker-compose.override.yml', 'docker-compose.override.yaml'];
end;

// Is it the name of the data or the settings of an n8n? An uninstall can leave those behind. (.old: see OldNameFor.)
function IsKeptPart(const Name: String): Boolean;
var
  S: String;
  Names: TArrayOfString;
  I: Integer;
begin
  S := Lowercase(Name);
  Result := (Pos('|' + S + '|', '|.n8n|n8n-env.cmd|.env|compose.yml|n8n-task-runners.json|searxng-settings.yml|local-files|backups|') > 0) or
    (Pos('n8n-env.cmd.old', S) = 1) or (Pos('start-n8n.cmd.old', S) = 1) or (Pos('.n8n.old', S) = 1) or (Pos('.env.old', S) = 1);
  Names := OverrideNames;
  for I := 0 to GetArrayLength(Names) - 1 do
    if (S = Names[I]) or (Pos(Names[I] + '.old', S) = 1) then Result := True;
end;

// The name of the first thing in the folder that does not come from an install of this installer, or '' when the
// folder is empty or holds only things that come from one.
function FirstOtherFileIn(const Dir: String): String;
var
  Found: TFindRec;
begin
  Result := '';
  if FindFirst(Dir + '\*', Found) then
  begin
    try
      repeat
        if (Found.Name <> '.') and (Found.Name <> '..') and not IsProgramPart(Found.Name) and not IsKeptPart(Found.Name) then
        begin
          Result := Found.Name;
          Break;
        end;
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
  end;
end;

// ---------------------------------------------------------------------------
// Waiting, while the window goes on working
//
// Windows calls a window "Not Responding" when its program has not looked at its messages for 5 seconds. So everything that can take a while
// calls ReadMessages again and again: then the window can be moved, the log can be scrolled, and the time below the name of the step goes on.
// Sleep and Setup's own Exec are not for that: Sleep looks at no messages, and Exec switches the window off for as long as it waits (see run.iss).
// ---------------------------------------------------------------------------

type
  TWindowMessage = record
    Wnd: HWND;
    Msg: UINT;
    WParam, LParam: Longint;
    Time: DWORD;
    X, Y: Longint;
  end;

function PeekMessageW(var M: TWindowMessage; Wnd: HWND; First, Last, Remove: UINT): BOOL;
  external 'PeekMessageW@user32.dll stdcall';
function TranslateMessage(var M: TWindowMessage): BOOL;
  external 'TranslateMessage@user32.dll stdcall';
function DispatchMessageW(var M: TWindowMessage): Longint;
  external 'DispatchMessageW@user32.dll stdcall';
function MsgWaitForMultipleObjects(Count: DWORD; var Handles: THandle; All: BOOL; Milliseconds, Messages: DWORD): DWORD;
  external 'MsgWaitForMultipleObjects@user32.dll stdcall';
function GetTickCount: DWORD;
  external 'GetTickCount@kernel32.dll stdcall';
function GetTickCount64: Int64;
  external 'GetTickCount64@kernel32.dll stdcall';
function SetTimer(Wnd, Id, Milliseconds, Callback: Longword): Longword;
  external 'SetTimer@user32.dll stdcall';
function KillTimer(Wnd, Id: Longword): BOOL;
  external 'KillTimer@user32.dll stdcall';

const
  WaitCanceled = -3;         // the exit code of a program that was ended because of GCancelWait

var
  GAsking: Boolean;          // a page waits for the answer of a program. What somebody clicks or types meanwhile does not count
  GCancelWait: Boolean;      // the user has canceled what Setup is waiting for. A page that offers this sets it to False first

// Provided by install.iss: shows for how long the step has been running.
procedure ShowElapsedTime; forward;

// (After 100 milliseconds it stops, although there are messages left: a control that draws itself again and again always has another one.)
procedure ReadMessages;
var
  M: TWindowMessage;
  Key, Click: Boolean;
  Stop: Int64;
begin
  Stop := GetTickCount64 + 100;
  while GetTickCount64 < Stop do
  begin
    if not PeekMessageW(M, 0, 0, 0, 1) then Break;
    Key := (M.Msg >= $0100) and (M.Msg <= $0109);                          // WM_KEYFIRST to WM_KEYLAST
    Click := (M.Msg >= $0201) and (M.Msg <= $020E);                        // WM_LBUTTONDOWN to WM_MOUSEHWHEEL
    if GAsking and (Key or Click) then Continue;
    // Setup's controls get a key in this way first (CN_BASE). It is how Tab, Enter and Esc work.
    if Key and (SendMessageW(M.Wnd, $BC00 + M.Msg, M.WParam, M.LParam) <> 0) then Continue;
    TranslateMessage(M);
    DispatchMessageW(M);
  end;
  ShowNewLines;
  ShowElapsedTime;
end;

// Waits until a program has ended, for up to this many milliseconds. True when it has. (0 is no program.)
function WaitForEnd(Process: THandle; const Milliseconds: Integer): Boolean;
var
  Stop, Left: Int64;
  Count: Integer;
begin
  Count := 1;
  if Process = 0 then Count := 0;
  Stop := GetTickCount64 + Milliseconds;
  repeat
    ReadMessages;
    Left := Stop - GetTickCount64;
    if Left > 100 then Left := 100;
    if Left < 0 then Left := 0;
    // It returns at once when a message comes ($04FF is QS_ALLINPUT).
    Result := (MsgWaitForMultipleObjects(Count, Process, False, Left, $04FF) = 0) and (Count = 1);
  until Result or (Left = 0);
end;

// Lets some time pass.
procedure Pause(const Milliseconds: Integer);
begin
  WaitForEnd(0, Milliseconds);
end;

// Changes the pointer over a control and over everything in it. (Over the controls of a window its own pointer is not seen.)
procedure ChangePointer(const Control: TWinControl; const Before, After: TCursor);
var
  I: Integer;
begin
  if Control.Cursor = Before then Control.Cursor := After;
  for I := 0 to Control.ControlCount - 1 do
    if Control.Controls[I] is TWinControl then
      ChangePointer(TWinControl(Control.Controls[I]), Before, After);
end;

procedure ShowBusyPointer(const On: Boolean);
begin
  if On then
    ChangePointer(WizardForm, crDefault, crHourGlass)
  else
    ChangePointer(WizardForm, crHourGlass, crDefault);
end;

// ---------------------------------------------------------------------------
// What the window shows about a step (Setup only): below its name how far it is or what it is working on, and the bar
// ---------------------------------------------------------------------------

var
  GNews: Int64;              // when there was last something new to show (GetTickCount64)
  GRealBar: Boolean;         // the bar shows how much is done. Otherwise nobody knows that, and it only moves
  GStepAmount: String;       // how much is done: "44%   212 of 480 MB", or '' when it is not an amount

// Shows what the step is working on, like a line of npm. There can be hundreds of them in a second, so it shows one 10 times a second and no more.
procedure ShowWork(const Text: String);
begin
  if GetTickCount64 - GNews < 100 then Exit;
  GNews := GetTickCount64;
  GRealBar := False;
  WizardForm.FilenameLabel.Caption := Text;
end;

// ---------------------------------------------------------------------------
// Deleting folders with very many files, and showing which file it is at and how far it has got
// ---------------------------------------------------------------------------

function SetFileAttributesW(Path: String; Attributes: DWORD): BOOL;
  external 'SetFileAttributesW@kernel32.dll stdcall';
function DeleteFileW(Path: String): BOOL;
  external 'DeleteFileW@kernel32.dll stdcall';
function RemoveDirectoryW(Path: String): BOOL;
  external 'RemoveDirectoryW@kernel32.dll stdcall';

const
  FolderOrLink = FILE_ATTRIBUTE_DIRECTORY or FILE_ATTRIBUTE_REPARSE_POINT;
  LongPathMark = '\\?\';         // lets Windows reach files whose path is longer than 260 characters; n8n has some

var
  GFileLabel: TNewStaticText;    // shows the file that is being worked on
  GFileBar: TNewProgressBar;     // shows how much of the work is done
  GFileShown: DWORD;             // when these two were last updated
  GItems: Integer;               // how many files and folders there are to do
  GItemsDone: Integer;           // how many of them have had their turn
  GItemsLeft: Integer;           // how many could not be deleted
  GItemsLeftText: String;        // the first few of those, each with the reason

// Is there a folder of this name, and not only a link to a folder elsewhere?
function IsPlainFolder(const Path: String): Boolean;
var
  Found: TFindRec;
begin
  Result := FindFirst(Path, Found);
  if Result then
  begin
    FindClose(Found);
    Result := Found.Attributes and FolderOrLink = FILE_ATTRIBUTE_DIRECTORY;
  end;
end;

function WithoutLongPathMark(const Path: String): String;
begin
  Result := Path;
  if Copy(Path, 1, Length(LongPathMark)) = LongPathMark then
    Delete(Result, 1, Length(LongPathMark));
end;

// After the mark Windows takes a path exactly as it is written, so ExpandFileName tidies it up first (a double backslash, for example).
function WithLongPathMark(const Path: String): String;
begin
  Result := ExpandFileName(Path);
  if Copy(Result, 1, 2) <> '\\' then Result := LongPathMark + Result;
end;

// Shortens a path, so that it fits on one line. MinimizePathName can only shorten a path with the backslashes of Windows.
// For a path inside Linux it says whether it fits (it then returns it as it is).
function ShortPath(const Path: String; const Font: TFont; const Width: Integer): String;
var
  Rest: String;
begin
  Result := WithoutLongPathMark(Path);
  if Copy(Result, 1, 1) <> '/' then
  begin
    Result := MinimizePathName(Result, Font, Width);
    Exit;
  end;
  Rest := Result;
  while (MinimizePathName(Result, Font, Width) <> Result) and (Pos('/', Rest) > 0) do
  begin
    Delete(Rest, 1, Pos('/', Rest));
    Result := '/.../' + Rest;
  end;
end;

// Shows what is being worked on, and how much is done: from 0 (nothing) to 1 (everything). This is called for every
// single file, so it updates the window 10 times a second and no more. The window reads its messages then too.
// Returns whether it did.
function ShowProgress(const Name: String; const Done: Extended): Boolean;
var
  Now: DWORD;
begin
  Now := GetTickCount div 100;
  Result := Now <> GFileShown;
  if not Result then Exit;
  GFileShown := Now;
  GNews := GetTickCount64;
  GRealBar := True;
  GStepAmount := '';
  GFileLabel.Caption := ShortPath(Name, GFileLabel.Font, GFileLabel.Width);
  GFileBar.Style := npbstNormal;
  GFileBar.Position := GFileBar.Min + Round((GFileBar.Max - GFileBar.Min) * Done);
  ReadMessages;
end;

// The same for a file. The uninstaller's live log box shows it too, on a line of its own (24 is room for the margins).
procedure ShowFile(const Path: String; const Done: Extended);
begin
  if ShowProgress(Path, Done) and IsUninstaller then
    ShowInMemo('  ' + ShortPath(Path, GLogMemo.Font, GLogMemo.ClientWidth - ScaleX(24)));
end;

function DiscoveredText: String;
begin
  Result := 'Discovered ' + Format('%.0n', [1.0 * GItems]) + ' items';
end;

// Counts what is in a folder. Counting takes about a tenth of the whole time, so it gets the first tenth of the bar.
// From and Share say which part of the counting this folder is.
procedure CountFolder(const Dir: String; const From, Share: Extended);
var
  Found: TFindRec;
  Folders: TStringList;
  I: Integer;
begin
  Folders := TStringList.Create;
  try
    if FindFirst(Dir + '\*', Found) then
      try
        repeat
          if Found.Attributes and FolderOrLink <> FILE_ATTRIBUTE_DIRECTORY then
            GItems := GItems + 1
          else if (Found.Name <> '.') and (Found.Name <> '..') then
            Folders.Add(Dir + '\' + Found.Name);
        until not FindNext(Found);
      finally
        FindClose(Found);
      end;
    for I := 0 to Folders.Count - 1 do
      CountFolder(Folders[I], From + Share * I / Folders.Count, Share / Folders.Count);
  finally
    Folders.Free;
  end;
  GItems := GItems + 1;
  ShowProgress(DiscoveredText, (From + Share) / 10);
end;

var
  GHeldLooks: Integer;           // test mode: how many times Setup has looked for the program that uses a file
  GHeldIsFree: Boolean;          // and it has closed it

// Test mode: /FAKEHELD="node_modules;settings\.env" pretends that another program uses the files and folders with these names, until Setup has closed it (see
// InUseTryAgain). With /FAKEHELDFOR=1 it uses them only until Setup has looked for it once. Returns what Windows says about one of them, and '' for all others.
function HeldInTest(const Path: String): String;
var
  Names: TArrayOfString;
  Name: String;
  I: Integer;
begin
  Result := '';
  if not GDryRun or GHeldIsFree then Exit;
  if SwitchGiven('FAKEHELDFOR') and (GHeldLooks >= StrToInt(Switch('FAKEHELDFOR', ''))) then Exit;
  Names := StringSplit(Switch('FAKEHELD', ''), [';'], stExcludeEmpty);
  for I := 0 to GetArrayLength(Names) - 1 do
  begin
    Name := '\' + Names[I];
    if CompareText(Copy(Path, Length(Path) - Length(Name) + 1, Length(Name)), Name) = 0 then
      Result := Path + #13#10 + SysErrorMessage(32);
  end;
end;

// Deletes a file, a folder that is empty, or a link. Returns '' or why that did not work, in the words of Windows.
function DeleteNow(const Path: String; const Attributes: Integer): String;
var
  Gone: Boolean;
begin
  Result := '';
  if HeldInTest(Path) <> '' then
  begin
    Result := SysErrorMessage(32);
    Exit;
  end;
  if Attributes and FILE_ATTRIBUTE_READONLY <> 0 then
    SetFileAttributesW(Path, Attributes and not FILE_ATTRIBUTE_READONLY);
  if Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
    Gone := RemoveDir(Path)
  else
    Gone := DeleteFile(Path);
  if Gone then Exit;
  // Once more, straight to Windows, because that gives the reason too.
  if Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
    Gone := RemoveDirectoryW(Path)
  else
    Gone := DeleteFileW(Path);
  if not Gone then Result := SysErrorMessage(DLLGetLastError);
end;

procedure DeleteItem(const Path: String; const Attributes: Integer);
var
  Why: String;
begin
  Why := DeleteNow(Path, Attributes);
  if Why <> '' then
  begin
    GItemsLeft := GItemsLeft + 1;
    if GItemsLeft <= 100 then
      FileLog('Warning: Could not be deleted: ' + WithoutLongPathMark(Path) + ': ' + Why);
    if GItemsLeft <= 5 then
      GItemsLeftText := GItemsLeftText + WithoutLongPathMark(Path) + #13#10 + Why + #13#10#13#10;
  end;
  if GItemsDone < GItems then GItemsDone := GItemsDone + 1;
  ShowFile(Path, 0.1 + 0.9 * GItemsDone / GItems);
end;

// A link to a folder is treated like a file: only the link goes, not what it points to.
procedure DeleteFolder(const Dir: String; const Attributes: Integer);
var
  Found: TFindRec;
  LeftBefore: Integer;
begin
  LeftBefore := GItemsLeft;
  if (Attributes and FolderOrLink = FILE_ATTRIBUTE_DIRECTORY) and FindFirst(Dir + '\*', Found) then
    try
      repeat
        if Found.Attributes and FolderOrLink <> FILE_ATTRIBUTE_DIRECTORY then
          DeleteItem(Dir + '\' + Found.Name, Found.Attributes)
        else if (Found.Name <> '.') and (Found.Name <> '..') then
          DeleteFolder(Dir + '\' + Found.Name, Found.Attributes);
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
  // A folder that still holds something cannot go either, and the reason has been noted already.
  if GItemsLeft = LeftBefore then
    DeleteItem(Dir, Attributes);
end;

// Deletes folders with everything in them. Returns '', or what could not be deleted and why, in the words of Windows.
// n8n is about 300,000 files and folders, and one DelTree for all of them freezes the window until it is done. So this
// goes file by file. The window shows the file it is at, and the bar how many of them are gone.
function RemoveFolders(const Dirs: TArrayOfString): String;
var
  Paths: TArrayOfString;
  Found: TFindRec;
  Status: TNewStaticText;
  StatusBefore: String;
  I, N, Turn: Integer;
begin
  if IsUninstaller then
    Status := UninstallProgressForm.StatusLabel      // the other two are made by BuildUninstallWindow
  else
  begin
    Status := WizardForm.StatusLabel;
    GFileLabel := WizardForm.FilenameLabel;
    GFileBar := WizardForm.ProgressGauge;
  end;
  StatusBefore := Status.Caption;
  Status.Caption := 'Preparing to delete files...';
  GItems := 0;
  GItemsDone := 0;
  N := 0;
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if (Dirs[I] <> '') and DirExists(Dirs[I]) then
    begin
      SetArrayLength(Paths, N + 1);
      Paths[N] := WithLongPathMark(Dirs[I]);
      N := N + 1;
    end;
  for I := 0 to N - 1 do
    CountFolder(Paths[I], 1.0 * I / N, 1.0 / N);     // 1.0, because a division of whole numbers drops the fraction
  LogLine('  ' + DiscoveredText);
  Status.Caption := 'Deleting files...';

  // A virus scanner can hold on to a file for a moment, so what could not be deleted gets a second turn.
  for Turn := 1 to 2 do
  begin
    GItemsLeft := 0;
    GItemsLeftText := '';
    for I := 0 to N - 1 do
      if FindFirst(Paths[I], Found) then
      begin
        FindClose(Found);
        DeleteFolder(Paths[I], Found.Attributes);
      end;
    if GItemsLeft = 0 then Break;
    if Turn = 1 then Pause(1000);
  end;
  GFileBar.Position := GFileBar.Max;
  GFileLabel.Caption := '';
  Status.Caption := StatusBefore;
  Result := Trim(GItemsLeftText);
  if GItemsLeft > 5 then
    Result := Result + #13#10#13#10 + 'and ' + IntToStr(GItemsLeft - 5) + ' more';
end;

// ---------------------------------------------------------------------------
// Renaming and deleting, when another program can hold on to a file for a moment
// ---------------------------------------------------------------------------

function MoveFileW(OldPath, NewPath: String): BOOL;
  external 'MoveFileW@kernel32.dll stdcall';

// Windows has just refused to rename or delete Path. Returns whether to try again, after a short wait. Another program, like
// a virus scanner, can hold on to a file or folder, some of them for up to a minute when the files are new. So this does
// what npm does (in graceful-fs, its part for files): it tries again for up to 60 seconds, but only for the errors that
// come from another program. Problem gets the path and what Windows said. It is '' before the first try.
function TryAgain(const Path: String; const Start: DWORD; var Problem: String): Boolean;
var
  Error: Integer;
  Before: String;
begin
  Error := DLLGetLastError;
  Before := Problem;
  Problem := Path + #13#10 + SysErrorMessage(Error);
  // 5 = access is denied, 32 = another program is using it, 33 = another program has locked a part of it
  Result := ((Error = 5) or (Error = 32) or (Error = 33)) and (GetTickCount - Start < 60000);
  if Result then
  begin
    if Before = '' then
      LogLine('Cannot access ' + Path + ': ' + AsSentence(SysErrorMessage(Error)) + ' Retrying for up to one minute...');
    Pause(100);
  end;
end;

// Gives a file or folder another name on the same drive. Returns '', or what could not be renamed and why, in the words of
// Windows.
function RenamePath(const Path, NewPath: String): String;
var
  Start: DWORD;
begin
  Result := '';
  if GDryRun then
  begin
    Result := HeldInTest(Path);
    if Result = '' then LogLine('(dry run) would rename ' + Path + ' to ' + NewPath);
    Exit;
  end;
  Start := GetTickCount;
  while not MoveFileW(Path, NewPath) do
    if not TryAgain(Path, Start, Result) then
    begin
      FileLog('Warning: Not renamed to ' + NewPath + ': ' + ReplaceAll(Result, #13#10, ': '));
      Exit;
    end;
  Result := '';
  FileLog('Renamed ' + Path + ' to ' + NewPath);
end;

// A free name for what gets out of the way: with .old at the end, or with .old2, .old3 and so on.
function OldNameFor(const Path: String): String;
var
  N: Integer;
begin
  Result := Path + '.old';
  N := 2;
  while FileOrDirExists(Result) do
  begin
    Result := Path + '.old' + IntToStr(N);
    N := N + 1;
  end;
end;

// Deletes a file. Returns '', or what could not be deleted and why, in the words of Windows.
function DeleteOneFile(const Path: String): String;
var
  Start: DWORD;
begin
  Result := '';
  Start := GetTickCount;
  while not DeleteFileW(Path) do
    if not TryAgain(Path, Start, Result) then
    begin
      FileLog('Warning: Could not be deleted: ' + ReplaceAll(Result, #13#10, ': '));
      Exit;
    end;
  Result := '';
end;

// Deletes files, and folders with everything in them. Returns '', or what could not be deleted and why, in the words of Windows.
function DeletePaths(const Paths: TArrayOfString): String;
var
  Dirs: TArrayOfString;
  I, N: Integer;
begin
  Result := '';
  N := 0;
  for I := 0 to GetArrayLength(Paths) - 1 do
    if GDryRun then
    begin
      if HeldInTest(Paths[I]) = '' then LogLine('(dry run) would delete ' + Paths[I]);
      Result := Trim(Result + #13#10#13#10 + HeldInTest(Paths[I]));
    end
    else if DirExists(Paths[I]) then
    begin
      SetArrayLength(Dirs, N + 1);
      Dirs[N] := Paths[I];
      N := N + 1;
    end
    else
      Result := Trim(Result + #13#10#13#10 + DeleteOneFile(Paths[I]));
  if N > 0 then
    Result := Trim(Result + #13#10#13#10 + RemoveFolders(Dirs));
end;

// The names of everything in a folder.
function NamesIn(const Dir: String): TArrayOfString;
var
  Found: TFindRec;
  N: Integer;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  N := 0;
  if not FindFirst(Dir + '\*', Found) then Exit;
  try
    repeat
      if (Found.Name = '.') or (Found.Name = '..') then Continue;
      SetArrayLength(Result, N + 1);
      Result[N] := Found.Name;
      N := N + 1;
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// ---------------------------------------------------------------------------
// Reading a shortcut (a .lnk file)
// ---------------------------------------------------------------------------

type
  // The interfaces that Windows has for this. Only the functions that are used here have their parameters.
  IShellLinkW = interface(IUnknown)
    '{000214F9-0000-0000-C000-000000000046}'
    procedure GetPath;
    procedure GetIDList;
    procedure SetIDList;
    procedure GetDescription;
    procedure SetDescription;
    function GetWorkingDirectory(Dir: String; Size: Integer): HResult;
  end;
  IPersistFile = interface(IUnknown)
    '{0000010B-0000-0000-C000-000000000046}'
    procedure GetClassID;
    procedure IsDirty;
    function Load(FileName: String; Mode: Longint): HResult;
  end;

// The folder that a shortcut starts its program in. It raises an exception when the shortcut cannot be read.
function ShortcutFolder(const Path: String): String;
var
  Shortcut: IUnknown;
begin
  Shortcut := CreateComObject(StringToGuid('{00021401-0000-0000-C000-000000000046}'));
  OleCheck(IPersistFile(Shortcut).Load(Path, 0));
  SetLength(Result, 1024);
  OleCheck(IShellLinkW(Shortcut).GetWorkingDirectory(Result, Length(Result)));
  Result := Copy(Result, 1, Pos(#0, Result) - 1);
end;

// ---------------------------------------------------------------------------
// The PATH of the current user (Windows keeps it in the registry)
// ---------------------------------------------------------------------------

function UserPathValue: String;
begin
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Result) then
    Result := '';
end;

var
  GPutOnPath, GTakenOffPath: String;     // the folder that this run has put on the PATH, and the one that it has taken off it. '' when there is none

procedure AddToUserPath(const Dir: String);
var
  Current: String;
begin
  Current := UserPathValue;
  if GDryRun and S2B(LoadState('path_added', '0')) and (GTakenOffPath = '') then Current := Dir;
  if GDryRun then
    LogLine('(dry run) would put ' + Dir + ' on the PATH');
  if Pos(';' + Lowercase(Dir) + ';', ';' + Lowercase(Current) + ';') > 0 then Exit;
  if GTakenOffPath = Dir then GTakenOffPath := '' else GPutOnPath := Dir;
  if GDryRun then Exit;
  if (Current <> '') and (Current[Length(Current)] <> ';') then
    Current := Current + ';';
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Current + Dir);
end;

procedure RemoveFromUserPath(const Dir: String);
var
  Rest, Item, Kept: String;
begin
  Rest := UserPathValue;
  if GDryRun then
  begin
    LogLine('(dry run) would take ' + Dir + ' off the PATH');
    Rest := Dir;
  end;
  Kept := '';
  while Rest <> '' do
  begin
    SplitOnce(Rest, ';', Item, Rest);
    if (Item <> '') and (CompareText(CutBackslash(Item), CutBackslash(Dir)) <> 0) then
    begin
      if Kept <> '' then Kept := Kept + ';';
      Kept := Kept + Item;
    end
    else if Item <> '' then
    begin
      if GPutOnPath = Dir then GPutOnPath := '' else GTakenOffPath := Dir;
    end;
  end;
  if not GDryRun then RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Kept);
end;

// The n8n that this run has changed the PATH for does not stay, so the PATH gets back what it had.
procedure PutPathBack;
var
  Dir: String;
begin
  Dir := GPutOnPath;
  if Dir <> '' then RemoveFromUserPath(Dir);
  Dir := GTakenOffPath;
  if Dir <> '' then AddToUserPath(Dir);
end;
