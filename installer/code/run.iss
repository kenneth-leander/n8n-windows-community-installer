// ---------------------------------------------------------------------------
// run.iss - starting other programs, with their output shown live
//
// Setup's own Exec, ExecAndLogOutput and ExecAndCaptureOutput switch off all windows of Setup for as long as they wait. The window looks frozen
// then: it does not react to the mouse, and the log cannot be scrolled. So nothing here waits with them. Execute does it with the functions
// of Windows, and the window goes on working.
// ---------------------------------------------------------------------------

type
  TInherit = record                    // SECURITY_ATTRIBUTES
    Size: DWORD;
    Descriptor: Longint;
    Inherit: BOOL;
  end;
  TStartupInfo = record                // STARTUPINFOW
    Size: DWORD;
    Reserved, Desktop, Title: Longint;
    X, Y, Width, Height, Columns, Rows, Colours, Flags: DWORD;
    Show, ReservedSize: Word;
    ReservedData: Longint;
    Input, Output, Errors: THandle;
  end;
  TProcessInfo = record                // PROCESS_INFORMATION
    Process, Thread: THandle;
    ProcessId, ThreadId: DWORD;
  end;
  TPipe = record                       // for what a program prints
    Ours, Theirs: THandle;             // Setup reads from the one end, and the program writes to the other
    Text: AnsiString;                  // what has come and is not used yet
    AfterCR: Boolean;                  // the line before it ended with CR. When an LF follows, it belongs to that line
  end;

