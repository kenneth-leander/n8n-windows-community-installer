// Does n8n start?
//
// wait-n8n.ps1 asks n8n until it answers, or until it is clear that it cannot start. In Docker n8n runs from then on. With the other
// install options people start n8n when they want to, so after a change Setup only tries it: Start n8n runs without its window, and
// n8n is stopped again when it has answered. Nobody could see that it runs, or stop it.

[Code]
type
  TStart = record
    State: String;                     // ready, runners (n8n runs, and the container for its Code nodes does not), failed or late
    Reason: String;                    // why, in the words of n8n or of Docker
    Last: String;                      // with late: the last line that n8n wrote
    Seconds: Integer;                  // how long it took
  end;

var
  GStartsLeft: String;                 // test mode, see below
  GPortsBefore: TArrayOfInteger;       // the ports that n8n had until now
  GHadPorts: TArrayOfString;           // which program had each of them while the old n8n ran (see WhoListens)
  GPortLooks: Integer;                 // test mode, see TakenPort
  GNotSure: Boolean;                   // nobody knows yet whether the new n8n works

// Waits until an n8n answers, or until it is clear that it cannot start. Params tell wait-n8n.ps1 which one it is.
function WaitForN8n(const Params: String): TStart;
var
  Answer, State: String;
  Code: Integer;
begin
  Step('Waiting for n8n to start...');
  ExtractTemporaryFile('common.ps1');
  Answer := ExpandConstant('{tmp}\start.ini');
  DeleteFile(Answer);
  Code := RunHelperLive('wait-n8n.ps1', Params + ' -Answer ' + Q(Answer));
  if GDryRun then
  begin
    // Test mode: /FAKESTART=ready, runners, failed or late is how the start went, and /FAKESTARTMSG="..." is why. When n8n is started
    // more than once, /FAKESTART=failed;ready says it for each start. After the last word it is ready.
    if GStartsLeft = '' then GStartsLeft := Switch('FAKESTART', 'ready');
    SplitOnce(GStartsLeft, ';', State, GStartsLeft);
    if GStartsLeft = '' then GStartsLeft := 'ready';
    SetIniString('start', 'state', State, Answer);
    if State = 'late' then
      SetIniString('start', 'last', Switch('FAKESTARTMSG', ''), Answer)
    else
      SetIniString('start', 'reason', Switch('FAKESTARTMSG', ''), Answer);
  end;
  Result.State := GetIniString('start', 'state', '', Answer);
  Result.Reason := GetIniString('start', 'reason', ErrorOf('wait-n8n.ps1', Code), Answer);
  Result.Last := GetIniString('start', 'last', '', Answer);
  Result.Seconds := GetIniInt('start', 'seconds', 0, 0, 0, Answer);
end;

// ---------------------------------------------------------------------------
// The ports of n8n
// ---------------------------------------------------------------------------

// The ports of an n8n that has this one, with the settings that are in the folder now. In Docker only this one is used on Windows.
// The others need a second one, for Code nodes.
function PortsOf(const Port: Integer; const Method: String): TArrayOfInteger;
begin
  Result := [Port];
  if Method = MethodWsl then
    Result := [Port, Port + 1]                            // its start script works it out
  else if Method <> MethodDocker then
    Result := [Port, BrokerPort(AppDir)];
end;

// Who has this port, apart from the forwarding of Windows to the n8n in WSL2. That one stays when n8n stops (see forwarding.iss).
function WhoHasPort(const Port: Integer): String;
begin
  Result := WhoListens(Port);
  if (Result = '') or (Cfg.Method <> MethodWsl) or not IsForwardedToWsl(Port) then Exit;
  StringChangeEx(Result, '|' + IntToStr(ProcessOfService('iphlpsvc')) + '|', '|', False);
  if Result = '|' then Result := '';
end;

// Before n8n is stopped and anything is changed: its ports, and which programs have them. Docker and Linux keep a port for a moment
// longer than n8n itself.
procedure RememberPorts;
var
  I, Port: Integer;
  Method: String;
