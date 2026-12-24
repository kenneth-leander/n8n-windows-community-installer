// ---------------------------------------------------------------------------
// detect.iss - what is available on this computer
// ---------------------------------------------------------------------------

type
  // What this computer can have. With an answer that Windows does not give ('' or 0) nothing is greyed out.
  TSystem = record
    Wsl: String;                // the version of WSL. inbox: the one that is a part of Windows, which has no version number. missing: there is none
    Platform: String;           // yes or no: the Windows feature "Virtual Machine Platform", which WSL2 needs
    Virtualization: String;     // yes or no
    Slat: String;               // yes or no: Second Level Address Translation, a feature of the processor
    Server: Boolean;
    Build: Integer;             // of Windows
    Memory: Integer;            // GB
  end;

const
  // https://docs.docker.com/desktop/setup/install/windows-install/
  DesktopNeedsWsl = '2.1.5';
  DesktopNeedsMemory = 8;
  // https://learn.microsoft.com/windows/wsl/install
  WslNeedsBuild = 19041;

function GetPhysicallyInstalledSystemMemory(var KB: Int64): BOOL;
  external 'GetPhysicallyInstalledSystemMemory@kernel32.dll stdcall';

var
  GDetected: Boolean;
  GSystem: TSystem;
  GDesktopIsNew: Boolean;     // Setup has just installed Docker Desktop (only the dry run needs this)
  GCannotSwitch: Boolean;     // this Docker Desktop has no command that switches it to Linux containers
  GDesktopUpdated: Boolean;   // Setup has updated Docker Desktop
  GDesktopSize: Int64;        // of its download, in bytes. 0 when it is not known

  GDockerState: String;       // ready, windows, nocompose, stopped, timeout, failed, missing, or error when the check itself did not work
  GDockerVersion: String;
  GComposeVersion: String;    // of Docker Compose, a part of Docker with a version of its own
  GDockerDetail: String;      // in words: Docker's message, or why the check did not work ('' when there is nothing to add)

  GWslProblem: String;        // when there is no distribution: none, missing (WSL itself), timeout, failed, or error when the check did not work
  GWslDetail: String;         // in words: the message of WSL, or why the check did not work
  GWslCount: Integer;
  GWslName: array of String;
  GWslVersion: array of String;
  GWslState: array of String;
  GWslUpdated: Boolean;       // Setup has updated WSL
  GDockerInWsl: Boolean;      // Docker Desktop runs in WSL2
  GWslAwake: Boolean;         // (test mode) it responds now, after /FAKEWSLMSG=timeout

// The first message that the last captured program wrote to its error output, or ''. PowerShell breaks a message into lines.
// With it come the place in the script, which is a line with some under it that start with a +, and more lines with a +.
// And sometimes it wraps its error output in XML, which says nothing.
function FirstError: String;
var
  I, Last: Integer;
  S, Next: String;
