// ---------------------------------------------------------------------------
// node.iss - installing Node.js for an n8n of a user account (npm global install)
//
// nvm for Windows installs a version next to the others, without administrator rights. Everywhere else it is Node.js' own installer: for all
// users, in the place of the one that it has installed before, and Windows prompts for administrator rights. What counts is the Node.js that
// is there afterwards (see FindNode in detect.iss). An exit code only says why there is none.
// ---------------------------------------------------------------------------

type
  TConsole = record                    // CONSOLE_SCREEN_BUFFER_INFO
    Width, Height, X, Y, Attributes, Left, Top, Right, Bottom, MaxWidth, MaxHeight: Word;
  end;

function GetConsoleScreenBufferInfo(Console: THandle; var Info: TConsole): BOOL;
  external 'GetConsoleScreenBufferInfo@kernel32.dll stdcall';
function ReadConsoleOutputCharacter(Console: THandle; Text: String; Count, Place: DWORD; var Got: DWORD): BOOL;
  external 'ReadConsoleOutputCharacterW@kernel32.dll stdcall';

const
  MsiCanceled = 1602;                  // by the person, who can also have said No to the prompt of Windows
  MsiBusy = 1618;                      // Windows installs one program at a time
  MsiRestart = 3010;                   // it has worked, and Windows has to be restarted before all of it is in its place

var
  GMsiRuns: String;                    // test mode: what is left of /FAKEMSI

procedure NodeIsReady(const Node: TNode);
begin
  GNodeBrought := Node.Version;
  LogLine(NodeOf(Node.Version) + ' is ready.');
end;

// Test mode: from here on Setup finds what would be on this computer now, also when no switch has said what there was before.
procedure PretendWhatIsHere;
begin
  if GPretendsNode then Exit;
  GFakeNode := GNode.Version;
  GFakeNodeSaid := GNode.Detail;
  GFakeMsiNode := GMsiNode.Version;
  GFakeMsiOnPath := MsiNodeIsOnPath or (WithSpace(GNode.Version, GNode.Detail) = '');
  GFakeNvm := '';
  if GNvmDir <> '' then GFakeNvm := GNvmDir + '|';
  GPretendsNode := True;
end;

// ---------------------------------------------------------------------------
// nvm for Windows
// ---------------------------------------------------------------------------

// Runs a program of the command line in a window that nobody sees, and reads what stands in there when it has ended. (Version 1.1 of nvm for
// Windows does nothing at all without a window.) Returns its exit code, and what it said is in the log and in the last lines, as with RunTool.
function RunInConsole(const Exe, Params: String): Integer;
var
  Inherit: TInherit;
  Info: TStartupInfo;
  Started: TProcessInfo;
  Console: TConsole;
  Output: THandle;
  Line: String;
  Code, Got: DWORD;
  Row: Integer;
  Joined: Boolean;
begin
  if PretendToRun(Exe, Params, Result) then Exit;

  Result := -1;
  Info.Size := SizeOf(Info);
  Info.Flags := WithShow or 8;         // Show stays 0. STARTF_USECOUNTCHARS
  Info.Columns := 500;                 // so that Windows does not break its lines
  Info.Rows := 300;
  GStarted := CreateProcess(0, Q(Exe) + ' ' + Params, 0, 0, False, $10, 0, ExpandConstant('{tmp}'), Info, Started);      // CREATE_NEW_CONSOLE
  if not GStarted then
  begin
    RememberLine('Could not start ' + Exe + ': ' + SysErrorMessage(DLLGetLastError));
    LogLine('Error: ' + GLastLines[9]);
    Exit;
  end;
  // The window is there a moment later than the program, and stays until Setup has left it too.
  Joined := False;
  repeat
    if not Joined then Joined := AttachConsole(Started.ProcessId);
  until WaitForEnd(Started.Process, 100);
  if GetExitCodeProcess(Started.Process, Code) then Result := Code;
  CloseHandle(Started.Thread);
  CloseHandle(Started.Process);
  if Joined then
  begin
    Inherit.Size := SizeOf(Inherit);
    Output := CreateInherited('CONOUT$', ReadIt or WriteIt, 3, Inherit, 3, 0, 0);
    if GetConsoleScreenBufferInfo(Output, Console) then
      for Row := 0 to Console.Y do
      begin
        Line := StringOfChar(' ', Console.Width);
        Got := 0;
        ReadConsoleOutputCharacter(Output, Line, Console.Width, Row shl 16, Got);
        Line := TrimRight(Copy(Line, 1, Got));
        if Line <> '' then OnToolOutput(Line);
      end;
    CloseHandle(Output);
    FreeConsole;
  end;
  FileLog('  (exit code ' + IntToStr(Result) + ')');