begin
  if GOldOption <> '' then Exit;                         // that was done before the old one was closed
  if GetArrayLength(GPortsBefore) > 0 then Exit;         // or before n8n was stopped for a port forwarding
  Port := InstallPort(AppDir);
  if HasPlain(AppDir) then Port := StrToIntDef(GPlain.Port, 0);
  Method := InstallRecord(AppDir, 'method');
  if HasPlain(AppDir) or (Method = '') then Method := Cfg.Method;
  GPortsBefore := PortsOf(Port, Method);
  SetArrayLength(GHadPorts, GetArrayLength(GPortsBefore));
  for I := 0 to GetArrayLength(GPortsBefore) - 1 do
    if not GDryRun and (GPortsBefore[I] > 0) then GHadPorts[I] := WhoHasPort(GPortsBefore[I]);
end;

// The port of the new n8n that another program has. 0 when there is none.
// Test mode: /FAKEPORTTAKEN=2 means that one has it the first two times that Setup looks.
function TakenPort: Integer;
var
  Ports: TArrayOfInteger;
  Now: String;
  I, J: Integer;
begin
  Result := 0;
  if GDryRun then
  begin
    GPortLooks := GPortLooks + 1;
    if GPortLooks <= StrToIntDef(Switch('FAKEPORTTAKEN', '0'), 0) then Result := Cfg.Port;
    Exit;
  end;
  Ports := PortsOf(Cfg.Port, Cfg.Method);
  for I := 0 to GetArrayLength(Ports) - 1 do
  begin
    if Ports[I] = 0 then Continue;
    Now := WhoHasPort(Ports[I]);
    for J := 0 to GetArrayLength(GPortsBefore) - 1 do
      if (GN8nRan or GOldOptionRan) and (GPortsBefore[J] = Ports[I]) and (GHadPorts[J] = Now) then Now := '';
    if Now <> '' then
    begin
      Result := Ports[I];
      Exit;
    end;
  end;
end;

// When another program has a port of n8n, Setup names it and closes it after a question, or the person closes it. WithoutCheck: the person can also go on
// without seeing whether n8n starts, and the result is False then.
function PortIsFree(const WithoutCheck: Boolean): Boolean;
var
  State, ToDo, AndThen: String;
  Users: TUsers;
  Port, Answer, Silent, I: Integer;
  Buttons: TArrayOfString;
begin
  Result := True;
  Buttons := ['Try again', 'Roll back to ' + N8nBefore];
  Silent := 1;
  if WithoutCheck then
  begin
    Buttons := ['Try again', 'Roll back to ' + N8nBefore, 'Continue without checking'];
    Silent := 2;
  end;
  repeat
    Port := TakenPort;
    if Port = 0 then Exit;
    ForgetAnswers;                                       // the user can have closed something since the last look
    Users := UsersOfPort(Port);
    Answer := 0;
    if CloseUsers(PortInUse(Port, Users) + ' n8n cannot start.', Users) then Continue;
    State := PortInUse(Port, Users) + ' n8n cannot start.';                               // without the ones that are closed now
    ToDo := CloseIt(Users, 'Close the program that uses the port');
    ForgetUsers(Users);
    Answer := AskWhich(ErrorMessage(State, ToDo + ', then click Try again.', ''), Buttons, Silent);
  until Answer <> 0;
  Result := False;
  if Answer = 2 then Exit;

  AndThen := '';
  for I := 0 to GetArrayLength(GPortsBefore) - 1 do
    if GPortsBefore[I] = Port then GPortIsTaken := True;
  if GPortIsTaken then AndThen := ToDo + ', then start n8n.';
  FailToGoBack(State, '', AndThen);
end;

// ---------------------------------------------------------------------------
// The new n8n
// ---------------------------------------------------------------------------

function TakesLonger: String;
begin
  Result := 'The first start after an update migrates the database and can take longer.';
  if GMark.Kind = 'move' then Result := 'The first start in Docker migrates the database and can take longer.';
  if GMark.Kind = '' then Result := 'The first start can take longer.';