begin
  Result := '';
  Last := GetArrayLength(GCaptureErrors) - 1;
  for I := 0 to Last do
  begin
    S := Trim(ReplaceAll(GCaptureErrors[I], #0, ''));
    Next := '';
    if I < Last then
      Next := ReplaceAll(GCaptureErrors[I + 1], #0, '');
    if (S <> '') and (Copy(S, 1, 1) <> '+') and (Copy(Next, 1, 1) <> '+') and (Copy(S, 1, 2) <> '#<') and (Copy(S, 1, 5) <> '<Objs') then
      Result := JoinText(Result, S)
    else if Result <> '' then
      Exit;
  end;
end;

// In words, what a check did that ran but did not give an answer that Setup knows.
function OddAnswer(const Line: String; const Code: Integer): String;
begin
  if FirstError <> '' then
    Result := StartOf(FirstError, 200) + ' (exit code ' + IntToStr(Code) + ')'
  else if Line = '' then
    Result := 'The check returned no result (exit code ' + IntToStr(Code) + ').'
  else
    Result := 'Unexpected result of the check: ' + EndOf(Line, 150) + ' (exit code ' + IntToStr(Code) + ')';
end;

const
  DockerDesktopKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop';

// The folder of Docker Desktop, or '' when it is not installed. Its entry in the list of installed apps names the folder. After that come the
// usual ones: the first is for the current user, the second for all users.
function FindDesktop(var ForAll: Boolean): String;
var
  Places: TArrayOfString;
  Registered: String;
  I: Integer;
begin
  Places := ['', '', ExpandConstant('{localappdata}\Programs\DockerDesktop'), ExpandConstant('{commonpf64}\Docker\Docker')];
  if RegQueryStringValue(HKCU, DockerDesktopKey, 'InstallLocation', Registered) then Places[0] := CutBackslash(Registered);
  if RegQueryStringValue(HKLM64, DockerDesktopKey, 'InstallLocation', Registered) then Places[1] := CutBackslash(Registered);
  for I := 0 to GetArrayLength(Places) - 1 do
  begin
    Result := Places[I];
    ForAll := (I = 1) or (I = 3);
    if (Result <> '') and FileExists(Result + '\Docker Desktop.exe') then Exit;
  end;
  Result := '';
end;

function DockerDesktopFolder: String;
var
  ForAll: Boolean;
begin
  Result := FindDesktop(ForAll);
end;

// Is Docker Desktop installed for all users? Then it takes administrator rights to update it. Test mode: with /FAKEDESKTOP=user, it is not.
function DesktopIsForAll: Boolean;
var
  ForAll: Boolean;
begin
  Result := (FindDesktop(ForAll) <> '') and ForAll;
  if GDryRun and SwitchGiven('FAKEDOCKER') then Result := Switch('FAKEDESKTOP', '') <> 'user';
end;

// Puts the folder of docker.exe on the PATH of Setup, and of the programs that it starts, when it is not there. That can be so with a Docker
// Desktop for the current user. False when there is no docker.exe.
function FindDocker: Boolean;
var
  Exe, Dir: String;
begin
  Exe := FileSearch('docker.exe', GetEnv('PATH'));
  if Exe = '' then
  begin
    Dir := DockerDesktopFolder + '\resources\bin';
    if FileExists(Dir + '\docker.exe') then
    begin
      PutOnPath(Dir);
      Exe := Dir + '\docker.exe';
    end;
  end;
  Result := Exe <> '';
  if Result then FileLog('  docker.exe: ' + Exe);
end;

procedure DetectDocker;
var
  Lines: TArrayOfString;
  Code: Integer;
  Line, Head, Tail: String;
begin
  GDockerState := 'missing';
  GDockerVersion := '';
  GComposeVersion := '';
  GDockerDetail := '';
  FindDocker;
  // Test hook: with /DRYRUN, /FAKEDOCKER=ready|windows|nocompose|stopped|timeout|failed|missing|error pretends to have asked
  // Docker, and /FAKEDOCKERMSG="..." is the message or detail that goes with it.
  if GDryRun and SwitchGiven('FAKEDOCKER') then
  begin
    GDockerState := Switch('FAKEDOCKER', 'missing');
    GDockerVersion := '29.1.0';
    GComposeVersion := '5.8.1';
    GDockerDetail := Switch('FAKEDOCKERMSG', '');
    Exit;
  end;
  UnpackScript('common.ps1');
  Code := RunHelperCapture('docker-probe.ps1', '', Lines);
  Line := FirstNonEmpty(Lines);
  if Code < 0 then
  begin
    GDockerState := 'error';
    GDockerDetail := 'PowerShell could not be started.';
    Exit;
  end;
  SplitOnce(Line, '|', Head, Tail);
  if (Head = 'ready') or (Head = 'windows') or (Head = 'nocompose') then
  begin
    GDockerState := Head;
    SplitOnce(Tail, '|', GDockerVersion, GComposeVersion);
  end
  else if (Head = 'stopped') or (Head = 'timeout') or (Head = 'failed') or (Head = 'error') or (Head = 'missing') then
  begin
    GDockerState := Head;
    GDockerDetail := Tail;
    if (Head = 'missing') and (DockerDesktopFolder <> '') then GDockerDetail := 'installed';     // it has lost its docker.exe
  end
  else
  begin
    // The check ran but did not give an answer we know. Say so, instead of guessing "not installed".
    GDockerState := 'error';
    GDockerDetail := OddAnswer(Line, Code);
  end;
end;

// Is Docker Desktop on this computer? There can also be a docker.exe without it. Test mode: /FAKEDESKTOP=none.
function HasDockerDesktop: Boolean;
begin
  if GDryRun and SwitchGiven('FAKEDOCKER') then
    Result := GDesktopIsNew or ((Switch('FAKEDESKTOP', '') <> 'none') and ((GDockerState <> 'missing') or (GDockerDetail = 'installed')))
  else
    Result := DockerDesktopFolder <> '';
end;

// Is there no Docker at all? Then Setup can install Docker Desktop.
function DesktopIsMissing: Boolean;
begin
  Result := (GDockerState = 'missing') and not HasDockerDesktop;
end;

// The address of the installer of Docker Desktop, always the newest one: https://docs.docker.com/desktop/setup/install/windows-install/
function DesktopDownload: String;
var
  Processor: String;
begin
  Processor := 'amd64';
  if IsArm64 then Processor := 'arm64';
  Result := 'https://desktop.docker.com/win/main/' + Processor + '/Docker%20Desktop%20Installer.exe';
end;

// ---------------------------------------------------------------------------
// Node.js, for an n8n of a user account (npm global install)
//
// A computer can have more than one. The PATH leads to one of them. Node.js' own installer puts one in its folder, for all users, and
// replaces the one that it has put there before. nvm for Windows keeps every version in a folder of its own. n8n needs the line of Node.js
// that this installer settled on (see settings.iss): on an older one npm would install an old n8n.
// ---------------------------------------------------------------------------

type
  TNode = record
    Dir: String;              // its folder, or '' for the one that the PATH leads to
    Version: String;          // like 24.11.0, or '' when it is not there or does not run
    Npm: String;              // the version of its npm. (Only one of the right line is asked for that.)
    Detail: String;           // when it is there but did not run: its message
  end;

const
  NodeFamily = '{47C07A3A-42EF-4213-A85D-8F5A59077C28}';     // the UpgradeCode of Node.js' own installer, the same for every version
  UsualFakeNpm = '11.6.1';                                   // test mode

var
  GNode: TNode;               // the one that the PATH leads to
  GMsiNode: TNode;            // the one from Node.js' own installer. Its folder is known also when there is none yet
  GMsiNodeCode: String;       // the number that Windows Installer knows that one by, or ''
  GNvmDir: String;            // the folder of nvm for Windows, or ''
  GNodes: array of TNode;     // every Node.js that Setup has asked since it looked at this computer
  GNodeBrought: String;       // the version of the Node.js that this run has installed, or ''

  // Test mode: what the computer pretends to have. /FAKENODE=22.22.2 is the Node.js on the PATH ('' for none), or /FAKENODEMSG="..." the
  // message of one that does not run. It is the one from Node.js' own installer, unless /FAKENODEMSI=24.10.0 says another version ('' for
  // none), and with ! behind it that one does not run. /FAKENVM="C:\nvm|22.22.2;24.10.0" is the folder of nvm for Windows and the versions
  // that it has. With /FAKENPM= they have no npm.
  GPretendsNode: Boolean;
  GFakeMsiOnPath: Boolean;    // the PATH leads to the one from Node.js' own installer
  GFakeNode, GFakeNodeSaid, GFakeMsiNode, GFakeNvm, GFakeNpm: String;

function MsiEnumRelatedProducts(Family: String; Reserved, Index: DWORD; Product: String): DWORD;
  external 'MsiEnumRelatedProductsW@msi.dll stdcall delayload';
function MsiGetProductInfo(Product, Name, Value: String; var Size: DWORD): DWORD;
  external 'MsiGetProductInfoW@msi.dll stdcall delayload';

procedure PretendNode;
begin
  if GPretendsNode then Exit;
  GPretendsNode := SwitchGiven('FAKENODE') or SwitchGiven('FAKENODEMSG') or SwitchGiven('FAKENODEMSI') or SwitchGiven('FAKENVM');
  GFakeNode := Switch('FAKENODE', '');
  GFakeNodeSaid := Switch('FAKENODEMSG', '');
  GFakeNpm := Switch('FAKENPM', UsualFakeNpm);
  GFakeNvm := Switch('FAKENVM', '');
  GFakeMsiNode := '';
  if (GFakeNvm = '') and (GFakeNodeSaid = '') then GFakeMsiNode := GFakeNode;
  GFakeMsiNode := Switch('FAKENODEMSI', GFakeMsiNode);
  GFakeMsiOnPath := (GFakeNvm = '') and (GFakeNodeSaid = '') and ((GFakeNode = '') or not SwitchGiven('FAKENODEMSI'));
end;

// What a dry run finds in a folder, or with '' on the PATH.
function PretendedNode(const Dir: String): TNode;
var
  Name, Versions: String;
begin
  Result.Dir := Dir;
  Result.Version := '';
  Result.Npm := '';
  Result.Detail := '';
  if (Dir = '') and not GFakeMsiOnPath then
  begin
    Result.Version := GFakeNode;
    Result.Detail := GFakeNodeSaid;
  end
  else if (Dir = '') or (Dir = GMsiNode.Dir) then
    Result.Version := GFakeMsiNode
  else
  begin
    SplitOnce(GFakeNvm, '|', Name, Versions);
    Name := ExtractFileName(Dir);
    Delete(Name, 1, 1);
    if Pos(';' + Name + ';', ';' + Versions + ';') > 0 then Result.Version := Name;
  end;
  if Copy(Result.Version, Length(Result.Version), 1) = '!' then
  begin
    Result.Version := '';
    Result.Detail := 'node --version failed with exit code 1';
  end;
  if NodeLineOf(Result.Version) = PrivateNodeLine then Result.Npm := GFakeNpm;
end;

// Asks a Node.js for its version, and npm for its own.
function AskNode(const Dir: String): TNode;
var
  Lines: TArrayOfString;
  Code: Integer;
  Node, Npm, V: String;
begin
  Result.Dir := Dir;
  Result.Version := '';
  Result.Npm := '';
  Result.Detail := '';
  Node := 'node';
  Npm := 'npm';
  if Dir <> '' then
  begin
    if not FileExists(Dir + '\node.exe') then Exit;
    Node := Q(Dir + '\node.exe');
    Npm := Q(Dir + '\npm.cmd');
  end;
  // 2>&1 so that what Node.js says when it fails is captured as well. cmd.exe answers 9009 when it finds no such program.
  if not CaptureCmd(Node + ' --version 2>&1', Lines, Code) then
    Result.Detail := 'cmd.exe could not be started.'
  else if (Code <> 0) and (Code <> 9009) then
  begin
    Result.Detail := 'node --version failed with exit code ' + IntToStr(Code);
    if FirstNonEmpty(Lines) <> '' then
      Result.Detail := Result.Detail + ': ' + StartOf(FirstNonEmpty(Lines), 300);
  end
  else if Code = 0 then
  begin
    V := FirstNonEmpty(Lines);
    if NodeLineOf(V) = '' then
      Result.Detail := 'Unexpected output of node --version: ' + StartOf(V, 100)
    else if V[1] = 'v' then
      Result.Version := Copy(V, 2, Length(V))
    else
      Result.Version := V;
  end;
  if NodeLineOf(Result.Version) <> PrivateNodeLine then Exit;
  if not CaptureCmd(Npm + ' --version 2>&1', Lines, Code) then
    Result.Detail := 'cmd.exe could not be started.'
  else if Code = 0 then
    Result.Npm := FirstNonEmpty(Lines)
  else
  begin
    Result.Detail := 'npm --version failed with exit code ' + IntToStr(Code);
    if FirstNonEmpty(Lines) <> '' then
      Result.Detail := Result.Detail + ': ' + StartOf(FirstNonEmpty(Lines), 300);
  end;
end;

// The Node.js in this folder, or with '' the one that the PATH leads to. Each is asked once, until Setup looks at the computer again.
function NodeAt(const Dir: String): TNode;
var
  N: Integer;
begin
  for N := 0 to GetArrayLength(GNodes) - 1 do
    if CompareText(GNodes[N].Dir, Dir) = 0 then
    begin
      Result := GNodes[N];
      Exit;
    end;
  if GPretendsNode then Result := PretendedNode(Dir) else Result := AskNode(Dir);
  N := GetArrayLength(GNodes);
  SetArrayLength(GNodes, N + 1);
  GNodes[N] := Result;
end;

// Asks Windows Installer which Node.js it has put on this computer.
procedure FindMsiNode;
var
  Product, Version: String;
  Size, Index: DWORD;
begin
  GMsiNode.Dir := '';
  GMsiNode.Version := '';
  GMsiNodeCode := '';
  // (The 32-bit Node.js writes its folder in the other part of the registry.)
  if not RegQueryStringValue(HKLM64, 'SOFTWARE\Node.js', 'InstallPath', GMsiNode.Dir) then
    if not RegQueryStringValue(HKLM32, 'SOFTWARE\Node.js', 'InstallPath', GMsiNode.Dir) then
      GMsiNode.Dir := ExpandConstant('{commonpf64}\nodejs');
  GMsiNode.Dir := CutBackslash(GMsiNode.Dir);
  if GPretendsNode then
  begin
    GMsiNode.Version := GFakeMsiNode;
    StringChangeEx(GMsiNode.Version, '!', '', True);
    if GFakeMsiNode <> '' then GMsiNodeCode := '{00000000-0000-0000-0000-000000000000}';
    Exit;
  end;
  Index := 0;
  repeat
    Product := StringOfChar(' ', 39);                                  // a number of 38 characters, and the #0 behind it
    if MsiEnumRelatedProducts(NodeFamily, 0, Index, Product) <> 0 then Exit;
    Product := Copy(Product, 1, 38);
    Size := 100;
    Version := StringOfChar(' ', Size);
    if MsiGetProductInfo(Product, 'VersionString', Version, Size) = 0 then
    begin
      Version := Copy(Version, 1, Size);
      if (GMsiNodeCode = '') or (CompareDotted(Version, GMsiNode.Version) > 0) then
      begin
        GMsiNodeCode := Product;
        GMsiNode.Version := Version;
      end;
    end;
    Index := Index + 1;
  until False;
end;

// The folders of the versions of this line that nvm for Windows has, the newest first.
function NvmNodes: TArrayOfString;
var
  Roots, Lines: TArrayOfString;
  Found: TFindRec;
  Name, Dir: String;
  I, J, N: Integer;
begin
  SetArrayLength(Result, 0);                                           // or the variable keeps what it had before
  if GNvmDir = '' then Exit;
  N := 0;
  if GPretendsNode then
  begin
    SplitOnce(GFakeNvm, '|', Name, Dir);
    Lines := StringSplit(Dir, [';'], stExcludeEmpty);
    for I := 0 to GetArrayLength(Lines) - 1 do
      if NodeLineOf(Lines[I]) = PrivateNodeLine then
      begin
        SetArrayLength(Result, N + 1);
        Result[N] := GNvmDir + '\v' + Lines[I];
        N := N + 1;
      end;
  end
  else
  begin
    // nvm 1 has them next to itself, or in the folder in its settings file. nvm 2 has them in "installs", or in the folder in its settings in
    // the registry.
    Roots := [GNvmDir, GNvmDir + '\installs', ''];
    if RegQueryStringValue(HKCU, 'Software\Author Software\Preferences\nvm', 'InstallRoot', Dir) then Roots[1] := CutBackslash(Dir);
    if LoadStringsFromFile(GNvmDir + '\settings.txt', Lines) then
      for I := 0 to GetArrayLength(Lines) - 1 do
        if CompareText(Copy(Lines[I], 1, 5), 'root:') = 0 then Roots[2] := CutBackslash(Copy(Lines[I], 6, Length(Lines[I])));
    for I := 1 to 2 do
      if IsSameFolder(Roots[I], GNvmDir) then Roots[I] := '';
    for I := 0 to 2 do
      if (Roots[I] <> '') and FindFirst(Roots[I] + '\v' + PrivateNodeLine + '.*', Found) then
      try
        repeat
          if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY = 0) or not FileExists(Roots[I] + '\' + Found.Name + '\node.exe') then Continue;
          SetArrayLength(Result, N + 1);
          Result[N] := Roots[I] + '\' + Found.Name;
          N := N + 1;
        until not FindNext(Found);
      finally
        FindClose(Found);
      end;
  end;
  for I := 1 to N - 1 do
    for J := I downto 1 do
      if CompareDotted(Copy(ExtractFileName(Result[J]), 2, 50), Copy(ExtractFileName(Result[J - 1]), 2, 50)) > 0 then
      begin
        Dir := Result[J];
        Result[J] := Result[J - 1];
        Result[J - 1] := Dir;
      end;
end;

procedure DetectNode;
var
  Nvm: TArrayOfString;
  Name: String;
begin
  SetArrayLength(GNodes, 0);
  if GDryRun then PretendNode;
  if GPretendsNode then
    SplitOnce(GFakeNvm, '|', GNvmDir, Name)
  else
  begin
    GNvmDir := CutBackslash(GetEnv('NVM_HOME'));
    if (GNvmDir <> '') and not FileExists(GNvmDir + '\nvm.exe') then GNvmDir := '';
  end;
  FindMsiNode;
  GNode := NodeAt('');
  FileLog('  Node.js: ' + WithSpace(GNode.Version, GNode.Detail) + '  npm: ' + GNode.Npm);
  if GMsiNodeCode <> '' then FileLog('    From its own installer: ' + GMsiNode.Version + ' in ' + GMsiNode.Dir);
  if GNvmDir = '' then Exit;
  Nvm := NvmNodes;
  FileLog('    nvm for Windows: ' + GNvmDir);
  if GetArrayLength(Nvm) > 0 then FileLog('      ' + StringJoin(', ', Nvm));
end;

// Is the Node.js on the PATH the one from Node.js' own installer? That one is there under the same name after it has been replaced.
function MsiNodeIsOnPath: Boolean;
begin
  if GPretendsNode then
    Result := GFakeMsiOnPath
  else
    Result := IsSameFolder(ExtractFileDir(FileSearch('node.exe', GetEnv('PATH'))), GMsiNode.Dir);
end;

// Where the registry of Windows has the values of a Linux distribution. It keeps them for each user. '' when it is not in WSL (any more).
function WslKey(const Distro: String): String;
var
  Keys: TArrayOfString;
  Name: String;
  I: Integer;
begin
  Result := '';
  if RegGetSubkeyNames(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Lxss', Keys) then
    for I := 0 to GetArrayLength(Keys) - 1 do
      if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Lxss\' + Keys[I], 'DistributionName', Name) then
        if CompareText(Name, Distro) = 0 then
          Result := 'Software\Microsoft\Windows\CurrentVersion\Lxss\' + Keys[I];
end;

// The ID of a distribution, which is the name of its key there: {4F7C2A5E-9D1B-4C38-8A60-2B7E5D9C1F43}. '' when it is not in WSL.
function WslIdOf(const Distro: String): String;
var
  Rest, One: String;
  Fields: TArrayOfString;
begin
  if not GDryRun then
  begin
    Result := ExtractFileName(WslKey(Distro));
    Exit;
  end;
  Result := '';
  Rest := Switch('FAKEWSL', '');
  while Rest <> '' do
  begin
    SplitOnce(Rest, ';', One, Rest);
    Fields := StringSplit(One, ['|'], stAll);
    if (GetArrayLength(Fields) = 4) and (CompareText(PathFromRecord(Fields[0]), Distro) = 0) then Result := Fields[3];
  end;
end;

// The parameter that names the distribution to wsl.exe:  -d Ubuntu.  wsl.exe ends the name there at the first space, also between quotation marks. So
// one that is not a name by the rule of today has its ID in the command. '' when there is no distribution with such a name.
function WslArg(const Distro: String): String;
begin
  Result := '-d ' + Distro;
  if IsWslName(Distro) then Exit;
  Result := WslIdOf(Distro);
  if Result <> '' then Result := '--distribution-id ' + Result;
end;

function NotInWsl(const Distro: String): String;
begin
  Result := 'The Linux distribution "' + Distro + '" is not installed in WSL2.';
end;

const
  WslWithIds = '2.6.1';                // the first version of WSL that knows --distribution-id
  WslForDistro = '2.4.4';              // the first one that installs a distribution without starting it, and under a name that Setup chooses
  NoResponse = 'No response within 15 seconds.';         // the time that wsl-list.ps1 gives WSL2

var
  GNewDistro: String;                  // the Linux distribution that this run has installed
  GNewDistroVersion: String;           // test mode: the version of WSL that it uses, 1 or 2
  GConverted: String;                  // the one that this run has converted to WSL2, or its backup that this run has restored
  GRestoredDistro: String;             // test mode: that restored one
  GSystemKnown: Boolean;               // DetectSystem has run since the last check

// The name that WSL accepts for a new distribution: letters, digits, periods, underscores and hyphens. Every other letter becomes a hyphen.
function NameForWsl(const Name: String): String;
var
  I: Integer;
begin
  Result := Copy(Name, 1, 256);
  for I := 1 to Length(Result) do
    if not IsWslName(Copy(Result, I, 1)) then Result[I] := '-';
end;

// Finds out which Linux distributions there are. Waits: when WSL2 does not respond, it is asked again until it does, or until GCancelWait is True.
procedure AskWsl(const Waits: Boolean);
var
  Lines: TArrayOfString;
  Code, I, N: Integer;
  Name, Rest, Ver, State, Args: String;
begin
  GWslCount := 0;
  GWslProblem := 'none';
  GWslDetail := '';
  GDockerInWsl := False;
  SetArrayLength(GWslName, 0);
  SetArrayLength(GWslVersion, 0);
  SetArrayLength(GWslState, 0);
  // Test hooks: with /DRYRUN, /FAKEWSL="Ubuntu|2|Running;Debian|1|Stopped" pretends to have listed distributions. A fourth field is the ID.
  // /FAKEWSLMSG="failed|..." is what the helper script pretends to have said when it found none, and /FAKEWSLEXE=missing
  // pretends that wsl.exe is not on this computer. With /FAKEWSLMSG="timeout|...", WSL2 responds after a wait (see PretendWslWait) or a restart.
  if GDryRun and (Switch('FAKEWSLEXE', '') = 'missing') then
  begin
    GWslProblem := 'missing';
    Exit;
  end;
  if GDryRun and SwitchGiven('FAKEWSL') then
  begin
    if SwitchGiven('FAKEWSLMSG') and not GWslAwake then SplitOnce(Switch('FAKEWSLMSG', ''), '|', GWslProblem, GWslDetail);
    Rest := Switch('FAKEWSL', '');
    if GWslProblem = 'timeout' then Rest := '';
    while Rest <> '' do
    begin
      SplitOnce(Rest, ';', Name, Rest);
      N := GetArrayLength(Lines);
      SetArrayLength(Lines, N + 1);
      Lines[N] := Name;
    end;
    if (GNewDistro <> '') and (GWslProblem <> 'timeout') then AddTo(Lines, GNewDistro + '|' + GNewDistroVersion + '|Stopped');
    if (GRestoredDistro <> '') and (GWslProblem <> 'timeout') then AddTo(Lines, GRestoredDistro + '|2|Stopped');
  end
  else
  begin
    if not FileExists(ExpandConstant('{sys}\wsl.exe')) then
    begin
      GWslProblem := 'missing';
      Exit;
    end;
    UnpackScript('common.ps1');
    Args := '';
    if Waits then Args := '-Wait';
    Code := RunHelperCapture('wsl-list.ps1', Args, Lines);
    if Code = WaitCanceled then
    begin
      GWslProblem := 'timeout';
      GWslDetail := NoResponse;
      SetArrayLength(Lines, 0);
    end
    else if Code <> 0 then
    begin
      // Nothing listed is a normal answer (no distribution). A check that did not run is not, so it is reported.
      GWslProblem := 'error';
      GWslDetail := 'PowerShell could not be started.';
      if Code > 0 then GWslDetail := OddAnswer('', Code);
      SetArrayLength(Lines, 0);
    end;
  end;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    if Trim(Lines[I]) = '' then Continue;
    // A line that starts with ! is the helper script saying why it found no distribution.
    if Copy(Trim(Lines[I]), 1, 1) = '!' then
    begin
      SplitOnce(Copy(Trim(Lines[I]), 2, 500), '|', GWslProblem, GWslDetail);
      Continue;
    end;
    SplitOnce(Trim(Lines[I]), '|', Name, Rest);
    SplitOnce(Rest, '|', Ver, Rest);
    SplitOnce(Rest, '|', State, Rest);
    if GDryRun and (CompareText(Name, GConverted) = 0) then Ver := '2';
    if (Name = 'docker') and (Ver = 'running') then GDockerInWsl := True;
    if (Name = '') or ((Name = 'docker') and (Ver = 'running')) then Continue;
    N := GWslCount;
    SetArrayLength(GWslName, N + 1);
    SetArrayLength(GWslVersion, N + 1);
    SetArrayLength(GWslState, N + 1);
    GWslName[N] := PathFromRecord(Name);
    GWslVersion[N] := Ver;
    GWslState[N] := State;
    GWslCount := N + 1;
  end;
end;

procedure DetectWsl;
begin
  AskWsl(False);
end;

// Takes over one line of system-info.ps1.
procedure ReadSystem(const Name, Value: String);
begin
  if Name = 'wsl' then GSystem.Wsl := Value;
  if Name = 'platform' then GSystem.Platform := Value;
  if Name = 'virtualization' then GSystem.Virtualization := Value;
  if Name = 'slat' then GSystem.Slat := Value;
  if Name = 'server' then GSystem.Server := Value = 'yes';
  if Name = 'build' then GSystem.Build := StrToIntDef(Value, 0);
  if Name = 'memory' then GSystem.Memory := StrToIntDef(Value, 0);
end;

function OrUnknown(const Answer: String): String;
begin
  Result := Answer;
  if Result = '' then Result := 'unknown';
end;

// Finds out what this computer can have.
// Test mode: /FAKESYSTEM="wsl=missing;platform=no;virtualization=no;slat=no;server=yes;memory=4;build=19044" changes one thing or more in a computer
// that can have everything. After an update of WSL its version is /FAKEWSLUPDATED=3.1.0.
procedure DetectSystem;
var
  Lines: TArrayOfString;
  Windows: TWindowsVersion;
  Name, Value: String;
  KB: Int64;
  I, Code: Integer;
begin
  GSystemKnown := True;
  GSystem.Wsl := '';
  GSystem.Platform := '';
  GSystem.Virtualization := '';
  GSystem.Slat := '';
  if GDryRun then
  begin
    Value := 'wsl=2.6.3;platform=yes;';
    if GWslProblem = 'missing' then Value := 'wsl=missing;platform=no;';
    Value := Value + 'virtualization=yes;slat=yes;server=no;memory=16;build=22631;' + Switch('FAKESYSTEM', '');
    if GWslUpdated then Value := Value + ';wsl=' + Switch('FAKEWSLUPDATED', '3.1.0');
    Lines := StringSplit(ReplaceAll(Value, '=', '|'), [';'], stExcludeEmpty);
  end
  else
  begin
    GetWindowsVersionEx(Windows);
    GSystem.Server := Windows.ProductType <> VER_NT_WORKSTATION;
    GSystem.Build := Windows.Build;
    GSystem.Memory := 0;
    if GetPhysicallyInstalledSystemMemory(KB) then GSystem.Memory := (KB + 524288) div 1048576;
    UnpackScript('common.ps1');
    Code := RunHelperCapture('system-info.ps1', '', Lines);
    if Code < 0 then FileLog('  The system information could not be determined. PowerShell could not be started.');
    if Code > 0 then FileLog('  The system information could not be determined. ' + OddAnswer('', Code));
  end;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Trim(Lines[I]), '|', Name, Value);
    ReadSystem(Name, Value);
  end;
  Value := '  Windows build ';
  if GSystem.Server then Value := '  Windows Server build ';
  FileLog(Value + IntToStr(GSystem.Build) + ', ' + IntToStr(GSystem.Memory) + ' GB of memory, WSL: ' + OrUnknown(GSystem.Wsl) + '. Virtual Machine Platform: ' + OrUnknown(GSystem.Platform) +
    '. Virtualization: ' + OrUnknown(GSystem.Virtualization) + '. SLAT: ' + OrUnknown(GSystem.Slat) + '.');
end;

// Looks again, for example after an update of WSL, and returns the version of WSL (see GSystem).
function VersionOfWsl: String;
begin
  DetectSystem;
  Result := GSystem.Wsl;
end;

// The version of WSL that this distribution uses, 1 or 2. '' when it is not in the list.
function WslVersionOf(const Distro: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GWslCount - 1 do
    if CompareText(GWslName[I], Distro) = 0 then Result := GWslVersion[I];
end;

function WslDistroIsV1(const Name: String): Boolean;
begin
  Result := WslVersionOf(Name) = '1';
end;

// Is there a Linux distribution that uses this version?
function HasDistroWithWsl(const Version: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GWslCount - 1 do
    if GWslVersion[I] = Version then Result := True;
end;

// Is there a distribution that wsl.exe can be told by its ID only?
function HasOddDistro: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GWslCount - 1 do
    if not IsWslName(GWslName[I]) then Result := True;
end;

// Only what Setup installs, updates or converts has to be possible here. (A WSL that does not respond would not answer this either.)
procedure DetectSystemIfNeeded;
begin
  if DesktopIsMissing or (GDockerState = 'nocompose') or (GWslProblem = 'missing') or ((GWslProblem = 'none') and not HasDistroWithWsl('2')) or
    HasDistroWithWsl('1') or HasOddDistro then DetectSystem;
end;

procedure DetectEverything;
begin
  FileLog('Checking system requirements...');
  ReadPathAgain;                     // Docker or Node.js can have been installed while Setup is open
  DetectDocker;
  FileLog('  Docker: ' + GDockerState + ' ' + GDockerVersion);
  if GDockerDetail <> '' then FileLog('    ' + GDockerDetail);
  DetectNode;
  DetectWsl;
  FileLog('  WSL distributions: ' + IntToStr(GWslCount));
  if GWslCount = 0 then FileLog('    ' + WithSpace(GWslProblem, GWslDetail));
  GSystemKnown := False;
  DetectSystemIfNeeded;
  GDetected := True;
end;

function DockerReady: Boolean;
begin
  Result := GDockerState = 'ready';
end;

// The names of all Docker containers, running or not. Test mode: /FAKECONTAINERS="n8n;n8n-2" pretends that there are these.
function ContainerNames: TArrayOfString;
var
  Code: Integer;
begin
  if GDryRun and SwitchGiven('FAKECONTAINERS') then
    Result := StringSplit(Switch('FAKECONTAINERS', ''), [';'], stExcludeEmpty)
  else if not CaptureCmd('docker ps -a --format "{{.Names}}"', Result, Code) or (Code <> 0) then
    SetArrayLength(Result, 0);
end;

// ---------------------------------------------------------------------------
// The installs of n8n that are here already, and whether there is a newer n8n or a newer version of this installer
//
// check-updates.ps1 finds that out. It runs in the background, as asking the websites can take a while. The wizard stays
// usable, and looks every now and then whether the answer is there (see pages.iss).
// ---------------------------------------------------------------------------

var
  GInstalls: TInstalls;           // the n8n that this installer put on this computer, the last one first
  GNotFound: TInstalls;           // the ones that are not where they were installed. Problem says why
  GInstallerState: String;        // newer, same, or error when it could not be found out
  GInstallerNewest: String;       // the newest version of this installer
  GInstallerAddress: String;      // where its file is, or '' when Setup could not verify it
  GInstallerSha256: String;       // the checksum of the file
  GInstallerProblem: String;      // why it could not be found out
  GNewestNpm: String;             // the newest n8n v2 for the install options without Docker, '' when it is not known
  GNewestDocker2: String;         // the newest n8n v2 for Docker, '' when it is not known
  GNewestDocker3: String;         // the newest stable n8n v3 for Docker, '' when it is not known
  GCheck: THelper;                // the check, while it is running
  GCheckProblem: String;          // why the check could not be started

// The place in GInstalls of the n8n in a folder, or -1 when it is not in that list.
function InstallIndex(const Dir: String): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to GetArrayLength(GInstalls) - 1 do
    if CompareText(GInstalls[I].Dir, Dir) = 0 then
      Result := I;
end;

// The version of Node.js that the newest n8n for this install needs, or '' when that is not known. A backup brings back an n8n that ran with
// the Node.js that is here.
function NodeNeeds(const Dir: String): String;
begin
  Result := '';
  if (InstallIndex(Dir) >= 0) and not IsRestore then Result := GInstalls[InstallIndex(Dir)].Needs;
end;

function NodeFits(const Dir, Needs: String; var Node: TNode): Boolean;
begin
  Node := NodeAt(Dir);
  Result := (NodeLineOf(Node.Version) = PrivateNodeLine) and (Node.Npm <> '') and not IsOlder(Node.Version, Needs);
end;

// Finds a Node.js that the n8n in this folder can run with ('' for a new one). False when there is none.
function FindNode(const Dir: String; var Node: TNode): Boolean;
var
  Nvm: TArrayOfString;
  Needs, OnPath: String;
  I: Integer;
begin
  Result := True;
  Needs := NodeNeeds(Dir);
  // The one that it runs with now, when that is not the one on the PATH.
  OnPath := PathFromRecord(InstallRecord(Dir, 'node_dir'));
  if (OnPath <> '') and NodeFits(OnPath, Needs, Node) then Exit;
  // The one on the PATH. nvm for Windows changes which one that is, and then n8n would be gone: each has global packages of its own. So n8n
  // gets the folder of that version.
  Nvm := NvmNodes;
  OnPath := '';
  for I := 0 to GetArrayLength(Nvm) - 1 do
    if ExtractFileName(Nvm[I]) = 'v' + GNode.Version then OnPath := Nvm[I];
  if NodeFits(OnPath, Needs, Node) then Exit;
  for I := 0 to GetArrayLength(Nvm) - 1 do
    if NodeFits(Nvm[I], Needs, Node) then Exit;
  if (NodeLineOf(GMsiNode.Version) = PrivateNodeLine) and NodeFits(GMsiNode.Dir, Needs, Node) then Exit;
  Result := False;
end;

// Can somebody answer a question of Setup, and the prompt of Windows for administrator rights? In a silent install nobody can.
// Test mode: a dry run is silent, and yet does as if somebody could. /FAKESILENT=user makes it a silent install, and /FAKESILENT=admin one that
// was started as administrator.
function SomebodyIsThere: Boolean;
begin
  Result := not IsSilent or (GDryRun and not SwitchGiven('FAKESILENT'));
end;

function HasAdminRights: Boolean;
begin
  Result := IsAdmin;
  if GDryRun then Result := Switch('FAKESILENT', '') = 'admin';
end;

// nvm for Windows installs a Node.js without administrator rights. Node.js' own installer needs them.
function CanInstallNode: Boolean;
begin
  Result := (GNvmDir <> '') or HasAdminRights or SomebodyIsThere;
end;

// ---------------------------------------------------------------------------
// What Setup can do about a Docker that is not ready
// ---------------------------------------------------------------------------

// It has settings as soon as it has been started for the first time. Test mode: /FAKEDESKTOP=new has none.
function DesktopWasStarted: Boolean;
begin
  if GDryRun and SwitchGiven('FAKEDOCKER') then
    Result := not GDesktopIsNew and (Switch('FAKEDESKTOP', '') <> 'new')
  else
    Result := FileExists(ExpandConstant('{userappdata}\Docker\settings-store.json'));
end;

// Why this computer cannot have Docker Desktop, or ''. What Windows says for sure, and what can be changed, comes first.
function DesktopObstacle: String;
begin
  Result := '';
  if GSystem.Slat = 'no' then Result := 'slat';
  if GSystem.Virtualization = 'no' then Result := 'virtualization';
  // Windows 10 22H2 is build 19045, and Windows 11 23H2 is build 22631.
  if (GSystem.Build > 0) and ((GSystem.Build < 19045) or ((GSystem.Build >= 22000) and (GSystem.Build < 22631))) then Result := 'windows';
  if GSystem.Server then Result := 'server';
end;

// The same for WSL2.
function WslObstacle: String;
begin
  Result := '';
  if GSystem.Virtualization = 'no' then Result := 'virtualization';
  if (GSystem.Build > 0) and (GSystem.Build < WslNeedsBuild) then Result := 'windows';
end;

// Does WSL2 have to be installed? A computer can also have WSL without the feature of Windows that WSL2 needs.
function WslIsMissing: Boolean;
begin
  Result := (GSystem.Wsl = 'missing') or (GSystem.Platform = 'no');
end;

// Is WSL older than this version? The one that is a part of Windows is older than all that have a number.
function WslIsOlder(const Version: String): Boolean;
begin
  Result := (GSystem.Wsl = 'inbox') or IsOlder(GSystem.Wsl, Version);
end;

// Can Setup install WSL2 for the install option of that name? In a silent install that takes administrator rights, as nobody would see the prompt.
function CanInstallWsl: Boolean;
begin
  Result := (GWslCount = 0) and WslIsMissing and (WslObstacle = '') and (SomebodyIsThere or HasAdminRights);
end;

// Can it install a Linux distribution, after WSL2 itself when that is missing or too old for it? That one takes no administrator rights.
function CanInstallDistro: Boolean;
begin
  Result := ((GWslProblem = 'none') or (GWslProblem = 'missing')) and (WslObstacle = '') and
    (SomebodyIsThere or HasAdminRights or not (WslIsMissing or WslIsOlder(WslForDistro)));
end;

// WSL2 does not respond, and Setup waits until it does. In a silent install nobody could restart it.
function WslFirstResponds: Boolean;
begin
  Result := (GWslProblem = 'timeout') and SomebodyIsThere;
end;

function WslUsable: Boolean;
begin
  Result := (GWslCount > 0) or CanInstallWsl or CanInstallDistro or WslFirstResponds;
end;

// What helps: desktop (install Docker Desktop), start (it is not running), switch (from Windows containers to Linux containers), update (Docker
// Desktop has no Docker Compose, or no command for the switch) or respond (wait until it responds). '' when Docker is ready, and when Setup can do
// nothing.
function DockerNeeds: String;
begin
  Result := '';
  if DesktopIsMissing and (DesktopObstacle = '') then Result := 'desktop';
  if not HasDockerDesktop then Exit;
  if GDockerState = 'stopped' then Result := 'start';
  if (GDockerState = 'windows') and not GCannotSwitch then Result := 'switch'
  else if ((GDockerState = 'windows') or (GDockerState = 'nocompose')) and (DesktopObstacle <> 'windows') then Result := 'update';
  if GDockerState = 'timeout' then Result := 'respond';
end;

// Docker is ready, or Setup can make it ready. In a silent install it only starts a Docker Desktop that was started before, as nobody would see its
// license agreement, a question or a prompt for administrator rights, and nobody could restart one that does not respond.
function DockerUsable: Boolean;
begin
  Result := DockerReady;
  if Result or (DockerNeeds = '') then Exit;
  Result := SomebodyIsThere or ((DockerNeeds = 'start') and DesktopWasStarted);
end;

// What Setup does about Docker Desktop first, or ''.
function DockerFirst: String;
begin
  Result := '';
  if DockerUsable then Result := DockerNeeds;
end;

// Is there a Docker Desktop that Setup can start, or wait for?
function DesktopCanStart: Boolean;
begin
  Result := (DockerFirst = 'start') or (DockerFirst = 'respond');
end;

// Has this computer less memory than Docker asks for? That only counts before Docker Desktop is installed, and does not keep anybody from it.
function HasLittleMemory: Boolean;
begin
  Result := (DockerFirst = 'desktop') and (GSystem.Memory > 0) and (GSystem.Memory < DesktopNeedsMemory);
end;

// Asks Docker once more, as Docker Desktop can have been started or closed since.
// Test mode: /FAKEDOCKERLATER="ready|stopped|" is one answer after the other (see /FAKEDOCKER). With the empty one and all that follow, nothing has
// changed.
procedure LookAtDockerAgain;
var
  State: String;
begin
  if not GDryRun or (SwitchGiven('FAKEDOCKER') and (GDockerState = '')) then DetectDocker;
  if not GDryRun then Exit;
  if not SwitchGiven('FAKEDOCKER') then GDockerState := 'ready';
  State := NextFake('FAKEDOCKERLATER');
  if State <> '' then GDockerState := State;
end;

// The version of the n8n in a folder: the one that the check found, or else the one in its settings file (in Docker) or in its
// record. '' when it is not known. A container without Docker Compose says it itself, as somebody can have made it again with another
// one. But the n8n of an update that was cut off can have changed the data already, and then that one counts.
function InstalledVersion(const Dir: String): String;
var
  I: Integer;
begin
  if not InstallSetting(Dir, 'N8N_VERSION', Result) or not IsVersion(Result) then
    Result := InstallRecord(Dir, 'n8n_version');
  I := InstallIndex(Dir);
  if (I >= 0) and (GInstalls[I].Have <> '') then
    Result := GInstalls[I].Have;
  if HasPlain(Dir) and (InstallRecord(Dir, 'method') = MethodDocker) and IsVersion(GPlain.Version) and (InstallRecord(Dir, 'change') = '') then
    Result := GPlain.Version;
end;

function CheckAnswerFile: String;
begin
  Result := ExpandConstant('{tmp}\updates.ini');
end;

// Is there no Docker? This is asked before Docker itself is, so it only looks for the files.
function NoDockerFiles: Boolean;
begin
  if GDryRun and SwitchGiven('FAKEDOCKER') then
    Result := (Switch('FAKEDOCKER', '') = 'missing') and (Switch('FAKEDOCKERMSG', '') <> 'installed')
  else
    Result := (DockerDesktopFolder = '') and (FileSearch('docker.exe', GetEnv('PATH')) = '');
end;

// Lists the installs and starts the check for newer versions. When Docker Desktop has to be installed, it also asks how large the download is.
// Test mode asks no website: /FAKEUPDATES=<file> is an answer to read instead.
procedure StartUpdateCheck;
var
  Moved: TInstalls;
  Dirs: TArrayOfString;
  List, Args: String;
  I, J: Integer;
begin
  GInstalls := ListInstalls(GNotFound);
  for I := 0 to GetArrayLength(GNotFound) - 1 do
    GNotFound[I].Problem := WhyNotFound(GNotFound[I].Dir);
  SetArrayLength(Dirs, GetArrayLength(GInstalls));
  for I := 0 to GetArrayLength(GInstalls) - 1 do
  begin
    Dirs[I] := WithEarlierFolders(GInstalls[I].Dir);
    List := '  Installed: ' + GInstalls[I].Title + ' in ' + GInstalls[I].Dir;
    Moved := MovedHere(GInstalls[I].Dir);
    for J := 0 to GetArrayLength(Moved) - 1 do List := List + ' (moved from ' + Moved[J].Dir + ')';
    FileLog(List);
    GInstalls[I].Port := InstallPort(GInstalls[I].Dir);
  end;
  GCheckProblem := '';
  DeleteFile(CheckAnswerFile);
  List := ExpandConstant('{tmp}\installs.txt');
  Args := '-Installs ' + Q(List) + ' -Installer {#AppVersion} -Answer ' + Q(CheckAnswerFile);
  ReadPathAgain;
  if NoDockerFiles then Args := Args + ' -SizeOf ' + Q(DesktopDownload);
  if GDryRun then
  begin
    FileLog('  (dry run) would check for updates with ' + BackgroundExe + ' ' + PsParams('check-updates.ps1', Args));
    Exit;
  end;

  ExtractTemporaryFile('docker-tag.ps1');
  SaveStringsToUTF8File(List, Dirs, False);
  GCheckProblem := StartHelper('check-updates.ps1', Args, GCheck);
end;

// Why the check for newer versions ended with this code and left no answer. When PowerShell may not run the script, for example,
// it says so, but the check runs without a window. So the script is started once more, only to hear that: it asks no website.
function WhyNoAnswer(const Code: Integer): String;
var
  Lines: TArrayOfString;
begin
  Result := '';
  if RunHelperCapture('check-updates.ps1', '-InstalledOnly -Installs ' + Q(ExpandConstant('{tmp}\installs.txt')) +
       ' -Answer ' + Q(ExpandConstant('{tmp}\installed.ini')), Lines) <> 0 then
    Result := FirstError;
  if Result <> '' then
    Result := AsSentence(StartOf(Result, 200))
  else
    Result := 'The check returned no result (exit code ' + IntToStr(Code) + ').';
end;

function UpdateCheckRunning: Boolean;
begin
  Result := HelperRuns(GCheck);
end;

// When a change was cut off, what is there now is half of each n8n. The version that the person has is the one from before then, and to
// finish the change is an update, also when the new n8n is in its place already. (A restore goes back to an older n8n, so there the one
// that is in its place is the one to update.)
procedure CountFromBefore(var Install: TInstall);
var
  Kind, Before, New, MajorBefore, MajorNew, Rest: String;
begin
  Kind := InstallRecord(Install.Dir, 'change');
  if Kind = '' then Exit;
  Before := InstallRecord(Install.Dir, 'change_from');
  FileLog('    Interrupted: ' + Kind + ' from ' + N8nOf(Before));
  if Kind = 'restore' then Exit;
  if (Install.State = 'newest') or (Install.State = 'none') then
  begin
    New := Install.Newest;
    if New = '' then New := Install.Have;
    // (From n8n v2 to n8n v3 is more than an update. The n8n that is there now can only be installed again then.)
    SplitOnce(Before, '.', MajorBefore, Rest);
    SplitOnce(New, '.', MajorNew, Rest);
    if not IsOlder(Before, New) or (MajorBefore <> MajorNew) then Exit;
    Install.State := 'update';
    Install.Newest := New;
  end;
  if (Install.State = 'update') and (Before <> '') then Install.Have := Before;
end;

// The newest n8n of this main version in the answer. Name is what it is called there: "npm", "docker2" or "docker3". '' when it is not known.
function NewestInAnswer(const Name, Major, Answer: String): String;
var
  Problem: String;
begin
  Result := GetIniString('n8n', Name, '', Answer);
  Problem := GetIniString('n8n', Name + '_problem', '', Answer);
  if Result + Problem <> '' then FileLog('  Latest version of n8n v' + Major + ' (' + Name + '): ' + Result + '  ' + Problem);
  if not IsVersion(Result) or (Copy(Result, 1, 2) <> Major + '.') then Result := '';
end;

// Reads the answer, once the check has ended.
procedure CollectUpdateCheck;
var
  Answer, Problem, Section: String;
  Code: DWORD;
  I: Integer;
begin
  Answer := CheckAnswerFile;
  if GCheck.Process <> 0 then
  begin
    GetExitCodeProcess(GCheck.Process, Code);
    EndHelper(GCheck);
    if not FileExists(Answer) then
      GCheckProblem := WhyNoAnswer(Code);
  end;
  Problem := GCheckProblem;
  if GDryRun then
  begin
    Answer := Switch('FAKEUPDATES', Answer);
    Problem := 'This is a test run, so no website was asked.';
  end;

  GInstallerState := 'error';
  GInstallerNewest := '';
  GInstallerAddress := '';
  GInstallerSha256 := '';
  GInstallerProblem := Problem;
  if FileExists(Answer) then
  begin
    GInstallerState := GetIniString('installer', 'state', 'error', Answer);
    GInstallerNewest := GetIniString('installer', 'newest', '', Answer);
    GInstallerAddress := GetIniString('installer', 'address', '', Answer);
    GInstallerSha256 := GetIniString('installer', 'sha256', '', Answer);
    GInstallerProblem := GetIniString('installer', 'problem', '', Answer);
  end;
  FileLog('  Latest version of the installer: ' + GInstallerState + ' ' + GInstallerNewest + '  ' + GInstallerProblem);
  GNewestNpm := NewestInAnswer('npm', '2', Answer);
  GNewestDocker2 := NewestInAnswer('docker2', '2', Answer);
  GNewestDocker3 := NewestInAnswer('docker3', '3', Answer);
  GDesktopSize := StrToInt64Def(GetIniString('download', 'size', '', Answer), 0);
  Problem := GetIniString('download', 'problem', '', Answer);
  if Problem <> '' then FileLog('  ' + ErrorLine('The size of the download could not be determined.', Problem));
  for I := 0 to GetArrayLength(GInstalls) - 1 do
  begin
    Section := IntToStr(I + 1);
    GInstalls[I].State := GetIniString(Section, 'state', 'error', Answer);
    GInstalls[I].Have := GetIniString(Section, 'have', InstallRecord(GInstalls[I].Dir, 'n8n_version'), Answer);
    GInstalls[I].Node := GetIniString(Section, 'node', '', Answer);
    GInstalls[I].Newest := GetIniString(Section, 'newest', '', Answer);
    GInstalls[I].Needs := GetIniString(Section, 'needs', '', Answer);
    GInstalls[I].Problem := GetIniString(Section, 'problem', GInstallerProblem, Answer);
    GInstalls[I].Newest3 := GetIniString(Section, 'newest3', '', Answer);
    GInstalls[I].Problem3 := GetIniString(Section, 'problem3', '', Answer);
    FileLog('  ' + GInstalls[I].Dir + ': ' + N8nOf(GInstalls[I].Have) + ', ' + NodeOf(GInstalls[I].Node) + ', ' + GInstalls[I].State + ' ' +
      GInstalls[I].Newest + ' ' + GInstalls[I].Needs + '  ' + GInstalls[I].Problem);
    CountFromBefore(GInstalls[I]);
    if GInstalls[I].Newest3 + GInstalls[I].Problem3 <> '' then
      FileLog('    Latest version of n8n v3: ' + GInstalls[I].Newest3 + '  ' + GInstalls[I].Problem3);
  end;
end;

// ---------------------------------------------------------------------------
// Ports and disk space
// ---------------------------------------------------------------------------

// Takes the first space-separated word off the front of S.
function NextWord(var S: String): String;
var
  P: Integer;
begin
  S := Trim(S);
  P := Pos(' ', S);
  if P = 0 then
  begin
    Result := S;
    S := '';
  end
  else
  begin
    Result := Copy(S, 1, P - 1);
    S := Trim(Copy(S, P + 1, Length(S)));
  end;
end;

type
  TListener = record
    Port, Id: Integer;                 // a TCP port, and the process ID of the program that listens on it
  end;

function GetExtendedTcpTable(Memory: Longint; var Size: DWORD; Sorted: BOOL; Family, Kind, Reserved: DWORD): DWORD;
  external 'GetExtendedTcpTable@iphlpapi.dll stdcall';
function LocalAlloc(Flags, Size: DWORD): Longint;
  external 'LocalAlloc@kernel32.dll stdcall';
function LocalFree(Memory: Longint): Longint;
  external 'LocalFree@kernel32.dll stdcall';
procedure CopyNumber(var Number: Longint; Place: Longint; Size: DWORD);
  external 'RtlMoveMemory@kernel32.dll stdcall';

// The number at a place in memory that Windows has filled in.
function NumberAt(const Place: Longint): Longint;
begin
  CopyNumber(Result, Place, 4);
end;

var
  GListeners: array of TListener;      // what the last look at the ports has found
  GPortProblem: String;                // when that did not work: why ('' when it did)
  GPortProblemLogged: String;          // the problem that is already in the log, so that it is written down once

procedure AddListener(const Port, Id: Integer);
var
  N: Integer;
begin
  N := GetArrayLength(GListeners);
  SetArrayLength(GListeners, N + 1);
  GListeners[N].Port := Port;
  GListeners[N].Id := Id;
end;

// Adds the ports of one of the two lists that Windows has of its TCP connections: 2 is IPv4, and 23 is IPv6. Returns 0 or the error code of Windows.
// A port that a program listens on has no other end, so its remote port is 0. The state is not enough to tell: since the update of October 2026
// (KB5127936), some PCs have 0 there for these ports. netstat prints no line for them, and the lists that have only these ports leave them out.
function ReadTcpList(const Family: DWORD): DWORD;
var
  Memory, Row, Number: Longint;
  Size: DWORD;
  StateAt, LocalAt, RemoteAt, IdAt, RowSize, I: Integer;
begin
  // The place of each number in a row, as iphlpapi.h has them in MIB_TCPROW_OWNER_PID and MIB_TCP6ROW_OWNER_PID
  StateAt := 0;
  LocalAt := 8;
  RemoteAt := 16;
  IdAt := 20;
  RowSize := 24;
  if Family = 23 then
  begin
    StateAt := 48;
    LocalAt := 20;
    RemoteAt := 44;
    IdAt := 52;
    RowSize := 56;
  end;
  Memory := 0;
  Size := 0;
  repeat                                                                                 // the list can grow while Setup makes room for it
    if Size > 0 then Memory := LocalAlloc(0, Size);
    Result := GetExtendedTcpTable(Memory, Size, True, Family, 5, 0);                     // TCP_TABLE_OWNER_PID_ALL
    if (Result <> 0) and (Memory <> 0) then Memory := LocalFree(Memory);
  until Result <> 122;                                                                   // ERROR_INSUFFICIENT_BUFFER
  if Result <> 0 then Exit;
  Row := Memory + 4;
  for I := 1 to NumberAt(Memory) do
  begin
    if (NumberAt(Row + StateAt) = 2) or ((NumberAt(Row + RemoteAt) and $FFFF) = 0) then  // MIB_TCP_STATE_LISTEN
    begin
      Number := NumberAt(Row + LocalAt);                                                 // its first byte is the high one
      AddListener(((Number and $FF) shl 8) or ((Number shr 8) and $FF), NumberAt(Row + IdAt));
    end;
    Row := Row + RowSize;
  end;
  LocalFree(Memory);
end;

// Reads which programs listen on TCP ports now. When that does not work, GPortProblem says why, so that nobody is told that a port is free when
// nobody has looked.
// Test mode: /FAKEUSEDPORTS=5678;5690:1234 are ports that programs have, with the process ID behind the colon, and /FAKEPORTSMSG="<error>" is why the look did
// not work.
procedure LookAtPorts;
var
  Ports: TArrayOfString;
  Port, Id: String;
  Code: DWORD;
  I: Integer;
begin
  SetArrayLength(GListeners, 0);
  GPortProblem := '';
  if GDryRun then
  begin
    Ports := StringSplit(Switch('FAKEUSEDPORTS', ''), [';'], stExcludeEmpty);
    for I := 0 to GetArrayLength(Ports) - 1 do
    begin
      SplitOnce(Ports[I], ':', Port, Id);
      AddListener(StrToIntDef(Port, 0), StrToIntDef(Id, 4));
    end;
    GPortProblem := Switch('FAKEPORTSMSG', '');
  end;
  if GPortProblem = '' then
  begin
    Code := ReadTcpList(2);
    if Code = 0 then Code := ReadTcpList(23);
    if Code <> 0 then GPortProblem := AsSentence(SysErrorMessage(Code));
  end;
  if (GPortProblem <> '') and (GPortProblem <> GPortProblemLogged) then
    FileLog('Warning: The port availability could not be checked. ' + Labeled(GPortProblem));
  GPortProblemLogged := GPortProblem;
end;

// Which programs listened on this port at the last look: their process IDs, like "|1234|5678|". '' when it is free.
function ListenersOn(const Port: Integer): String;
var
  I: Integer;
  Id: String;
begin
  Result := '';
  for I := 0 to GetArrayLength(GListeners) - 1 do
    if GListeners[I].Port = Port then
    begin
      Id := IntToStr(GListeners[I].Id) + '|';
      if Result = '' then Result := '|';
      if Pos('|' + Id, Result) = 0 then Result := Result + Id;
    end;
end;

// The same after a new look.
function WhoListens(const Port: Integer): String;
begin
  LookAtPorts;
  Result := ListenersOn(Port);
end;

// The first port from Start up that nothing is listening on, together with the one after it
// (n8n uses a second port for its task runner).
function FirstFreePort(const Start: Integer): Integer;
begin
  LookAtPorts;
  Result := Start;
  while (Result < Start + 40) and (ListenersOn(Result) + ListenersOn(Result + 1) <> '') do
    Result := Result + 1;
end;

type
  TForwarding = record                 // a port that Windows passes on to another address (netsh interface portproxy)
    Table: String;                     // the list of netsh that has it. In v4tov6 it goes from an IPv4 address to an IPv6 address
    ListenAddress: String;             // * is every address
    ListenPort: Integer;
    TargetAddress: String;
    TargetPort: Integer;
  end;
  TForwardings = array of TForwarding;

var
  GForwardings: TForwardings;
  GForwardingsKnown: Boolean;          // Windows has been asked for them
  GForwardingsError: String;           // and why it has not said them

// Which kind of address this is: v4, v6, or '' for a name and for *.
function KindOfAddress(const S: String): String;
var
  I: Integer;
begin
  Result := 'v4';
  for I := 1 to Length(S) do
    if Pos(S[I], '0123456789.') = 0 then Result := '';
  if Pos(':', S) > 0 then Result := 'v6';
end;

// The list of netsh for these two addresses, or '' when they do not say it.
function TableFor(const Listen, Target: String): String;
begin
  Result := '';
  if (KindOfAddress(Listen) <> '') and (KindOfAddress(Target) <> '') then Result := KindOfAddress(Listen) + 'to' + KindOfAddress(Target);
end;

// Is it an address or the name of a computer? It goes into commands with administrator rights, so nothing else can be in it.
function IsAddress(const S: String): Boolean;
var
  I: Integer;
begin
  Result := S <> '';
  for I := 1 to Length(S) do
    if Pos(Lowercase(S[I]), 'abcdefghijklmnopqrstuvwxyz0123456789.:-_') = 0 then Result := False;
  if S = '*' then Result := True;
end;

// Reads "0.0.0.0 5678 172.20.1.2 5678": the address and the port that Windows listens on, and the address and the port that it goes to. The lines of netsh are
// like this in every language, and the record of an n8n has them like this too. There the name of the list stands behind it when the addresses do not say it.
function ToForwarding(const Text: String; var One: TForwarding): Boolean;
var
  Rest: String;
begin
  Rest := Text;
  One.ListenAddress := NextWord(Rest);
  One.ListenPort := StrToIntDef(NextWord(Rest), 0);
  One.TargetAddress := NextWord(Rest);
  One.TargetPort := StrToIntDef(NextWord(Rest), 0);
  One.Table := TableFor(One.ListenAddress, One.TargetAddress);
  if (One.Table = '') and (Pos('|' + Rest + '|', '|v4tov4|v4tov6|v6tov4|v6tov6|') > 0) then One.Table := Rest;
  Result := IsAddress(One.ListenAddress) and (One.ListenPort > 0) and (One.ListenPort < 65536) and
    IsAddress(One.TargetAddress) and (One.TargetPort > 0) and (One.TargetPort < 65536);
end;

function HasForwarding(const List: TForwardings; const One: TForwarding): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(List) - 1 do
    if (List[I].Table = One.Table) and (List[I].ListenPort = One.ListenPort) and (List[I].TargetPort = One.TargetPort) and
      (CompareText(List[I].ListenAddress, One.ListenAddress) = 0) and (CompareText(List[I].TargetAddress, One.TargetAddress) = 0) then Result := True;
end;

procedure NoteForwarding(var List: TForwardings; const One: TForwarding);
begin
  if HasForwarding(List, One) then Exit;
  SetArrayLength(List, GetArrayLength(List) + 1);
  List[GetArrayLength(List) - 1] := One;
end;

// The ones in a text that has ; between them, as in the record of an n8n, and such a text.
function ForwardingsIn(const Text: String): TForwardings;
var
  Lines: TArrayOfString;
  One: TForwarding;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  Lines := StringSplit(Text, [';'], stExcludeEmpty);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    if not ToForwarding(Lines[I], One) then Continue;
    if One.Table = '' then One.Table := 'v4tov4';
    NoteForwarding(Result, One);
  end;
end;

function ForwardingsForRecord(const List: TForwardings): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(List) - 1 do
  begin
    if Result <> '' then Result := Result + ';';
    Result := Result + List[I].ListenAddress + ' ' + IntToStr(List[I].ListenPort) + ' ' + List[I].TargetAddress + ' ' + IntToStr(List[I].TargetPort);
    if TableFor(List[I].ListenAddress, List[I].TargetAddress) = '' then Result := Result + ' ' + List[I].Table;
  end;
end;

// The command that deletes a forwarding, or adds it. It needs administrator rights. (netsh takes every address when it is given none.)
function PortProxy(const Action: String; const One: TForwarding): String;
begin
  Result := 'netsh interface portproxy ' + Action + ' ' + One.Table + ' listenport=' + IntToStr(One.ListenPort);
  if One.ListenAddress <> '*' then Result := Result + ' listenaddress=' + One.ListenAddress;
  if Action = 'delete' then Exit;
  Result := Result + ' connectport=' + IntToStr(One.TargetPort);
  if One.TargetAddress <> '*' then Result := Result + ' connectaddress=' + One.TargetAddress;
end;

// Test mode: what a command has changed that RunAsAdmin has pretended to run.
procedure PretendToForward(const Command: String);
var
  Left: TForwardings;
  One: TForwarding;
  Words: TArrayOfString;
  Key, Value: String;
  I: Integer;
begin
  if Pos('netsh interface portproxy ', Command) <> 1 then Exit;
  Words := StringSplit(Command, [' '], stExcludeEmpty);
  One.Table := Words[4];
  One.ListenAddress := '*';
  One.TargetAddress := '*';
  for I := 5 to GetArrayLength(Words) - 1 do
  begin
    SplitOnce(Words[I], '=', Key, Value);
    if Key = 'listenaddress' then One.ListenAddress := Value;
    if Key = 'listenport' then One.ListenPort := StrToIntDef(Value, 0);
    if Key = 'connectaddress' then One.TargetAddress := Value;
    if Key = 'connectport' then One.TargetPort := StrToIntDef(Value, 0);
  end;
  for I := 0 to GetArrayLength(GForwardings) - 1 do
    if (GForwardings[I].Table <> One.Table) or (GForwardings[I].ListenPort <> One.ListenPort) or (GForwardings[I].ListenAddress <> One.ListenAddress) then
      NoteForwarding(Left, GForwardings[I]);
  if Words[3] = 'add' then NoteForwarding(Left, One);
  GForwardings := Left;
end;

// Reads one of the lists of netsh, or all of them. False: the addresses in a line do not say which list it is from.
function ReadTable(const Table: String): Boolean;
var
  Lines: TArrayOfString;
  One: TForwarding;
  I, Code: Integer;
begin
  Result := True;
  if not CaptureTool(ExpandConstant('{sys}\netsh.exe'), 'interface portproxy show ' + Table, Lines, Code) or (Code <> 0) then
    GForwardingsError := Labeled(JoinText(FirstError, FirstNonEmpty(Lines)));
  if GForwardingsError <> '' then Exit;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    if not ToForwarding(Lines[I], One) then Continue;
    if Table <> 'all' then One.Table := Table;
    if One.Table = '' then Result := False else NoteForwarding(GForwardings, One);
  end;
end;

// Asks Windows which ports it passes on, unless that is known. When netsh does not say it, the start of the new n8n shows whether its port is free.
// Test mode: /FAKENETSH="0.0.0.0 5678 172.20.1.2 5678;:: 5678 172.20.1.2 5678" are lines of its answer.
procedure ReadForwardings;
var
  Tables: TArrayOfString;
  I: Integer;
begin
  if GForwardingsKnown then Exit;
  GForwardingsKnown := True;
  GForwardingsError := '';
  SetArrayLength(GForwardings, 0);
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + ExpandConstant('{sys}\netsh.exe') + ' interface portproxy show all');
    GForwardings := ForwardingsIn(Switch('FAKENETSH', ''));
    for I := 0 to GetArrayLength(GAdminDid) - 1 do
      PretendToForward(GAdminDid[I]);
    Exit;
  end;
  Tables := ['v4tov4', 'v4tov6', 'v6tov4', 'v6tov6'];
  if not ReadTable('all') then
    for I := 0 to GetArrayLength(Tables) - 1 do
      ReadTable(Tables[I]);
  if GForwardingsError <> '' then FileLog('Warning: The port forwarding rules of Windows could not be determined. ' + GForwardingsError);
end;

// How Windows passes this port on to other addresses. People set that up to reach an n8n inside Linux (WSL2) from other devices. No other program can
// have the port then.
function ForwardingsOf(const Port: Integer): TForwardings;
var
  I: Integer;
begin
  SetArrayLength(Result, 0);
  ReadForwardings;
  for I := 0 to GetArrayLength(GForwardings) - 1 do
    if GForwardings[I].ListenPort = Port then NoteForwarding(Result, GForwardings[I]);
end;

function IsPassedOn(const Port: Integer): Boolean;
begin
  Result := GetArrayLength(ForwardingsOf(Port)) > 0;
end;

// The ones of this list that Windows does not have any more.
function ForwardingsLost(const List: TForwardings): TForwardings;
var
  I: Integer;
begin
  SetArrayLength(Result, 0);
  ReadForwardings;
  for I := 0 to GetArrayLength(List) - 1 do
    if not HasForwarding(GForwardings, List[I]) then NoteForwarding(Result, List[I]);
end;

// Do they accept connections from other devices?
function OpenToOthers(const List: TForwardings): Boolean;
var
  Address: String;
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(List) - 1 do
  begin
    Address := Lowercase(List[I].ListenAddress);
    if (Pos('127.', Address) <> 1) and (Address <> '::1') and (Address <> 'localhost') then Result := True;
  end;
end;

function HostAndPort(const Host: String; const Port: Integer): String;
begin
  Result := Host;
  if Pos(':', Host) > 0 then Result := '[' + Host + ']';
  Result := Result + ':' + IntToStr(Port);
end;

// "from 0.0.0.0:5678 to 172.20.1.2:5678"
function FromAndTo(const List: TForwardings): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(List) - 1 do
  begin
    if I > 0 then Result := Result + ' and ';
    Result := Result + 'from ' + HostAndPort(List[I].ListenAddress, List[I].ListenPort) + ' to ' + HostAndPort(List[I].TargetAddress, List[I].TargetPort);
  end;
end;

// What a message calls it that says who has a port.
function NameOfForwarding(const One: TForwarding): String;
begin
  Result := 'port forwarding to ' + One.TargetAddress + ':' + IntToStr(One.TargetPort);
end;

// The forwarding that Setup adds for an n8n in WSL2 with this port (see forwarding.iss).
function ForwardingFor(const Port: Integer): TForwarding;
begin
  Result.Table := 'v4tov6';
  Result.ListenAddress := '0.0.0.0';
  Result.ListenPort := Port;
  Result.TargetAddress := '::1';
  Result.TargetPort := Port;
end;

function IsForWsl(const One: TForwarding): Boolean;
begin
  Result := (One.Table = 'v4tov6') and (One.ListenAddress = '0.0.0.0') and (One.TargetAddress = '::1') and (One.TargetPort = One.ListenPort);
end;

function IsForwardedToWsl(const Port: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  ReadForwardings;
  for I := 0 to GetArrayLength(GForwardings) - 1 do
    if IsForWsl(GForwardings[I]) and (GForwardings[I].ListenPort = Port) then Result := True;
end;

function FreeSpaceMB(const Dir: String): Integer;
var
  Free, Total: Int64;
  Drive: String;
begin
  Result := -1;
  Drive := ExtractFileDrive(Dir);
  if Drive = '' then Exit;
  if GetSpaceOnDisk64(Drive + '\', Free, Total) then
    Result := Free div (1024 * 1024);
end;