end;

// Installs the newest release with nvm for Windows. Dir is the folder of the n8n that it is for, and Node the Node.js that n8n runs with then.
procedure InstallWithNvm(const Dir: String; var Node: TNode);
var
  State, Terminal, Error: String;
  Nvm: TArrayOfString;
  Code: Integer;
begin
  State := 'nvm for Windows could not install ' + NewNode + '.';
  Terminal := 'Run "nvm install ' + PrivateNodeLine + '" in a terminal, then ';
  while not FindNode(Dir, Node) do
  begin
    Step('Installing ' + NewNode + ' with nvm for Windows...');
    GQuiet := True;
    Code := RunInConsole(GNvmDir + '\nvm.exe', 'install ' + PrivateNodeLine);
    GQuiet := False;
    if GDryRun and (Code = 0) then
    begin
      PretendWhatIsHere;
      GFakeNvm := ReplaceAll(GFakeNvm + ';', '|;', '|') + PretendedRelease;
      GFakeNpm := UsualFakeNpm;
    end;
    Error := ErrorOf('nvm.exe', Code);
    DetectNode;
    if FindNode(Dir, Node) then
    begin
      NodeIsReady(Node);
      Exit;
    end;
    // It says that it has worked, and yet that Node.js does not run.
    Nvm := NvmNodes;
    if GetArrayLength(Nvm) > 0 then
    begin
      Node := NodeAt(Nvm[0]);
      if Node.Detail <> '' then Error := Node.Detail;
    end;
    if not SomebodyIsThere or not AskTryAgain(State, Terminal + 'click Try again.', Error) then
      Fail(ErrorMessage(State, 'No changes were made. ' + Terminal + 'run Setup again.', Error));
    DetectNode;
  end;
end;

// ---------------------------------------------------------------------------
// Node.js' own installer
// ---------------------------------------------------------------------------

function MsiHasWorked(const Code: Integer): Boolean;
begin
  Result := (Code = 0) or (Code = MsiRestart) or (Code = 1641);
end;

// Test mode: /FAKEMSI="1602;0" are the exit codes of msiexec.exe, one for each time that it runs, and it works when there are no more of
// them. Then the newest release is there, or none after it was removed, and when it has not worked, the one from before. Behind a colon can
// be what is there instead, in the same words as in /FAKENODEMSI: "1603:" for none, "3010:24.24.0!" for one that does not run.
function PretendedMsi(const Removes: Boolean): Integer;
var
  Run, Version: String;
begin
  if GMsiRuns = '' then GMsiRuns := Switch('FAKEMSI', ';');
  SplitOnce(GMsiRuns, ';', Run, GMsiRuns);
  if GMsiRuns = '' then GMsiRuns := ';';
  PretendWhatIsHere;
  Version := PretendedRelease;
  if Removes then Version := '';
  if Pos(':', Run) > 0 then SplitOnce(Run, ':', Run, Version)
  else if not MsiHasWorked(StrToIntDef(Run, 0)) then Version := GFakeMsiNode;
  Result := StrToIntDef(Run, 0);
  GFakeMsiNode := Version;
  if MsiHasWorked(Result) and not Removes then GFakeNpm := UsualFakeNpm;
end;

// Runs Windows Installer and returns its exit code. It writes a log of its own. When somebody is there it shows how far it is, and Windows
// can prompt for administrator rights.
function RunMsi(const Action, Features: String; const Removes: Boolean; var LogFile: String): Integer;
var
  Exe, Params: String;
begin
  Exe := ExpandConstant('{sys}\msiexec.exe');
  LogFile := LogDir + '\node-' + GetDateTimeString('yyyymmdd-hhnnss', '-', ':') + '.log';
  if SomebodyIsThere then Params := Action + ' /passive' else Params := Action + ' /qn';
  // (Without this property it closes programs without a question when it shows no window.)
  Params := WithSpace(Params, Features) + ' /norestart MSIRESTARTMANAGERCONTROL=DisableShutdown /l*v ' + Q(LogFile);
  Result := RunTool(Exe, Params, '');
  if GDryRun and (Result = 0) then Result := PretendedMsi(Removes);