end;

// Waits until the new n8n answers. When it cannot start, the install fails. When it takes too long, the person decides. Params say
// where to look. The result is 'late' when the new n8n stays without having answered.
function CheckStart(const Params: String): TStart;
var
  Question, Said, InDocker: String;
  Buttons: TArrayOfString;
  Answer, Minutes: Integer;
begin
  Minutes := 0;
  Answer := 0;
  repeat
    Result := WaitForN8n(Params);
    Minutes := Minutes + 4;
    if (Result.State <> 'late') or not TakesAPlace then Break;
    Question := ErrorMessage(N8nNow + ' is running but has not responded for ' + IntToStr(Minutes) + ' minutes.', TakesLonger, '');
    if Result.Last <> '' then Question := Question + #13#10#13#10 + 'Last log entry: ' + Result.Last;
    if CanGoBack then
      Buttons := ['Continue waiting', 'Keep ' + N8nNow, 'Roll back to ' + N8nBefore]
    else
      Buttons := ['Continue waiting', 'Keep ' + N8nNow];
    Answer := AskWhich(Question, Buttons, 1);
    if Answer = 2 then FailToGoBack('', '', '');
  until Answer <> 0;

  Said := AsSentence(Result.Reason);
  if Result.State = 'ready' then
    LogLine('n8n started in ' + InSeconds(Result.Seconds) + '.')
  else if Result.State = 'failed' then
  begin
    if Said = '' then Said := 'No error message available.';
    InDocker := '';
    if GMark.Kind = 'move' then InDocker := ' in Docker';
    if TakesAPlace then FailToGoBack(N8nNow + ' did not start' + InDocker + '.', Labeled(Said), '');
    Fail(ErrorMessage(N8nNow + ' did not start.', '', Said));
  end
  else if Result.State = 'late' then
  begin
    LogLine('Warning: ' + N8nNow + ' is running but has not responded for ' + IntToStr(Minutes) + ' minutes.');
    SayAtTheEnd(N8nNow + ' has not responded yet. ' + TakesLonger);
  end
  else if Result.State <> 'runners' then
    SayAtTheEnd(ErrorLine('The n8n status could not be determined.', Said));
  GNotSure := (Result.State <> 'ready') and (Result.State <> 'runners');
end;

// ---------------------------------------------------------------------------
// Trying an n8n that does not run in Docker
// ---------------------------------------------------------------------------

// Runs the Start n8n of this folder without its window. What it prints goes into this file.
procedure StartHidden(const Path: String; var Started: TProcessInfo);
var
  Inherit: TInherit;
  Info: TStartupInfo;
  Problem: String;
begin
  Inherit.Size := SizeOf(Inherit);
  Inherit.Inherit := True;
  Info.Size := SizeOf(Info);
  Info.Flags := WithHandles;
  Info.Input := CreateInherited('NUL', ReadIt, 3, Inherit, 3, 0, 0);
  Info.Output := CreateInherited(Path, WriteIt, 7, Inherit, 2, 0, 0);                    // others can read it meanwhile
  Info.Errors := Info.Output;
  Problem := '';
  HearCtrlC;
  // (The name of the script is in a variable, because cmd would change a % in it.)
  SetEnv('N8N_SETUP_START', StartScript(AppDir));
  SetEnv('N8N_NO_BROWSER', '1');
  SetEnv('N8N_NO_HELPER', '1');
  SetEnv('N8N_NO_PAUSE', '1');
  if not CreateProcess(0, Q(ExpandConstant('{sysnative}\cmd.exe')) + ' /S /C ""%N8N_SETUP_START%""', 0, 0, True, WithoutWindow, 0,
    AppDir, Info, Started) then Problem := SysErrorMessage(DLLGetLastError);
  RemoveEnvironmentVariable('N8N_SETUP_START', 0);
  RemoveEnvironmentVariable('N8N_NO_BROWSER', 0);
  RemoveEnvironmentVariable('N8N_NO_HELPER', 0);
  RemoveEnvironmentVariable('N8N_NO_PAUSE', 0);
  CloseHandle(Info.Input);
  CloseHandle(Info.Output);
  if Problem <> '' then
    Fail(ErrorMessage(StartScript(AppDir) + ' could not be started.', '', Problem));
  FileLog('Started ' + StartScript(AppDir) + ' without its window (process ' + IntToStr(Started.ProcessId) + ')');
