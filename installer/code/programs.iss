// ---------------------------------------------------------------------------
// programs.iss - the programs that run on this computer: what they are called, which ones use a port or a file, and closing them after a question
//
// Nothing is closed without a question, and some things never are: a service, which Windows would start again, the programs with which Docker
// Desktop and WSL2 pass their ports on, and Windows itself. Then the user is told what to do.
// ---------------------------------------------------------------------------

// Provided by install.iss: the heading of a step in the log, and in the window of Setup or of the uninstaller too. And by stop.iss: closes the window of the
// Start n8n in this folder.
procedure LogStep(const Text: String); forward;
procedure UninstallStep(const Text, Name: String); forward;
procedure CloseStartWindow(const Dir: String); forward;

function OpenProcess(Access: DWORD; Inherit: BOOL; Id: DWORD): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function QueryFullProcessImageNameW(Handle: THandle; Flags: DWORD; Path: String; var Size: DWORD): BOOL;
  external 'QueryFullProcessImageNameW@kernel32.dll stdcall';
function IsProcessCritical(Handle: THandle; var Critical: BOOL): BOOL;                     // (delayload: Wine does not have it)
  external 'IsProcessCritical@kernel32.dll stdcall delayload';
function GetCurrentProcessId: DWORD;
  external 'GetCurrentProcessId@kernel32.dll stdcall';
function AttachConsole(Id: DWORD): BOOL;
  external 'AttachConsole@kernel32.dll stdcall';
function FreeConsole: BOOL;
  external 'FreeConsole@kernel32.dll stdcall';
function SetConsoleCtrlHandler(Handler: Longword; Add: BOOL): BOOL;
  external 'SetConsoleCtrlHandler@kernel32.dll stdcall';
function GenerateConsoleCtrlEvent(Event, Group: DWORD): BOOL;
  external 'GenerateConsoleCtrlEvent@kernel32.dll stdcall';
function NtQuerySystemInformation(What: DWORD; Memory: Longint; Size: DWORD; var Needed: DWORD): Longint;
  external 'NtQuerySystemInformation@ntdll.dll stdcall';
function OpenSCManager(Computer, Database: Longint; Access: DWORD): THandle;
  external 'OpenSCManagerW@advapi32.dll stdcall';
function EnumServicesStatusEx(Manager: THandle; Level, Kind, State: DWORD; Memory: Longint; Size: DWORD; var Needed, Count, Next: DWORD;
  Group: Longint): BOOL;
  external 'EnumServicesStatusExW@advapi32.dll stdcall';
function OpenService(Manager: THandle; Name: Longint; Access: DWORD): THandle;
  external 'OpenServiceW@advapi32.dll stdcall';
function QueryServiceConfig2(Service: THandle; What: DWORD; var Answer: DWORD; Size: DWORD; var Needed: DWORD): BOOL;
  external 'QueryServiceConfig2W@advapi32.dll stdcall';
function CloseServiceHandle(Handle: THandle): BOOL;
  external 'CloseServiceHandle@advapi32.dll stdcall';

type
  TServiceStatus = record              // SERVICE_STATUS_PROCESS
    Kind, State, Accepts, ExitCode, OwnExitCode, CheckPoint, WaitHint, Process, Flags: DWORD;
  end;

function OpenServiceNamed(Manager: THandle; Name: String; Access: DWORD): THandle;
  external 'OpenServiceW@advapi32.dll stdcall';
function QueryServiceStatusEx(Service: THandle; Level: DWORD; var Status: TServiceStatus; Size: DWORD; var Needed: DWORD): BOOL;
  external 'QueryServiceStatusEx@advapi32.dll stdcall';
function GetFileVersionInfoSize(Path: String; var Ignored: DWORD): DWORD;
  external 'GetFileVersionInfoSizeW@version.dll stdcall';
function GetFileVersionInfo(Path: String; Ignored, Size: DWORD; Memory: Longint): BOOL;
  external 'GetFileVersionInfoW@version.dll stdcall';
function VerQueryValue(Memory: Longint; Name: String; var Place: Longint; var Count: UINT): BOOL;
  external 'VerQueryValueW@version.dll stdcall';
function AllowSetForegroundWindow(Id: DWORD): BOOL;
  external 'AllowSetForegroundWindow@user32.dll stdcall';
function EnumWindows(Callback: Longword; Param: Longint): BOOL;
  external 'EnumWindows@user32.dll stdcall';
function GetWindowThreadProcessId(Wnd: HWND; var Id: DWORD): DWORD;
  external 'GetWindowThreadProcessId@user32.dll stdcall';
function IsWindowVisible(Wnd: HWND): BOOL;
  external 'IsWindowVisible@user32.dll stdcall';
function TextLength(Place: Longint): Integer;
  external 'lstrlenW@kernel32.dll stdcall';