function CreateInherited(Path: String; Access, Share: DWORD; var Attributes: TInherit; How, Flags: DWORD; Like: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function CreateProcess(App: Longint; CommandLine: String; A, B: Longint; Inherit: BOOL; Flags: DWORD; Environment: Longint;
  Dir: String; var Info: TStartupInfo; var Started: TProcessInfo): BOOL;
  external 'CreateProcessW@kernel32.dll stdcall';
function CreatePipe(var ReadEnd, WriteEnd: THandle; var Attributes: TInherit; Size: DWORD): BOOL;
  external 'CreatePipe@kernel32.dll stdcall';
function SetHandleInformation(Handle: THandle; Mask, Flags: DWORD): BOOL;
  external 'SetHandleInformation@kernel32.dll stdcall';
function PeekNamedPipe(Pipe: THandle; Buffer: Longint; Size: DWORD; Got: Longint; var Available: DWORD; Left: Longint): BOOL;
  external 'PeekNamedPipe@kernel32.dll stdcall';
function ReadFile(F: THandle; Buffer: AnsiString; Size: DWORD; var Got: DWORD; Overlapped: Longint): BOOL;
  external 'ReadFile@kernel32.dll stdcall';
// (SetFilePointerEx can tell the place too, but it writes the place it has read back, and the program may have gone on by then.)
function NtQueryInformationFile(F: THandle; var Status, Position: Int64; Size, What: DWORD): Longint;
  external 'NtQueryInformationFile@ntdll.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: DWORD): DWORD;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function GetExitCodeProcess(Handle: THandle; var Code: DWORD): BOOL;
  external 'GetExitCodeProcess@kernel32.dll stdcall';
function TerminateProcess(Handle: THandle; Code: DWORD): BOOL;
  external 'TerminateProcess@kernel32.dll stdcall';
function ResumeThread(Thread: THandle): DWORD;
  external 'ResumeThread@kernel32.dll stdcall';
function CreateJobObject(Attributes, Name: Longint): THandle;
  external 'CreateJobObjectW@kernel32.dll stdcall';
function AssignProcessToJobObject(Job, Process: THandle): BOOL;
  external 'AssignProcessToJobObject@kernel32.dll stdcall';
function TerminateJobObject(Job: THandle; Code: DWORD): BOOL;
  external 'TerminateJobObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';
function MultiByteToWideChar(CodePage, Flags: DWORD; Bytes: AnsiString; Count: Integer; Text: String; Size: Integer): Integer;
  external 'MultiByteToWideChar@kernel32.dll stdcall';
procedure CopyBytes(Text: String; Bytes: AnsiString; Count: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';
// Setup is a 32-bit program. These two let it start the 64-bit programs in Windows' system folder.
function Wow64DisableWow64FsRedirection(var Before: Longint): BOOL;
  external 'Wow64DisableWow64FsRedirection@kernel32.dll stdcall';
function Wow64RevertWow64FsRedirection(Before: Longint): BOOL;
  external 'Wow64RevertWow64FsRedirection@kernel32.dll stdcall';

const
  ReadIt = $80000000;                  // GENERIC_READ
  WriteIt = $40000000;                 // GENERIC_WRITE
  NoHandle = -1;                       // INVALID_HANDLE_VALUE
  WithoutWindow = $08000000;           // CREATE_NO_WINDOW
  Suspended = 4;                       // CREATE_SUSPENDED
  WithShow = $1;                       // STARTF_USESHOWWINDOW
  WithHandles = $100;                  // STARTF_USESTDHANDLES
  PlaceInFile = 14;                    // FilePositionInformation
  // What a program can print before Setup reads it. While a message box is open, Setup does not read, and a program that has filled its pipe
  // stands still until then. The most is what npm prints when it installs n8n, and that is about 400 KB.
  PipeSize = 1048576;

function SetEnvironmentVariableW(lpName, lpValue: String): Boolean;
  external 'SetEnvironmentVariableW@kernel32.dll stdcall';

var
  GBusy: Boolean;          // a long step is running: Cancel is switched off
  GQuiet: Boolean;         // keep tool output in the log file only (npm prints a lot)
  GListsFiles: Boolean;    // the uninstaller only: the program that runs names the files it is working on
  GLineCount: Integer;
  GLastLines: array [0..9] of String;   // the last few lines, to show in an error
  GNpmLines: Integer;                   // how many lines npm has printed since its error began
  GNpmError: array [0..3] of String;    // the first ones of them
  GNpmReason: String;                   // the one that says why a download failed
  GNpmReasonAt: Integer;                // which one that is
  GStarted: Boolean;       // the last program could be started; if not, the last line says why
  GCaptureErrors: TArrayOfString;       // what the last captured program wrote to its error output
  GShowsAmount: Boolean;   // the program that runs prints how far it is
  GShowsWorkflows: Boolean;             // it prints which workflow it is changing, and what has become of each one

// Provided by install.iss: shows a line that says how far a program is, and how many bytes of how many are done.
function ShowAmountLine(const S: String): Boolean; forward;
procedure ShowAmount(const Done, Total: Int64); forward;
// And by workflows.iss: shows a line of moved-workflows.js.
function ShowWorkflowLine(const S: String): Boolean; forward;

// npm's error can have hundreds of lines: when a program fails that one of n8n's parts has started, npm repeats everything that it printed. The first
// lines say which part that was, and why a download failed can stand anywhere. What follows the ? of a web address is left out, it can be very long.
procedure RememberNpmError(const S: String);
var
  Reason, Query: Integer;
begin
  if (GNpmLines = 0) and (Pos('npm error', S) <> 1) then Exit;
  if GNpmLines < 4 then GNpmError[GNpmLines] := S;
  Reason := Pos(' failed, reason: ', S);
  if (Reason > 0) and (GNpmReason = '') then
  begin
    GNpmReason := S;
    GNpmReasonAt := GNpmLines;
    Query := Pos('?', S);
    if (Query > 0) and (Query < Reason) then GNpmReason := Copy(S, 1, Query) + '...' + Copy(S, Reason, Length(S));
  end;
  GNpmLines := GNpmLines + 1;
end;

procedure RememberLine(const S: String);
var
  I: Integer;
begin
  for I := 0 to 8 do
    GLastLines[I] := GLastLines[I + 1];
  GLastLines[9] := S;
  RememberNpmError(S);
end;

function LastLinesText: String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 9 do
    if Trim(GLastLines[I]) <> '' then
      Result := Result + GLastLines[I] + #13#10;
end;

// What npm said about its error: the lines that RememberNpmError has kept, and the last ones. None is there twice, and ... stands for those that
// are left out.
function NpmSaid: String;
var
  I, Before, Shown: Integer;
begin
  Result := '';
  Before := GNpmLines - 10;            // so many are not among the last ten
  Shown := 0;
  for I := 0 to 3 do
    if I < Before then
    begin
      Result := Result + GNpmError[I] + #13#10;
      Shown := Shown + 1;
    end;
  if (GNpmReason <> '') and (GNpmReasonAt > 3) and (GNpmReasonAt < Before) then
  begin
    Result := Result + GNpmReason + #13#10;
    Shown := Shown + 1;
  end;
  if Shown < Before then Result := Result + '...' + #13#10;
  Result := Trim(Result + LastLinesText);
end;

// The error message of a program that did not do what it was asked. Code is its exit code.
function ErrorOf(const Who: String; const Code: Integer): String;
begin
  Result := Trim(LastLinesText);
  if Result = '' then Result := Who + ' failed with exit code ' + IntToStr(Code) + '.';
end;

// The first line of a message about npm: what did not work, and how npm ended.
function NpmEnded(const What: String; const Code: Integer): String;
begin
  if Code <> 0 then
    Result := What + '. npm failed with exit code ' + IntToStr(Code) + '.'
  else
    Result := What + '. npm finished, but the n8n files are missing.';
end;

// Why npm did not install n8n: how it ended, and what it printed.
function NpmFailed(const What: String; const Code: Integer): String;
begin
  Result := ErrorMessage(NpmEnded(What, Code), '', NpmSaid);
end;

procedure ClearLastLines;
var
  I: Integer;
begin
  for I := 0 to 9 do
    GLastLines[I] := '';
  GNpmLines := 0;
  GNpmReason := '';
end;

// The uninstaller only: a line that names the file a program is working on is shown in the window and not logged.
// Linux puts the number of files so far in front of it (see WslDelete); robocopy prints a line for every file.
function ShowFileLine(const S: String): Boolean;
var
  Count, Name: String;
begin
  Result := True;
  SplitOnce(Trim(S), ' ', Count, Name);
  if (StrToIntDef(Count, -1) >= 0) and (Copy(Name, 1, 1) = '/') then
    ShowFile(Name, 1.0 * (GItemsDone + StrToInt(Count)) / GItems)
  else if Copy(Trim(S), 1, 2) = '\\' then
  begin
    if GItemsDone < GItems then GItemsDone := GItemsDone + 1;
    ShowFile(Trim(S), 1.0 * GItemsDone / GItems);
  end
  else
    Result := False;
end;

// Without the codes for colours that some programs write between their words: #27, "[", numbers, and one letter that ends it.
function WithoutColours(const S: String): String;
var
  Start, Last: Integer;
begin
  Result := S;
  Start := Pos(#27'[', Result);
  while Start > 0 do
  begin
    Last := Start + 2;
    while (Last < Length(Result)) and ((Result[Last] < '@') or (Result[Last] > '~')) do
      Last := Last + 1;
    Delete(Result, Start, Last - Start + 1);
    Start := Pos(#27'[', Result);
  end;
end;

// Each line that a program prints comes here.
procedure OnToolOutput(const Raw: String);
var
  S: String;
begin
  // wsl.exe writes its own messages as UTF-16, which arrive with a zero byte after every letter.
  S := WithoutColours(ReplaceAll(Raw, #0, ''));
  if GListsFiles and ShowFileLine(S) then Exit;
  if GShowsAmount and ShowAmountLine(S) then Exit;
  if GShowsWorkflows and ShowWorkflowLine(S) then Exit;
  Inc(GLineCount);
  RememberLine(S);
  if GQuiet then
  begin
    // npm prints hundreds of lines. They go to the log file; the wizard shows the latest one, so it is clear that
    // something is happening.
    FileLog('  ' + S);
    if (Trim(S) <> '') and GWizardReady then
      ShowWork(Copy(Trim(S), 1, 100));
  end
  else
    LogLine('  ' + S);
end;

// Test mode only: /SLOW=seconds makes every step last that long, so a screenshot can catch it.
procedure DryRunPause;
begin
  if GDryRun and SwitchGiven('SLOW') then Pause(1000 * StrToIntDef(Switch('SLOW', '1'), 1));
end;

// Test mode: /DRYRUN=fail makes every program "fail", to try the error paths, and with /FAKEFAIL="text" only the ones that have this
// text in their command line. /FAKETOOLSAID="text" is what the failing program then printed, with | between its lines.
function PretendsToFail(const Params: String): Boolean;
begin
  Result := (Switch('DRYRUN', '') = 'fail') and (not SwitchGiven('FAKEFAIL') or (Pos(Switch('FAKEFAIL', ''), Params) > 0));
end;

// Says in the log what is about to run. True in a dry run: then it only says so, and Code is how the program would have ended.
function PretendToRun(const Exe, Params: String; var Code: Integer): Boolean;
var
  Lines: TArrayOfString;
  I: Integer;
begin
  FileLog('> ' + Exe + ' ' + Params);
  GLineCount := 0;
  ClearLastLines;
  GStarted := True;
  Result := GDryRun;
  if not Result then Exit;
  LogLine('  (dry run) would run: ' + Exe + ' ' + Params);
  Code := 0;
  if PretendsToFail(Params) then
  begin
    Lines := StringSplit(Switch('FAKETOOLSAID', '(dry run) pretend error output'), ['|'], stAll);
    for I := 0 to GetArrayLength(Lines) - 1 do
      OnToolOutput(Lines[I]);
    Code := 1;
  end;
end;

// Takes in what a program has written by now.
procedure Receive(var Pipe: TPipe);
var
  Part: AnsiString;
  Size, Got: DWORD;
begin
  if not PeekNamedPipe(Pipe.Ours, 0, 0, 0, Size, 0) then Exit;
  if Size = 0 then Exit;
  SetLength(Part, Size);
  if not ReadFile(Pipe.Ours, Part, Size, Got, 0) then Exit;
  if Got = 0 then Exit;
  SetLength(Part, Got);
  Pipe.Text := Pipe.Text + Part;
  if Pipe.AfterCR and (Pipe.Text[1] = #10) then Delete(Pipe.Text, 1, 1);
  Pipe.AfterCR := False;
end;

// Docker, Node.js and Linux print UTF-8. The programs of Windows print in the code page of the console, and most letters that are not English
// cannot be UTF-8 then.
function IsUtf8(const Bytes: AnsiString): Boolean;
begin
  Result := (Length(Bytes) = 0) or (MultiByteToWideChar(65001, 8, Bytes, Length(Bytes), '', 0) > 0);      // CP_UTF8, MB_ERR_INVALID_CHARS
end;

function OfConsole(const Bytes: AnsiString): String;
var
  Size: Integer;
begin
  Size := MultiByteToWideChar(1, 0, Bytes, Length(Bytes), '', 0);                        // CP_OEMCP
  SetLength(Result, Size);
  MultiByteToWideChar(1, 0, Bytes, Length(Bytes), Result, Size);
end;

// Whether the line that begins here is UTF-16. In UTF-16 every letter has two bytes, and the second one of an English letter, a CR and an LF is
// zero. The first half of another letter can look like an LF.
function IsWide(const Text: AnsiString; const First: Integer): Boolean;
var
  Line: AnsiString;
  I: Integer;
begin
  Result := False;
  for I := First to Length(Text) do
  begin
    Result := Text[I] = #0;
    if Result then Exit;
    if Text[I] = #10 then
    begin
      if I < Length(Text) then Result := (Text[I + 1] = #0) and ((I - First) mod 2 = 0);
      if Result then Exit;
      if (I > First) and (Text[I - 1] = #13) then Exit;
      Line := Text;                    // (not Copy: that makes letters of the bytes, and in Japanese Windows two bytes can be one letter)
      SetLength(Line, I);
      Delete(Line, 1, First - 1);
      if IsUtf8(Line) then Exit;
    end;
  end;
end;

// Text that is not UTF-8 all through. Several programs can have printed it, so each line is looked at on its own. wsl.exe prints its own messages
// as UTF-16.
function OfPrograms(const Text: AnsiString): String;
var
  Line: AnsiString;
  S: String;
  First, Last: Integer;
  Wide: Boolean;
begin
  Result := '';
  First := 1;
  if (Length(Text) > 0) and (Text[1] = #0) then First := 2;                              // the second half of an LF
  while First <= Length(Text) do
  begin
    Wide := IsWide(Text, First);
    Last := First;
    while (Last < Length(Text)) and ((Text[Last] <> #10) or (Wide and (((Last - First) mod 2 = 1) or (Text[Last + 1] <> #0)))) do
      Last := Last + 1;
    if Wide and (Last < Length(Text)) then Last := Last + 1;
    Line := Text;
    SetLength(Line, Last);
    Delete(Line, 1, First - 1);
    if Wide then
    begin
      SetLength(S, Length(Line) div 2);
      CopyBytes(S, Line, 2 * Length(S));
    end
    else if IsUtf8(Line) then S := Utf8Decode(Line)
    else S := OfConsole(Line);
    Result := Result + S;
    First := Last + 1;
  end;
end;

// A line ends with CR LF, with LF, or with CR alone, as some programs write their progress again and again on the same line.
function LinesOf(const Text: AnsiString): TArrayOfString;
var
  S: String;
begin
  if IsUtf8(Text) and (Pos(#0, Text) = 0) then S := Utf8Decode(Text) else S := OfPrograms(Text);
  StringChangeEx(S, #13#10, #10, False);
  StringChangeEx(S, #13, #10, False);
  Result := StringSplit(S, [#10], stExcludeLastEmpty);
end;

// Hands on the lines that are complete. When the program has ended, the last one is complete too.
procedure ShowLines(var Pipe: TPipe; const Ended: Boolean);
var
  Complete: AnsiString;
  Lines: TArrayOfString;
  I, Last, Zero: Integer;
begin
  Last := Length(Pipe.Text);
  Zero := 0;
  if Pos(#0, Pipe.Text) > 0 then Zero := 1;                    // UTF-16: a zero byte follows the CR or the LF
  if (Zero = 1) and (Last > 2) and not Ended then              // a CR and the first half of an LF: the other half comes next
    if (Pipe.Text[Last] = #10) and (Pipe.Text[Last - 1] = #0) and (Pipe.Text[Last - 2] = #13) then Exit;
  if not Ended then
    while (Last > Zero) and (((Zero = 1) and (Pipe.Text[Last] <> #0)) or
       ((Pipe.Text[Last - Zero] <> #10) and (Pipe.Text[Last - Zero] <> #13))) do
      Last := Last - 1;
  if Last <= Zero then Exit;
  Complete := Pipe.Text;
  SetLength(Complete, Last);
  Pipe.AfterCR := Complete[Last - Zero] = #13;
  Delete(Pipe.Text, 1, Last);
  Lines := LinesOf(Complete);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    OnToolOutput(Lines[I]);
    ReadMessages;
  end;
end;

// Runs a program and returns when it has ended. False when it could not be started, and then Code is the error code of Windows. Without a WorkDir
// it runs in the folder that Exe names, or in Windows' system folder. InputFile is what it reads as its input, and the window shows how much of it
// is done.
// Live: each line that it prints goes to OnToolOutput at once. Otherwise all of them are in Lines at the end, and in Errors what it wrote to
// its error output.
// When GCancelWait becomes True, the program is ended and Code is WaitCanceled. What the program itself has started goes on.
function Execute(const Exe, Params, WorkDir, InputFile: String; const Live: Boolean; var Lines, Errors: TArrayOfString; var Code: Integer): Boolean;
var
  Inherit: TInherit;
  Info: TStartupInfo;
  Started: TProcessInfo;
  Said, Wrong: TPipe;
  Input, Folder: String;
  Status, Place, Total: Int64;
  Redirects: Longint;
  ExitCode: DWORD;
  Ended, Asks, Pointer: Boolean;
begin
  SetArrayLength(Lines, 0);
  SetArrayLength(Errors, 0);
  Input := InputFile;
  if Input = '' then Input := 'NUL' else FileSize64(InputFile, Total);
  Folder := WorkDir;
  if Folder = '' then Folder := ExtractFileDir(Exe);
  if Folder = '' then Folder := ExpandConstant('{sys}');
  Asks := GWizardReady and not GBusy and not GAsking;
  Pointer := False;
  Inherit.Size := SizeOf(Inherit);
  Inherit.Inherit := True;
  Info.Size := SizeOf(Info);
  Info.Flags := WithShow or WithHandles;
  if Live then Info.Show := SW_SHOWNORMAL else Info.Show := SW_HIDE;
  Info.Input := CreateInherited(Input, ReadIt, 1, Inherit, 3, 0, 0);                     // it has to be there
  try
    Result := False;
    Code := DLLGetLastError;
    if Info.Input = NoHandle then Exit;
    if CreatePipe(Said.Ours, Said.Theirs, Inherit, PipeSize) then
      if Live then Result := True else if CreatePipe(Wrong.Ours, Wrong.Theirs, Inherit, PipeSize) then Result := True;
    Code := DLLGetLastError;
    if not Result then Exit;
    // The program gets only its own ends.
    SetHandleInformation(Said.Ours, 1, 0);
    Info.Output := Said.Theirs;
    Info.Errors := Said.Theirs;
    if not Live then
    begin
      SetHandleInformation(Wrong.Ours, 1, 0);
      Info.Errors := Wrong.Theirs;
    end;
    Wow64DisableWow64FsRedirection(Redirects);
    Result := CreateProcess(0, Q(Exe) + ' ' + Params, 0, 0, True, WithoutWindow, 0, Folder, Info, Started);
    Code := DLLGetLastError;
    Wow64RevertWow64FsRedirection(Redirects);
    if not Result then Exit;

    if Asks then GAsking := True;
    repeat
      Ended := WaitForEnd(Started.Process, 100);
      if Asks and not Ended and (WizardForm.Cursor = crDefault) then
      begin
        Pointer := True;
        ShowBusyPointer(True);
      end;
      Receive(Said);
      if Live then ShowLines(Said, Ended) else Receive(Wrong);
      if GCancelWait and not Ended then TerminateProcess(Started.Process, WaitCanceled);
      if InputFile <> '' then
        if NtQueryInformationFile(Info.Input, Status, Place, 8, PlaceInFile) = 0 then ShowAmount(Place, Total);
    until Ended;
    if not Live then
    begin
      Lines := LinesOf(Said.Text);
      Errors := LinesOf(Wrong.Text);
    end;
    GetExitCodeProcess(Started.Process, ExitCode);
    Code := ExitCode;
  finally
    if Asks then GAsking := False;
    if Pointer then ShowBusyPointer(False);
    if Info.Input <> NoHandle then CloseHandle(Info.Input);
    if Said.Ours <> 0 then CloseHandle(Said.Ours);
    if Said.Theirs <> 0 then CloseHandle(Said.Theirs);
    if Wrong.Ours <> 0 then CloseHandle(Wrong.Ours);
    if Wrong.Theirs <> 0 then CloseHandle(Wrong.Theirs);
    if Started.Thread <> 0 then CloseHandle(Started.Thread);
    if Started.Process <> 0 then CloseHandle(Started.Process);
  end;
end;

// Runs a program that reads a file, shows what it prints, and returns its exit code (-1 if it could not be started).
function RunWithInput(const Exe, Params, WorkDir, InputFile: String): Integer;
var
  Given: String;
  None: TArrayOfString;
begin
  Given := '';
  if InputFile <> '' then Given := ' <' + Q(InputFile);
  if PretendToRun(Exe, Params + Given, Result) then Exit;
  GStarted := Execute(Exe, Params, WorkDir, InputFile, True, None, None, Result);
  if not GStarted then
  begin
    RememberLine('Could not start ' + Exe + ': ' + SysErrorMessage(Result));
    LogLine('Error: ' + GLastLines[9]);
    Result := -1;
  end;
  FileLog('  (exit code ' + IntToStr(Result) + ')');
end;

// The same for a program without an input.
function RunTool(const Exe, Params, WorkDir: String): Integer;
begin
  Result := RunWithInput(Exe, Params, WorkDir, '');
end;

// Runs one command line through cmd.exe. Needed for .cmd files such as npm.cmd.
function RunCmd(const CommandLine, WorkDir: String): Integer;
begin
  Result := RunTool(ExpandConstant('{cmd}'), '/S /C "' + CommandLine + '"', WorkDir);
end;

// Runs a program and returns what it printed, line by line. What it wrote to its error output is kept apart,
// in GCaptureErrors, for callers that want to say what went wrong.
function CaptureTool(const Exe, Params: String; var Lines: TArrayOfString; var ExitCode: Integer): Boolean;
begin
  Result := Execute(Exe, Params, '', '', False, Lines, GCaptureErrors, ExitCode);
end;

// Runs a program whose output nobody needs. Returns whether it could be started.
function RunHidden(const Exe, Params, WorkDir: String): Boolean;
var
  Lines, Errors: TArrayOfString;
  Code: Integer;
begin
  Result := Execute(Exe, Params, WorkDir, '', False, Lines, Errors, Code);
end;

function CaptureCmd(const CommandLine: String; var Lines: TArrayOfString; var ExitCode: Integer): Boolean;
begin
  Result := CaptureTool(ExpandConstant('{cmd}'), '/S /C "' + CommandLine + '"', Lines, ExitCode);
end;

// ---------------------------------------------------------------------------
// Administrator rights. Setup runs without them, and only the steps that need them ask for them.
// ---------------------------------------------------------------------------

type
  TShellExecuteInfo = record           // SHELLEXECUTEINFOW
    cbSize: DWORD;
    fMask: Cardinal;
    Wnd: HWND;
    lpVerb, lpFile, lpParameters, lpDirectory: String;
    nShow: Integer;
    hInstApp: THandle;
    lpIDList: DWORD;
    lpClass: String;
    hkeyClass: THandle;
    dwHotKey: DWORD;
    hMonitor, hProcess: THandle;
  end;

function ShellExecuteExW(var Info: TShellExecuteInfo): BOOL;
  external 'ShellExecuteExW@shell32.dll stdcall';
function CreateNamedPipe(Name: String; Access, Kind, Count, OutSize, InSize, Milliseconds: DWORD; Attributes: Longint): THandle;
  external 'CreateNamedPipeW@kernel32.dll stdcall';

const
  AdminDeclined = -2;                  // the user has answered No to the prompt of Windows
  PowerShellIn = '\WindowsPowerShell\v1.0';

var
  GAdminRuns: Integer;                 // how many times RunAsAdmin has run
  GAdminCode: Integer;                 // what came of the last time
  GAdminDid: TArrayOfString;           // test mode: the commands that have worked

// Whether RunAsAdmin can do its work. In a silent install nobody would see the prompt.
// Test mode: a silent trial install has administrator rights only with /FAKEADMIN.
function CanBeAdmin: Boolean;
begin
  Result := IsAdmin or not IsSilent;
  if GDryRun and IsSilent then Result := SwitchGiven('FAKEADMIN');
end;

// Runs a program after the prompt of Windows, and returns its exit code. With Prints, it is a command line for cmd.exe, and what that prints comes through
// a pipe with a name: a program with administrator rights cannot be given the handles of one without them.
function RunElevated(const Exe, Params: String; const Prints: Boolean): Integer;
var
  Info: TShellExecuteInfo;
  Said: TPipe;
  Name: String;
  ExitCode: DWORD;
  Ended, Busy: Boolean;
begin
  Name := '\\.\pipe\n8n-' + ExtractFileName(ExpandConstant('{tmp}'));
  Info.cbSize := SizeOf(Info);
  Info.fMask := $540;                  // gives a handle, returns when the program runs, and shows no message box of Windows
  if IsUninstaller then Info.Wnd := UninstallProgressForm.Handle else Info.Wnd := WizardForm.Handle;
  Info.lpVerb := 'runas';
  Info.lpFile := Exe;
  Info.lpParameters := Params;
  if Prints then Info.lpParameters := '/D /S /C "' + Params + ' > ' + Name + ' 2>&1"';
  Info.nShow := SW_HIDE;
  Busy := GBusy;
  GBusy := True;
  // Only programs on this PC can write to it, and a pipe of another program that has this name already is not used.
  Said.Ours := NoHandle;
  if Prints then Said.Ours := CreateNamedPipe(Name, $80001, 8, 1, 0, PipeSize, 0, 0);
  try
    GStarted := not Prints or (Said.Ours <> NoHandle);
    if GStarted then GStarted := ShellExecuteExW(Info);
    Result := DLLGetLastError;
    if Info.hProcess = 0 then GStarted := False;
    if not GStarted then Exit;
    repeat
      Ended := WaitForEnd(Info.hProcess, 100);
      if not Prints then Continue;
      Receive(Said);
      ShowLines(Said, Ended);
    until Ended;
    GetExitCodeProcess(Info.hProcess, ExitCode);
    Result := ExitCode;
  finally
    GBusy := Busy;
    if Said.Ours <> NoHandle then CloseHandle(Said.Ours);
    if Info.hProcess <> 0 then CloseHandle(Info.hProcess);
  end;
end;

// What the two functions below return for the exit code of RunElevated.
function ElevatedCode(const Code: Integer; const Exe: String): Integer;
begin
  Result := Code;
  if not GStarted and (Code = 1223) then                                                 // ERROR_CANCELLED
    Result := AdminDeclined
  else if not GStarted then
  begin
    RememberLine('Could not start ' + Exe + ': ' + SysErrorMessage(Code));
    LogLine('Error: ' + GLastLines[9]);
    Result := -1;
  end;
  GAdminCode := Result;
  if Result = AdminDeclined then FileLog('  (administrator rights were not granted)') else FileLog('  (exit code ' + IntToStr(Result) + ')');
end;

// Runs commands with administrator rights, one after the other, each only when the one before it has worked. Windows prompts once for all of them, and not
// at all when Setup runs as administrator. Returns 0, or the exit code of the command that failed. AdminDeclined: the user has answered No. -1: it could not
// be started. What the commands print is in the log and in LastLinesText, as with RunTool.
// Somebody else can have entered the password, so nothing of the user belongs here: no HKEY_CURRENT_USER, no Linux distribution, no folder. And
// only programs of Windows: another program in a folder of the user could have taken the place of the right one.
// The commands have to be short: Windows can refuse a line of more than 2,080 characters (says the documentation of Process.Start), and 330 are added here.
// Test mode: /FAKEADMIN="no|<exit code>|" is what one prompt after the other comes to. The empty one and all that follow work. In "1@5" the commands before the
// fifth one have worked. /FAKEADMINMSG="line|line" is what a command that fails has printed.
function RunAsAdmin(const Commands: TArrayOfString): Integer;
var
  Line, Answer, From: String;
  Lines: TArrayOfString;
  I, Worked: Integer;
begin
  GAdminRuns := GAdminRuns + 1;
  Line := '';
  for I := 0 to GetArrayLength(Commands) - 1 do
  begin
    if I > 0 then Line := Line + ' && ';
    Line := Line + '(' + Commands[I] + ')';
  end;
  FileLog('> as administrator: ' + Line);
  GLineCount := 0;
  ClearLastLines;
  GStarted := True;
  if GDryRun then
  begin
    LogLine('  (dry run) as administrator: ' + Line);
    SplitOnce(NextFake('FAKEADMIN'), '@', Answer, From);
    Result := StrToIntDef(Answer, 0);
    if Answer = 'no' then Result := AdminDeclined;
    GAdminCode := Result;
    Worked := GetArrayLength(Commands);
    if From <> '' then Worked := StrToIntDef(From, 1) - 1
    else if Result <> 0 then Worked := 0;
    for I := 0 to Worked - 1 do
      if I < GetArrayLength(Commands) then AddTo(GAdminDid, Commands[I]);
    if Result > 0 then
    begin
      Lines := StringSplit(Switch('FAKEADMINMSG', '(dry run) pretend error output'), ['|'], stAll);
      for I := 0 to GetArrayLength(Lines) - 1 do
        OnToolOutput(Lines[I]);
    end;
    Exit;
  end;

  // The folder and the PATH are those of Windows, so no other program of the same name can run. PowerShell looks for its modules only in its own folder, and not
  // in the Documents folder of the user first. (Setup is a 32-bit program, so Windows starts the 32-bit cmd.exe. It finds the 64-bit programs under the name
  // Sysnative, which does not exist in the 64-bit one.)
  Line := 'cd /d "%SystemRoot%" & set "PATH=%SystemRoot%\Sysnative;%SystemRoot%\System32;%SystemRoot%\Sysnative' + PowerShellIn + ';%SystemRoot%\System32' + PowerShellIn +
    '" & set "PSModulePath=%SystemRoot%\System32' + PowerShellIn + '\Modules" & set "WSL_UTF8=1" & (' + Line + ')';
  if IsAdmin then
  begin
    Result := RunTool(ExpandConstant('{cmd}'), '/D /S /C "' + Line + '"', '');
    GAdminCode := Result;
    Exit;
  end;
  Result := ElevatedCode(RunElevated(ExpandConstant('{cmd}'), Line, True), ExpandConstant('{cmd}'));
end;

// Runs the installer of another program with administrator rights, after its signature has been checked. The prompt of Windows names it and its publisher.
// Returns what RunAsAdmin does. It has a log of its own.
function RunSignedAsAdmin(const Exe, Params: String): Integer;
var
  Answer: String;
begin
  if IsAdmin and not GDryRun then
  begin
    Result := RunTool(Exe, Params, '');
    Exit;
  end;
  FileLog('> as administrator: ' + Q(Exe) + ' ' + Params);
  GLineCount := 0;
  ClearLastLines;
  GStarted := True;
  if GDryRun then
  begin
    LogLine('  (dry run) as administrator: ' + Q(Exe) + ' ' + Params);
    Answer := NextFake('FAKEADMIN');
    Result := StrToIntDef(Answer, 0);
    if Answer = 'no' then Result := AdminDeclined;
    Exit;
  end;
  Result := ElevatedCode(RunElevated(Exe, Params, False), Exe);
end;

// First non-empty line of the output, or ''.
function FirstNonEmpty(const Lines: TArrayOfString): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    if Trim(Lines[I]) <> '' then
    begin
      Result := Trim(Lines[I]);
      Exit;
    end;
end;

// ---------------------------------------------------------------------------
// PowerShell helper scripts that ship inside the installer (installer\scripts)
// ---------------------------------------------------------------------------

function PowerShellExe: String;
begin
  Result := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
end;

// Setup unpacks a script before it uses it. The uninstaller cannot do that, so it takes the one in the install folder.
procedure UnpackScript(const Script: String);
begin
  if not IsUninstaller then ExtractTemporaryFile(Script);
end;

function PsParams(const Script, Args: String): String;
var
  Folder: String;
begin
  if IsUninstaller then Folder := '{app}\support\' else Folder := '{tmp}\';
  Result := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' + Q(ExpandConstant(Folder + Script));
  if Args <> '' then
    Result := Result + ' ' + Args;
end;

// Runs one of the helper scripts and returns its exit code (-1 if PowerShell could not be started). Lines gets what the
// script printed; what it wrote to its error output is in GCaptureErrors. Both are also written to the log, so that a
// check that went wrong can be read about afterwards.
function RunHelperCapture(const Script, Args: String; var Lines: TArrayOfString): Integer;
var
  Code, I: Integer;
begin
  UnpackScript(Script);
  if not CaptureTool(PowerShellExe, PsParams(Script, Args), Lines, Code) then
    Code := -1;
  FileLog('  ' + Script + ': exit code ' + IntToStr(Code) + ', ' + IntToStr(GetArrayLength(Lines)) + ' line(s) of output, ' +
    IntToStr(GetArrayLength(GCaptureErrors)) + ' line(s) of error output');
  for I := 0 to GetArrayLength(Lines) - 1 do
    if I < 20 then
      FileLog('    | ' + ReplaceAll(Lines[I], #0, ''));
  for I := 0 to GetArrayLength(GCaptureErrors) - 1 do
    if I < 20 then
      FileLog('    ! ' + ReplaceAll(GCaptureErrors[I], #0, ''));
  Result := Code;
end;

// Runs one of the helper scripts with its output shown live.
function RunHelperLive(const Script, Args: String): Integer;
begin
  UnpackScript(Script);
  Result := RunTool(PowerShellExe, PsParams(Script, Args), '');
end;

// ---------------------------------------------------------------------------
// Helper scripts that run in the background, while the wizard can be used. Each one writes its answer into a file
// ---------------------------------------------------------------------------

type
  THelper = record
    Process: THandle;        // 0 when none is running
    Job: THandle;            // the script and all programs that it starts. Windows can end them together
  end;

// Windows shows the 32-bit system folder to Setup, except under this name.
function BackgroundExe: String;
begin
  Result := ExpandConstant('{sysnative}\WindowsPowerShell\v1.0\powershell.exe');
end;

// Starts one of the helper scripts and does not wait for it. Returns '', or why it could not be started.
function StartHelper(const Script, Args: String; var Helper: THelper): String;
var
  Info: TStartupInfo;
  Started: TProcessInfo;
  InJob: Boolean;
begin
  Result := '';
  UnpackScript(Script);
  Info.Size := SizeOf(Info);
  if not CreateProcess(0, Q(BackgroundExe) + ' ' + PsParams(Script, Args), 0, 0, False, WithoutWindow or Suspended, 0, ExpandConstant('{sys}'),
    Info, Started) then
  begin
    Result := 'PowerShell could not be started: ' + AsSentence(SysErrorMessage(DLLGetLastError));
    Exit;
  end;
  Helper.Process := Started.Process;
  Helper.Job := CreateJobObject(0, 0);
  InJob := Helper.Job <> 0;
  if InJob then InJob := AssignProcessToJobObject(Helper.Job, Helper.Process);
  if not InJob then
  begin
    FileLog('Warning: The programs that ' + Script + ' starts cannot be stopped together with it. ' + Labeled(SysErrorMessage(DLLGetLastError)));
    if Helper.Job <> 0 then CloseHandle(Helper.Job);
    Helper.Job := 0;
  end;
  ResumeThread(Started.Thread);
  CloseHandle(Started.Thread);
end;

function HelperRuns(const Helper: THelper): Boolean;
begin
  Result := (Helper.Process <> 0) and (WaitForSingleObject(Helper.Process, 0) = 258);      // 258: it has not ended yet
end;

// Ends a script that still runs, with the programs that it has started, and lets its handles go. (Not with taskkill: Setup would have to wait for that,
// and what somebody types meanwhile would be lost.)
procedure EndHelper(var Helper: THelper);
begin
  if Helper.Process = 0 then Exit;
  if Helper.Job <> 0 then
    TerminateJobObject(Helper.Job, 1)
  else if HelperRuns(Helper) then
    TerminateProcess(Helper.Process, 1);
  if Helper.Job <> 0 then CloseHandle(Helper.Job);
  CloseHandle(Helper.Process);
  Helper.Job := 0;
  Helper.Process := 0;
end;

// Waits until a script has ended, as Execute waits for a program: what somebody clicks or types meanwhile does not count.
procedure WaitForHelper(const Helper: THelper);
var
  Asks, Pointer: Boolean;
begin
  if not HelperRuns(Helper) then Exit;
  Asks := GWizardReady and not GBusy and not GAsking;
  Pointer := False;
  if Asks then GAsking := True;
  try
    while not WaitForEnd(Helper.Process, 100) do
      if Asks and (WizardForm.Cursor = crDefault) then
      begin
        Pointer := True;
        ShowBusyPointer(True);
      end;
  finally
    if Asks then GAsking := False;
    if Pointer then ShowBusyPointer(False);
  end;
end;

// ---------------------------------------------------------------------------
// Environment for the programs we start
// ---------------------------------------------------------------------------

const
  ComputerVariables = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment';      // in HKLM
  UserVariables = 'Environment';                                                            // in HKCU

var
  GOnPath: String;         // the folders that PutOnPath has put on the PATH, with a ; behind each of them
  GUsedNode: String;       // the one of them that UseNode has put there, or ''

procedure SetEnv(const Name, Value: String);
begin
  SetEnvironmentVariableW(Name, Value);
end;

procedure PutOnPath(const Dir: String);
begin
  GOnPath := Dir + ';' + GOnPath;
  SetEnv('PATH', Dir + ';' + GetEnv('PATH'));
end;

// S with the values of the variables in it, like %SystemRoot%. One that is not set stays as it is, as in Windows itself.
function WithVariables(const S: String): String;
var
  Name, Value: String;
  I, Count: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    Value := '';
    Count := 0;
    if S[I] = '%' then Count := Pos('%', Copy(S, I + 1, Length(S)));
    if Count > 1 then
    begin
      Name := Copy(S, I + 1, Count - 1);
      // Setup is a 32-bit program, and Windows gives those another %ProgramFiles% than the programs that it starts.
      if CompareText(Name, 'ProgramFiles') = 0 then Name := 'ProgramW6432';
      if CompareText(Name, 'CommonProgramFiles') = 0 then Name := 'CommonProgramW6432';
      Value := GetEnv(Name);
    end;
    if Value = '' then
    begin
      Value := S[I];
      Count := 0;
    end;
    Result := Result + Value;
    I := I + Count + 1;
  end;
end;

// Gives Setup the variables of a key in the registry that it does not have yet, like the NVM_HOME of an nvm for Windows that was installed
// after Setup was started. The PATH can have them in it, and the programs that they belong to need them.
procedure TakeNewVariables(const Root: Integer; const Key: String);
var
  Names: TArrayOfString;
  Value: String;
  I: Integer;
begin
  if not RegGetValueNames(Root, Key, Names) then Exit;
  for I := 0 to GetArrayLength(Names) - 1 do
    if (GetEnv(Names[I]) = '') and RegQueryStringValue(Root, Key, Names[I], Value) then
      SetEnv(Names[I], WithVariables(Value));
end;

function IsOnPath(const Dir, Path: String): Boolean;
var
  Item, Rest: String;
begin
  Result := False;
  Rest := Path;
  while (Rest <> '') and not Result do
  begin
    SplitOnce(Rest, ';', Item, Rest);
    Result := CompareText(CutBackslash(Item), CutBackslash(Dir)) = 0;
  end;
end;

// Windows gives a program its PATH once, when it starts. What is installed after that is only on the PATH in the registry. This gives Setup, and
// every program that it starts from now on, the PATH that a program from the Start menu gets now: the one of the computer, then the one of
// the user. The folders that PutOnPath has put in front stay there, and the ones that only Setup has stay behind the others.
procedure ReadPathAgain;
var
  Before, Computer, User, Path, Item, Rest: String;
  HasNew: Boolean;
begin
  if GDryRun and SwitchGiven('FAKEPATH') then SetEnv('PATH', Switch('FAKEPATH', ''));     // the PATH that Setup was started with
  TakeNewVariables(HKLM, ComputerVariables);
  TakeNewVariables(HKCU, UserVariables);
  if not RegQueryStringValue(HKLM, ComputerVariables, 'Path', Computer) then Computer := '';
  if not RegQueryStringValue(HKCU, UserVariables, 'Path', User) then User := '';
  Before := GetEnv('PATH');
  Rest := GOnPath + WithVariables(Computer) + ';' + WithVariables(User) + ';' + Before;
  Path := '';
  HasNew := False;
  while Rest <> '' do
  begin
    SplitOnce(Rest, ';', Item, Rest);
    if (Trim(Item) = '') or IsOnPath(Item, Path) then Continue;
    if not IsOnPath(Item, Before) then HasNew := True;
    if Path <> '' then Path := Path + ';';
    Path := Path + Item;
  end;
  SetEnv('PATH', Path);
  if HasNew then FileLog('  PATH: ' + Path);
end;

// From now on Setup, and every program that it starts, finds the Node.js in this folder and its npm. With '' it is the one on the PATH.
procedure UseNode(const Dir: String);
var
  Path: String;
begin
  if Dir = GUsedNode then Exit;
  if GUsedNode <> '' then
  begin
    Path := GetEnv('PATH');
    Delete(Path, Pos(GUsedNode + ';', Path), Length(GUsedNode) + 1);
    SetEnv('PATH', Path);
    StringChangeEx(GOnPath, GUsedNode + ';', '', True);
    ReadPathAgain;                   // it can be on the PATH of Windows as well, further back
  end;
  GUsedNode := Dir;
  if Dir <> '' then PutOnPath(Dir);
end;