end;

// Stops it again, and what is left of its window. Returns '' or why n8n still runs. What it has printed goes into the log.
function StopHidden(const Path: String; const Started: TProcessInfo): String;
var
  Lines: TArrayOfString;
  I, Wait, Looks: Integer;
begin
  Result := '';
  LoadStringsFromLockedFile(Path, Lines);
  for I := 0 to GetArrayLength(Lines) - 1 do
    FileLog('  | ' + WithoutColours(ReplaceAll(Lines[I], #0, '')));
  // The script ends when its n8n has stopped. When wait-n8n.ps1 could not run, Linux may start n8n only a moment later. Then Setup looks again
  // every second, for as long as it gives n8n to stop.
  Looks := 1;
  if Cfg.Method = MethodWsl then Looks := N8nStopSeconds;
  I := 0;
  Wait := 0;
  while (Result = '') and (I < Looks) and not WaitForEnd(Started.Process, Wait) do
  begin
    Result := StopThisN8n;
    Wait := 1000;
    I := I + 1;
  end;
  // On Windows n8n is a child of the script and ends with it, also when Setup cannot see it because PowerShell is blocked.
  if not WaitForEnd(Started.Process, 0) then
    RunHidden(ExpandConstant('{sys}\taskkill.exe'), '/PID ' + IntToStr(Started.ProcessId) + ' /T /F', '');
  CloseHandle(Started.Thread);
  CloseHandle(Started.Process);
  DeleteFile(Path);
end;

// Starts the n8n in this folder, looks whether it answers, and stops it again. New: it is the one that this run has brought, and when
// it does not start the install fails.
function TryStart(const New: Boolean): TStart;
var
  Path, Params, Problem: String;
  Started: TProcessInfo;
  Port: Integer;
begin
  Path := GenerateUniqueName(ExpandConstant('{tmp}'), '.log');
  if GDryRun then
    LogLine('(dry run) would start ' + StartScript(AppDir) + ' without its window')
  else
    StartHidden(Path, Started);
  Port := InstallPort(AppDir);
  if New and (GOldOption <> '') then Port := Cfg.Port;                    // the record is still the one of the old option
  Params := '-Url ' + Q(LocalUrl(Port)) + ' -ProcessId ' + IntToStr(Started.ProcessId) + ' -Log ' + Q(Path);
  Problem := '';
  try
    if New then Result := CheckStart(Params) else Result := WaitForN8n(Params);
  finally
    if GDryRun then
      LogLine('(dry run) would stop it again')
    else
      Problem := StopHidden(Path, Started);
  end;
  FailIf(Problem);
end;

// Does the new n8n start? After a first install people see that themselves. When it takes the folder of an n8n with another install option,
// that one is removed after it.
procedure CheckNewN8n;
begin
  if not TakesAPlace then Exit;
  Step('Verifying ' + N8nNow + '...');
  if not PortIsFree(True) then
  begin
    GNotSure := True;                                    // the person goes on without this check
    Exit;
  end;
  GNewRan := True;
  if IsOlder(GMark.DataVersion, GN8nVersion) then DataIsFrom(GN8nVersion);       // it changes the data that it opens
  TryStart(True);
end;

// What a start says about an n8n that has come back: '' when it works.
function WhyNotBack(const Start: TStart): String;
begin
  Result := '';
  if Start.State <> 'failed' then Exit;
  Result := ErrorMessage('n8n did not start after the rollback.', '', Start.Reason);
end;

function StartOldHere: String;
begin
  Result := WhyNotBack(TryStart(False));
end;