procedure CopyLetters(Text: String; Place: Longint; Bytes: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';
procedure CopyTime(var Time: Int64; Place: Longint; Bytes: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';
procedure WriteLetters(Place: Longint; Text: String; Bytes: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';
procedure WriteNumber(Place: Longint; var Number: Longint; Bytes: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';
function CreateFile(Path: String; Access, Share: DWORD; Attributes: Longint; How, Flags: DWORD; Like: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
// The Restart Manager of Windows
function RmStartSession(var Session: DWORD; Flags: DWORD; Key: String): DWORD;
  external 'RmStartSession@rstrtmgr.dll stdcall delayload';
function RmRegisterResources(Session: DWORD; Files: UINT; FileNames: Longint; Programs: UINT; Processes: Longint; Services: UINT;
  ServiceNames: Longint): DWORD;
  external 'RmRegisterResources@rstrtmgr.dll stdcall delayload';
function RmGetList(Session: DWORD; var Needed, Count: UINT; Memory: Longint; var Reasons: DWORD): DWORD;
  external 'RmGetList@rstrtmgr.dll stdcall delayload';
function RmEndSession(Session: DWORD): DWORD;
  external 'RmEndSession@rstrtmgr.dll stdcall delayload';

type
  // What Windows says about a process in the list of all of them.
  TProcess = record
    Id, Parent: Integer;          // its process ID, and that of the process that has started it
    Session: Integer;             // each user who is signed in has a session, and so do the services
    FileName: String;
    Started: Int64;               // when it was started
  end;

  // A program that runs. Handle is what Windows gives for it: as long as Setup holds that, its number is not given to
  // another program. Setup may not wait for a program that was started as administrator or by another user, and not end it. NotAllowed is
  // what Windows says then, and Handle can only be asked whether it still runs, or it is 0.
  TProgram = record
    Id, Parent: Integer;          // its number, and that of the program that started it
    Name, Path: String;           // the name of its file, and where that is
    Command: String;              // its command line
    Handle: THandle;
    NotAllowed: String;
  end;
  TPrograms = array of TProgram;

  // Who uses a port or a file.
  TUser = record
    Kind: String;                 // program, explorer, service, protected (a service that nobody can stop), windows (Windows itself), n8n, container,
                                  // distribution or forwarding. docker and wsl are the programs of Docker Desktop and WSL2, when it is not known for
                                  // which container or distribution
    Name: String;                 // as in "is in use by ...": Skype (Skype.exe)
    What: String;                 // as in "Close ...": Skype, the container web, n8n in C:\n8n-2
    Folder: String;               // of an n8n of this installer
    Container: String;            // what Docker has to stop, or ''
    HasWindow, NoConsole: Boolean;     // (NoConsole is for the test mode. Without it, Windows says so when Ctrl+C is sent.)
    Closable: Boolean;            // Setup can close it after a question
    Told: Boolean;                // Setup has sent it a Ctrl+C
    One: TProgram;                // its process. For a container that is the program of Docker Desktop
  end;
  TUsers = array of TUser;

const
  CloseSeconds = 30;              // a program gets so long to close. It is the time that Windows gives one too (RmShutdown)
  RunAgain = ', then run Setup again.';
  CloseFile = 'Close any program that is using the file' + RunAgain;
  CloseFolder = 'Close any program that is using the folder' + RunAgain;
  ByAnother = 'in use by another program';

// ---------------------------------------------------------------------------
// Programs, by their number
// ---------------------------------------------------------------------------

procedure AddProgram(var List: TPrograms; const One: TProgram);
var
  N: Integer;
begin
  N := GetArrayLength(List);
  SetArrayLength(List, N + 1);
  List[N] := One;
end;

function IsListed(const List: TPrograms; const Id: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(List) - 1 do
    if List[I].Id = Id then Result := True;
end;

// The path of a program that runs, or '' when Windows does not say.
function ProgramPath(const Handle: THandle): String;
var
  Size: DWORD;
begin
  Size := 32767;                  // no path in Windows is longer
  SetLength(Result, Size);
  if QueryFullProcessImageNameW(Handle, 0, Result, Size) then
    SetLength(Result, Size)
  else
    Result := '';
end;

// Asks Windows for a program that runs, to get its path, wait for it and end it. False when it has ended already.
function OpenProgram(var One: TProgram): Boolean;
var
  Problem: Integer;
begin
  Result := True;
  One.Path := '';
  One.NotAllowed := '';
  One.Handle := OpenProcess($1000 or $100000 or 1, False, One.Id);
  if One.Handle = 0 then
  begin
    Problem := DLLGetLastError;
    Result := Problem <> 87;                                           // nobody has this number any more
    if not Result then Exit;
    One.NotAllowed := AsSentence(SysErrorMessage(Problem));
    One.Handle := OpenProcess($1000, False, One.Id);                   // only to ask for its path, and whether it still runs
  end;
  if One.Handle <> 0 then One.Path := ProgramPath(One.Handle);
end;

procedure CloseHandles(const List: TPrograms);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(List) - 1 do
    if List[I].Handle <> 0 then
      CloseHandle(List[I].Handle);
end;

// A program as the log names it.
function NameOf(const One: TProgram): String;
begin
  Result := 'process ' + IntToStr(One.Id) + ' (' + Trim(One.Command) + ')';
end;

function HasEnded(const One: TProgram): Boolean;
var
  Code: DWORD;
begin
  Result := False;
  if One.Handle = 0 then Exit;
  if One.NotAllowed = '' then
    Result := WaitForSingleObject(One.Handle, 0) <> 258                // 258: it has not ended yet
  else if GetExitCodeProcess(One.Handle, Code) then
    Result := Code <> 259;                                             // STILL_ACTIVE
end;

// Waits until these programs have ended, for as long as n8n gets to stop. True when they have. The window keeps answering.
function WaitForThem(const List: TPrograms): Boolean;
var
  Start: DWORD;
  I, Left: Integer;
begin
  Start := GetTickCount;
  repeat
    Left := 0;
    for I := 0 to GetArrayLength(List) - 1 do
      if not HasEnded(List[I]) then
        Left := Left + 1;
    if Left > 0 then Pause(100);
  until (Left = 0) or (GetTickCount - Start >= N8nStopSeconds * 1000);
  Result := Left = 0;
end;

// Sends Ctrl+C to the window that a program runs in. Returns '', or why that did not work, in the words of Windows.
// Setup joins that window for a moment, so the Ctrl+C reaches Setup too, and it has to ignore it. That can be a moment after n8n has
// ended, and without a word Setup would end as well. So it goes on ignoring Ctrl+C until it starts an n8n, see HearCtrlC.
function SendCtrlC(const One: TProgram): String;
begin
  Result := '';
  if GDryRun then
  begin
    LogLine('(dry run) would send Ctrl+C to ' + NameOf(One));
    Exit;
  end;
  SetConsoleCtrlHandler(0, True);
  if not AttachConsole(One.Id) then
  begin
    Result := AsSentence(SysErrorMessage(DLLGetLastError));
    Exit;
  end;
  SetConsoleCtrlHandler(0, True);                                      // once more, because what is set for Ctrl+C starts anew in another window
  if not GenerateConsoleCtrlEvent(0, 0) then
    Result := AsSentence(SysErrorMessage(DLLGetLastError));
  FreeConsole;
end;

// Before Setup starts an n8n: a program that Setup starts ignores Ctrl+C when Setup does, and that is how people stop n8n.
procedure HearCtrlC;
begin
  SetConsoleCtrlHandler(0, False);
end;

// Ends a program. Returns '', or why that did not work, in the words of Windows.
function EndProgram(const One: TProgram): String;
begin
  Result := One.NotAllowed;
  if Result = '' then
  begin
    if GDryRun then
      LogLine('(dry run) would end ' + NameOf(One))
    else if not HasEnded(One) then
    begin
      if TerminateProcess(One.Handle, 0) then
        FileLog('Ended ' + NameOf(One))
      else
        Result := AsSentence(SysErrorMessage(DLLGetLastError));
    end;
  end;
  if Result <> '' then
    LogLine('Warning: ' + NameOf(One) + ' could not be ended: ' + Result);
end;

// ---------------------------------------------------------------------------
// What a program is called
// ---------------------------------------------------------------------------

function NewMemory(const Size: DWORD): Longint;
begin
  Result := LocalAlloc(0, Size);
  if Result = 0 then RaiseException(SysErrorMessage(DLLGetLastError));
end;

// The text at a place in memory that Windows has filled in.
function TextAt(const Place: Longint): String;
begin
  Result := '';
  if Place = 0 then Exit;
  SetLength(Result, TextLength(Place));
  if Result <> '' then CopyLetters(Result, Place, 2 * Length(Result));
end;

// What the list of all processes says about one of them. Windows gives everybody this list, with the processes of other users and of services in it. (The place
// of each number is that of SYSTEM_PROCESS_INFORMATION in winternl.h.)
function FindProcess(const Id: Integer; var Found: TProcess): Boolean;
var
  Memory, Place, Status, Bytes: Longint;
  Size, Needed: DWORD;
begin
  Result := False;
  Memory := 0;
  Needed := 0;
  repeat                                                               // the list can grow while Setup makes room for it
    Size := Needed;
    if Memory <> 0 then LocalFree(Memory);
    Memory := 0;
    if Size > 0 then Memory := NewMemory(Size);
    Status := NtQuerySystemInformation(5, Memory, Size, Needed);       // SystemProcessInformation
  until (Status >= 0) or (Needed <= Size);
  if Status >= 0 then
  begin
    Place := Memory;
    repeat
      Result := NumberAt(Place + 68) = Id;
      if Result then
      begin
        Found.Id := Id;
        Found.Parent := NumberAt(Place + 72);
        Found.Session := NumberAt(Place + 80);
        CopyTime(Found.Started, Place + 32, 8);
        Bytes := NumberAt(Place + 56) and $FFFF;
        SetLength(Found.FileName, Bytes div 2);
        if Bytes > 0 then CopyLetters(Found.FileName, NumberAt(Place + 60), Bytes);
      end;
      Bytes := NumberAt(Place);
      Place := Place + Bytes;
    until Result or (Bytes = 0);
  end;
  if Memory <> 0 then LocalFree(Memory);
end;

// The process that has started this one, when that still runs. Windows gives the process ID of one that has ended to another one, so it has to be the older one.
function FindParent(const One: TProcess; var Parent: TProcess): Boolean;
begin
  Result := False;
  if FindProcess(One.Parent, Parent) then Result := Parent.Started < One.Started;
end;

// The process ID of the one that has started this one, or 0 when that does not run any more.
function ParentOf(const Id: Integer): Integer;
var
  One, Parent: TProcess;
begin
  Result := 0;
  if FindProcess(Id, One) then
    if FindParent(One, Parent) then Result := Parent.Id;
end;

// Does Windows protect this service? Then nobody can stop it, administrators neither. Name is the place of its name in memory. When Windows does not say it,
// it is a service like the others.
function IsProtected(const Manager: THandle; const Name: Longint): Boolean;
var
  Service: THandle;
  Answer, Needed: DWORD;
begin
  Result := False;
  Service := OpenService(Manager, Name, 1);                            // SERVICE_QUERY_CONFIG
  if Service = 0 then Exit;
  if QueryServiceConfig2(Service, 12, Answer, 4, Needed) then Result := Answer <> 0;                       // SERVICE_CONFIG_LAUNCH_PROTECTED
  CloseServiceHandle(Service);
end;

// The process in which a service runs: 0 when it is stopped, and -1 when Windows does not say.
function ProcessOfService(const Name: String): Integer;
var
  Manager, Service: THandle;
  Status: TServiceStatus;
  Needed: DWORD;
begin
  Result := -1;
  Manager := OpenSCManager(0, 0, 1);                                   // SC_MANAGER_CONNECT
  if Manager = 0 then Exit;
  Service := OpenServiceNamed(Manager, Name, 4);                       // SERVICE_QUERY_STATUS
  if Service <> 0 then
  begin
    if QueryServiceStatusEx(Service, 0, Status, 36, Needed) then Result := Status.Process;
    CloseServiceHandle(Service);
  end;
  CloseServiceHandle(Manager);
end;

// The names of the services that run in a process, as Windows shows them, and Locked: it protects one of them, so that nobody can stop it.
// (The place of each number is that of ENUM_SERVICE_STATUS_PROCESSW in winsvc.h.)
function ServicesOf(const Id: Integer; var Locked: Boolean): TArrayOfString;
var
  Manager: THandle;
  Memory, Place: Longint;
  Size, Needed, Count, Next: DWORD;
  Code, I: Integer;
begin
  SetArrayLength(Result, 0);
  Locked := False;
  Manager := OpenSCManager(0, 0, 4);                                   // SC_MANAGER_ENUMERATE_SERVICE
  if Manager = 0 then
  begin
    FileLogOnce('Warning: The Windows services could not be determined. ' + Labeled(SysErrorMessage(DLLGetLastError)));
    Exit;
  end;
  Memory := 0;
  Size := 0;
  Next := 0;
  repeat                                                               // each time, the rest of the list or a part of it
    Code := 0;
    if not EnumServicesStatusEx(Manager, 0, $30, 1, Memory, Size, Needed, Count, Next, 0) then Code := DLLGetLastError;     // the ones that run
    Place := Memory;
    if (Code = 0) or (Code = 234) then                                 // 234: ERROR_MORE_DATA
      for I := 1 to Count do
      begin
        if NumberAt(Place + 36) = Id then
        begin
          AddTo(Result, TextAt(NumberAt(Place + 4)));
          if IsProtected(Manager, NumberAt(Place)) then Locked := True;
        end;
        Place := Place + 44;
      end;
    if Memory <> 0 then LocalFree(Memory);
    Memory := 0;
    Size := Needed;
    if Size > 262144 then Size := 262144;                              // Windows allows no more
    if Code = 234 then Memory := NewMemory(Size);
  until Code <> 234;
  if Code <> 0 then FileLogOnce('Warning: The Windows services could not be determined. ' + Labeled(SysErrorMessage(Code)));
  CloseServiceHandle(Manager);
end;

// What Windows shows as the name of a program: the description in its file. '' when it has none.
function FileDescription(const Path: String): String;
var
  Memory, Place, Language, Redirects: Longint;
  Size, Ignored: DWORD;
  Count: UINT;
begin
  Result := '';
  Memory := 0;
  Wow64DisableWow64FsRedirection(Redirects);
  try
    Size := GetFileVersionInfoSize(Path, Ignored);
    if Size = 0 then Exit;
    Memory := NewMemory(Size);
    if not GetFileVersionInfo(Path, 0, Size, Memory) then Exit;
    if not VerQueryValue(Memory, '\VarFileInfo\Translation', Place, Count) then Exit;
    if Count < 4 then Exit;
    Language := NumberAt(Place);
    if not VerQueryValue(Memory, Format('\StringFileInfo\%.4x%.4x\FileDescription', [Language and $FFFF, (Language shr 16) and $FFFF]), Place, Count) then Exit;
    if Count > 0 then Result := Trim(TextAt(Place));
  finally
    Wow64RevertWow64FsRedirection(Redirects);
    if Memory <> 0 then LocalFree(Memory);
  end;
end;

var
  GOnWindow: Longword;            // OnWindow, as Windows can call it
  GWindowOf: DWORD;               // the process that it looks for
  GWindowFound: Boolean;

// Windows calls this for each window on the desktop, until it returns False.
function OnWindow(Wnd: HWND; Param: Longint): BOOL;
var
  Id: DWORD;
begin
  GetWindowThreadProcessId(Wnd, Id);
  if Id = GWindowOf then GWindowFound := IsWindowVisible(Wnd);
  Result := not GWindowFound;
end;

function HasWindow(const Id: Integer): Boolean;
begin
  if GOnWindow = 0 then GOnWindow := CreateCallback(@OnWindow);
  GWindowOf := Id;
  GWindowFound := False;
  EnumWindows(GOnWindow, 0);
  Result := GWindowFound;
end;

// A program can run as several processes, as Visual Studio Code does, and only one of them has the window. That is the one to close, so it counts for the others
// that it has started.
function MainProcess(const Id: Integer): Integer;
var
  One, Parent: TProcess;
begin
  Result := Id;
  if HasWindow(Id) or not FindProcess(Id, One) then Exit;
  while FindParent(One, Parent) do
  begin
    if CompareText(Parent.FileName, One.FileName) <> 0 then Exit;
    if HasWindow(Parent.Id) then
    begin
      Result := Parent.Id;
      Exit;
    end;
    One := Parent;
  end;
end;

// ---------------------------------------------------------------------------
// Who it is, in the words that people know
// ---------------------------------------------------------------------------

procedure AddUser(var Users: TUsers; const User: TUser);
var
  N: Integer;
begin
  N := GetArrayLength(Users);
  SetArrayLength(Users, N + 1);
  Users[N] := User;
end;

// Lets go of the programs in the list. From then on Windows can give their numbers to others.
procedure ForgetUsers(var Users: TUsers);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(Users) - 1 do
    if Users[I].One.Handle <> 0 then CloseHandle(Users[I].One.Handle);
  SetArrayLength(Users, 0);
end;

// The folders of the n8n that this installer has put on this computer, with the one that is chosen now.
function OurFolders: TArrayOfString;
var
  Dir: String;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(GInstalls) - 1 do AddTo(Result, GInstalls[I].Dir);
  if IsUninstaller then Exit;
  Dir := CutBackslash(WizardDirValue);
  if HasInstall(Dir) and (InstallIndex(Dir) < 0) then AddTo(Result, Dir);
end;

// The port that an n8n outside of Docker uses for its Code nodes, next to its own one.
function BrokerPort(const Dir: String): Integer;
var
  Value: String;
begin
  Result := 5679;                                                      // the one that n8n takes when its settings do not say another one
  if InstallSetting(Dir, 'N8N_RUNNERS_BROKER_PORT', Value) then Result := StrToIntDef(Value, 0);
end;

// The folder of the n8n that a Node.js runs, or '' when it is another program. An npm folder install has a Node.js of its own. The one of an npm global
// install is there for everybody, so its port says which n8n it is.
function FolderOfNode(const Path: String; const Port: Integer): String;
var
  Dirs: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Dirs := OurFolders;
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if Pos(AnsiLowercase(Dirs[I]) + '\', AnsiLowercase(Path)) = 1 then
      Result := Dirs[I]
    else if (Port > 0) and (InstallRecord(Dirs[I], 'method') = MethodGlobal) and ((Port = InstallPort(Dirs[I])) or (Port = BrokerPort(Dirs[I]))) then
      Result := Dirs[I];
end;

// The same for the n8n in a container.
function FolderOfContainer(const Name: String): String;
var
  Dirs: TArrayOfString;
  Container, Volume: String;
  I: Integer;
begin
  Result := '';
  Dirs := OurFolders;
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if DockerNamesOf(Dirs[I], Container, Volume) and (Container = Name) then Result := Dirs[I];
end;

// The names as a part of a sentence: "A", "A and B", "A, B and C".
function AsList(const Names: TArrayOfString): String;
var
  I, Last: Integer;
begin
  Result := '';
  Last := GetArrayLength(Names) - 1;
  for I := 0 to Last do
    if I = 0 then Result := Names[I]
    else if I = Last then Result := Result + ' and ' + Names[I]
    else Result := Result + ', ' + Names[I];
end;

procedure SetNames(var User: TUser; const Kind, Name, What: String);
begin
  User.Kind := Kind;
  User.Name := Name;
  User.What := What;
end;

procedure IsN8n(var User: TUser; const Dir: String);
begin
  SetNames(User, 'n8n', 'n8n (' + Dir + ')', 'n8n in ' + Dir);
  User.Folder := Dir;
end;

const
  OneFile = 0;                         // in the place of a port: it is about a file that they use
  SeveralFiles = -1;                   // or about files

// Adds a program to the list under the name that people know. User has its process, and whether Setup may close it. Description is what Windows shows as
// its name, Services are the ones that run in it, and with Locked nobody can stop these. Port is the one that it has, or one of the two above.
procedure AddNamed(var Users: TUsers; User: TUser; const Description: String; const Services: TArrayOfString; const Locked: Boolean; const Port: Integer);
var
  Passed: TForwardings;
  FileName, What, AndUses: String;
  I: Integer;
begin
  What := 'the port';
  if Port = OneFile then What := 'the file';
  if Port = SeveralFiles then What := 'the files';
  AndUses := ' that uses ' + What;
  User.One.Command := User.One.Path;                                   // for the log and the tooltip
  if User.One.Command = '' then User.One.Command := User.One.Name;
  FileName := Lowercase(User.One.Name);
  if (FileName = 'svchost.exe') and (Port > 0) then Passed := ForwardingsOf(Port);

  if User.One.Id = 4 then
    SetNames(User, 'windows', 'Windows (System)', '')
  else if FileName = 'com.docker.backend.exe' then
    SetNames(User, 'docker', 'Docker Desktop (' + User.One.Name + ')', 'the container' + AndUses)
  else if (FileName = 'wslrelay.exe') or (FileName = 'wslhost.exe') or (FileName = 'wslservice.exe') then
    SetNames(User, 'wsl', 'WSL2 (' + User.One.Name + ')', 'the program in WSL2' + AndUses)
  else if Locked and (Port <= 0) and (GetArrayLength(Services) = 1) then
    SetNames(User, 'protected', Services[0] + ' (Windows service)', Services[0] + ' no longer uses ' + What)
  else if Locked and (Port <= 0) then
    SetNames(User, 'protected', AsList(Services) + ' (Windows services)', AsList(Services) + ' no longer use ' + What)
  else if GetArrayLength(Services) = 1 then
    SetNames(User, 'service', Services[0] + ' (Windows service)', 'the service ' + Services[0])
  else if GetArrayLength(Services) > 1 then
    SetNames(User, 'service', AsList(Services) + ' (Windows services)', 'the services ' + AsList(Services))
  else if (Description = '') or (CompareText(Description, User.One.Name) = 0) then
    SetNames(User, 'program', User.One.Name, User.One.Name)
  else
    SetNames(User, 'program', Description + ' (' + User.One.Name + ')', Description);
  if (User.Kind = 'program') and (FileName = 'explorer.exe') then
    SetNames(User, 'explorer', User.Name, 'all File Explorer windows');
  if (User.Kind = 'program') and (FileName = 'node.exe') and (FolderOfNode(User.One.Path, Port) <> '') then
    IsN8n(User, FolderOfNode(User.One.Path, Port));

  if (User.Kind <> 'program') and (User.Kind <> 'n8n') then User.Closable := False;
  if not User.Closable and (User.One.Handle <> 0) then
  begin
    CloseHandle(User.One.Handle);
    User.One.Handle := 0;
  end;
  for I := 0 to GetArrayLength(Passed) - 1 do
  begin
    // The one that n8n in WSL2 has itself is not in its way. (On the pages it can belong to another n8n, see IsOwn.)
    if GBusy and (Cfg.Method = MethodWsl) and IsForWsl(Passed[I]) then Continue;
    SetNames(User, 'forwarding', NameOfForwarding(Passed[I]), 'the port forwarding');
    AddUser(Users, User);
  end;
  if GetArrayLength(Passed) = 0 then AddUser(Users, User);
end;

// May Setup close this program after a question? Not Setup itself, not a program of another user who is signed in too, and nothing that Windows cannot do
// without. Without a handle, its number could belong to another program by the time that it is closed.
function MayClose(const One: TProgram): Boolean;
var
  Found, Own: TProcess;
  Critical: BOOL;
begin
  Result := False;
  if (One.Handle = 0) or (One.Id = GetCurrentProcessId) then Exit;
  if not FindProcess(One.Id, Found) or not FindProcess(GetCurrentProcessId, Own) or (Found.Session <> Own.Session) then Exit;
  Critical := False;
  IsProcessCritical(One.Handle, Critical);
  Result := not Critical;
end;

// Adds the program with this process to the list, unless it has ended or is in there already.
procedure AddProcess(var Users: TUsers; const Process, Port: Integer);
var
  User: TUser;
  Found: TProcess;
  Services: TArrayOfString;
  Description: String;
  Locked: Boolean;
  I: Integer;
begin
  if Process = 0 then Exit;
  User.One.Id := MainProcess(Process);
  for I := 0 to GetArrayLength(Users) - 1 do
    if Users[I].One.Id = User.One.Id then Exit;
  if not FindProcess(User.One.Id, Found) or (Found.FileName = '') then Exit;
  User.One.Name := Found.FileName;
  User.One.Parent := ParentOf(User.One.Id);
  if not OpenProgram(User.One) then Exit;
  Services := ServicesOf(User.One.Id, Locked);
  Description := '';
  if User.One.Path <> '' then Description := FileDescription(User.One.Path);
  User.HasWindow := HasWindow(User.One.Id);
  User.Closable := MayClose(User.One);
  AddNamed(Users, User, Description, Services, Locked, Port);
end;

// Test mode: /FAKEUSER="<name>|<path>|<kind>;..." are the programs that have the port or the file. Without it nobody is known. The kind is window, console
// or background (neither of the two), child (like console, and the one before it in the list has started it), service, protected (a service that Windows
// protects), explorer, system (Windows itself), or critical. With |admin behind it, closing it requires administrator rights.
procedure AddPretended(var Users: TUsers; const Port: Integer);
var
  All, Parts, Services: TArrayOfString;
  User: TUser;
  I: Integer;
begin
  All := StringSplit(Switch('FAKEUSER', ''), [';'], stExcludeEmpty);
  for I := 0 to GetArrayLength(All) - 1 do
  begin
    Parts := StringSplit(All[I] + '||', ['|'], stAll);
    User.One.Id := 1234 + 4 * I;
    User.One.Parent := 0;
    if Parts[2] = 'child' then User.One.Parent := User.One.Id - 4;
    User.One.Path := Parts[1];
    User.One.Name := ExtractFileName(Parts[1]);
    User.One.NotAllowed := '';
    if Parts[3] = 'admin' then User.One.NotAllowed := AsSentence(SysErrorMessage(5));
    User.HasWindow := Parts[2] = 'window';
    User.NoConsole := Parts[2] = 'background';
    User.Closable := Parts[2] <> 'critical';
    SetArrayLength(Services, 0);
    if (Parts[2] = 'service') or (Parts[2] = 'protected') then Services := [Parts[0]];
    if Parts[2] = 'system' then
    begin
      User.One.Id := 4;
      User.One.Name := 'System';
    end;
    AddNamed(Users, User, Parts[0], Services, Parts[2] = 'protected', Port);
  end;
end;

// ---------------------------------------------------------------------------
// Who uses a port
//
// Docker Desktop and WSL2 each have one program for the ports of all containers and distributions. Which one it is, port-user.ps1 asks Docker or Linux. That
// can take seconds, so it runs in the background, one at a time, and its answers are kept until ForgetAnswers.
// ---------------------------------------------------------------------------

type
  TAnswer = record
    Key: String;                  // what was asked: the port, docker or wsl, and the process that has the port
    Names: String;                // the names, with ; between them, or ''
  end;

var
  GAnswers: array of TAnswer;
  GAsk: THelper;                  // port-user.ps1, while it runs
  GAskedKey: String;              // what it was asked, or ''

function PortUserFile: String;
begin
  Result := ExpandConstant('{tmp}\port-user.ini');
end;

// Ends the script when it runs. What it was asked is asked again when somebody wants to know it.
procedure StopAsking;
begin
  EndHelper(GAsk);
  GAskedKey := '';
end;

// The next time, Docker and Linux are asked again.
procedure ForgetAnswers;
begin
  StopAsking;
  SetArrayLength(GAnswers, 0);
end;

// Test mode: /FAKEPORTUSER=web is what the script finds out, and /FAKEPORTUSERMSG="<error>" is why it did not.
procedure StartAsking(const Port: Integer; const Kind, Key: String);
var
  Params, Problem: String;
begin
  StopAsking;
  DeleteFile(PortUserFile);
  Params := '-Port ' + IntToStr(Port) + ' -Of ' + Kind + ' -Answer ' + Q(PortUserFile);
  GAskedKey := Key;
  if GDryRun then
  begin
    LogLine('(dry run) would run: ' + BackgroundExe + ' ' + PsParams('port-user.ps1', Params));
    SetIniString('port', 'names', Switch('FAKEPORTUSER', ''), PortUserFile);
    SetIniString('port', 'problem', Switch('FAKEPORTUSERMSG', ''), PortUserFile);
    Exit;
  end;
  UnpackScript('common.ps1');
  Problem := StartHelper('port-user.ps1', Params, GAsk);
  if Problem <> '' then SetIniString('port', 'problem', Problem, PortUserFile);
end;

// Keeps the answer of the script, when it has ended.
procedure TakeAnswer;
var
  Port, Kind, Id, Problem: String;
  Code: DWORD;
  N: Integer;
begin
  if (GAskedKey = '') or HelperRuns(GAsk) then Exit;
  N := GetArrayLength(GAnswers);
  SetArrayLength(GAnswers, N + 1);
  GAnswers[N].Key := GAskedKey;
  GAnswers[N].Names := GetIniString('port', 'names', '', PortUserFile);
  Problem := GetIniString('port', 'problem', '', PortUserFile);
  if not FileExists(PortUserFile) then
  begin
    Code := 0;
    GetExitCodeProcess(GAsk.Process, Code);
    Problem := 'port-user.ps1 failed with exit code ' + IntToStr(Code) + '.';
  end;
  if Problem <> '' then
  begin
    SplitOnce(GAskedKey, '|', Port, Kind);
    SplitOnce(Kind, '|', Kind, Id);
    if Kind = 'docker' then Kind := 'container' else Kind := 'Linux distribution';
    FileLog('Warning: The ' + Kind + ' that uses port ' + Port + ' could not be determined. ' + Labeled(Problem));
  end;
  StopAsking;
end;

// Adds the containers or the distribution behind this program of Docker Desktop or WSL2. Waits: they are not known yet, and then it is the program.
procedure AddBehind(var Users: TUsers; const Found: TUser; const Port: Integer; var Waits: Boolean);
var
  Names: TArrayOfString;
  User: TUser;
  Key, Dir: String;
  I, N: Integer;
begin
  Key := IntToStr(Port) + '|' + Found.Kind + '|' + IntToStr(Found.One.Id);
  N := -1;
  for I := 0 to GetArrayLength(GAnswers) - 1 do
    if GAnswers[I].Key = Key then N := I;
  if N >= 0 then
    Names := StringSplit(GAnswers[N].Names, [';'], stExcludeEmpty)
  else
  begin
    if Pos(IntToStr(Port) + '|', GAskedKey) <> 1 then StartAsking(Port, Found.Kind, Key);          // (Docker and WSL2 can both have the port: one after the other)
    Waits := True;
  end;
  if GetArrayLength(Names) = 0 then AddUser(Users, Found);
  for I := 0 to GetArrayLength(Names) - 1 do
  begin
    User := Found;
    if Found.Kind = 'wsl' then
      SetNames(User, 'distribution', Names[I] + ' (WSL2)', 'the program in ' + Names[I] + ' that uses the port')
    else
    begin
      SetNames(User, 'container', Names[I] + ' (Docker container)', 'the container ' + Names[I]);
      User.Container := Names[I];
      User.Closable := True;
      Dir := FolderOfContainer(Names[I]);
      if Dir <> '' then IsN8n(User, Dir);
    end;
    AddUser(Users, User);
  end;
end;

// Who had this port at the last look (see LookAtPorts), as far as Setup knows it now. Waits: Docker or Linux is still being asked for a name.
function UsersNow(const Port: Integer; var Waits: Boolean): TUsers;
var
  Ids: TArrayOfString;
  Found: TUsers;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  Waits := False;
  TakeAnswer;
  if GDryRun then
    AddPretended(Found, Port)
  else
  begin
    Ids := StringSplit(ListenersOn(Port), ['|'], stExcludeEmpty);
    for I := 0 to GetArrayLength(Ids) - 1 do
      AddProcess(Found, StrToInt(Ids[I]), Port);
  end;
  for I := 0 to GetArrayLength(Found) - 1 do
    if (Found[I].Kind = 'docker') or (Found[I].Kind = 'wsl') then
      AddBehind(Result, Found[I], Port, Waits)
    else
      AddUser(Result, Found[I]);
end;

// Who uses this port now. It waits for the names.
function UsersOfPort(const Port: Integer): TUsers;
var
  Waits: Boolean;
begin
  repeat
    LookAtPorts;
    Result := UsersNow(Port, Waits);
    if Waits then
    begin
      ForgetUsers(Result);
      WaitForHelper(GAsk);
    end;
  until not Waits;
end;

// ---------------------------------------------------------------------------
// Who uses a file
//
// When a folder cannot be renamed or deleted, Windows does not say which file in it is in use. So Setup tries all of them, and asks the Restart Manager of
// Windows who has them.
// ---------------------------------------------------------------------------

type
  // A folder or a file that Setup needs, and what others use of it.
  TPlace = record
    Path: String;
    Files: TArrayOfString;             // the files in it that somebody has open, or it is the file itself
    Parts: TArrayOfString;             // its program files. A program that has loaded one does not have it open any more, but it cannot be deleted
    Ids: TArrayOfString;               // the process IDs of the programs that use one of all these
  end;
  TPlaces = array of TPlace;

// What Windows says when somebody uses a file. TryAgain tries it again after these errors too.
function InUseErrors: TArrayOfString;
begin
  Result := [SysErrorMessage(5), SysErrorMessage(32), SysErrorMessage(33), ByAnother];
end;

// Did this not work because somebody uses a file?
function SaysInUse(const Problem: String): Boolean;
var
  Errors: TArrayOfString;
  I: Integer;
begin
  Result := False;
  Errors := InUseErrors;
  for I := 0 to GetArrayLength(Errors) - 1 do
    if Pos(Errors[I], Problem) > 0 then Result := True;
end;

// Writes these texts into memory, behind a list of their places there. That is how Windows wants a list of texts.
function ListInMemory(const Texts: TArrayOfString): Longint;
var
  Size: DWORD;
  Place: Longint;
  I: Integer;
begin
  Size := 4 * GetArrayLength(Texts);
  for I := 0 to GetArrayLength(Texts) - 1 do Size := Size + 2 * (Length(Texts[I]) + 1);
  Result := NewMemory(Size);
  Place := Result + 4 * GetArrayLength(Texts);
  for I := 0 to GetArrayLength(Texts) - 1 do
  begin
    WriteNumber(Result + 4 * I, Place, 4);
    WriteLetters(Place, Texts[I], 2 * (Length(Texts[I]) + 1));         // with the 0 at its end
    Place := Place + 2 * (Length(Texts[I]) + 1);
  end;
end;

// Tells the Restart Manager which files it is about. Returns 0 or an error code of Windows. All files go to it at once: that is much faster than one after the
// other.
function RegisterFiles(const Session: DWORD; const Files: TArrayOfString): DWORD;
var
  Names: Longint;
begin
  Result := 0;
  if GetArrayLength(Files) = 0 then Exit;
  Names := ListInMemory(Files);
  Result := RmRegisterResources(Session, GetArrayLength(Files), Names, 0, 0, 0, 0);
  LocalFree(Names);
end;

// The process IDs of the programs that use one of these files, as far as the Restart Manager can say it.
// (The place of the number is that of RM_PROCESS_INFO in restartmanager.h.)
function ProgramsWith(const Files: TArrayOfString): TArrayOfString;
var
  Session, Code, Reasons: DWORD;
  Needed, Count: UINT;
  Key, Id: String;
  Usual, Long: TArrayOfString;
  Memory: Longint;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  if GetArrayLength(Files) = 0 then Exit;
  for I := 0 to GetArrayLength(Files) - 1 do
    if Length(Files[I]) < 260 then AddTo(Usual, Files[I]) else AddTo(Long, WithLongPathMark(Files[I]));
  SetLength(Key, 33);                                                  // CCH_RM_SESSION_KEY, and a 0 at the end
  Code := RmStartSession(Session, 0, Key);
  if Code = 0 then
  begin
    Code := RegisterFiles(Session, Long);                              // apart from the others, so that an error costs only these
    if Code <> 0 then FileLog('Warning: Files with a long path could not be checked. ' + Labeled(SysErrorMessage(Code)));
    Code := RegisterFiles(Session, Usual);
    Memory := 0;
    Count := 0;
    if Code = 0 then
      repeat
        Code := RmGetList(Session, Needed, Count, Memory, Reasons);
        if Code <> 234 then Break;                                     // ERROR_MORE_DATA. The list can grow meanwhile
        if Memory <> 0 then LocalFree(Memory);
        Count := Needed;
        Memory := NewMemory(668 * Count);
      until False;
    if Code = 0 then
      for I := 1 to Count do
      begin
        Id := IntToStr(MainProcess(NumberAt(Memory + 668 * (I - 1))));
        if Pos('|' + Id + '|', '|' + StringJoin('|', Result) + '|') = 0 then AddTo(Result, Id);
      end;
    if Memory <> 0 then LocalFree(Memory);
    RmEndSession(Session);
  end;
  if Code <> 0 then FileLog('Warning: The programs that use the files could not be determined. ' + Labeled(SysErrorMessage(Code)));
end;

// Notes a file when somebody has it open, for whatever. (Even one that is only read keeps Windows from renaming the folder that it is in.)
procedure TryFile(const Path: String; var Place: TPlace);
var
  F: THandle;
  Kind: String;
begin
  F := CreateFile(Path, $10000, 0, 0, 3, $200000, 0);                    // DELETE, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT
  if (F = NoHandle) and (DLLGetLastError = 32) then
  begin
    AddTo(Place.Files, WithoutLongPathMark(Path));
    Exit;
  end;
  if F <> NoHandle then CloseHandle(F);
  Kind := Lowercase(ExtractFileExt(Path));
  if (Kind = '.exe') or (Kind = '.dll') or (Kind = '.node') then AddTo(Place.Parts, WithoutLongPathMark(Path));
end;

// Tries everything in a folder. From and Share say which part of the bar this folder is. A link is not followed.
procedure LookThrough(const Dir: String; const From, Share: Extended; var Place: TPlace);
var
  Found: TFindRec;
  Folders: TStringList;
  Path: String;
  I: Integer;
begin
  Folders := TStringList.Create;
  try
    if FindFirst(Dir + '\*', Found) then
      try
        repeat
          Path := Dir + '\' + Found.Name;
          if (Found.Name = '.') or (Found.Name = '..') then Continue;
          if HeldInTest(Path) <> '' then
            AddTo(Place.Files, WithoutLongPathMark(Path))
          else if Found.Attributes and FolderOrLink = FILE_ATTRIBUTE_DIRECTORY then
            Folders.Add(Path)
          else if Found.Attributes and FolderOrLink = 0 then
            TryFile(Path, Place);
          ShowFile(Path, From);
        until not FindNext(Found);
      finally
        FindClose(Found);
      end;
    for I := 0 to Folders.Count - 1 do
      LookThrough(Folders[I], From + Share * I / Folders.Count, Share / Folders.Count, Place);
  finally
    Folders.Free;
  end;
end;

// The status line of the window, to show it again after something else. (The uninstaller moves the dots behind it, so there can be only one of them now.)
function StatusText: String;
begin
  if IsUninstaller then Result := UninstallProgressForm.StatusLabel.Caption else Result := WizardForm.StatusLabel.Caption;
  if not IsUninstaller or (Copy(Result, Length(Result), 1) <> '.') then Exit;
  while Copy(Result, Length(Result), 1) = '.' do SetLength(Result, Length(Result) - 1);
  Result := Result + '...';
end;

// Looks through these folders and files for what others use now. It shows the file that it is at, and how far it has got.
function PlacesInUse(const Paths: TArrayOfString): TPlaces;
var
  Status: TNewStaticText;
  Before: String;
  All: TArrayOfString;
  I, J, N: Integer;
begin
  LogLine('Checking which program is using the files...');
  if IsUninstaller then
    Status := UninstallProgressForm.StatusLabel
  else
  begin
    Status := WizardForm.StatusLabel;
    GFileLabel := WizardForm.FilenameLabel;
    GFileBar := WizardForm.ProgressGauge;
  end;
  Before := StatusText;
  Status.Caption := 'Checking which program is using the files...';
  N := GetArrayLength(Paths);
  SetArrayLength(Result, N);
  for I := 0 to N - 1 do
  begin
    Result[I].Path := Paths[I];
    if Paths[I] = '' then Continue;
    if HeldInTest(Paths[I]) <> '' then
      AddTo(Result[I].Files, Paths[I])
    else if IsPlainFolder(Paths[I]) then
      LookThrough(WithLongPathMark(Paths[I]), 1.0 * I / N, 1.0 / N, Result[I])
    else if FileExists(Paths[I]) then
      TryFile(WithLongPathMark(Paths[I]), Result[I]);
    if GDryRun then Continue;
    All := Result[I].Files;
    for J := 0 to GetArrayLength(Result[I].Parts) - 1 do AddTo(All, Result[I].Parts[J]);
    Result[I].Ids := ProgramsWith(All);
  end;
  GFileBar.Position := GFileBar.Max;
  GFileLabel.Caption := '';
  Status.Caption := Before;
end;

// All files that somebody has open, from all places.
function OpenFiles(const Places: TPlaces): TArrayOfString;
var
  I, J: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Places) - 1 do
    for J := 0 to GetArrayLength(Places[I].Files) - 1 do AddTo(Result, Places[I].Files[J]);
end;

// Is it only this one file, and everybody who is in the way uses that one?
function IsOneFile(const Places: TPlaces): Boolean;
var
  Files, Ids: TArrayOfString;
  I, J: Integer;
begin
  Files := OpenFiles(Places);
  Result := False;
  if GetArrayLength(Files) <> 1 then Exit;
  Result := FileExists(Files[0]);
  if GDryRun or not Result then Exit;
  Ids := ProgramsWith(Files);
  for I := 0 to GetArrayLength(Places) - 1 do
    for J := 0 to GetArrayLength(Places[I].Ids) - 1 do
      if Pos('|' + Places[I].Ids[J] + '|', '|' + StringJoin('|', Ids) + '|') = 0 then Result := False;
end;

// Who uses something in these places. Kind is OneFile or SeveralFiles.
function UsersOfPlaces(const Places: TPlaces; const Kind: Integer): TUsers;
var
  I, J: Integer;
begin
  SetArrayLength(Result, 0);
  if GDryRun and (GetArrayLength(OpenFiles(Places)) > 0) then AddPretended(Result, Kind);
  for I := 0 to GetArrayLength(Places) - 1 do
    for J := 0 to GetArrayLength(Places[I].Ids) - 1 do AddProcess(Result, StrToInt(Places[I].Ids[J]), Kind);
end;

// The ones in this list that have one of these process IDs. (In test mode all of them use every file.)
function UsersWith(const Users: TUsers; const Ids: TArrayOfString): TUsers;
var
  I: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Users) - 1 do
    if GDryRun or (Pos('|' + IntToStr(Users[I].One.Id) + '|', '|' + StringJoin('|', Ids) + '|') > 0) then AddUser(Result, Users[I]);
end;

function UsersOfFile(const Users: TUsers; const Path: String): TUsers;
var
  Ids: TArrayOfString;
begin
  if not GDryRun then Ids := ProgramsWith([Path]);
  Result := UsersWith(Users, Ids);
end;

// ---------------------------------------------------------------------------
// What the texts say about them
// ---------------------------------------------------------------------------

// Is one before this one in the list called the same? Then a text does not name it again.
function NamedBefore(const Users: TUsers; const Place: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Place - 1 do
    if (Users[I].Name = Users[Place].Name) and (Users[I].What = Users[Place].What) then Result := True;
end;

// Their names: "Skype (Skype.exe)", or with Short: "Skype", "the container web".
function NamesOf(const Users: TUsers; const Short: Boolean): TArrayOfString;
var
  I: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Users) - 1 do
    if NamedBefore(Users, I) then Continue
    else if Short then AddTo(Result, Users[I].What)
    else AddTo(Result, Users[I].Name);
end;

// " by Skype (Skype.exe) and Python (python.exe)", or '' when nobody is known.
function InWords(const Users: TUsers): String;
begin
  Result := AsList(NamesOf(Users, False));
  if Result <> '' then Result := ' by ' + Result;
end;

// "Port 5678 is already in use by Skype (Skype.exe)."
function PortInUse(const Port: Integer; const Users: TUsers): String;
begin
  Result := 'Port ' + IntToStr(Port) + ' is already in use' + InWords(Users) + '.';
end;

// "Files in C:\n8n\node_modules are in use by Skype (Skype.exe).", or when it is only one file: "C:\n8n\.env is in use by Skype (Skype.exe)."
function FilesInUse(const Places: TPlaces; const Users: TUsers; const Kind: Integer): String;
var
  Files, Where: TArrayOfString;
  I: Integer;
begin
  Files := OpenFiles(Places);
  for I := 0 to GetArrayLength(Places) - 1 do
    if (GetArrayLength(Places[I].Ids) > 0) or (GDryRun and (GetArrayLength(Places[I].Files) > 0)) then AddTo(Where, Places[I].Path);
  if Kind = OneFile then Result := Files[0] + ' is in use' else Result := 'Files in ' + AsList(Where) + ' are in use';
  Result := Result + InWords(Users) + '.';
end;

// The name of a program with its process ID, for the log: "Skype (Skype.exe, process 1234)"
function WithProcess(const User: TUser): String;
var
  Id: String;
begin
  Id := 'process ' + IntToStr(User.One.Id);
  Result := User.Name + ' (' + Id + ')';
  if Copy(User.Name, Length(User.Name), 1) = ')' then Result := Copy(User.Name, 1, Length(User.Name) - 1) + ', ' + Id + ')';
end;

// The same for all of them, as a list.
function WithProcesses(const Users: TUsers): String;
var
  Names: TArrayOfString;
  I: Integer;
begin
  for I := 0 to GetArrayLength(Users) - 1 do AddTo(Names, WithProcess(Users[I]));
  Result := AsList(Names);
end;

// A line for each process, for a tooltip.
function ProcessesOf(const Users: TUsers): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Users) - 1 do
    AddLine(Result, 'Process ID ' + IntToStr(Users[I].One.Id) + ': ' + Users[I].One.Command);
end;

const
  ToDoIt = 0;                          // the forms of a verb: close
  DoingIt = 1;                         // closing
  IsDone = 2;                          // closed

function VerbFor(const User: TUser; const Form: Integer): String;
var
  Forms: TArrayOfString;
begin
  Forms := ['stop', 'stopping', 'stopped'];
  if (User.Kind = 'program') or (User.Kind = 'explorer') then Forms := ['close', 'closing', 'closed'];
  if User.Kind = 'forwarding' then Forms := ['remove', 'removing', 'removed'];
  if User.Kind = 'protected' then Forms := ['wait until', 'waiting until', 'waited until'];
  Result := Forms[Form];
end;

function Capital(const S: String): String;
begin
  Result := Uppercase(Copy(S, 1, 1)) + Copy(S, 2, Length(S));
end;

// "The container web", but "n8n in C:\n8n-2": the name of a program stays as it is at the start of a sentence too.
function AtStart(const Names: String): String;
begin
  Result := Names;
  if Copy(Names, 1, 4) = 'the ' then Result := Capital(Names);
end;

// "close Skype and Python", "stopping the container web", "close Skype and stop the container web"
function Actions(const Users: TUsers; const Form: Integer): String;
var
  Parts: TArrayOfString;
  Verb, Last: String;
  I: Integer;
begin
  Last := '';
  for I := 0 to GetArrayLength(Users) - 1 do
  begin
    if NamedBefore(Users, I) then Continue;
    Verb := VerbFor(Users[I], Form);
    if Verb = Last then AddTo(Parts, Users[I].What) else AddTo(Parts, Verb + ' ' + Users[I].What);
    Last := Verb;
  end;
  Result := AsList(Parts);
end;

// What the user has to do: "Close Skype". Unknown is that text for when nobody can say who it is.
function CloseIt(const Users: TUsers; const Unknown: String): String;
var
  I: Integer;
begin
  Result := Capital(Actions(Users, ToDoIt));
  if Result = '' then Result := Unknown;
  for I := 0 to GetArrayLength(Users) - 1 do
    if Users[I].Kind = 'windows' then Result := Unknown;
end;

// "Skype could not be closed", "The container web was not stopped", "Skype and Python were not closed". One and More are the words in the middle, for one
// and for more than one.
function NotClosed(const Users: TUsers; const One, More: String): String;
var
  Names: TArrayOfString;
  Verb: String;
  I: Integer;
begin
  Verb := VerbFor(Users[0], IsDone);
  for I := 1 to GetArrayLength(Users) - 1 do
    if VerbFor(Users[I], IsDone) <> Verb then Verb := 'closed';        // some programs, and an n8n
  Names := NamesOf(Users, True);
  Result := AtStart(AsList(Names)) + One + Verb;
  if GetArrayLength(Names) > 1 then Result := AtStart(AsList(Names)) + More + Verb;
end;

// The line in the log about one that is gone.
function GoneLine(const User: TUser): String;
begin
  Result := AtStart(User.What);
  if User.Kind = 'program' then Result := WithProcess(User);
  Result := Result + ' was ' + VerbFor(User, IsDone) + '.';
end;

// ---------------------------------------------------------------------------
// Closing them
//
// A container is stopped by Docker. A program with a window gets the same message as from a click on its X, so it can ask about unsaved changes itself. Any
// other one gets a Ctrl+C, and when it does not run in a window of the command line either, only ending it is left. n8n stops in order after a Ctrl+C.
// ---------------------------------------------------------------------------

// A command for RunAsAdmin that sends Ctrl+C to programs, as SendCtrlC does. All are the process IDs of these programs, with commas between them, and Told those
// that get the Ctrl+C: one for each window of the command line. It ends a program that does not run in one. OfN8n are those of n8n: the command waits for them, and
// ends what is still there after the time that n8n gets. Starters are the Command Prompts that have started it. The one that runs Start n8n is closed. Its command
// line is only shown to administrators, so the command finds that out. When PowerShell may not do all this on this computer, the programs are ended without a Ctrl+C.
// The command has no double quotes and no % in it, because it goes through cmd.exe. Its temporary files are where the user cannot change them. It says the same
// thing only once, because Windows may refuse a long one, see RunAsAdmin.
function CtrlCCommand(const All, Told, OfN8n, Starters: String): String;
var
  Seconds: String;
begin
  Seconds := IntToStr(N8nStopSeconds);
  // (What is set for Ctrl+C starts anew in another window, so AttachConsole comes before SetConsoleCtrlHandler.)
  Result := '$ErrorActionPreference = ''Stop''; $env:TMP = $env:TEMP = $env:SystemRoot + ''\Temp''; $out = [Console]::Out; $n8n = @(' + OfN8n + '); ' +
    '$keys = Add-Type -PassThru -Namespace N8n -Name Keys -MemberDefinition (' +
    '''#FreeConsole(); #AttachConsole(uint id); #SetConsoleCtrlHandler(IntPtr handler, bool add); #GenerateConsoleCtrlEvent(uint what, uint group);''' +
    '.Replace(''#'', ''[DllImport(~kernel32~, SetLastError = true)] public static extern bool '').Replace(''~'', [string][char]34)); ' +
    'foreach ($id in ' + Told + ') { [void]$keys::FreeConsole(); ' +
    'if ($keys::AttachConsole($id) -and $keys::SetConsoleCtrlHandler([IntPtr]::Zero, $true) -and $keys::GenerateConsoleCtrlEvent(0, 0)) ' +
    '{ $out.WriteLine(''Ctrl+C was sent to '' + @(''process {0}.'', ''n8n (process {0}).'')[$n8n -contains $id] -f $id) } ' +
    'else { $why = New-Object ComponentModel.Win32Exception ([Runtime.InteropServices.Marshal]::GetLastWin32Error()); ' +
    '$out.WriteLine(''The stop request could not be sent. Ending the process. '' + $why.Message); Stop-Process -Id $id -Force } }; ' +
    '[void]$keys::FreeConsole(); ';
  if OfN8n <> '' then Result := Result +
    'Wait-Process -Id $n8n -Timeout ' + Seconds + ' -ErrorAction SilentlyContinue; ' +
    '$left = @(Get-Process -Id $n8n -ErrorAction SilentlyContinue); ' +
    'if ($left.Count) { $out.WriteLine(''n8n did not stop within ' + Seconds + ' seconds. Ending the process.''); $left | Stop-Process -Force }; ';
  if Starters <> '' then Result := Result +
    'foreach ($id in ' + Starters + ') { try { if ((Get-CimInstance Win32_Process -Filter (''ProcessId = '' + $id)).CommandLine -like ''*start-n8n.cmd*'') ' +
    '{ taskkill /F /T /PID $id | Out-Null } } catch { $out.WriteLine(''Warning: The n8n window could not be closed: '' + $_.Exception.Message) } }; ';
  Result := 'powershell -NoProfile -NonInteractive -Command "' + Result + 'exit 0" || taskkill /F /PID ' + ReplaceAll(All, ',', ' /PID ');
end;

// Adds the Command Prompt that has started this program, when one has. Setup holds on to it, so nobody else gets its process ID.
procedure AddStarter(var Starters: TPrograms; const Id: Integer);
var
  One, Parent: TProcess;
  Starter: TProgram;
begin
  if GDryRun or not FindProcess(Id, One) then Exit;
  if not FindParent(One, Parent) then Exit;
  if CompareText(Parent.FileName, 'cmd.exe') <> 0 then Exit;
  Starter.Id := Parent.Id;
  if OpenProgram(Starter) and (Starter.Handle <> 0) then AddProgram(Starters, Starter);
end;

// The process IDs of these programs, with commas between them.
function IdsOf(const List: TPrograms): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(List) - 1 do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + IntToStr(List[I].Id);
  end;
end;

// The place in this list of the program that has started this one, or -1. When it has no window of its own, both run in the same window of the command line, and a
// Ctrl+C for the first one reaches this one too.
function StarterOf(const Users: TUsers; const Place: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (Users[Place].One.Parent = 0) or Users[Place].HasWindow then Exit;
  for I := 0 to GetArrayLength(Users) - 1 do
    if (Users[I].One.Id = Users[Place].One.Parent) and not Users[I].HasWindow and (Users[I].Container = '') and
       ((Users[I].One.NotAllowed = '') = (Users[Place].One.NotAllowed = '')) then Result := I;
end;

// Has a Ctrl+C reached this program through the one that has started it, or through the one that has started that?
function HasHeard(const Users: TUsers; const Place: Integer): Boolean;
var
  Starter, I: Integer;
begin
  Result := False;
  Starter := Place;
  for I := 1 to GetArrayLength(Users) do
  begin
    Starter := StarterOf(Users, Starter);
    if Starter < 0 then Exit;
    if Users[Starter].Told then Result := True;
  end;
end;

// The commands that close the programs in the list which Setup has no right to close, or end them. Starters gets the Command Prompts that one of them asks for.
function AdminCommands(const Users: TUsers; const EndThem: Boolean; var Starters: TPrograms): TArrayOfString;
var
  Ids, Windows, Told, N8ns: TArrayOfString;
  Id: String;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Users) - 1 do
  begin
    if Users[I].One.NotAllowed = '' then Continue;
    Id := IntToStr(Users[I].One.Id);
    AddTo(Ids, Id);
    if StarterOf(Users, I) >= 0 then Continue;
    if (Users[I].Kind <> 'n8n') and Users[I].HasWindow then
    begin
      AddTo(Windows, Id);
      Continue;
    end;
    AddTo(Told, Id);
    if Users[I].Kind <> 'n8n' then Continue;
    AddTo(N8ns, Id);
    if not EndThem then AddStarter(Starters, Users[I].One.Id);
  end;
  if GetArrayLength(Ids) = 0 then Exit;
  if EndThem then
  begin
    AddTo(Result, 'taskkill /F /PID ' + StringJoin(' /PID ', Ids));
    Exit;
  end;
  if GetArrayLength(Windows) > 0 then AddTo(Result, 'taskkill /PID ' + StringJoin(' /PID ', Windows));
  if GetArrayLength(Told) > 0 then AddTo(Result, CtrlCCommand(StringJoin(',', Told), StringJoin(',', Told), StringJoin(',', N8ns), IdsOf(Starters)));
end;

var
  GStaysOpen: Boolean;                 // test mode: the programs have not ended this time

function IsGone(const User: TUser): Boolean;
begin
  if GDryRun then Result := not GStaysOpen else Result := HasEnded(User.One);
end;

// Waits until these programs have ended, or their time is up.
procedure WaitForUsers(const Users: TUsers);
var
  Start: DWORD;
  I, Seconds: Integer;
  Waits: Boolean;
begin
  if GDryRun then Exit;
  Start := GetTickCount;
  repeat
    Waits := False;
    for I := 0 to GetArrayLength(Users) - 1 do
    begin
      Seconds := CloseSeconds;
      if Users[I].Kind = 'n8n' then Seconds := N8nStopSeconds;
      if (Users[I].Container = '') and not IsGone(Users[I]) and (GetTickCount - Start < Seconds * 1000) then Waits := True;
    end;
    if Waits then Pause(100);
  until not Waits;
end;

// Closes a program that Setup has the right to close, or ends it. Returns '' or what went wrong.
function CloseOne(var User: TUser; const EndIt: Boolean): String;
var
  Code: Integer;
begin
  if EndIt then
    Result := EndProgram(User.One)
  else if (User.Kind = 'program') and User.HasWindow then
  begin
    Result := '';
    AllowSetForegroundWindow(User.One.Id);                             // so that its question about changes comes up in front of Setup
    Code := RunTool(ExpandConstant('{sys}\taskkill.exe'), '/PID ' + IntToStr(User.One.Id), '');
    if (Code <> 0) and not HasEnded(User.One) then Result := ErrorOf('taskkill.exe', Code);
  end
  else
  begin
    if User.NoConsole then Result := 'There is no console.' else Result := SendCtrlC(User.One);
    User.Told := Result = '';
    if User.Told then Exit;
    LogLine('The stop request could not be sent. Ending the process. ' + Result);
    Result := EndProgram(User.One);
  end;
end;

// Stops the containers in the list. The ones that are stopped leave it. Returns '' or what Docker said about one that still runs.
function StopContainers(var Users: TUsers): String;
var
  Left: TUsers;
  Params: String;
  I, Code: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Users) - 1 do
  begin
    Code := 1;
    if Users[I].Container <> '' then
    begin
      Params := Users[I].Container;
      if Users[I].Kind = 'n8n' then Params := '-t ' + IntToStr(N8nStopSeconds) + ' ' + Params;
      Code := RunCmd('docker stop ' + Params, '');
      if Code = 0 then LogLine(GoneLine(Users[I])) else Result := ErrorOf('docker', Code);
    end;
    if Code <> 0 then AddUser(Left, Users[I]);
  end;
  Users := Left;
end;

type
  TClosing = record
    Declined: Boolean;                 // the user has answered No to the prompt of Windows, and nothing has been closed
    Failed: Boolean;                   // one of them cannot be closed or ended. Otherwise the ones that are left have not reacted in time
    Error: String;                     // in the words of Windows or of Docker, or ''
  end;

// Closes these programs, or ends them, and waits for them. The ones that are gone leave the list.
function CloseThem(var Users: TUsers; const EndThem: Boolean): TClosing;
var
  Commands: TArrayOfString;
  Starters: TPrograms;
  Left: TUsers;
  Why: String;
  I, Turn, Code: Integer;
begin
  Result.Declined := False;
  Result.Failed := False;
  Result.Error := '';
  Commands := AdminCommands(Users, EndThem, Starters);
  if GetArrayLength(Commands) > 0 then
  begin
    Code := RunAsAdmin(Commands);
    CloseHandles(Starters);
    Result.Declined := Code = AdminDeclined;
    if Result.Declined then Exit;
    Result.Failed := Code <> 0;
    if Result.Failed then Result.Error := ErrorOf('cmd.exe', Code);
  end;
  Why := StopContainers(Users);
  if Why <> '' then Result.Error := Why;
  for I := 0 to GetArrayLength(Users) - 1 do Users[I].Told := False;
  for Turn := 1 to 2 do                                                // first the programs that have started others in the list
    for I := 0 to GetArrayLength(Users) - 1 do
    begin
      if (Users[I].Container <> '') or (Users[I].One.NotAllowed <> '') or ((StarterOf(Users, I) < 0) <> (Turn = 1)) then Continue;
      if not EndThem and HasHeard(Users, I) then Continue;
      Why := CloseOne(Users[I], EndThem);
      if Why <> '' then Result.Error := Why;
      if EndThem and (Why <> '') then Result.Failed := True;
    end;

  GStaysOpen := (GetArrayLength(Users) > 0) and (NextFake('FAKECLOSE') = 'no');
  if Result.Error = '' then WaitForUsers(Users);
  for I := 0 to GetArrayLength(Users) - 1 do
  begin
    // n8n has had its time. (With administrator rights, the command has ended it already.)
    if (Users[I].Kind = 'n8n') and (Users[I].Container = '') and (Users[I].One.NotAllowed = '') and not IsGone(Users[I]) then
    begin
      LogLine('n8n did not stop within ' + IntToStr(N8nStopSeconds) + ' seconds. Ending the process.');
      Why := EndProgram(Users[I].One);
      GStaysOpen := False;
      if Why = '' then WaitForEnd(Users[I].One.Handle, N8nStopSeconds * 1000);
      if Why <> '' then Result.Error := Why;
      if Why <> '' then Result.Failed := True;
    end;
    if (Users[I].Container <> '') or not IsGone(Users[I]) then
    begin
      AddUser(Left, Users[I]);
      Continue;
    end;
    LogLine(GoneLine(Users[I]));
    if (Users[I].Kind = 'n8n') and (Users[I].One.NotAllowed = '') then CloseStartWindow(Users[I].Folder);
    if Users[I].One.Handle <> 0 then CloseHandle(Users[I].One.Handle);
  end;
  Users := Left;
end;

// What to do about the ones that are left: 0 is to try again, 1 to end them, and 2 to give up.
function AskAboutLeft(const Users: TUsers; const Closing: TClosing; const Ended: Boolean): Integer;
var
  Containers: TUsers;
  State, ToDo: String;
  I: Integer;
begin
  Result := 2;
  for I := 0 to GetArrayLength(Users) - 1 do
    if Users[I].Container <> '' then AddUser(Containers, Users[I]);
  if Closing.Declined then
  begin
    State := NotClosed(Users, ' was not ', ' were not ') + ' because administrator rights were not granted.';
    if AskTryAgain(State, 'Click Try again, then click Yes when Windows prompts for permission.', '') then Result := 0;
  end
  else if GetArrayLength(Containers) > 0 then
  begin
    State := NotClosed(Containers, ' could not be ', ' could not be ') + '.';
    if AskTryAgain(State, CloseIt(Containers, '') + ', then click Try again.', Closing.Error) then Result := 0;
  end
  else if Closing.Failed or Ended then
  begin
    State := NotClosed(Users, ' could not be ', ' could not be ') + '.';
    if AskTryAgain(State, CloseIt(Users, '') + ', then click Try again.', Closing.Error) then Result := 0;
  end
  else
  begin
    State := AsList(NamesOf(Users, False)) + ' is still running.';
    if GetArrayLength(NamesOf(Users, False)) > 1 then State := AsList(NamesOf(Users, False)) + ' are still running.';
    ToDo := 'Save your changes and ' + Actions(Users, ToDoIt) + ', then click Try again. End task closes ' + AsList(NamesOf(Users, True)) +
      ' without saving changes.';
    Result := AskWithButtons(mbError, MB_YESNOCANCEL, ErrorMessage(State, ToDo, Closing.Error), ['Try again', 'End task', 'Cancel'], 2);
  end;
end;

// Asks whether Setup may close all of these programs, and closes them. State is the first line of the question: what is in the way of what. True: they are
// gone, and the caller looks again. False without a question: nobody is there to answer it, nobody is known, or Setup cannot close one of them.
// Test mode: /FAKECLOSE="no|no|" is whether they have ended, each time that Setup has waited for them. The empty one and all that follow: they have.
function CloseUsers(const State: String; var Users: TUsers): Boolean;
var
  Question, Doing, Before: String;
  ByAdmin: TUsers;
  Closing: TClosing;
  I, Answer: Integer;
  HasProgram, Asks: Boolean;
begin
  Result := False;
  HasProgram := False;
  if not SomebodyIsThere or (GetArrayLength(Users) = 0) then Exit;
  for I := 0 to GetArrayLength(Users) - 1 do
  begin
    if not Users[I].Closable then Exit;
    if Users[I].Kind = 'program' then HasProgram := True;
    if Users[I].One.NotAllowed <> '' then AddUser(ByAdmin, Users[I]);
  end;
  if (GetArrayLength(ByAdmin) > 0) and not CanBeAdmin then Exit;
  Question := State + #13#10#13#10;
  if HasProgram then Question := Question + 'Unsaved changes may be lost.' + #13#10#13#10;
  if GetArrayLength(ByAdmin) > 0 then Question := Question + Capital(Actions(ByAdmin, DoingIt)) + ' requires administrator rights.' + #13#10#13#10;
  if not AskYesNo(Question + 'Do you want to ' + Actions(Users, ToDoIt) + '?', False) then Exit;

  // On a page of the wizard, what somebody clicks or types meanwhile does not count.
  Asks := GWizardReady and not GBusy and not GAsking;
  if Asks then
  begin
    GAsking := True;
    ShowBusyPointer(True);
  end
  else Before := StatusText;
  try
    Answer := 0;
    repeat
      Doing := Capital(Actions(Users, DoingIt)) + '...';
      if Asks then LogStep(Doing) else UninstallStep(Doing, '');
      Closing := CloseThem(Users, Answer = 1);
      Result := GetArrayLength(Users) = 0;
      if not Result then Answer := AskAboutLeft(Users, Closing, Answer = 1);
    until Result or (Answer = 2);
    if not Asks then UninstallStep(Before, '');
  finally
    if Asks then
    begin
      GAsking := False;
      ShowBusyPointer(False);
    end;
  end;
end;

// ---------------------------------------------------------------------------
// A step that cannot be done because a file is in use
// ---------------------------------------------------------------------------

// Writes into the log who uses which file: the first five, as many as a message names. When it is a program file that is in use, it is the folder.
procedure LogUsersOf(const Places: TPlaces; const Users: TUsers);
var
  Some: TUsers;
  I, J, Files: Integer;
  Named: Boolean;
begin
  if GetArrayLength(Users) = 0 then Exit;
  Files := 0;
  for I := 0 to GetArrayLength(Places) - 1 do
  begin
    Named := False;
    for J := 0 to GetArrayLength(Places[I].Files) - 1 do
    begin
      Files := Files + 1;
      if Files > 5 then Break;
      Some := UsersOfFile(Users, Places[I].Files[J]);
      if GetArrayLength(Some) = 0 then Continue;
      LogLine('In use by ' + WithProcesses(Some) + ': ' + Places[I].Files[J]);
      Named := True;
    end;
    if Named or (GetArrayLength(Places[I].Ids) = 0) then Continue;
    Some := UsersWith(Users, Places[I].Ids);
    if GetArrayLength(Some) > 0 then LogLine('In use by ' + WithProcesses(Some) + ': ' + Places[I].Path);
  end;
end;

// Puts the names into an error message, in the place of what Windows says about these files.
procedure NameInError(var Problem: String; const Files: TArrayOfString; const Users: TUsers);
var
  Some: TUsers;
  Errors: TArrayOfString;
  I, J: Integer;
begin
  Errors := InUseErrors;
  for I := 0 to GetArrayLength(Files) - 1 do
  begin
    if Pos(Files[I] + #13#10, Problem) = 0 then Continue;
    Some := UsersOfFile(Users, Files[I]);
    if GetArrayLength(Some) = 0 then Continue;
    for J := 0 to GetArrayLength(Errors) - 1 do
      Problem := ReplaceAll(Problem, Files[I] + #13#10 + Errors[J], Files[I] + #13#10 + 'In use' + InWords(Some) + '.');
  end;
end;

// A step could not be done. When the reason is that somebody uses one of these files or folders, this finds out who it is, asks whether Setup may close it,
// and says otherwise what the user can do. True: the step should run again.
// State is the first line of the message about the step, and Problem its error message, which gets the names. ToDo is what the message says today that the
// user can do, or '', and gets the names when it returns False. Asks: when the program stays open, there is a box with the button Try again. (The steps
// without it go on, and say at the end what could not be deleted.)
// Test mode: /FAKEHELD= are the files that are in use, and /FAKEUSER= the programs that use them.
function InUseTryAgain(const State: String; const Paths: TArrayOfString; const Asks: Boolean; var ToDo, Problem: String): Boolean;
var
  Places: TPlaces;
  Users: TUsers;
  DoThis: String;
  I, Kind: Integer;
begin
  Result := False;
  if not SaysInUse(Problem) then Exit;
  Places := PlacesInUse(Paths);
  Kind := SeveralFiles;
  if IsOneFile(Places) then Kind := OneFile;
  Users := UsersOfPlaces(Places, Kind);
  LogUsersOf(Places, Users);
  if GetArrayLength(Users) > 0 then Problem := ReplaceAll(Problem, ByAnother, 'in use' + InWords(Users));
  for I := 0 to GetArrayLength(Places) - 1 do
    if not Asks then
    begin
      NameInError(Problem, Places[I].Files, Users);
      NameInError(Problem, Places[I].Parts, Users);
    end;

  Result := CloseUsers(FilesInUse(Places, Users, Kind), Users);
  if Result then
    GHeldIsFree := True
  else
  begin
    DoThis := ToDo;
    if (DoThis = '') and (GetArrayLength(Paths) = 1) and FileExists(Paths[0]) then DoThis := CloseFile;
    if DoThis = '' then DoThis := CloseFolder;
    DoThis := CloseIt(Users, Copy(DoThis, 1, Pos(RunAgain, DoThis) - 1));
    if Asks and SomebodyIsThere then Result := AskTryAgain(State, DoThis + ', then click Try again.', Problem);
    if not Result then ToDo := DoThis + RunAgain;
  end;
  GHeldLooks := GHeldLooks + 1;
  ForgetUsers(Users);
end;

// Why this file cannot be read now, in the words of Windows, or ''.
function CannotRead(const Path: String): String;
var
  F: THandle;
begin
  Result := '';
  if HeldInTest(Path) <> '' then
  begin
    Result := SysErrorMessage(32);
    Exit;
  end;
  F := CreateFile(Path, ReadIt, 1, 0, 3, 0, 0);                        // others may only read it meanwhile, as with LoadStringFromFile
  if F = NoHandle then Result := SysErrorMessage(DLLGetLastError) else CloseHandle(F);
end;

// Reads a file that Setup cannot do without. Returns '' or the message about it. What says which file it is: "The settings file".
function ReadNeededFile(const What, Path: String; var Text: AnsiString): String;
var
  State, ToDo, Problem: String;
  IsRead: Boolean;
begin
  Result := '';
  State := What + ' could not be read: ' + Path;
  ToDo := CloseFile;
  repeat
    Problem := CannotRead(Path);
    IsRead := (Problem = '') and LoadStringFromFile(Path, Text);
    if not IsRead and (Problem = '') then Problem := CannotRead(Path);                 // somebody has opened it just now
  until IsRead or not InUseTryAgain(State, [Path], True, ToDo, Problem);
  if not IsRead then Result := ErrorMessage(State, ToDo, Problem);
end;
