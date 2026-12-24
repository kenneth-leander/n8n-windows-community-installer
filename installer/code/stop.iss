// ---------------------------------------------------------------------------
// stop.iss - stopping an n8n that runs on Windows, before its files are replaced or deleted
// (wsl.iss does it for an n8n inside Linux)
//
// Start n8n runs n8n in a window. The way to stop it there is Ctrl+C: n8n lets running workflows finish and closes its
// database. When it is ended from outside, or its window is closed, it takes that for a crash the next time it starts. So
// Setup sends that Ctrl+C, gives n8n the time it needs (N8nStopSeconds), and ends only what is still there after that.
// ---------------------------------------------------------------------------

// Takes the program itself off the front of a command line and returns it. It has quotes when there is a space in its path.
function TakeProgram(var CommandLine: String): String;
begin
  if Copy(CommandLine, 1, 1) = '"' then
  begin
    Delete(CommandLine, 1, 1);
    SplitOnce(CommandLine, '"', Result, CommandLine);
  end
  else
    SplitOnce(CommandLine, ' ', Result, CommandLine);
end;

// The file that a program was told to run, with what follows it. In front of it are only switches:
//   node.exe --no-warnings FILE        cmd.exe /c ""FILE" "        powershell.exe -NoProfile -File "FILE"
function FileToRun(const One: TProgram): String;
var
  First: String;
begin
  Result := One.Command;
  TakeProgram(Result);
  Result := Trim(ReplaceAll(Result, '"', ''));
  if CompareText(One.Name, 'powershell.exe') = 0 then
    SplitOnce(Result, '-File ', First, Result)
  else
    while (Copy(Result, 1, 1) = '-') or (Copy(Result, 1, 1) = '/') do
    begin
      SplitOnce(Result, ' ', First, Result);
      Result := Trim(Result);
    end;
end;

// Is a program, or the file that it was told to run, in one of these folders or one of these files? A path further on in its
// command line is only something that it works with. n8n that is started by typing n8n has a double backslash in its path.
function StartedFrom(const One: TProgram; const Paths: TArrayOfString): Boolean;
var
  Ran: String;
  I: Integer;