end;

// What went wrong, in the words of this log: from a line like  MSI (s) (74:10) [01:02:04:333]: Product: Node.js -- Error 1925. You do not ...
// Its last line of this kind only says that it has failed. That one has no number in it, in any language of Windows.
function MsiSaid(const LogFile: String): String;
var
  Raw: AnsiString;
  Text, Line: String;
  I, P: Integer;
begin
  Result := '';
  if not LoadStringFromLockedFile(LogFile, Raw) then Exit;
  SetLength(Text, Length(Raw) div 2);                                  // it is UTF-16
  CopyBytes(Text, Raw, Length(Text) * 2);
  repeat
    P := Pos(': Node.js -- ', Text);
    if P = 0 then Exit;
    Delete(Text, 1, P + 12);
    P := Pos(#13, Text);
    if P = 0 then P := Length(Text) + 1;
    Line := Copy(Text, 1, P - 1);
    for I := 1 to Length(Line) do
      if (Line[I] >= '0') and (Line[I] <= '9') then
      begin
        Result := StartOf(ReplaceAll(Line, '  ', ' '), 300);
        Exit;
      end;
  until False;
end;

// The error message for its exit code. Windows has the same words for most of what can go wrong, so the ones in its log come first.
function MsiError(const Code: Integer; const LogFile: String): String;
begin
  Result := ErrorOf('msiexec.exe', Code);
  if not GStarted then Exit;
  if GDryRun then Result := MsiSaid(Switch('FAKEMSILOG', '')) else Result := MsiSaid(LogFile);
  if Result = '' then Result := SysErrorMessage(Code);
  Result := 'msiexec.exe failed with exit code ' + IntToStr(Code) + ': ' + Result;
end;

// The end of a message about a Node.js that could not be installed. Old is the version of the one that it was to replace, and ToDo what the
// person can do. Windows Installer removes the old one first, so it can be gone. Otherwise the n8n that Setup has stopped runs again.
function AfterNoNode(const Old, ToDo: String): String;
begin
  if (Old <> '') and (GMsiNodeCode = '') then
  begin
    Result := NodeOf(Old) + ' was removed. n8n requires ' + NewNode + '. Run Setup again to install it.';
    Exit;
  end;
  Result := 'No changes were made.';
  if not SwitchesOption(AppDir) then Result := WithSpace(Result, StartAgain);
  Result := WithSpace(Result, ToDo);
end;

// Windows cannot replace a file that a program has open. So the programs that run with the Node.js that goes have to be closed. A silent
// install closes nothing. It ends with the same message.
procedure FreeOldNode;
var
  All: TPrograms;
  Users: TUsers;
  User: TUser;
  InUse, Name: String;
  I, N: Integer;
begin
  while GMsiNodeCode <> '' do
  begin
    N := 0;
    InUse := NodeOf(GMsiNode.Version) + ' is in use by other programs and cannot be replaced:';
    All := RunningPrograms;
    for I := 0 to GetArrayLength(All) - 1 do
    begin
      if not IsSameFolder(ExtractFileDir(All[I].Path), GMsiNode.Dir) then
      begin
        if All[I].Handle <> 0 then CloseHandle(All[I].Handle);
        Continue;
      end;
      User.One := All[I];
      User.Closable := GDryRun or MayClose(All[I]);
      SetNames(User, 'program', All[I].Name, All[I].Name);
      AddUser(Users, User);
      N := N + 1;
      Name := All[I].Name + ' (process ' + IntToStr(All[I].Id) + ')';
      if FileToRun(All[I]) <> '' then Name := Name + ': ' + StartOf(FileToRun(All[I]), 100);
      if N <= 10 then InUse := InUse + #13#10 + Name;
    end;
    if N = 0 then Exit;
    if N > 10 then InUse := InUse + #13#10 + 'and ' + IntToStr(N - 10) + ' more';

    if CloseUsers(InUse, Users) then
    begin
      if GDryRun then Exit;                                            // the next look would find them again
    end
    else if not SomebodyIsThere or not AskTryAgain(InUse, 'Close these programs, then click Try again.', '') then
    begin
      ForgetUsers(Users);
      GCanceled := SomebodyIsThere;
      Fail(ErrorMessage(InUse, AfterNoNode(GMsiNode.Version, 'Close these programs, then run Setup again.'), ''));
    end;
    ForgetUsers(Users);
  end;
end;

// Installs the newest release with its own installer. Msi is the file of that, Dir the folder of the n8n that it is for, and Node the
// Node.js that n8n runs with then.
procedure InstallWithMsi(const Msi, Dir: String; var Node: TNode);
var
  Newest, Old, OldCode, Action, Features, State, Resolve, Again, Error, LogFile: String;
  Code: Integer;
  Removes, Restart: Boolean;
begin
  Newest := Copy(ExtractFileName(Msi), 7, Length(ExtractFileName(Msi)) - 14);            // node-v24.24.0-x64.msi
  Old := GMsiNode.Version;
  Restart := False;
  repeat
    FreeOldNode;
    OldCode := GMsiNodeCode;
    Removes := (OldCode <> '') and (CompareDotted(GMsiNode.Version, Newest) > 0);
    Features := '';
    if Removes then
    begin
      // It refuses to take the place of a later version. So that one is removed first.
      Step('Removing ' + NodeOf(GMsiNode.Version) + '...');
      Action := '/x ' + OldCode;
    end
    else
    begin
      Step('Installing ' + NewNode + '...');
      Action := '/i ';
      if OldCode <> '' then
      begin
        // npm is a part that can be left out, and stays out until all parts are asked for. When all of the same version is there, something
        // is wrong with its files, and they are installed again.
        if (GDryRun and (GFakeNpm = '')) or not (GDryRun or FileExists(GMsiNode.Dir + '\npm.cmd')) then Features := 'ADDLOCAL=ALL'
        else if GMsiNode.Version = Newest then Action := '/fa ';
      end;
      Action := Action + Q(Msi);
    end;
    Code := RunMsi(Action, Features, Removes, LogFile);
    if (Code = MsiRestart) or (Code = 1641) then Restart := True;
    ReadPathAgain;
    DetectNode;
    if FindNode(Dir, Node) then Break;
    if Removes and (GMsiNodeCode <> OldCode) then Continue;            // and now the new one

    if MsiHasWorked(Code) and not Removes then
    begin
      Node := NodeAt(GMsiNode.Dir);
      if (Node.Version <> '') and (Node.Npm = '') and (Features = '') and not FileExists(GMsiNode.Dir + '\npm.cmd') then Continue;
      Error := Node.Detail;
      if Node.Version = '' then
      begin
        if Error = '' then Error := 'node.exe was not found in ' + GMsiNode.Dir;
        Fail(ErrorMessage(NewNode + ' was installed but does not start.', 'Restart Windows, then run Setup again.', Error));
      end;
      if Node.Npm <> '' then Fail(NodeIsTooOld(Dir, Node.Version));
      Fail(ErrorMessage(NewNode + ' was installed but npm does not start.', 'Resolve the error, then run Setup again.', Error));
    end;

    Error := '';
    Resolve := '';
    if Code = MsiCanceled then
    begin
      State := NewNode + ' was not installed. The installation was canceled or administrator rights were not granted.';
      Again := 'Click Try again, then click Yes when Windows prompts for permission.';
    end
    else if Code = MsiBusy then
    begin
      State := NewNode + ' could not be installed because another installation is in progress.';
      Resolve := 'Wait until the other installation is complete, then ';
    end
    else
    begin
      State := NewNode + ' could not be installed.';
      if Removes then State := NodeOf(GMsiNode.Version) + ' could not be removed.';
      Resolve := 'Resolve the error, then ';
      Error := MsiError(Code, LogFile);
      LogLine('Windows Installer log: ' + LogFile);
    end;
    if Resolve <> '' then Again := Resolve + 'click Try again.';
    if SomebodyIsThere and AskTryAgain(State, Again, Error) then Continue;
    GCanceled := SomebodyIsThere and (Error = '');
    if Resolve <> '' then Resolve := Resolve + 'run Setup again.';
    Fail(ErrorMessage(State, AfterNoNode(Old, Resolve), Error));
  until False;
  NodeIsReady(Node);
  if Restart then SayAtTheEnd('Restart Windows to complete the installation of ' + NewNode + '.');
end;