begin
  Result := False;
  Ran := AnsiLowercase(ReplaceAll(FileToRun(One), '\\', '\'));
  for I := 0 to GetArrayLength(Paths) - 1 do
    if (Pos(AnsiLowercase(Paths[I]), AnsiLowercase(One.Path)) = 1) or (Pos(AnsiLowercase(Paths[I]), Ran) = 1) then
      Result := True;
end;

const
  // What PowerShell is asked: a line for each of these programs that runs, with its number, the number of the program that
  // started it, its name and its command line. Why that did not work goes to its error output.
  AskWhatRuns = 'try { try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }; ' +
    'Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object Name -in node.exe, cmd.exe, powershell.exe | ' +
    'ForEach-Object { ($_.ProcessId, $_.ParentProcessId, $_.Name, $_.CommandLine) -join ''|'' } } ' +
    'catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }';

// Reads such a line. False for any other, like the rest of a command line that has a line break in it.
function ReadProgram(Line: String; var One: TProgram): Boolean;
var
  Id, Parent: String;
begin
  SplitOnce(Line, '|', Id, Line);
  SplitOnce(Line, '|', Parent, Line);
  SplitOnce(Line, '|', One.Name, One.Command);
  One.Id := StrToIntDef(Id, -1);
  One.Parent := StrToIntDef(Parent, -1);
  One.Path := '';
  One.Handle := 0;
  One.NotAllowed := '';
  Result := (One.Id > 0) and (One.Parent >= 0);
end;

// Asks Windows for a program that PowerShell has in its list. False when it has ended since.
function LookAtProgram(var One: TProgram): Boolean;
begin
  Result := OpenProgram(One);
  if not Result or (One.Path = '') or (CompareText(ExtractFileName(One.Path), One.Name) = 0) then Exit;
  CloseHandle(One.Handle);                                             // its number belongs to another program by now
  Result := False;
end;

var
  GEndedInTest: Boolean;               // test mode: the programs that run as administrator have ended

// Lists the programs that run now and that n8n can be or run in: Node.js, and the two that Start n8n runs in its window.
// PowerShell asks Windows for them. A 32-bit program like Setup gets the command line of a 64-bit one only when it hands an
// object over with the question, and the script language of Setup lets go of such an object once too often: that ends in an
// access violation.
// Test mode: /FAKEPROCESSES="number|number of the one that started it|name|command line;..." are the programs that run, with '
// for the quotes in a command line. Setup is not allowed to stop one that has a ! in front of its number, because it runs as administrator. One with
// a + has been started after Setup has stopped those.
function RunningPrograms: TPrograms;
var
  Lines: TArrayOfString;
  One: TProgram;
  I, Code: Integer;
  Line: String;
begin
  SetArrayLength(Result, 0);
  if GDryRun then
    Lines := StringSplit(ReplaceAll(ExpandConstant(Switch('FAKEPROCESSES', '')), '''', '"'), [';'], stExcludeEmpty)
  else if not CaptureTool(PowerShellExe, '-NoProfile -NonInteractive -Command "' + AskWhatRuns + '"', Lines, Code) then
    LogLine('Warning: The n8n status could not be determined. PowerShell could not be started.')
  else if Code <> 0 then
    LogLine('Warning: The n8n status could not be determined. ' + OddAnswer('', Code));

  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    Line := Lines[I];
    if GDryRun and ((Copy(Line, 1, 1) = '!') or (Copy(Line, 1, 1) = '+')) then
      Delete(Line, 1, 1);
    if not ReadProgram(Line, One) then Continue;
    if GDryRun then
    begin
      if (Line <> Lines[I]) and ((Copy(Lines[I], 1, 1) = '!') = GEndedInTest) then Continue;
      if Copy(Lines[I], 1, 1) = '!' then
        One.NotAllowed := AsSentence(SysErrorMessage(5));
      Line := One.Command;
      One.Path := TakeProgram(Line);
    end
    else if not LookAtProgram(One) then
      Continue;
    AddProgram(Result, One);
  end;
end;

// Stops n8n. These are its Node.js programs: n8n itself and what it started. The ones that n8n started share its window, so the
// Ctrl+C reaches them too, and a second one would make n8n stop at once. True when all of them have ended. Otherwise Why is what
// Windows says about it.
function StopThem(const List: TPrograms; var Why: String): Boolean;
var
  I: Integer;
  Told: Boolean;
  Problem: String;
begin
  Told := False;
  for I := 0 to GetArrayLength(List) - 1 do
  begin
    if IsListed(List, List[I].Parent) then Continue;
    Problem := SendCtrlC(List[I]);
    if Problem = '' then
      Told := True
    else
      LogLine('The stop request could not be sent. Ending the process. ' + Problem);
  end;
  Result := GDryRun;
  if Result then Exit;
  Result := Told and WaitForThem(List);
  if not Result then
  begin
    if Told then
      LogLine('n8n did not stop within ' + IntToStr(N8nStopSeconds) + ' seconds. Ending the process.');
    for I := 0 to GetArrayLength(List) - 1 do
    begin
      Problem := EndProgram(List[I]);
      if Problem <> '' then Why := Problem;
    end;
    Result := (Why = '') and WaitForThem(List);
  end;
  if Result then
    LogLine('n8n was stopped.');
end;

// Says that n8n is being stopped. (The uninstaller has said so already, in its own window.)
procedure StoppingN8n;
begin
  if not IsUninstaller then
    Step('Stopping n8n. Waiting up to ' + IntToStr(N8nStopSeconds) + ' seconds for running workflows...');
end;

// What to do about an n8n that could not be stopped.
function StopItYourself: String;
begin
  Result := 'Press Ctrl+C in the n8n window to stop n8n, then ';
  if IsUninstaller then
    Result := Result + 'uninstall n8n again.'
  else
    Result := Result + 'run Setup again.';
end;

// Closes the window of the Start n8n in this folder, when it is one of these programs. It stays open after n8n has stopped,
// and would go on with its script while that is replaced.
procedure CloseWindowIn(const All: TPrograms; const Dir: String);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(All) - 1 do
    if (CompareText(All[I].Name, 'node.exe') <> 0) and
       StartedFrom(All[I], [Dir + '\start-n8n.cmd', Dir + '\support\wait-n8n.ps1']) then
      EndProgram(All[I]);
end;

// The same for an n8n that does not run on Windows itself.
procedure CloseStartWindow(const Dir: String);
var
  All: TPrograms;
begin
  All := RunningPrograms;
  CloseWindowIn(All, Dir);
  CloseHandles(All);
end;

// Is this a Node.js that runs as administrator? Windows does not show its command line then.
function IsHiddenNode(const One: TProgram): Boolean;
begin
  Result := (CompareText(One.Name, 'node.exe') = 0) and (One.NotAllowed <> '') and (FileToRun(One) = '');
end;

// Which of these programs are the n8n whose program is in these folders? With npm global install, one that runs as administrator does not show it: its path is that
// of the Node.js that every program can use. So the port of n8n tells it, and the Node.js that this one has started belongs to it. (Port is 0 when the path is
// enough, or when the port is not known.) Why gets what Windows says when Setup may not stop one of them.
function ProgramsOfN8n(const All: TPrograms; const Paths: TArrayOfString; const Port: Integer; var Why: String): TPrograms;
var
  Hidden: TPrograms;
  Listeners: String;
  I: Integer;
  More: Boolean;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  for I := 0 to GetArrayLength(All) - 1 do
    if (CompareText(All[I].Name, 'node.exe') = 0) and StartedFrom(All[I], Paths) then
      AddProgram(Result, All[I])
    else if (Port > 0) and IsHiddenNode(All[I]) and (GDryRun or (All[I].Handle <> 0)) then     // without a handle, its number can be given to another program
      AddProgram(Hidden, All[I]);
  if GetArrayLength(Hidden) > 0 then
  begin
    Listeners := WhoListens(Port);
    repeat
      More := False;
      for I := 0 to GetArrayLength(Hidden) - 1 do
        if not IsListed(Result, Hidden[I].Id) and ((Pos('|' + IntToStr(Hidden[I].Id) + '|', Listeners) > 0) or IsListed(Result, Hidden[I].Parent)) then
        begin
          AddProgram(Result, Hidden[I]);
          More := True;
        end;
    until not More;
  end;
  Why := '';
  for I := 0 to GetArrayLength(Result) - 1 do
    if Result[I].NotAllowed <> '' then Why := Result[I].NotAllowed;
end;

function NotStopped(const Why: String): String;
begin
  Result := ErrorMessage('n8n could not be stopped.', StopItYourself, '');
  if Why <> '' then
    Result := ErrorMessage('n8n could not be stopped.', StopItYourself, Why + ' n8n may have been started as administrator.');
end;

// Looks whether Setup can stop the n8n that StopN8n is going to stop later. Returns '' or the message about it.
function MayNotStop(const Paths: TArrayOfString; const Port: Integer): String;
var
  All: TPrograms;
  Why: String;
begin
  Result := '';
  if GDryRun and not SwitchGiven('FAKEPROCESSES') then Exit;
  All := RunningPrograms;
  ProgramsOfN8n(All, Paths, Port, Why);
  CloseHandles(All);
  if Why = '' then Exit;
  if CanBeAdmin then
    LogLine('n8n runs as administrator. Stopping it requires administrator rights.')
  else
    Result := NotStopped(Why);
end;

// Lists the programs that run now, and which of them are this n8n.
procedure LookForN8n(const Paths: TArrayOfString; const Port: Integer; var All, OfN8n: TPrograms; var Why: String);
begin
  All := RunningPrograms;
  OfN8n := ProgramsOfN8n(All, Paths, Port, Why);
  FileLog('Node.js, cmd.exe and PowerShell processes: ' + IntToStr(GetArrayLength(All)) + '. Of this n8n: ' + IntToStr(GetArrayLength(OfN8n)));
end;

// Test mode: have the programs that run as administrator ended by the next look? /FAKECLOSE="no||yes" says it for one look after the other. Where it says nothing,
// they have when a command to stop them has worked.
procedure PretendToLook(const Worked: Boolean);
var
  Said: String;
begin
  Said := NextFake('FAKECLOSE');
  GEndedInTest := (Said = 'yes') or (Worked and (Said <> 'no'));
end;

// Stops the programs of n8n that run as administrator, all of them with one command. Returns what RunAsAdmin does.
function StopAsAdmin(const All, OfN8n: TPrograms): Integer;
var
  ByAdmin, Told, Starters: TPrograms;
  I, J: Integer;
begin
  for I := 0 to GetArrayLength(OfN8n) - 1 do
    if OfN8n[I].NotAllowed <> '' then AddProgram(ByAdmin, OfN8n[I]);
  for I := 0 to GetArrayLength(ByAdmin) - 1 do
  begin
    if IsListed(ByAdmin, ByAdmin[I].Parent) then Continue;
    AddProgram(Told, ByAdmin[I]);
    for J := 0 to GetArrayLength(All) - 1 do
      if (All[J].Id = ByAdmin[I].Parent) and (CompareText(All[J].Name, 'cmd.exe') = 0) and (GDryRun or (All[J].Handle <> 0)) then AddProgram(Starters, All[J]);
  end;
  Result := RunAsAdmin([CtrlCCommand(IdsOf(ByAdmin), IdsOf(Told), IdsOf(ByAdmin), IdsOf(Starters))]);
  if (Result = 0) and not GDryRun then WaitForThem(ByAdmin);           // one that was ended takes a moment
end;

// What runs after such a command: one of the programs from before that it was for, or an n8n that has been started since. Returns '' or a line about it.
function StillRuns(const Before, Now: TPrograms): String;
var
  I: Integer;
  Left: Boolean;
begin
  Result := '';
  for I := GetArrayLength(Now) - 1 downto 0 do
    if not IsListed(Before, Now[I].Id) then
      Result := 'n8n was started again (process ' + IntToStr(Now[I].Id) + ').';
  for I := GetArrayLength(Before) - 1 downto 0 do
  begin
    if Before[I].NotAllowed = '' then Continue;
    if GDryRun then Left := IsListed(Now, Before[I].Id) else Left := not HasEnded(Before[I]);
    if Left then Result := 'n8n (process ' + IntToStr(Before[I].Id) + ') is still running.';
  end;
end;

// Stops the programs of n8n that run as administrator, after the prompt of Windows. Then Setup looks again, because an exit code does not say that they have ended, and
// a task or a service can have started n8n again. All, OfN8n and Why are what the last look has found. Returns '' or the message when n8n still runs.
function StopWithRights(const Paths: TArrayOfString; const Port: Integer; var All, OfN8n: TPrograms; var Why: String): String;
var
  Old, Before: TPrograms;
  Refused, Error: String;
  Code: Integer;
  Again: Boolean;
begin
  Result := '';
  Refused := Why;
  repeat
    UninstallStep('Stopping n8n (administrator rights required). Waiting up to ' + IntToStr(N8nStopSeconds) + ' seconds for running workflows...', '');
    Code := StopAsAdmin(All, OfN8n);
    if Code = AdminDeclined then
      Again := AskTryAgain('n8n was not stopped because administrator rights were not granted.', 'Click Try again, then click Yes when Windows prompts for permission.', '')
    else
    begin
      if GDryRun then PretendToLook(Code = 0);
      Old := All;
      Before := OfN8n;
      LookForN8n(Paths, Port, All, OfN8n, Why);
      Error := StillRuns(Before, OfN8n);
      CloseHandles(Old);                                               // not before that, so no other program has got one of their numbers
      if Error = '' then Break;
      if Code <> 0 then Error := ErrorOf('cmd.exe', Code);
      Again := AskTryAgain('n8n could not be stopped.', 'Press Ctrl+C in the n8n window to stop n8n, then click Try again.', Error);
    end;
    if not Again then
    begin
      GCanceled := (Code = AdminDeclined) and SomebodyIsThere;
      if Code = AdminDeclined then Result := NotStopped(Refused) else Result := ErrorMessage('n8n could not be stopped.', StopItYourself, Error);
      Exit;
    end;
    if GDryRun then PretendToLook(False);
    CloseHandles(All);
    LookForN8n(Paths, Port, All, OfN8n, Why);                          // somebody can have stopped it meanwhile
  until Why = '';
  GN8nRan := True;
  LogLine('n8n was stopped.');
end;

// Stops an n8n that runs on Windows, and closes the window of its Start n8n. Dir is the folder of that Start n8n, and Paths are
// the folders that the program of n8n is in, each with a backslash at the end. Port is its port, or 0 (see ProgramsOfN8n). Returns '', or a message when
// n8n still runs: its files are in use then, so nothing may be replaced or deleted.
function StopN8n(const Dir: String; const Paths: TArrayOfString; const Port: Integer): String;
var
  All, OfN8n: TPrograms;
  I: Integer;
  Why: String;
begin
  Result := '';
  if GDryRun and not SwitchGiven('FAKEPROCESSES') then
  begin
    LogLine('(dry run) would stop an n8n that runs from ' + Paths[0]);
    Exit;
  end;
  LookForN8n(Paths, Port, All, OfN8n, Why);
  for I := 0 to GetArrayLength(All) - 1 do
    if IsHiddenNode(All[I]) and not IsListed(OfN8n, All[I].Id) then
      LogLine('Warning: The command line of node.exe (process ' + IntToStr(All[I].Id) + ') could not be read: ' + All[I].NotAllowed +
        ' If this process is n8n, stop it manually.');
  // When one of them may not be stopped, the others are left alone too.
  if Why <> '' then
  begin
    if CanBeAdmin then Result := StopWithRights(Paths, Port, All, OfN8n, Why) else Result := NotStopped(Why);
  end;
  if (Result = '') and (GetArrayLength(OfN8n) > 0) then
  begin
    GN8nRan := True;
    StoppingN8n;
    if not StopThem(OfN8n, Why) then Result := NotStopped(Why);
  end;
  if Result = '' then
    CloseWindowIn(All, Dir);
  CloseHandles(All);
end;
