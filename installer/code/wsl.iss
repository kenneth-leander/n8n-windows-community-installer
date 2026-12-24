// ---------------------------------------------------------------------------
// wsl.iss - n8n inside a Linux distribution in WSL2
//
// The distribution is one the user already has. Inside it this installer
//   - looks around: default user, home folder, which Linux, which Node.js
//   - adds Node.js v24 when it is not there yet: with the system packages (as root), or with nvm for a Node.js
//     that nvm keeps in the user's own home folder. Where neither can do it, the Node.js of nodejs.org gets a folder
//     of its own in /opt/n8n-installer, and only n8n uses it
//   - runs  npm install -g n8n@2  (as root for a system-wide Node.js, as the user otherwise)
// and on the Windows side it writes start-n8n.cmd and stop-n8n.cmd.
// n8n keeps its data in  <home of the default user>/.n8n  on the Linux disk.
//
// Everything runs as   wsl.exe -d <distribution> [-u root] --exec <program> ...
// --exec starts the program directly. Without it wsl.exe hands the text to the shell
// of the Linux user, which would expand $PATH and $HOME before the command runs.
// wsl.exe cannot take every name behind -d. Then it gets the ID of the distribution (see WslArg in detect.iss).
// The commands are written as   sh -c "..."   with no double quote inside and no
// backslash at the end, so Windows splits the command line exactly as meant (see WslSh).
// Nothing here asks for a password: root is reached with  -u root,  and every script
// starts with its keyboard input closed, so nothing can wait for an answer in a hidden window.
//
// Test hooks for /DRYRUN (nothing is started, the answers of Linux are made up):
//   /FAKEWSLUSER=ken|root|none   (none: Linux does not answer)   /FAKEWSLOS=ubuntu|alpine|fedora|...   /FAKEWSLNODE=24.11.0|none|22.11.0
//   /FAKEWSLHOME=/home/ken    /FAKEWSLNODEDIR=/usr/bin      the home folder, and the folder with Node.js. A letter can stand there as
//                             %uXXXX, like in n8n-installer.ini
//   /FAKEWSLNVM               Node.js sits in the user's own nvm folder
//   /FAKEWSLPREFIX=/home/ken/.npm-global     npm puts global packages in that folder
//   /FAKEWSLN8N=2.40.0        an n8n is already there
//   /FAKEWSLRUNS=/usr/bin/n8n the n8n with this command is running (with ; between several)
//   /FAKEWSLNONPM             Node.js is there without npm    /FAKEWSLNOBASH  there is no bash
//   /FAKEWSLMACHINE=aarch64   the processor (x86_64 without this switch)       /FAKEWSLLIBC=musl  the C library (alpine has it by itself)
//   /FAKEWSLNET="none|ok|"    has Linux a connection to the internet? One answer for each time a step has failed: ok, none, or
//                             anything else when the check says nothing
//   /FAKENET=none             Windows has none
//   /FAKEWSLSHUTDOWN="stuck|ok|"   how each shutdown of WSL2 ends. stuck: WSL2 has not ended after 15 seconds
//   /FAKEWSLWAIT="restart|canceled|"   how each wait for a WSL2 that does not respond ends, see PretendWslWait
//   /FAKEWSLUPDATED=2.5.10    the version of WSL after Setup has updated it (3.1.0 without this switch)
//   /FAKEWSLINSTALL="notfound|ok|"   how each  wsl --install  ends, see TryWslInstall
//   /FAKEUSERNAME="Ken Doe"   the name of the Windows user, for the Linux user that Setup creates
//   /FAKEWSLOOBE              the first start of the distribution has not taken place yet
//   /FAKEWSLNETMODE=mirrored  the network mode of WSL2 (nat without this switch)        /FAKEWSLNOIPV6  IPv6 is disabled in Linux
//   /FAKEWSLSIZE="9000|"      how many MB are in the distribution that is converted to WSL2, each time that Setup asks (1024 without this switch).
//                             unknown: Linux does not say it
//   /FAKEWSLCONVERT="ok|failed:<message>|broken:<message>|"   how each conversion ends. broken: the distribution cannot be started any more
//   /FAKEWSLIMPORT="failed:<message>"   the backup of the distribution cannot be restored
// With /SHOWFILES the log shows the start and stop scripts and the readme that would be written.
// ---------------------------------------------------------------------------

var
  GWslDistro: String;          // the Linux distribution that is used
  GWslUser: String;            // its default Linux user
  GWslHome: String;            // that user's home folder, like /home/ken
  GWslOsId: String;            // ID from /etc/os-release, like ubuntu
  GWslOsLike: String;          // ID_LIKE from /etc/os-release, like "rhel fedora"
  GWslHasBash: Boolean;
  GWslNodePath: String;        // where node really is, or 'none'
  GWslNodeVer: String;         // like 24.11.0, or 'none'
  GWslNpmPath: String;         // where npm is, or 'none'
  GWslNpmVer: String;          // or 'none'
  GWslNpmPrefix: String;       // where npm puts global packages, or 'none'
  GWslN8nPath: String;         // an n8n that was there before this install, or 'none'
  GWslN8nVer: String;          // its version, or 'none'
  GWslNodeOk: Boolean;         // it is of the line that this installer uses (same rule as detect.iss)
  GWslNodeBin: String;         // the folder with node in it
  GWslBinPath: String;         // folders that go first on the PATH: the one with node, and npm's own when that is another one
  GWslListen: String;          // the address that n8n listens on
  GWslN8nExe: String;          // the n8n of this install, as the start script finds it, like /usr/bin/n8n
  GWslAsRoot: Boolean;         // packages are installed with root rights (a system-wide Node.js)
  GWslIsNvm: Boolean;          // the Node.js is managed by nvm
  GWslPathHint: String;        // looked at first when searching for node
  GWslNodeAdded: Boolean;      // Node.js was just added (only the dry run needs this)
  GWslAnswerText: String;      // what the last look inside printed, for error messages
  GWslOldExe: String;          // the n8n from before this install, like GWslN8nExe. '' when nobody knows where it was
  GWslOldBinPath: String;      // and its GWslBinPath
  GWslOldRoot: Boolean;        // and its GWslAsRoot
  GWslNewBinPath: String;      // GWslBinPath of the new n8n, while the one from before is tried again
  GWslNewRoot: Boolean;        // and its GWslAsRoot
  GWslMachine: String;         // the processor, like x86_64 or aarch64
  GWslMusl: Boolean;           // the C library is musl, as in Alpine Linux, and not glibc
  GWslNetMode: String;         // how the network of WSL2 works, like nat or mirrored. 'none' when it does not say so
  GNoIpv6: Boolean;            // IPv6 is disabled in Linux, see WslNoIpv6
  GNetworkWaits: Boolean;      // access from other devices is set up when the n8n of another install option has been closed
  GWslArchive: String;         // the Node.js of nodejs.org for this Linux, when it has been downloaded
  GWslMade: String;            // the folder that this run has made for it in Linux
  GWslToDo: String;            // what a message says about the connection when nobody is there to answer
  GWslRestarted: Boolean;      // Setup has restarted WSL2
  GWslStopped: Boolean;        // the n8n that is there has been stopped for this install
  GWslStartAgain: Boolean;     // it was stopped for a restart of WSL2, and the install has changed nothing yet
  GWslLooked: String;          // where the pages have looked inside
  GInstallsDistro: String;     // the Linux distribution that is being installed
  GHalfDistro: String;         // the one that this run has installed, as long as it has no Linux user
  GWebDownload: Boolean;       // the next download of one does not come from the Microsoft Store
  GNewUser: String;            // the Linux user that this run has created

const
  OwnFolder = '/opt/n8n-installer';      // in Linux: each Node.js that only n8n uses has a folder in it

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

function WslExe: String;
begin
  Result := ExpandConstant('{sys}\wsl.exe');
end;

procedure WslAddLine(var Lines: TArrayOfString; const S: String);
var
  N: Integer;
begin
  N := GetArrayLength(Lines);
  SetArrayLength(Lines, N + 1);
  Lines[N] := S;
end;

// wsl.exe writes its own messages as UTF-16, which arrive with a zero byte after every letter.
function WslNoNul(const S: String): String;
begin
  Result := ReplaceAll(S, #0, '');
end;

function WslLastLines: String;
begin
  Result := WslNoNul(LastLinesText);
end;

// Letters, digits and  / . _ -  can be put into a Linux command without any quoting.
function WslSafeChar(const C: Char): Boolean;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or ((C >= '0') and (C <= '9')) or
            (C = '/') or (C = '.') or (C = '_') or (C = '-');
end;

// A Linux folder that is safe to write into a command: absolute, no spaces, no special characters.
function WslSafePath(const S: String): Boolean;
var
  I: Integer;
begin
  Result := (Length(S) > 1) and (Length(S) <= 200) and (S[1] = '/') and (Pos('..', S) = 0);
  if not Result then Exit;
  for I := 1 to Length(S) do
    if not WslSafeChar(S[I]) then
    begin
      Result := False;
      Exit;
    end;
end;

// A whole path of Linux. The names in it can have any letter, see WslWord.
function WslIsPath(const S: String): Boolean;
begin
  Result := (Length(S) > 1) and (S[1] = '/') and (Pos('/../', S + '/') = 0);
end;

// Folders separated by colons, like a PATH.
function WslArePaths(const S: String): Boolean;
var
  Rest, Item: String;
begin
  Result := S <> '';
  Rest := S;
  while Result and (Rest <> '') do
  begin
    SplitOnce(Rest, ':', Item, Rest);
    if not WslIsPath(Item) then Result := False;
  end;
end;

// A folder or file of Linux as one word of a command. One with ordinary letters stands there as it is.
function WslWord(const Path: String): String;
begin
  if WslSafePath(Path) then Result := Path else Result := LinuxQ(Path);
end;

// The same for folders separated by colons.
function WslWords(const Paths: String): String;
var
  Rest, Item: String;
begin
  Result := '';
  Rest := Paths;
  while Rest <> '' do
  begin
    SplitOnce(Rest, ':', Item, Rest);
    if Result <> '' then Result := Result + ':';
    Result := Result + WslWord(Item);
  end;
end;

// A path for  find -path,  which takes it for a pattern.
function WslPattern(const Path: String): String;
var
  Text: String;
  I: Integer;
begin
  Text := '';
  for I := 1 to Length(Path) do
  begin
    if Pos(Copy(Path, I, 1), '*?[\') > 0 then Text := Text + '\';
    Text := Text + Path[I];
  end;
  Result := WslWord(Text);
end;

// A path as  cat -v  shows it.
function WslShown(const Path: String): String;
var
  Bytes: AnsiString;
  I, N: Integer;
begin
  Result := '';
  Bytes := Utf8Encode(Path);
  for I := 1 to Length(Bytes) do
  begin
    N := Ord(Bytes[I]);
    if N > 127 then Result := Result + 'M-';
    if N = 9 then Result := Result + #9
    else if N mod 128 = 127 then Result := Result + '^?'
    else if N mod 128 < 32 then Result := Result + '^' + Chr(N mod 128 + 64)
    else Result := Result + Chr(N mod 128);
  end;
end;

// The folder part of a Linux path:  /usr/bin/node -> /usr/bin
function WslDirOf(const P: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := Length(P) downto 1 do
    if P[I] = '/' then
    begin
      if I = 1 then Result := '/' else Result := Copy(P, 1, I - 1);
      Exit;
    end;
end;

function WslUp(const P: String; const Levels: Integer): String;
var
  I: Integer;
begin
  Result := P;
  for I := 1 to Levels do
    Result := WslDirOf(Result);
end;

// The folder of a Node.js that only n8n uses, like /opt/n8n-installer/node-v24.24.0-linux-x64, when these folders of a PATH belong to one.
// '' for any other Node.js. Setup deletes no other folder with a Node.js in it.
function WslOwnNode(const BinPath: String): String;
var
  Name: String;
begin
  Result := WslDirOf(BinPath);
  Name := Copy(Result, Length(OwnFolder) + 2, Length(Result));
  if (Copy(Name, 1, 6) <> 'node-v') or not IsWslName(Name) or (BinPath <> OwnFolder + '/' + Name + '/bin') then Result := '';
end;

function WslHasWord(const List, Word: String): Boolean;
begin
  Result := Pos(' ' + Word + ' ', ' ' + Lowercase(List) + ' ') > 0;
end;

// nvm keeps its Node.js versions in  <nvm folder>/versions/node/<version>/bin  and the folder
// is called  .nvm  (or just  nvm  when XDG folders are used).
function WslIsNvmPath(const P: String): Boolean;
begin
  Result := (Pos('/.nvm/', P) > 0) or (Pos('/nvm/', P) > 0);
end;

// WSL puts the PATH of Windows behind the Linux one, so a program found under /mnt/ belongs to Windows.
function WslIsWindowsPath(const P: String): Boolean;
begin
  Result := Copy(P, 1, 5) = '/mnt/';
end;

// The text after  Key=  on the first output line that starts with it (Default when there is none). A path can end with a space.
function WslValue(const Lines: TArrayOfString; const Key, Default: String): String;
var
  I: Integer;
  L: String;
begin
  Result := Default;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    L := TrimLeft(WslNoNul(Lines[I]));
    if Copy(L, 1, Length(Key) + 1) = Key + '=' then
    begin
      Result := Copy(L, Length(Key) + 2, Length(L));
      if Copy(Result, 1, 1) <> '/' then Result := Trim(Result);
      if Result = '' then Result := Default;
      Exit;
    end;
  end;
end;

// The first dotted number in S:  v24.11.0 -> 24.11.0,  n8n/2.42.5 linux-x64 -> 2.42.5.  '' when there is none.
function WslNumber(const S: String): String;
var
  I, Start, Dots: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] >= '0') and (S[I] <= '9') then
    begin
      Start := I;
      Dots := 0;
      while (I <= Length(S)) and (((S[I] >= '0') and (S[I] <= '9')) or (S[I] = '.')) do
      begin
        if S[I] = '.' then Inc(Dots);
        Inc(I);
      end;
      if Dots >= 1 then
      begin
        Result := Copy(S, Start, I - Start);
        Exit;
      end;
    end
    else
      Inc(I);
  end;
end;

// ---------------------------------------------------------------------------
// Running commands inside the distribution
// ---------------------------------------------------------------------------

// The parameters for wsl.exe:   -d <distribution> [-u root] --exec <shell> -c "<script>"
function WslSh(const Distro: String; const AsRoot: Boolean; const Shell, Script: String): String;
begin
  if (Pos('"', Script) > 0) or (Copy(Script, Length(Script), 1) = '\') then
    Fail('Internal error: a Linux command cannot be quoted safely.');
  Result := WslArg(Distro);
  if Result = '' then Fail(NotInWsl(Distro));
  if AsRoot then Result := Result + ' -u root';
  Result := Result + ' --exec ' + Shell + ' -c "' + Script + '"';
end;

// Every script starts like this: no keyboard input (so nothing can wait for an answer in a
// hidden window), and a folder that always exists (wsl.exe starts in a Windows folder otherwise).
function WslScriptStart: String;
begin
  Result := 'exec </dev/null; cd /; ';
end;

// The PATH that n8n is installed and started with. The folders of the Node.js come first,
// and the PATH that WSL itself provides stays at the end.
function WslRunPath(const BinPath: String): String;
begin
  if BinPath = '/usr/local/bin' then
    Result := '/usr/local/bin:/usr/bin:/bin:$PATH'
  else
    Result := WslWords(BinPath) + ':/usr/local/bin:/usr/bin:/bin:$PATH';
end;

// Two plain steps: a plain assignment is never split at spaces, and the PATH of Windows has some
// ("Program Files").
function WslPathLine(const BinPath: String): String;
begin
  Result := 'PATH=' + WslRunPath(BinPath) + '; export PATH; ';
end;

function WslNpmScript(const BinPath, NpmArguments: String): String;
begin
  Result := WslScriptStart + WslPathLine(BinPath);
  // A Node.js that only n8n uses has n8n in its folder, whatever the settings of npm say. The user has to be able to read what root installs.
  if WslOwnNode(BinPath) <> '' then
    Result := Result + 'umask 022; npm_config_prefix=' + WslOwnNode(BinPath) + '; export npm_config_prefix; ';
  Result := Result + 'npm ' + NpmArguments;
end;

// Folder is a word of a command, see WslWord.
function WslFolderExists(const Distro, Folder: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := GDryRun;
  if GDryRun then Exit;
  if CaptureTool(WslExe, WslSh(Distro, False, 'sh', 'if [ -d ' + Folder + ' ]; then echo N8NDIR=yes; else echo N8NDIR=no; fi'), Lines, Code) then
    Result := WslValue(Lines, 'N8NDIR', '') = 'yes'
  else
    Result := False;
end;

// ---------------------------------------------------------------------------
// Where n8n keeps its data (see DataOf in backup.iss)
// ---------------------------------------------------------------------------

// Puts By_ in the place of every Part. The text stays the bytes that it was, whatever the language of Windows is.
procedure ReplaceBytes(var Text: AnsiString; const Part, By_: AnsiString);
var
  P: Integer;
begin
  P := BytePos(Part, Text, 1);
  while P > 0 do
  begin
    Delete(Text, P, Length(Part));
    Insert(By_, Text, P);
    P := BytePos(Part, Text, P + Length(By_));
  end;
end;

// A text as  echo  and  title  take it in a .cmd file.
function CmdText(const Text: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Text) do
  begin
    if Text[I] = '%' then Result := Result + '%';
    if Pos(Copy(Text, I, 1), '&|<>()^"') > 0 then Result := Result + '^';
    Result := Result + Text[I];
  end;
end;

// How Start n8n finds out whether the distribution is installed. Windows has a key in the registry for each one, with its name in it.
function WslFind(const Distro: String): String;
var
  Where, Compared: String;
begin
  Where := '" /s';
  Compared := 'if /i "%%B"=="' + Distro + '" ';
  if not IsWslName(Distro) then
  begin
    Where := '\' + WslIdOf(Distro) + '"';
    Compared := 'if "%%A"=="REG_SZ" ';
  end;
  Result := 'for /f "tokens=2*" %%A in (' + #39 + '%N8N_SYSTEM%\reg.exe query "HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss' + Where +
    ' /v DistributionName 2^>nul' + #39 + ') do ' + Compared + 'set "N8N_FOUND=1"';
end;

// The name of the distribution in the templates: for wsl.exe, for people, for echo and title in a .cmd file, and in a remark or between
// quotation marks there.
procedure SetDistroVars(const Distro: String);
begin
  SetVar('WSL_ARG', WslArg(Distro));
  SetVar('WSL_FIND', WslFind(Distro));
  SetVar('DISTRO', Distro);
  SetVar('DISTRO_ECHO', CmdText(Distro));
  SetVar('DISTRO_QUOTED', ReplaceAll(ReplaceAll(Distro, '%', '%%'), '"', #39));
end;

// A folder in the commands of the Read me, which people read and copy: '/home/ken'\''s files'. In a Command Prompt a % could be read as a variable, and a
// quotation mark would end the command.
function ReadableWord(const Path: String): String;
begin
  if (Pos('"', Path) > 0) or (Pos('%', Path) > 0) then Result := LinuxQ(Path) else Result := #39 + ReplaceAll(Path, #39, #39'\'#39#39) + #39;
end;

// The start script that n8n in this distribution has or is going to get. EnvDir is the folder with its settings file.
function WslStartText(const Dir, Distro: String; var EnvDir: String): AnsiString;
var
  Settings: AnsiString;
begin
  EnvDir := Dir;
  if (InstallRecord(Dir, 'method') = MethodWsl) and (CompareText(InstallRecord(Dir, 'wsl_distro'), Distro) = 0) and
     LoadStringFromFile(StartScript(Dir), Result) then Exit;
  Result := '';
  if IsUninstaller then Exit;                            // it has no templates, and nothing is going to be there

  ClearVars;
  SetDistroVars(Distro);
  // Nobody has asked this Linux for the home folder yet. IFS= and set -f keep a folder whole, whatever its name is.
  SetVar('WSL_HOME', '$HOME');
  SetVar('WSL_PATH', '$PATH; set -f; IFS=');
  SetVar('WSL_COOKIE', '');
  SetVar('UPDATE_URL', '');
  Result := Utf8Encode(Fill(LoadTemplate('start-wsl.cmd')));
  if WslSettingsFromStartScript(Dir, Settings) then
  begin
    EnvDir := ExpandConstant('{tmp}');
    SaveStringToFile(SettingsFile(EnvDir), Settings, False);
  end
  else if (InstallRecord(Dir, 'method') <> MethodWsl) and not HasKeptSettings(Dir) then
  begin
    EnvDir := ExpandConstant('{tmp}\none');              // the settings file of a new install says nothing about the data
    ForceDirectories(EnvDir);
  end;
end;

function WslCommand(const Distro, Script: String): String;
begin
  Result := WslSh(Distro, False, 'sh', Script);
end;

// Start n8n knows with which settings n8n starts. So a copy of it runs here, with these commands in the place of starting n8n. What they
// print goes into the file Answer. With WithErrors, what goes wrong is in it too. False: this start script does not start n8n.
function RunInsteadOfN8n(const Dir, Distro, Commands, Answer: String; const WithErrors: Boolean; var Code: Integer): Boolean;
var
  Text: AnsiString;
  EnvDir, Script: String;
  P: Integer;
begin
  Text := WslStartText(Dir, Distro, EnvDir);
  ReplaceBytes(Text, '%~dp0', '%N8N_SETUP_DIR%');
  ReplaceBytes(Text, 'start "" /b ', 'rem ');            // the helper that waits for n8n
  P := BytePos(' exec n8n ', Text, 1);
  Result := P > 0;
  if not Result then Exit;
  Insert(' ' + Commands, Text, P);
  while (P > 1) and (Text[P - 1] <> #10) do
    P := P - 1;
  if WithErrors then
    Insert('>"%N8N_SETUP_ANSWER%" 2>&1 ', Text, P)
  else
    Insert('>"%N8N_SETUP_ANSWER%" 2>nul ', Text, P);

  Script := ExpandConstant('{tmp}\n8n-settings.cmd');
  SaveStringToFile(Script, Text, False);
  SetEnv('N8N_SETUP_DIR', EnvDir + '\');
  SetEnv('N8N_SETUP_ANSWER', Answer);
  SetEnv('N8N_NO_PAUSE', '1');
  ClearLastLines;
  GStarted := RunHidden(ExpandConstant('{cmd}'), '/S /C "' + Q(Script) + ' <nul >nul 2>&1"', '');
  RemoveEnvironmentVariable('N8N_SETUP_DIR', 0);
  RemoveEnvironmentVariable('N8N_SETUP_ANSWER', 0);
  RemoveEnvironmentVariable('N8N_NO_PAUSE', 0);
  DeleteFile(Script);
end;

// Is there nothing left of the n8n that the record of this folder names, neither the program nor its data, although its distribution is there? So it is when
// the distribution is a new one with the same name. (With a data folder of its own, n8n says itself where that is.) Test mode: /FAKEVOLUME=gone.
function WslIsEmptied(const Dir, Distro: String): Boolean;
var
  Lines: TArrayOfString;
  Exe, Data, Params: String;
  Settings: AnsiString;
  Code: Integer;
begin
  Result := False;
  if IsUninstaller or (GNpmHas <> '') or (Distro = '') then Exit;           // (npm has brought the new one)
  Result := CompareText(Distro, GNewDistro) = 0;
  if Result or (InstallRecord(Dir, 'method') <> MethodWsl) or (CompareText(NameForWsl(InstallRecord(Dir, 'wsl_distro')), NameForWsl(Distro)) <> 0) then Exit;
  if GDryRun then
  begin
    Result := Switch('FAKEVOLUME', '') = 'gone';
    Exit;
  end;
  Exe := InstallRecord(Dir, 'wsl_n8n');
  Data := InstallRecord(Dir, 'wsl_data');
  if not WslIsPath(Exe) or not WslIsPath(Data) then Exit;
  if LoadStringFromFile(SettingsFile(Dir), Settings) then
    if BytePos('N8N_USER_FOLDER', Settings, 1) > 0 then Exit;
  Params := WslSh(Distro, True, 'sh', WslScriptStart + 'set -f; IFS=; L=no; for X in ' + WslWord(Exe) + ' ' + WslWord(Data) +
    '; do if [ -e $X ] || [ -h $X ]; then L=yes; fi; done; echo N8NLEFT=$L');
  FileLog('> ' + WslExe + ' ' + Params);
  if CaptureTool(WslExe, Params, Lines, Code) then Result := WslValue(Lines, 'N8NLEFT', '') = 'no';
  if Result then FileLog('  Neither ' + Exe + ' nor ' + Data + ' exists in ' + Distro + '.');
end;

// It writes the settings, and after them the file .env of the folder that n8n starts in.
procedure FindWslData(const Dir: String; var D: TData);
var
  Answer, Name, Value: String;
  Text: AnsiString;
  Lines: TArrayOfString;
  I, P, Code: Integer;
begin
  D.Distro := Cfg.WslDistro;
  if D.Distro = '' then D.Distro := InstallRecord(Dir, 'wsl_distro');      // the uninstaller has no Cfg
  if UpdatesWsl and not IsWslName(D.Distro) then
  begin
    D.IsThere := False;                                  // it can be asked after the update only, see RunInstall
    Exit;
  end;
  if not IsUninstaller and DistroIsGone(D.Distro) then
  begin
    D.IsThere := False;                                  // and the data is gone with it
    Exit;
  end;
  if WslArg(D.Distro) = '' then
  begin
    D.Problem := NotInWsl(D.Distro);
    Exit;
  end;
  if WslIsEmptied(Dir, D.Distro) then
  begin
    D.IsThere := False;
    Exit;
  end;
  if GDryRun then
  begin
    FileLog('(dry run) would ask ' + D.Distro + ' with which settings Start n8n starts n8n');
    TakeFakeSettings;
    Name := GWslHome;
    if Name = '' then Name := InstallRecord(Dir, 'wsl_home');
    if Name = '' then Name := '/home/ken';
    Value := SettingOfN8n('N8N_USER_FOLDER');
    if Value = '' then Value := Name;
    ReadDataSettings(Value, Name, D);
    Exit;
  end;

  Answer := ExpandConstant('{tmp}\n8n-settings.txt');
  if not RunInsteadOfN8n(Dir, D.Distro, 'set -f; IFS=; env; printf ''%%s\n'' N8N_START=$(pwd); echo .env:; cat .env 2>/dev/null; exit 0;', Answer,
     True, Code) then
  begin
    D.Problem := 'The settings used by Start n8n could not be read.';
    Exit;
  end;
  SetArrayLength(Lines, 0);
  if LoadStringFromFile(Answer, Text) then Lines := LinesOf(Text);
  DeleteFile(Answer);                                    // there can be passwords in it

  I := 0;
  while (I < GetArrayLength(Lines)) and (Lines[I] <> '.env:') do
    I := I + 1;
  if I = GetArrayLength(Lines) then
  begin
    for I := 0 to GetArrayLength(Lines) - 1 do
      if Trim(WslNoNul(Lines[I])) <> '' then RememberLine(WslNoNul(Lines[I]));
    D.Problem := WithCause('The n8n settings in ' + D.Distro + ' could not be read', ErrorOf('wsl.exe', Code));
    Exit;
  end;
  NewSettings;
  for P := 0 to I - 1 do
    if Pos('=', Lines[P]) > 1 then
    begin
      SplitOnce(Lines[P], '=', Name, Value);
      SetIniString('env', Name, Q(Value), GSettings);    // Windows takes these marks away again, and keeps the spaces inside them
    end;
  for P := I + 1 to GetArrayLength(Lines) - 1 do
    GDotEnv := GDotEnv + Utf8Encode(Lines[P]) + #10;

  Value := SettingOfN8n('N8N_USER_FOLDER');
  if Value = '' then Value := SettingOfN8n('HOME');
  ReadDataSettings(Value, SettingOfN8n('N8N_START'), D);
end;

// ---------------------------------------------------------------------------
// Stopping n8n
//
// Exe is the command of an install, like /usr/bin/n8n, and BinPath the folders that its start script puts first on the PATH.
// ---------------------------------------------------------------------------

// The commands that find the n8n of an install. They leave its folders in /proc in $1, $2 and so on, and in $P.
// Newer versions of n8n change their own command line to "n8n start" while they run, or to "n8n" when that is all that was
// typed. So the path of the command is not in there any more. What still tells whose n8n it is: the PATH that it was started
// with, or a file of its own folder that it has in memory, which takes it about 6 seconds from its start. Older versions still
// have the path of the command there, behind node.
// kill -0 leaves out the programs of other Linux users. cat -v shows the zero byte behind every word as ^@. The texts are put
// together from variables, because these commands would find themselves otherwise.
// A folder with other letters stands there as cat -v shows it, and between quotation marks. They keep a pattern from being one, so it is no variable then.
function WslFindN8n(const Exe, BinPath: String): String;
var
  Names, Itself, Shown, InMaps: String;
begin
  Names := 'E=' + Exe + '; ';
  Itself := '$E';
  Shown := BinPath;
  InMaps := 'grep -qF ${R:-none}/ $F/maps';
  if (WslWord(Exe) <> Exe) or (WslWords(BinPath) <> BinPath) then
  begin
    Names := '';
    Itself := WslWord(WslShown(Exe));
    Shown := WslWord(WslShown(BinPath));
    InMaps := '(IFS=; set -f; ' + InMaps + ')';
  end;
  Result := WslScriptStart + 'Z=^@; ' + Names + 'R=$(cd ' + WslWord(WslUp(Exe, 2) + '/lib/node_modules/n8n') + ' 2>/dev/null && pwd -P); ' +
    'f() { P=; for F; do case $(cat -v $F/cmdline) in *node$Z' + Itself + '$Z*|*$Z' + Itself + '${Z}start$Z*) ;; ' +
    'n8n$Z*|''n8n ''*) case $Z$(cat -v $F/environ) in *${Z}PATH=' + Shown + ':*) ;; *) ' + InMaps + ' || continue;; esac;; ' +
    '*) continue;; esac; kill -0 ${F#/proc/} && P=$P'' ''$F; done; } 2>/dev/null; f /proc/[0-9]*; set -- $P; ';
end;

// The commands that stop it. n8n is asked to, and gets N8nStopSeconds for it. Their exit code is 0 when it has stopped by
// itself, 4 when it was not done by then and was ended, and 3 when it was not running, as Linux services say it.
// (1 can also come from wsl.exe itself.)
function WslStopScript(const Exe, BinPath: String): String;
begin
  Result := WslFindN8n(Exe, BinPath) + '[ $# -gt 0 ] || exit 3; for F; do kill ${F#/proc/}; done; ' +
    'S=0; while f $P; set -- $P; [ $# -gt 0 ]; do ' +
    'if [ $S = ' + IntToStr(N8nStopSeconds) + ' ]; then for F; do kill -9 ${F#/proc/}; done; sleep 1; exit 4; fi; ' +
    'S=$((S+1)); sleep 1; done; exit 0';
end;

// Stops the n8n of an install, when it runs. It runs as the default user of the distribution, so this does too.
// Returns '', or a message when n8n still runs: then nothing may be replaced or deleted.
function StopWslN8n(const Distro, Exe, BinPath: String): String;
var
  Lines: TArrayOfString;
  Code, I: Integer;
  Params, Running: String;
begin
  Result := '';
  Params := WslSh(Distro, False, 'sh', WslFindN8n(Exe, BinPath) + 'echo N8NRUNS=$#');
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    WslAddLine(Lines, 'N8NRUNS=' + B2S(Pos(';' + Exe + ';', ';' + PathFromRecord(Switch('FAKEWSLRUNS', '')) + ';') > 0));
  end
  else
  begin
    FileLog('> ' + WslExe + ' ' + Params);
    if not CaptureTool(WslExe, Params, Lines, Code) then
      FileLog('  wsl.exe could not be started');
    for I := 0 to GetArrayLength(Lines) - 1 do
      FileLog('  ' + WslNoNul(Lines[I]));
  end;
  Running := WslValue(Lines, 'N8NRUNS', '');
  if Running = '' then
    LogLine('Warning: The status of n8n in ' + Distro + ' could not be determined.');
  if (Running = '') or (Running = '0') then Exit;

  GN8nRan := True;
  StoppingN8n;
  Code := RunTool(WslExe, WslSh(Distro, False, 'sh', WslStopScript(Exe, BinPath)), '');
  if Code = 4 then
    LogLine('n8n did not stop within ' + IntToStr(N8nStopSeconds) + ' seconds and was terminated.');
  if (Code = 0) or (Code = 3) or (Code = 4) then
    LogLine('n8n was stopped.')
  else
    Result := ErrorMessage('n8n in ' + Distro + ' could not be stopped.', StopItYourself, ErrorOf('wsl.exe', Code));
end;

// ---------------------------------------------------------------------------
// Where the data is, in words
// ---------------------------------------------------------------------------

// A folder or file of Linux as Windows File Explorer shows it:  \\wsl$\Ubuntu\home\ken\.n8n
function WslWinPath(const Distro, Path: String): String;
begin
  Result := '\\wsl$\' + Distro + ReplaceAll(Path, '/', '\');
end;

function WslPathText(const Distro, Path: String): String;
begin
  Result := WslWinPath(Distro, Path) + ' (' + Distro + ': ' + Path + ')';
end;

// The folder for the files of workflows, as Windows File Explorer shows it.
function WslFilesFolder: String;
begin
  Result := WslWinPath(Cfg.WslDistro, GWslHome + '/.n8n-files');
end;

// Has the first start of this distribution not taken place yet? It is the one that asks for the name of the Linux user.
function WslNeverOpened(const Distro: String): Boolean;
var
  Value: Cardinal;
begin
  Result := SwitchGiven('FAKEWSLOOBE');
  if GDryRun then Exit;
  Result := RegQueryDWordValue(HKCU, WslKey(Distro), 'RunOOBE', Value) and (Value = 1);
end;

// Does this install create the Linux user of the chosen distribution? Otherwise n8n would keep its data in the folder of root, and the user that the first
// start creates later would have an empty n8n.
function WslNeedsUser: Boolean;
var
  Dir: String;
begin
  Result := False;
  if IsUninstaller or (GWslUser <> 'root') or (CompareText(GWslDistro, GNewDistro) = 0) or (GData.Files > 0) then Exit;
  Dir := CutBackslash(WizardDirValue);
  if (InstallRecord(Dir, 'method') = MethodWsl) and (CompareText(InstallRecord(Dir, 'wsl_distro'), GWslDistro) = 0) then Exit;
  Result := WslNeverOpened(GWslDistro);
end;

// The usual place of the data. Before the install has looked inside Linux the home folder is not known
// yet, so the words are general.
function WslDataDisplay: String;
begin
  if (GWslHome <> '') and not WslNeedsUser then
    Result := WslPathText(Cfg.WslDistro, GWslHome + '/.n8n')
  else
    Result := '~/.n8n (' + Cfg.WslDistro + ', default user)';
end;

// ---------------------------------------------------------------------------
// Looking inside the distribution (the "probe")
//
// The script prints  KEY=value  lines and sentinel values ('none') so
// that every key has a value. It runs as the DEFAULT user, because that user's PATH is the
// one the start script will use.
// The folders come first: IFS= and set -f keep their names whole, and printf does not read the backslashes in them, as some echo do. The
// versions come after them, as n8n can have more to say than its version, and then the usual IFS makes one line of it.
// A Linux with the C library musl has its loader in /lib. Debian can have that one too, next to its own C library, and then ldd says which one it is.
// ---------------------------------------------------------------------------

function WslProbeScript(const PathHint: String): String;
begin
  Result := WslScriptStart +
    'set -f; IFS=; PATH=' + WslWords(PathHint) + ':$PATH; export PATH; ' +
    'printf ''%s\n'' WSLUSER=$(id -un); ' +
    'H=$HOME; case $H in /*) ;; *) H=$(getent passwd $(id -un) 2>/dev/null | cut -d: -f6);; esac; printf ''%s\n'' WSLHOME=$H; ' +
    'if [ -r /etc/os-release ]; then . /etc/os-release; fi; ' +
    'echo OSID=${ID:-none}; ' +
    'echo OSLIKE=${ID_LIKE:-none}; ' +
    'BH=$(command -v bash 2>/dev/null); echo HASBASH=${BH:-none}; ' +
    'NP=$(command -v node 2>/dev/null); NP=${NP:-none}; ' +
    'case $NP in none|' + OwnFolder + '/*) ;; *) NP=$(readlink -f $NP); PATH=$(dirname $NP):$PATH; export PATH;; esac; printf ''%s\n'' NODEPATH=$NP; ' +
    'NM=$(command -v npm 2>/dev/null); printf ''%s\n'' NPMPATH=${NM:-none}; ' +
    'printf ''%s\n'' NPMPREFIX=$(npm config get prefix 2>/dev/null || echo none); ' +
    'NB=$(command -v n8n 2>/dev/null); printf ''%s\n'' N8NPATH=${NB:-none}; ' +
    'unset IFS; ' +
    'echo NODEVER=$(node -v 2>/dev/null || echo none); ' +
    'echo NPMVER=$(npm -v 2>/dev/null || echo none); ' +
    'echo N8NVER=$(n8n --version 2>/dev/null || echo none); ' +
    'echo MACHINE=$(uname -m); ' +
    'echo NETMODE=$(wslinfo --networking-mode 2>/dev/null || echo none); ' +
    'I=no; case $(cat /proc/net/if_inet6 2>/dev/null) in *00000000000000000000000000000001*) I=yes;; esac; echo IPV6=$I; ' +
    'set +f; L=glibc; for F in /lib/ld-musl-*; do if [ -e $F ]; then case $(ldd --version 2>&1) in *GLIBC*|*GNU*) ;; *) L=musl;; esac; fi; done; echo LIBC=$L';
end;

// Made-up answers for the dry run, in the same KEY=value form.
procedure WslFakeAnswer(const PathHint: String; var Lines: TArrayOfString);
var
  User, Home, Node, NodePath, Prefix, N8nPath: String;
begin
  SetArrayLength(Lines, 0);
  User := GNewUser;
  if (User = '') or SwitchGiven('FAKEWSLUSER') then User := Switch('FAKEWSLUSER', 'ken');
  if User = 'none' then Exit;
  if User = 'root' then Home := '/root' else Home := '/home/' + User;
  Home := PathFromRecord(Switch('FAKEWSLHOME', Home));
  Node := Switch('FAKEWSLNODE', '24.11.0');
  if GWslNodeAdded then Node := '24.24.0';
  N8nPath := '/usr/bin/n8n';
  if Node = 'none' then
  begin
    NodePath := 'none';
    Prefix := 'none';
  end
  else if WslOwnNode(PathHint) <> '' then
  begin
    NodePath := PathHint + '/node';
    Prefix := WslOwnNode(PathHint);
    if not GWslNodeAdded then N8nPath := PathHint + '/n8n';
  end
  else if SwitchGiven('FAKEWSLNVM') then
  begin
    NodePath := Home + '/.nvm/versions/node/v' + Node + '/bin/node';
    Prefix := Home + '/.nvm/versions/node/v' + Node;
  end
  else if SwitchGiven('FAKEWSLNODEDIR') and not GWslNodeAdded then
  begin
    NodePath := PathFromRecord(Switch('FAKEWSLNODEDIR', '')) + '/node';
    Prefix := WslUp(NodePath, 2);
  end
  else
  begin
    NodePath := '/usr/bin/node';
    Prefix := '/usr';
  end;
  if SwitchGiven('FAKEWSLPREFIX') and (Node <> 'none') then Prefix := Switch('FAKEWSLPREFIX', '/usr');
  WslAddLine(Lines, 'WSLUSER=' + User);
  WslAddLine(Lines, 'WSLHOME=' + Home);
  WslAddLine(Lines, 'OSID=' + Switch('FAKEWSLOS', 'ubuntu'));
  WslAddLine(Lines, 'OSLIKE=none');
  if SwitchGiven('FAKEWSLNOBASH') then WslAddLine(Lines, 'HASBASH=none') else WslAddLine(Lines, 'HASBASH=/usr/bin/bash');
  WslAddLine(Lines, 'NODEPATH=' + NodePath);
  if Node = 'none' then
  begin
    WslAddLine(Lines, 'NODEVER=none');
    WslAddLine(Lines, 'NPMPATH=none');
    WslAddLine(Lines, 'NPMVER=none');
  end
  else
  begin
    WslAddLine(Lines, 'NODEVER=v' + Node);
    if SwitchGiven('FAKEWSLNONPM') and not GWslNodeAdded then
    begin
      Prefix := 'none';
      WslAddLine(Lines, 'NPMPATH=none');
      WslAddLine(Lines, 'NPMVER=none');
    end
    else
    begin
      WslAddLine(Lines, 'NPMPATH=' + WslDirOf(NodePath) + '/npm');
      WslAddLine(Lines, 'NPMVER=11.6.1');
    end;
  end;
  WslAddLine(Lines, 'NPMPREFIX=' + Prefix);
  if Switch('FAKEWSLN8N', 'none') = 'none' then
  begin
    WslAddLine(Lines, 'N8NPATH=none');
    WslAddLine(Lines, 'N8NVER=none');
  end
  else
  begin
    WslAddLine(Lines, 'N8NPATH=' + N8nPath);
    WslAddLine(Lines, 'N8NVER=' + Switch('FAKEWSLN8N', 'none'));
  end;
  WslAddLine(Lines, 'MACHINE=' + Switch('FAKEWSLMACHINE', 'x86_64'));
  WslAddLine(Lines, 'NETMODE=' + Switch('FAKEWSLNETMODE', 'nat'));
  if SwitchGiven('FAKEWSLNOIPV6') then WslAddLine(Lines, 'IPV6=no') else WslAddLine(Lines, 'IPV6=yes');
  if Switch('FAKEWSLOS', '') = 'alpine' then N8nPath := 'musl' else N8nPath := 'glibc';
  WslAddLine(Lines, 'LIBC=' + Switch('FAKEWSLLIBC', N8nPath));
end;

// Who runs npm, and where Node.js lives. These are the rules of the old batch installer:
//   - a Node.js (or npm prefix) in a user's home folder, or managed by nvm, is installed into as that user;
//     a root-owned tree must never appear in it
//   - everything else is a system-wide Node.js, and is installed into as root
//   - when the default user is root, root it is
procedure WslWorkOutRoles;
var
  Extra: String;
begin
  // (See WslNpmScript.)
  if WslOwnNode(WslDirOf(GWslNodePath)) <> '' then GWslNpmPrefix := WslOwnNode(WslDirOf(GWslNodePath));
  GWslAsRoot := True;
  if Copy(GWslNpmPrefix, 1, 6) = '/home/' then GWslAsRoot := False;
  if WslIsNvmPath(GWslNpmPrefix) then GWslAsRoot := False;
  GWslIsNvm := WslIsNvmPath(GWslNodePath);
  if GWslUser = 'root' then GWslAsRoot := True;
  if GWslNodePath = 'none' then
    GWslNodeBin := '/usr/local/bin'
  else
    GWslNodeBin := WslDirOf(GWslNodePath);
  GWslNodeOk := (NodeLineOf(GWslNodeVer) = PrivateNodeLine) and (Pos(':', GWslNodeBin) = 0);       // no folder with a colon can be in a PATH

  // npm puts the n8n command in  <prefix>/bin.  That is the folder of node nearly always, but not when
  // npm is set to use a folder of its own (like ~/.npm-global), and then that folder must be on the PATH too.
  GWslBinPath := GWslNodeBin;
  if WslIsPath(GWslNpmPrefix) and (Pos(':', GWslNpmPrefix) = 0) then
  begin
    Extra := GWslNpmPrefix + '/bin';
    if (Extra <> GWslNodeBin) and (Extra <> '/usr/local/bin') and (Extra <> '/usr/bin') and (Extra <> '/bin') then
      GWslBinPath := GWslNodeBin + ':' + Extra;
  end;
end;

// Keeps what the probe printed. False when the distribution did not answer at all.
function WslReadAnswer(const Lines: TArrayOfString): Boolean;
begin
  GWslUser := WslValue(Lines, 'WSLUSER', '');
  GWslHome := WslValue(Lines, 'WSLHOME', '');
  if (Length(GWslHome) > 1) and (GWslHome[Length(GWslHome)] = '/') then
    Delete(GWslHome, Length(GWslHome), 1);
  GWslOsId := Lowercase(WslValue(Lines, 'OSID', 'none'));
  GWslOsLike := Lowercase(WslValue(Lines, 'OSLIKE', 'none'));
  GWslHasBash := WslValue(Lines, 'HASBASH', 'none') <> 'none';
  GWslNodePath := WslValue(Lines, 'NODEPATH', 'none');
  GWslNodeVer := WslNumber(WslValue(Lines, 'NODEVER', 'none'));
  if GWslNodeVer = '' then GWslNodeVer := 'none';
  GWslNpmPath := WslValue(Lines, 'NPMPATH', 'none');
  GWslNpmVer := WslNumber(WslValue(Lines, 'NPMVER', 'none'));
  if GWslNpmVer = '' then GWslNpmVer := 'none';
  GWslNpmPrefix := WslValue(Lines, 'NPMPREFIX', 'none');
  GWslN8nPath := WslValue(Lines, 'N8NPATH', 'none');
  GWslN8nVer := WslNumber(WslValue(Lines, 'N8NVER', 'none'));
  if GWslN8nVer = '' then GWslN8nVer := 'none';
  GWslMachine := WslValue(Lines, 'MACHINE', 'unknown');
  GWslMusl := WslValue(Lines, 'LIBC', '') = 'musl';
  GWslNetMode := Lowercase(WslValue(Lines, 'NETMODE', 'none'));
  GNoIpv6 := WslValue(Lines, 'IPV6', '') = 'no';
  // Programs found on a Windows drive (the Windows PATH is behind the Linux one) are not part of Linux.
  if WslIsWindowsPath(GWslNodePath) then
  begin
    GWslNodePath := 'none';
    GWslNodeVer := 'none';
  end;
  if WslIsWindowsPath(GWslNpmPath) then
  begin
    GWslNpmPath := 'none';
    GWslNpmVer := 'none';
    GWslNpmPrefix := 'none';
  end;
  if WslIsWindowsPath(GWslN8nPath) then
  begin
    GWslN8nPath := 'none';
    GWslN8nVer := 'none';
  end;
  WslWorkOutRoles;
  Result := GWslUser <> '';
end;

// Asks the distribution about itself. False when it did not answer.
function WslAsk(const PathHint: String): Boolean;
var
  Lines: TArrayOfString;
  Code, I: Integer;
  Params: String;
begin
  Params := WslSh(GWslDistro, False, 'sh', WslProbeScript(PathHint));
  GWslAnswerText := '';
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    WslFakeAnswer(PathHint, Lines);
  end
  else
  begin
    FileLog('> ' + WslExe + ' ' + Params);
    SetArrayLength(Lines, 0);
    if not CaptureTool(WslExe, Params, Lines, Code) then
      FileLog('  wsl.exe could not be started');
    for I := 0 to GetArrayLength(Lines) - 1 do
    begin
      FileLog('  ' + WslNoNul(Lines[I]));
      if (I < 4) and (Trim(WslNoNul(Lines[I])) <> '') then
        GWslAnswerText := GWslAnswerText + Trim(WslNoNul(Lines[I])) + #13#10;
    end;
  end;
  Result := WslReadAnswer(Lines);
end;

// Where to look for Node.js first. When the n8n of this folder has a Node.js that only n8n uses, that is the one.
function WslHintFrom(const Dir: String): String;
var
  Bin: String;
begin
  Result := '/usr/local/bin';
  Bin := InstallRecord(Dir, 'wsl_binpath');
  if (InstallRecord(Dir, 'method') = MethodWsl) and (CompareText(InstallRecord(Dir, 'wsl_distro'), Cfg.WslDistro) = 0) and (WslOwnNode(Bin) <> '') then
    Result := Bin;
end;

// A look inside the chosen distribution for the pages, once for each one. False when that is not possible, or when Linux does not answer.
function WslLookInside: Boolean;
var
  Hint: String;
begin
  Result := False;
  if GWslDistro <> Cfg.WslDistro then
  begin
    GWslHome := '';                                      // it is the one of another distribution
    GWslLooked := '';
  end;
  GWslDistro := Cfg.WslDistro;
  if UpdatesWsl or (WslArg(GWslDistro) = '') then Exit;
  if not GDryRun and not FileExists(WslExe) then Exit;
  Hint := WslHintFrom(CutBackslash(WizardDirValue));
  Result := GWslLooked = GWslDistro + '|' + Hint;
  if Result then Exit;
  GWslLooked := '';
  ShowBusy(True);
  try
    Result := WslAsk(Hint);
  finally
    ShowBusy(False);
  end;
  if Result then GWslLooked := GWslDistro + '|' + Hint;
end;

// The home folder of the Linux user in the chosen distribution, or '' when Linux does not say it.
function HomeInWsl: String;
begin
  Result := '';
  if (GWslDistro <> Cfg.WslDistro) or (GWslHome = '') then
    if not WslLookInside then Exit;
  Result := GWslHome;
end;

// ---------------------------------------------------------------------------
// The network of WSL2, and the address that n8n listens on
// ---------------------------------------------------------------------------

// Linux has the network of Windows itself. Then n8n listens on this computer only, or on every address of it. (A distribution that Setup is going to convert to
// WSL2 says more about its network after that, and the pages count with the usual mode.)
function WslSharesNetwork: Boolean;
begin
  Result := (WslDistroIsV1(Cfg.WslDistro) and not ConvertsWsl1) or (GWslNetMode = 'mirrored');
end;

function WslNoIpv6: Boolean;
begin
  Result := GNoIpv6 and not ConvertsWsl1;
end;

// Linux is in a virtual machine that other devices do not see, so Windows has to forward the port (see forwarding.iss). That is how it is with nat, the usual mode,
// and with bridged. consomme and virtioproxy open each port of Linux on this computer for other devices too.
function WslIsBehindWindows: Boolean;
begin
  Result := not WslSharesNetwork and (GWslNetMode <> 'consomme') and (GWslNetMode <> 'virtioproxy');
end;

// The folder with the settings that the new n8n is going to have, when it stays in its distribution. Or ''.
function WslSettingsFrom(const Dir: String): String;
begin
  if GBusy then Result := GBackupToRestore else Result := BackupFor(Dir);
  Result := SettingsOf(Result, Dir);
  if (InstallRecord(Result, 'method') <> MethodWsl) or (CompareText(InstallRecord(Result, 'wsl_distro'), Cfg.WslDistro) <> 0) then Result := '';
end;

// The address that somebody has given to n8n in these settings, or ''. It stays. (Setup gives it one of these three.)
function WslOwnListen(const Dir: String): String;
var
  From: String;
begin
  Result := '';
  From := WslSettingsFrom(Dir);
  if From = '' then Exit;
  if not InstallSetting(From, 'N8N_LISTEN', Result) or (Result = '0.0.0.0') or (Result = '127.0.0.1') or (Result = '::') then Result := '';
end;

// Asks again how the network works. That is something else after a distribution has been converted to WSL2.
procedure WslAskNetwork;
begin
  GWslLooked := '';
  WslLookInside;
end;

// Where n8n listens in Linux. Behind Windows it can be opened on this computer when it listens on 0.0.0.0. Setup forwards the port to [::1], and there it is only
// when it listens on ::. (As long as Windows has that forwarding, nothing else can have the port on this computer.) An n8n that stays in its distribution
// keeps its address when nothing about the network changes. (The conversion to WSL2 changes it.)
procedure WslChooseListen;
var
  From, Listen: String;
begin
  GWslListen := '0.0.0.0';
  if WslIsBehindWindows then
  begin
    if IsForwardedToWsl(Cfg.Port) then GWslListen := '::';
  end
  else if WslSharesNetwork and not Cfg.Lan then
    GWslListen := '127.0.0.1';
  From := WslSettingsFrom(AppDir);
  if From = '' then Exit;
  if not InstallSetting(From, 'N8N_LISTEN', Listen) or (Listen = '') then
    LogNoLine(SettingsFile(From), 'N8N_LISTEN', GWslListen)
  else if WslOwnListen(AppDir) <> '' then
    GWslListen := Listen
  else if not Cfg.Lan and not InstallLan(From) and (GWslListen <> '::') and (Listen <> '::') and (GConverted = '') then
    GWslListen := Listen;
end;

// The message about what is wrong with the answers, or '' when they are fine to use.
function WslProblemWithAnswer: String;
begin
  Result := '';
  if not WslIsPath(GWslHome) then
    Result := ErrorMessage('The home folder of ' + GWslUser + ' in ' + GWslDistro + ' could not be determined.',
      'Run "wsl ' + WslArg(GWslDistro) + '" in a terminal, check that "echo $HOME" shows a folder, then run Setup again.', '');
end;

// ---------------------------------------------------------------------------
// The connection of WSL2, and its restart
//
// When a step fails that needs the internet, Setup asks whether Linux has a connection, and then whether Windows has one. When only
// Linux has none, a restart of WSL2 can bring it back. That closes all Linux programs, so the user decides about it.
// ---------------------------------------------------------------------------

// What a restart of WSL2 ends. (A WSL2 that does not respond cannot say whether Docker Desktop runs in it.)
function WslCloses: String;
begin
  Result := 'All running Linux programs are closed.';
  if GDockerInWsl or ((GWslProblem = 'timeout') and (DockerAnswers or (GDockerState = 'timeout'))) then
    Result := 'All running Linux programs and Docker containers are stopped.';
end;

// Runs  wsl --shutdown  and returns 'ok', 'timeout' when it has not ended after 15 seconds, or its error message.
// Test mode: /FAKEWSLSHUTDOWN="ok|stuck|" has the result of each one.
function ShutDownWsl(const Force: Boolean): String;
var
  Lines: TArrayOfString;
  Params, Detail: String;
  Code: Integer;
begin
  if GDryRun then
  begin
    Params := ' --shutdown';
    if Force then Params := Params + ' --force';
    FileLog('(dry run) would run: ' + WslExe + Params);
    Result := NextFake('FAKEWSLSHUTDOWN');
    if Result = '' then Result := 'ok';
    if Result = 'stuck' then Result := 'timeout' else GWslAwake := True;
    Exit;
  end;
  Params := '';
  if Force then Params := '-Force';
  UnpackScript('common.ps1');
  Code := RunHelperCapture('wsl-shutdown.ps1', Params, Lines);
  SplitOnce(FirstNonEmpty(Lines), '|', Result, Detail);
  if Result = 'failed' then Result := Detail
  else if Code < 0 then Result := 'PowerShell could not be started.'
  else if (Code <> 0) or (Result = '') then Result := OddAnswer(FirstNonEmpty(Lines), Code);
end;

// Shuts WSL2 down. It starts again with the next command. Returns '' or why it could not be restarted. The user can decide against a
// forced shutdown: then the result is '' too, and GWslRestarted is still False.
function RestartWsl: String;
begin
  Result := '';
  Step('Restarting WSL2...');
  Result := ShutDownWsl(False);
  if Result = 'timeout' then
  begin
    Result := '';
    if not AskYesNo('WSL2 could not be shut down.' + #13#10#13#10 + 'A forced shutdown can cause data loss in running Linux programs.' + #13#10#13#10 +
      'Do you want to force the shutdown?', False) then Exit;
    // It can have ended in the meantime.
    DetectWsl;
    if GWslProblem = 'timeout' then Result := ShutDownWsl(True) else Result := 'ok';
    if Result = 'timeout' then Result := NoResponse;
  end;
  if Result <> 'ok' then Exit;
  Result := '';
  GWslRestarted := True;
  DetectWsl;
  if GWslProblem = 'timeout' then Result := NoResponse;
end;

// Before Linux programs are closed. n8n is not one of those that are just closed.
procedure StopEarlierWslN8n; forward;
procedure StopN8nFirst;
begin
  if GWslStopped or SwitchesOption(AppDir) then Exit;
  RememberPorts;
  StopEarlierWslN8n;
  GWslStartAgain := GN8nRan;
end;

// Asks whether the step runs again, now or after a restart of WSL2. False: the user has canceled.
function AskRestartWsl(const State, ToDo, Error: String): Boolean;
var
  Title, Why: String;
  Answer: Integer;
begin
  Title := WizardForm.StatusLabel.Caption;
  repeat
    Answer := AskWithButtons(mbError, MB_ABORTRETRYIGNORE,
      ErrorMessage(State, WithSpace(ToDo, 'Restarting WSL2 may resolve this. ' + WslCloses), Error), ['Try again', 'Restart WSL2', 'Cancel'], 2);
    if Answer = 1 then
    begin
      StopN8nFirst;
      Why := RestartWsl;
      if Why <> '' then Fail(ErrorMessage('WSL2 could not be restarted.', 'Restart Windows, then run Setup again.', Why));
    end;
  until (Answer <> 1) or GWslRestarted;
  Result := Answer <> 2;
  if Result then Step(Title);
end;

// Has one of these lines one of these words in it? (There is a | between them.)
function HasOneOf(const Lines: TArrayOfString; const Words: String): Boolean;
var
  Rest, Word: String;
  I: Integer;
begin
  Result := False;
  Rest := Words;
  while Rest <> '' do
  begin
    SplitOnce(Rest, '|', Word, Rest);
    for I := 0 to GetArrayLength(Lines) - 1 do
      if Pos(Word, Lines[I]) > 0 then Result := True;
  end;
end;

// Has this Linux a connection to the internet? npm takes the same way as an installation does, with its proxy. Without it, curl, wget or
// getent ask for nodejs.org. Only an error of the connection itself counts, and no other one, like that of a certificate.
// Test mode: /FAKEWSLNET="none|ok|" has the answer to each question (ok, none, or anything else when the check says nothing).
function WslHasConnection: Boolean;
var
  Lines: TArrayOfString;
  Params, Tool, Fake: String;
  Code: Integer;
begin
  Result := True;
  if GWslNpmVer <> 'none' then
    Params := WslSh(GWslDistro, GWslAsRoot, 'sh', WslNpmScript(GWslBinPath, 'ping --fetch-retries=0 --fetch-timeout=15000 2>&1; echo NETCODE=$?'))
  else
    Params := WslSh(GWslDistro, False, 'sh', 'set -f; ' + WslScriptStart + 'LC_ALL=C; export LC_ALL; A=' + NodeDownloads + 'SHASUMS256.txt; ' +
      'if command -v curl >/dev/null 2>&1; then T=curl; R=$(curl -sS -o /dev/null --max-time 15 $A 2>&1); C=$?; ' +
      'elif command -v wget >/dev/null 2>&1; then T=wget; R=$(wget -nv -T 15 -t 1 -O /dev/null $A 2>&1); C=$?; ' +
      'else T=getent; L=; if command -v timeout >/dev/null 2>&1; then L=''timeout 15''; fi; R=$($L getent hosts nodejs.org 2>&1); C=$?; fi; ' +
      'echo NETTOOL=$T; echo NETCODE=$C; echo NETSAID=$R');
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    Fake := NextFake('FAKEWSLNET');
    Result := Fake <> 'none';
    Exit;
  end;
  FileLog('> ' + WslExe + ' ' + Params);
  if not CaptureTool(WslExe, Params, Lines, Code) then Exit;
  for Code := 0 to GetArrayLength(Lines) - 1 do
    FileLog('  ' + WslNoNul(Lines[Code]));
  Tool := WslValue(Lines, 'NETTOOL', 'npm');
  Code := StrToIntDef(WslValue(Lines, 'NETCODE', ''), 0);
  if Tool = 'npm' then
    Result := (Code = 0) or not HasOneOf(Lines, 'ECONNRESET|ENOTFOUND|ETIMEDOUT|ERR_SOCKET_TIMEOUT|EAI_FAIL|syscall getaddrinfo|syscall connect')
  else if Tool = 'curl' then
    Result := (Code <> 6) and (Code <> 7) and (Code <> 28)
  else if Tool = 'wget' then
    // (4 is the code of GNU wget for it. The one of BusyBox has 1 for everything.)
    Result := (Code <> 4) and not ((Code = 1) and HasOneOf(Lines, 'bad address|connect to remote host|timed out'))
  else
    Result := (Code <> 2) and (Code <> 124);
end;

// Has Windows one? It is asked for the same address.
// Test mode: /FAKENET=none for a Windows without a connection.
function WindowsHasConnection: Boolean;
var
  Lines: TArrayOfString;
  Url: String;
begin
  Result := Switch('FAKENET', '') <> 'none';
  if GDryRun then Exit;
  Url := NodeDownloads + 'SHASUMS256.txt';
  if GWslNpmVer <> 'none' then Url := 'https://registry.npmjs.org/-/ping';
  UnpackScript('common.ps1');
  Result := (RunHelperCapture('connection.ps1', '-Url ' + Q(Url), Lines) <> 0) or (Pos('no|', FirstNonEmpty(Lines)) <> 1);
end;

// A step in Linux has failed. Is that because Linux has no connection?
function WslIsOffline: Boolean;
var
  Title: String;
begin
  GWslToDo := '';
  Title := WizardForm.StatusLabel.Caption;
  Step('Testing the internet connection in ' + GWslDistro + '...');
  Result := not WslHasConnection;
  WizardForm.StatusLabel.Caption := Title;
end;

// It is. True when the step runs again. State says what did not work, and Error is the error message.
function WslConnects(const State, Error: String): Boolean;
begin
  Result := False;
  if not WindowsHasConnection then
  begin
    if SomebodyIsThere then
      Result := RepeatStep(State, 'Check the internet connection, then click Try again.', Error)
    else
      GWslToDo := 'Check the internet connection, then run Setup again.';
  end
  else if not SomebodyIsThere then
    GWslToDo := 'WSL2 has no internet connection. Run "wsl --shutdown", then run Setup again.'
  else if GWslRestarted then
    Result := RepeatStep(State, 'WSL2 has no internet connection. A VPN or firewall may block it. ' + ResolveError, Error)
  else
    Result := AskRestartWsl(State, 'WSL2 has no internet connection.', Error);
end;

// RepeatStep for a step in Linux that needs the internet. After it, GWslToDo has what the last message says about the connection.
function WslRepeatStep(const State, ToDo, Error: String): Boolean;
begin
  if WslIsOffline then Result := WslConnects(State, Error) else Result := RepeatStep(State, ToDo, Error);
end;

// Runs a script in Linux that needs the internet, and returns its exit code. What it prints goes to the log file. When Linux has no
// connection, the user can run it again, and State is the first line of the message about it.
function WslRunOnline(const AsRoot: Boolean; const Shell, Script, State: String): Integer;
var
  Said: String;
begin
  repeat
    GQuiet := True;
    Result := RunTool(WslExe, WslSh(GWslDistro, AsRoot, Shell, Script), '');
    GQuiet := False;
    if (Result = 0) or not WslIsOffline then Exit;
    Said := Trim(WslLastLines);
  until not WslConnects(State, Said);
  Fail(ErrorMessage(State, GWslToDo, Said));
end;

// The look inside that the installation cannot do without.
procedure WslMustAsk(const PathHint: String);
var
  State, Said: String;
  Again: Boolean;
begin
  State := 'Commands could not be run in ' + GWslDistro + '.';
  while not WslAsk(PathHint) do
  begin
    Said := Trim(GWslAnswerText);
    if not SomebodyIsThere then Fail(ErrorMessage(State, 'Run "wsl --shutdown", then run Setup again.', Said));
    if GWslRestarted then Again := RepeatStep(State, ResolveError, Said) else Again := AskRestartWsl(State, '', Said);
    if not Again then Fail(ErrorMessage(State, '', Said));
  end;
end;

// ---------------------------------------------------------------------------
// Node.js
// ---------------------------------------------------------------------------

const
  OtherLinux = 'Select a different Linux distribution or install option.';
  TarIsMissing = 'tar is not installed.';

// How this Linux installs packages: DEB (Debian, Ubuntu), RPM (Fedora, Red Hat), PAC (Arch),
// ZYP (openSUSE), APK (Alpine), or '' when unknown.
function WslPackageFamily: String;
begin
  Result := '';
  if (GWslOsId = 'ubuntu') or (GWslOsId = 'debian') or WslHasWord(GWslOsLike, 'debian') or WslHasWord(GWslOsLike, 'ubuntu') then
    Result := 'DEB'
  else if (GWslOsId = 'fedora') or (GWslOsId = 'rhel') or WslHasWord(GWslOsLike, 'fedora') or WslHasWord(GWslOsLike, 'rhel') then
    Result := 'RPM'
  else if (GWslOsId = 'alpine') or WslHasWord(GWslOsLike, 'alpine') then
    Result := 'APK'
  else if GWslOsId = 'arch' then
    Result := 'PAC'
  else if (GWslOsId = 'opensuse-leap') or (GWslOsId = 'opensuse-tumbleweed') then
    Result := 'ZYP';
end;

// Can n8n use the Node.js that is there? (The search for updates has found out which one the newest n8n needs.)
function WslNodeFits: Boolean;
begin
  Result := GWslNodeOk and (GWslNpmVer <> 'none') and not IsOlder(GWslNodeVer, NodeNeeds(CutBackslash(WizardDirValue)));
end;

// Does a Node.js that only n8n uses give way to a new one? The rules are those of npm folder install, see WhyInstalledFresh.
function WslRenewsNode: Boolean;
begin
  Result := (WslOwnNode(WslDirOf(GWslNodePath)) <> '') and
    (IsRepair or not WslNodeFits or (GWslN8nVer = 'none') or (IsRestore and IsOlder(GWslN8nVer, GRestored.Version)));
end;

// How Node.js v24 gets into this Linux: '' when it is there, 'pkg' (system packages, as root), 'nvm' (as the user), or 'own': in a folder of
// its own, where only n8n uses it. A Node.js that is there stays as it is. Only the packages replace one, because Linux has one place for theirs.
function WslNodeRoute: String;
var
  Family: String;
begin
  Result := '';
  if WslNodeFits and not WslRenewsNode then Exit;
  Result := 'own';
  if (GWslNodePath <> 'none') and not WslSafePath(GWslNodePath) then Exit;
  if (WslOwnNode(WslDirOf(GWslNodePath)) <> '') or (GWslNodeOk and (GWslNpmVer = 'none')) then Exit;
  Family := WslPackageFamily;
  if not GWslAsRoot then
  begin
    if GWslIsNvm and GWslHasBash then Result := 'nvm';
  end
  // nodejs.org has no Node.js for Alpine Linux on ARM, but Alpine Linux has a package of this line.
  else if (Family = 'DEB') or (Family = 'RPM') or (Family = 'PAC') or (Family = 'ZYP') or ((Family = 'APK') and (GWslMachine = 'aarch64')) then
    Result := 'pkg';
end;

// How the name of the file on nodejs.org ends that is for this Linux. '' when there is none.
function WslNodeEnding: String;
begin
  Result := '';
  if (GWslMachine = 'x86_64') and GWslMusl then
    Result := '-linux-x64-musl.tar.gz'
  else if GWslMachine = 'x86_64' then
    Result := '-linux-x64.tar.gz'
  else if (GWslMachine = 'aarch64') and not GWslMusl then
    Result := '-linux-arm64.tar.gz';
end;

// The Node.js inside Linux, for the log.
function WslNodeText: String;
begin
  if GWslNodeVer = 'none' then
    Result := 'Node.js: Not installed'
  else if GWslNpmVer = 'none' then
    Result := NodeOf(GWslNodeVer) + ' (without npm): ' + GWslNodePath
  else
    Result := NodeOf(GWslNodeVer) + ' (npm version ' + GWslNpmVer + '): ' + GWslNodePath;
end;

// Why it is not the one that n8n is going to use, for the log.
function WslNodeWhy: String;
var
  Needs: String;
begin
  Needs := NodeNeeds(CutBackslash(WizardDirValue));
  if GWslNodeVer = 'none' then
    Result := 'Node.js is not installed in ' + GWslDistro + '. ' + NewNode + ' is required.'
  else if not GWslNodeOk then
    Result := NodeOf(GWslNodeVer) + ' in ' + GWslDistro + ' is not supported. ' + NewNode + ' is required.'
  else if GWslNpmVer = 'none' then
    Result := NodeOf(GWslNodeVer) + ' is installed in ' + GWslDistro + ', but npm was not found.'
  else if IsOlder(GWslNodeVer, Needs) then
    Result := N8nOf(GInstalls[InstallIndex(CutBackslash(WizardDirValue))].Newest) + ' requires ' + NodeOf(Needs) + ' or later (installed version: ' + GWslNodeVer + ').'
  else if IsRepair then
    Result := 'Repair selected.'
  else if GWslN8nVer = 'none' then
    Result := 'The n8n installation is damaged.'
  else
    Result := N8nOf(GRestored.Version) + ' is later than the installed version and may require a later version of Node.js.';
end;

// Where the setup script of the packages comes from.
function WslNodeSite(const Family: String): String;
begin
  if Family = 'DEB' then
    Result := 'https://deb.nodesource.com'
  else
    Result := 'https://rpm.nodesource.com';
end;

// zypper, the package tool of openSUSE. It leaves its exit code in $C, where 0 means that the packages are there.
// From 100 on its codes only tell something about a run that went well (102, 103: something should be restarted, 106: one of
// the package sources could not be reached, 107: a script of a package complained), with two exceptions: 104 = a package
// was not found, and then nothing is installed, and 105 = zypper was stopped.
function WslZypper(const Packages: String): String;
begin
  Result := 'zypper --non-interactive install ' + Packages + '; C=$?; case $C in 10[2367]) C=0;; esac; ';
end;

// The commands that add Node.js v24 from the system packages (run as root), or put it in the place of an older one.
// The NodeSource setup script is saved to a file first, so a failed download stops the install here
// (in a pipe,  curl | bash  would carry on with the Node.js of the distribution, which is too old).
// dnf install leaves a Node.js that is already there as it is, so dnf upgrade comes after it.
// Arch and openSUSE have a package for the 24 line itself; nodejs-lts-krypton is Arch's name for it. nodejs-lts-jod is the
// 22 line, which this installer added up to version 0.3.1. The two cannot be there together, and pacman --noconfirm answers
// no when it has to remove one for the other. --ask 4 turns that answer round, and it is only given for nodejs-lts-jod.
// Alpine has one package for Node.js, and ~ asks for this line of it.
function WslPackageScript(const Family: String): String;
begin
  Result := WslScriptStart;
  if Family = 'DEB' then
    Result := Result + 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq curl ca-certificates python3 make g++ && ' +
      'curl -fsSL ' + WslNodeSite(Family) + '/setup_' + PrivateNodeLine + '.x -o /tmp/n8n-nodesource.sh && bash /tmp/n8n-nodesource.sh && apt-get install -y -qq nodejs'
  else if Family = 'RPM' then
    Result := Result + 'curl -fsSL ' + WslNodeSite(Family) + '/setup_' + PrivateNodeLine + '.x -o /tmp/n8n-nodesource.sh && bash /tmp/n8n-nodesource.sh && ' +
      'dnf install -y -q nodejs gcc-c++ make python3 && dnf upgrade -y -q nodejs'
  else if Family = 'PAC' then
    Result := Result + 'pacman -Sy --noconfirm $(pacman -Qq nodejs-lts-jod >/dev/null 2>&1 && echo --ask 4) nodejs-lts-krypton npm python make gcc curl ca-certificates'
  else if Family = 'ZYP' then
    Result := Result + WslZypper('nodejs' + PrivateNodeLine + ' npm' + PrivateNodeLine + ' python3 make gcc-c++ curl ca-certificates') + 'exit $C'
  else
    Result := Result + 'apk add --no-cache ''nodejs~' + PrivateNodeLine + ''' npm';
end;

// nvm is a shell function that needs bash (under dash it quietly fails to find versions). It keeps its
// versions in <nvm folder>/versions/node/<version>/bin/node, so the nvm folder is five levels above node.
// The default alias of nvm is left alone: the start script puts the right folder on the PATH itself.
function WslNvmHead: String;
begin
  Result := WslScriptStart + 'NR=' + WslUp(GWslNodePath, 5) + '; if [ ! -s $NR/nvm.sh ]; then NR=$HOME/.nvm; fi; ';
end;

// The commands that install small tools with the package tool of a family, or with the one that is there when the family is not known.
function WslToolScript(const Family, Tools: String): String;
begin
  Result := 'apk add --no-cache ' + Tools;
  if Family = 'DEB' then Result := 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq ' + Tools;
  if Family = 'RPM' then Result := 'dnf install -y -q ' + Tools;
  if Family = 'PAC' then Result := 'pacman -Sy --noconfirm ' + Tools;
  // 104 = not found. Then the refresh says why, when the package sources of an old openSUSE cannot be used any more.
  if Family = 'ZYP' then Result := WslZypper(Tools) + 'case $C in 104) zypper --non-interactive --quiet refresh;; esac; exit $C';
  if Family = '' then
    Result := 'if command -v apt-get >/dev/null; then ' + WslToolScript('DEB', Tools) + '; elif command -v dnf >/dev/null; then ' + WslToolScript('RPM', Tools) +
      '; elif command -v zypper >/dev/null; then ' + WslToolScript('ZYP', Tools) + '; elif command -v pacman >/dev/null; then ' + WslToolScript('PAC', Tools) +
      '; elif command -v apk >/dev/null; then ' + WslToolScript('APK', Tools) + '; else echo NO_PACKAGE_TOOL; exit 1; fi';
end;

// Are these programs there? (Their names are separated by spaces.)
function WslHasTools(const Tools: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := not SwitchGiven('FAKEWSLNOTAR');
  if GDryRun then Exit;
  Result := CaptureTool(WslExe, WslSh(GWslDistro, False, 'sh', 'for T in ' + Tools + '; do command -v $T >/dev/null || exit 1; done'), Lines, Code) and
    (Code = 0);
end;

// Installs tar, or tar and gzip. The backup is made with tar, and the Node.js of nodejs.org is unpacked with both. Some Linux systems come
// without them, like openSUSE Leap. Returns '' or why it did not work.
function WslBringTar(const Tools: String): String;
var
  Code: Integer;
begin
  Result := '';
  Code := WslRunOnline(True, 'sh', WslScriptStart + WslToolScript(WslPackageFamily, Tools), 'tar could not be installed in ' + GWslDistro + '.');
  if Code = 0 then
  begin
    GData.NoTar := False;
    Exit;
  end;
  Result := TarIsMissing;
  if Pos('NO_PACKAGE_TOOL', WslLastLines) = 0 then
    Result := WithCause('tar could not be installed in ' + GWslDistro + ' (exit code ' + IntToStr(Code) + ')', Trim(WslLastLines));
end;

// The same for the data.
function WslBringTarForData: String;
begin
  Result := WslBringTar('tar');
  if Result = TarIsMissing then
    Result := 'tar is not installed, and Setup cannot install it on this Linux distribution (ID: ' + GWslOsId + ').';
end;

procedure WslAddTar;
var
  Why: String;
begin
  // (An n8n that moves to Docker needs it for the copy, also without a backup.)
  if (GNoBackup and not MovesToDocker(AppDir)) or not GData.NoTar or (GData.Files = 0) then Exit;
  Step('Installing tar in ' + GWslDistro + ' (required for the backup)...');
  Why := WslBringTarForData;
  if Why = '' then Exit;
  if MovesToDocker(AppDir) or not GoOnWithout(Why) then
    Fail(NoBackup('No changes were made. Install tar in ' + GWslDistro + ' manually, then run Setup again.', Why));
end;

// The data of a backup is unpacked with tar inside Linux.
procedure WslNeedsTar;
var
  Why: String;
begin
  if WslHasTools('tar') then Exit;
  Step('Installing tar in ' + GWslDistro + ' (required to restore the backup)...');
  Why := WslBringTarForData;
  if Why <> '' then
    Fail(ErrorMessage('The backup cannot be restored.',
      'No changes were made. Install tar in ' + GWslDistro + ' manually, then run Setup again.', Why));
end;

function WslNoNode: String;
begin
  Result := NewNode + ' could not be installed in ' + GWslDistro + '.';
end;

// Downloads the Node.js that only n8n is going to use, and sees to it that Linux can unpack it.
procedure WslDownloadNode;
var
  FileName, Sha, Archive, Why: String;
begin
  if not WslHasTools('tar gzip') then
  begin
    Step('Installing tar in ' + GWslDistro + ' (required for Node.js)...');
    Why := WslBringTar('tar gzip');
    if Why <> '' then Fail(ErrorMessage(WslNoNode, OtherLinux, Why));
  end;
  Step('Downloading ' + NewNode + '...');
  FileName := NodeFile(WslNodeEnding, Sha);
  Archive := Download(NodeDownloads + FileName, FileName, Sha);
  GWslArchive := Archive;
end;

// Makes the folder for it, like /opt/n8n-installer/node-v24.24.0-linux-x64. Another installation can have one with that name, and an update makes
// a second one next to the first.
function WslMakeOwnFolder: String;
var
  Lines: TArrayOfString;
  Name: String;
  I, Code: Integer;
begin
  Name := ExtractFileName(GWslArchive);
  Name := OwnFolder + '/' + Copy(Name, 1, Length(Name) - Length('.tar.gz'));
  GQuiet := True;
  Code := RunTool(WslExe, WslSh(GWslDistro, True, 'sh', WslScriptStart + 'umask 022; mkdir -p ' + OwnFolder + ' || exit; D=' + Name +
    '; N=2; while [ -e $D ]; do D=' + Name + '-$N; N=$((N+1)); done; mkdir $D && echo NODEDIR=$D'), '');
  GQuiet := False;
  for I := 0 to 9 do
    WslAddLine(Lines, GLastLines[I]);
  Result := WslOwnNode(WslValue(Lines, 'NODEDIR', '') + '/bin');
  if GDryRun and (Code = 0) then Result := Name;
  if Result = '' then Fail(ErrorMessage(WslNoNode, '', ErrorOf('mkdir', Code)));
end;

// Unpacks the Node.js of nodejs.org into a folder of its own. Nothing else in Linux knows about it: it has no links and is not on the PATH of
// the user. The start script names it, and npm puts n8n into the same folder.
procedure WslAddOwnNode;
var
  Dir, Said: String;
  Code: Integer;
begin
  if GWslArchive = '' then WslDownloadNode;
  Step('Installing ' + NewNode + ' in ' + GWslDistro + '...');
  Dir := WslMakeOwnFolder;
  // When this run is cut off, the next one finds the folder with this.
  GWslMade := Dir;
  GMark.Place := Dir + '/bin/n8n';
  GMark.Other := '';
  GWslNewBinPath := Dir + '/bin';
  GWslNewRoot := True;
  if GMark.Kind = '' then SaveMark('change_distro', GWslDistro);
  SaveMark('change_place', PathForRecord(GMark.Place));

  repeat
    Code := RunWithInput(WslExe, WslArg(GWslDistro) + ' -u root --exec tar -xzf - -C ' + Dir + ' --no-same-owner --strip-components 1', '', GWslArchive);
    if Code = 0 then Break;
    Said := ErrorOf('tar', Code);
  until not RepeatStep(WslNoNode, ResolveError, Said);
  if Code <> 0 then Fail(ErrorMessage(WslNoNode, '', Said));

  if GWslMusl and (WslPackageFamily = 'APK') then
  begin
    // The Node.js for musl needs this library, and Alpine Linux does not have it from the start.
    Code := WslRunOnline(True, 'sh', WslScriptStart + 'apk info -e libstdc++ >/dev/null 2>&1 || apk add --no-cache libstdc++', WslNoNode);
    if Code <> 0 then Fail(ErrorMessage(WslNoNode, OtherLinux, ErrorOf('apk', Code)));
  end;

  Step('Verifying Node.js in ' + GWslDistro + '...');
  Code := RunTool(WslExe, WslSh(GWslDistro, False, 'sh', WslScriptStart + Dir + '/bin/node --version'), '');
  if Code <> 0 then
    Fail(ErrorMessage(NewNode + ' could not be started in ' + GWslDistro + '.', OtherLinux, ErrorOf('node', Code)));
  GWslNodeAdded := True;
  WslMustAsk(Dir + '/bin');
  LogLine(WslNodeText);
  if (WslOwnNode(WslDirOf(GWslNodePath)) <> Dir) or not GWslNodeOk or (GWslNpmVer = 'none') then
    Fail(ErrorMessage(WslNoNode, OtherLinux, WslNodeText));
  LogLine(NewNode + ' is installed in ' + OwnFolder + ' in ' + GWslDistro + ' and is used by n8n only.');
end;

// Returns '' or what did not work, for the log.
function WslAddNodeWithPackages(const Family: String): String;
var
  Code: Integer;
begin
  Result := '';
  Code := WslRunOnline(True, 'sh', WslPackageScript(Family), WslNoNode);
  if Code <> 0 then
    Result := NewNode + ' could not be installed with the ' + Family + ' packages (exit code ' + IntToStr(Code) + ').';
  GWslPathHint := '/usr/bin';
end;

// The same with nvm.
function WslAddNodeWithNvm: String;
var
  Code: Integer;
  Lines: TArrayOfString;
  Params, Bin: String;
begin
  Result := '';
  Code := WslRunOnline(False, 'bash',
    WslNvmHead + 'if [ -s $NR/nvm.sh ]; then . $NR/nvm.sh; nvm install ' + PrivateNodeLine + '; else echo nvm.sh was not found.; exit 1; fi', WslNoNode);
  if Code <> 0 then
  begin
    Result := NewNode + ' could not be installed with nvm (exit code ' + IntToStr(Code) + ').';
    Exit;
  end;

  // nvm only changes the PATH of interactive shells, so ask it where the new version went.
  Params := WslSh(GWslDistro, False, 'bash',
    WslNvmHead + '. $NR/nvm.sh >/dev/null 2>&1; NW=$(nvm which ' + PrivateNodeLine + ' 2>/dev/null); ' +
    'case $NW in /*) echo NVMBIN=$(dirname $NW);; *) echo NVMBIN=none;; esac');
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    Bin := GWslHome + '/.nvm/versions/node/v24.24.0/bin';
  end
  else
  begin
    FileLog('> ' + WslExe + ' ' + Params);
    Bin := 'none';
    if CaptureTool(WslExe, Params, Lines, Code) then
      Bin := WslValue(Lines, 'NVMBIN', 'none');
  end;
  GWslPathHint := Bin;
  if not WslIsPath(Bin) then
    Result := 'nvm installed ' + NewNode + ', but its installation folder could not be determined.';
end;

// Looks at the Node.js that is there, and changes nothing yet. Returns how the one for n8n gets into Linux, see WslNodeRoute. When it is known by now
// that it comes from nodejs.org, it is downloaded while n8n still runs.
function WslCheckNode: String;
begin
  LogLine(WslNodeText);
  Result := WslNodeRoute;
  if Result = '' then Exit;
  LogLine(WslNodeWhy);
  if (WslNodeEnding = '') and not ((Result = 'pkg') and (WslPackageFamily = 'APK')) then
    Fail(ErrorMessage(NewNode + ' is not available for this processor (' + GWslMachine + ').', 'Select a different install option.', ''));
  if Result = 'own' then WslDownloadNode;
end;

procedure WslAddNode(const Route: String);
var
  Family, Failed: String;
begin
  Family := WslPackageFamily;
  Failed := '';
  if Route = 'nvm' then
  begin
    // It is there already after an earlier install, because the version that nvm starts is left alone.
    Step('Installing ' + NewNode + ' in ' + GWslDistro + ' with nvm (this may take several minutes)...');
    LogLine('nvm installs the latest version of ' + NewNode + ' for ' + GWslUser + '. Other Node.js versions are not changed.');
    Failed := WslAddNodeWithNvm;
  end
  else if Route = 'pkg' then
  begin
    Step('Installing ' + NewNode + ' in ' + GWslDistro + ' (this may take several minutes)...');
    LogLine(NewNode + ' is installed for all users (as root) from ' + Family + ' packages.');
    Failed := WslAddNodeWithPackages(Family);
  end;
  if (Route <> 'own') and (Failed = '') then
  begin
    GWslNodeAdded := True;
    Step('Verifying Node.js in ' + GWslDistro + '...');
    WslMustAsk(GWslPathHint);
    LogLine(WslNodeText);
    if WslNodeFits then Exit;
    Failed := 'The ' + Family + ' packages did not provide a suitable version of ' + NewNode + '.';
    if Route = 'nvm' then Failed := 'nvm did not provide a suitable version of ' + NewNode + '.';
    GWslNodeAdded := False;
  end;
  if Failed <> '' then
  begin
    if WslNodeEnding = '' then Fail(ErrorMessage(WslNoNode, OtherLinux, ErrorOf('apk', 1)));
    LogLine(Failed + ' Setup downloads it from nodejs.org instead.');
  end;
  WslAddOwnNode;
end;

// ---------------------------------------------------------------------------
// n8n itself
// ---------------------------------------------------------------------------

// The command that npm makes for n8n.
function WslNpmExe: String;
begin
  Result := GWslNodeBin + '/n8n';
  if WslIsPath(GWslNpmPrefix) and (Pos(':', GWslNpmPrefix) = 0) then Result := GWslNpmPrefix + '/bin/n8n';
end;

// Runs  n8n --version  the way the start script will. True when it works; then Version is the version
// and GWslN8nExe the file the start script runs (and the stop script looks for).
function WslCheckN8n(var Version: String): Boolean;
var
  Lines: TArrayOfString;
  Code: Integer;
  Params, Found: String;
begin
  Result := False;
  Version := '';
  GWslN8nExe := '';
  Params := WslSh(GWslDistro, False, 'sh', WslScriptStart + WslPathLine(GWslBinPath) +
    'NB=$(command -v n8n 2>/dev/null); set -f; IFS=; printf ''%s\n'' N8NPATH=${NB:-none}; unset IFS; echo N8NVER=$(n8n --version 2>/dev/null || echo none)');
  if GDryRun then
  begin
    // In test mode it is the one that npm has brought, or else the one that is there. What a place that is not on the PATH has, only the
    // record says.
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    GWslN8nExe := GWslNodeBin + '/n8n';
    Version := GNpmHas;
    if Version = '' then
    begin
      GWslN8nExe := GWslOldExe;
      Version := GMark.FromVersion;
      if (GWslN8nPath = GWslOldExe) and (GWslN8nVer <> 'none') then Version := GWslN8nVer;
    end;
    Result := Version <> '';
    Exit;
  end;
  FileLog('> ' + WslExe + ' ' + Params);
  if not CaptureTool(WslExe, Params, Lines, Code) then Exit;
  Found := WslValue(Lines, 'N8NPATH', 'none');
  Version := WslNumber(WslValue(Lines, 'N8NVER', ''));
  if (Version = '') or not WslIsPath(Found) or WslIsWindowsPath(Found) then
  begin
    Version := '';
    Exit;
  end;
  GWslN8nExe := Found;
  Result := True;
end;

function WslNpm(const Arguments: String): Integer;
begin
  Result := RunTool(WslExe, WslSh(GWslDistro, GWslAsRoot, 'sh', WslNpmScript(GWslBinPath, Arguments)), '');
end;

procedure WslInstallN8n;
var
  Code: Integer;
  Problem, Version: String;
begin
  Step('Downloading and installing n8n in ' + GWslDistro + ' (this may take several minutes)...');
  if WslOwnNode(GWslNodeBin) <> '' then
    LogLine('n8n is installed in ' + WslOwnNode(GWslNodeBin) + ' and runs as ' + GWslUser + '.')
  else if GWslAsRoot then
    LogLine('n8n is installed for all users (as root) and runs as ' + GWslUser + '.')
  else
    LogLine('n8n is installed for ' + GWslUser + ' only and runs as ' + GWslUser + '.');
  Code := NpmInstall(NpmSpec, '', N8nNotInstalled + ' in ' + GWslDistro);
  if GDryRun and (Code = 0) then GNpmHas := Switch('FAKENUMBER', DockerFallbackTag);
  if Code = 0 then Exit;
  Problem := ErrorMessage(NpmEnded(N8nNotInstalled + ' in ' + GWslDistro, Code), GWslToDo, NpmSaid);
  // (After a change, GoBack finds out what is there now.)
  if (GMark.Kind = '') and WslIsPath(GWslN8nPath) then
  begin
    // The one that was there can belong to another Node.js than the new one would.
    GWslBinPath := WslDirOf(GWslN8nPath) + ':' + GWslBinPath;
    WslCheckN8n(Version);
    Problem := Trim(Problem) + #13#10#13#10 + StillThere(Version, '');
  end;
  Fail(Problem);
end;

// The n8n that the last look into the distribution has found, like  n8n version 2.40.0 (/usr/bin/n8n).
function WslN8nText: String;
begin
  Result := 'n8n (' + GWslN8nPath + ')';
  if GWslN8nVer <> 'none' then Result := N8nOf(GWslN8nVer) + ' (' + GWslN8nPath + ')';
end;

// For the check before the install starts: the n8n that is already inside the chosen distribution, or '' when there is none (or Linux does not answer).
function WslExistingN8nText: String;
begin
  Result := '';
  if not WslLookInside then Exit;
  if GWslN8nPath <> 'none' then Result := WslN8nText;
end;

// ---------------------------------------------------------------------------
// The start and stop scripts, and the values the readme needs
// ---------------------------------------------------------------------------

// Called by SetCommonVars when the method is Linux (WSL2), so the readme and the scripts get these values too.
procedure SetWslVars;
var
  Data, KeptIn, Own: String;
begin
  SetDistroVars(Cfg.WslDistro);
  SetVar('WSL_USER', GWslUser);
  SetVar('WSL_HOME', WslWord(GWslHome));
  Data := GData.Folder;
  if Data = '' then Data := GWslHome + '/.n8n';
  SetVar('WSL_DATA', Data);
  SetVar('WSL_DATA_ARG', ReplaceAll(Data, '"', '\"'));                   // between quotation marks in a command
  SetVar('WSL_DATA_WIN', WslWinPath(Cfg.WslDistro, Data));
  SetVar('WSL_USER_FOLDER', WslDirOf(Data));
  SetVar('WSL_USER_FOLDER_WORD', ReadableWord(WslDirOf(Data)));
  // The stop script says it too. With other letters than plain ones in it, its window has to show UTF-8.
  KeptIn := Cfg.WslDistro + ' (' + Data + ')';
  SetVar('KEPT_IN', CmdText(KeptIn));
  if Length(Utf8Encode(KeptIn)) = Length(KeptIn) then SetVar('CODE_PAGE', '') else SetVar('CODE_PAGE', #13#10 + 'chcp 65001 >nul 2>&1');
  Own := WslOwnNode(GWslNodeBin);
  if Own <> '' then
  begin
    SetVar('WSL_NODE', Own + #13#10 + '                        (used by n8n only)');
    SetVar('WSL_RUNAS', 'in the same folder');
    SetVar('WSL_PREFIX', 'npm_config_prefix=' + Own + ' ');
    SetVar('WSL_REMOVE', 'rm -rf ' + Own);
    SetVar('WSL_STAYS', 'Other Node.js versions, the Linux distribution and all other files are not' + #13#10 + 'changed.');
  end
  else
  begin
    SetVar('WSL_NODE', GWslNodeVer + ' (npm version ' + GWslNpmVer + ')');
    SetVar('WSL_PREFIX', '');
    SetVar('WSL_REMOVE', 'sh -c "PATH=' + WslRunPath(GWslBinPath) + '; export PATH; npm uninstall -g n8n"');
    SetVar('WSL_STAYS', 'Node.js, the Linux distribution and all other files are not changed.');
  end;
  if GWslUser = 'root' then
    SetVar('WSL_PASSWORD', '')
  else
    SetVar('WSL_PASSWORD', #13#10#13#10 + 'Set the password of ' + GWslUser + ' (required for sudo):' + #13#10 + '   wsl ' + WslArg(Cfg.WslDistro) + ' -u root passwd ' + GWslUser);
  SetVar('WSL_PATH', WslRunPath(GWslBinPath));
  SetVar('WSL_STOP', WslStopScript(GWslN8nExe, GWslBinPath));
  SetVar('NPM_SPEC', N8nNpmSpec);
  if GWslAsRoot then
  begin
    SetVar('WSL_SU', ' -u root');
    SetVar('WSL_RUNAS', 'for all users (as root)');
  end
  else
  begin
    SetVar('WSL_SU', '');
    SetVar('WSL_RUNAS', 'for ' + GWslUser + ' only');
  end;
  SetVar('WSL_LISTEN', GWslListen);
  if IsReached then SetVar('WSL_REACH', WslReachesAll) else SetVar('WSL_REACH', WslReachesThis);
  // Other devices open n8n over plain http, so the login cookie cannot be marked secure.
  if Cfg.Lan then
    SetVar('WSL_COOKIE', 'export N8N_SECURE_COOKIE=false;')
  else
    SetVar('WSL_COOKIE', '');
end;

procedure WriteWslLaunchers;
begin
  Step('Creating the start and stop scripts...');
  SetCommonVars;      // for the Linux method this also calls SetWslVars
  WriteSettingsFile('env-wsl.cmd');
  WriteFromTemplate('start-wsl.cmd', AppDir + '\start-n8n.cmd');
  WriteFromTemplate('stop-wsl.cmd', AppDir + '\stop-n8n.cmd');
end;

// Deletes the folder of a Node.js that only n8n uses, with the n8n in it. Returns '' or what is left, and why.
function WslRemoveOwn(const Distro, Own: String): String;
var
  Code: Integer;
begin
  Result := '';
  Code := RunTool(WslExe, WslSh(Distro, True, 'sh', WslScriptStart + 'rm -rf ' + Own + ' || exit; rmdir ' + OwnFolder + ' 2>/dev/null; exit 0'), '');
  if Code <> 0 then Result := Own + ' (' + Distro + '): ' + ErrorOf('rm', Code);
end;

// Removes an n8n that this install does not use (any more), unless another install on this computer uses it. A Node.js that only n8n uses goes
// with it. From any other one npm removes n8n, and that Node.js stays. When it cannot be removed the install goes on, as the n8n that is used
// does not need that.
procedure WslRemoveN8n(const Exe, BinPath: String; const AsRoot: Boolean);
var
  Dirs: TArrayOfString;
  Own, Left: String;
  I, Code: Integer;
begin
  // The command is  <npm folder>/bin/n8n,  and the program behind it is in  <npm folder>/lib/node_modules/n8n.
  Own := WslOwnNode(WslDirOf(Exe));
  Left := WslUp(Exe, 2) + '/lib/node_modules/n8n';
  if Own <> '' then Left := Own;
  if not WslFolderExists(GWslDistro, WslWord(Left)) then Exit;

  Dirs := OtherInstalls(MethodWsl);
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if (CompareText(InstallRecord(Dirs[I], 'wsl_distro'), GWslDistro) = 0) and (InstallRecord(Dirs[I], 'wsl_n8n') = Exe) then
    begin
      LogLine(Exe + ' in ' + GWslDistro + ' was not removed because the installation in ' + Dirs[I] + ' also uses it.');
      Exit;
    end;

  if Own <> '' then
  begin
    Left := WslRemoveOwn(GWslDistro, Own);
    if Left <> '' then LogLine('Warning: Could not be removed: ' + Left);
    Exit;
  end;
  Code := RunTool(WslExe, WslSh(GWslDistro, AsRoot, 'sh', WslNpmScript(BinPath, 'uninstall -g n8n --no-fund --no-audit --loglevel=error')), '');
  if Code <> 0 then
    LogLine('Warning: npm could not remove ' + Exe + ' (exit code ' + IntToStr(Code) + '). This installation does not use it.');
end;

// nvm gives every version of Node.js a folder of its own, with its own n8n in it. So when the new n8n is in another
// place than the one this install used until now, that one is still there, and the uninstaller would not know about it
// any more. It goes when the new one works.
procedure WslRemoveEarlierN8n;
begin
  if (LoadState('method', '') <> MethodWsl) or (CompareText(LoadState('wsl_distro', ''), GWslDistro) <> 0) or
     (GWslOldExe = '') or (GWslOldExe = GWslN8nExe) then Exit;
  // (Another user can have an nvm of their own.)
  if (LoadState('wsl_user', '') <> GWslUser) and (WslOwnNode(WslDirOf(GWslOldExe)) = '') then Exit;
  Step('Removing the previous version from ' + GWslDistro + '...');
  WslRemoveN8n(GWslOldExe, GWslOldBinPath, GWslOldRoot);
end;

// The folder that an earlier run has made for Node.js, when that run was cut off. This run makes one of its own. The start script can have the
// n8n in it already, and then it stays until there is a new one.
procedure WslRemoveCutOff;
var
  Own, Left: String;
begin
  Own := WslOwnNode(WslDirOf(GCutOff.Place));
  if (Own = '') or (GCutOff.Place = GWslOldExe) or (WslArg(GCutOff.Distro) = '') then Exit;
  Step('Removing temporary files of a previous update...');
  Left := StopWslN8n(GCutOff.Distro, GCutOff.Place, Own + '/bin');
  if Left = '' then Left := WslRemoveOwn(GCutOff.Distro, Own);
  if Left <> '' then LogLine('Warning: Could not be removed: ' + Left);
  GCutOff.Place := '';
end;

// ---------------------------------------------------------------------------
// Going back to the n8n from before (see change.iss)
// ---------------------------------------------------------------------------

// With nvm, the new n8n does not get the place of the one from before. What is in its place now goes when Setup goes back to that one,
// unless it is somebody's own. After a cut-off, it is the new one of the first try.
procedure RememberWslPlace;
begin
  GWslNewBinPath := GWslBinPath;
  GWslNewRoot := GWslAsRoot;
  if IsRestore and (GOldOption <> '') then
  begin
    // The record is the one of this n8n already, and the uninstaller finds it with these.
    SaveMark('wsl_binpath', GWslBinPath);
    SaveMark('wsl_n8n', WslNpmExe);
    SaveMark('wsl_root', B2S(GWslAsRoot));
    SaveMark('wsl_node_dir', WslOwnNode(GWslNodeBin));
  end;
  if (GMark.Kind = '') or (GWslOldExe = '') or (GWslOldExe = WslNpmExe) then Exit;
  GMark.Place := WslNpmExe;
  if GCutOff.Place = GMark.Place then
    GMark.Other := GCutOff.Other
  else if (GWslN8nPath = GMark.Place) and (GWslN8nVer <> 'none') then
    GMark.Other := GWslN8nVer;
  SaveMark('change_place', PathForRecord(GMark.Place));
  SaveMark('change_other', GMark.Other);
end;

function StopThisWslN8n: String;
begin
  Result := '';
  if WslIsPath(GWslN8nExe) then Result := StopWslN8n(GWslDistro, GWslN8nExe, GWslBinPath);
end;

// From here on it is about the n8n from before. When nobody knows where that one was, it was where npm puts the new one.
procedure UseOldWsl;
begin
  if GWslOldExe = '' then Exit;
  GWslN8nExe := GWslOldExe;
  GWslBinPath := GWslOldBinPath;
  GWslAsRoot := GWslOldRoot;
end;

function WslVersionNow: String;
begin
  UseOldWsl;
  if not WslCheckN8n(Result) then Result := '';
  if (GWslOldExe <> '') and (GWslN8nExe <> GWslOldExe) then Result := '';              // it has found another one
  UseOldWsl;
end;

procedure RemoveNewWsl;
var
  Code: Integer;
begin
  if GMark.Place <> '' then
  begin
    GWslBinPath := GWslNewBinPath;
    GWslAsRoot := GWslNewRoot;
    if GMark.Other = '' then
      WslRemoveN8n(GMark.Place, GWslBinPath, GWslAsRoot)
    // Somebody has an n8n of their own in that place, and npm has replaced it. So it comes back.
    else if (GNpmHas <> '') or (GCutOff.Place = GMark.Place) then
    begin
      Code := NpmInstall('n8n@' + GMark.Other, ' --prefer-offline', N8nOf(GMark.Other) + ' could not be reinstalled');
      if Code <> 0 then
        GAlsoSay := N8nOf(GMark.Other) + ' could not be reinstalled in ' + GMark.Place + ' (' + GWslDistro + ')' + ItSaid(NpmLines, Code);
    end;
    GNpmHas := '';
  end;
  UseOldWsl;
end;

// A first install has failed. The Node.js that it has put into a folder of its own goes again, with the n8n in it. Returns what is left.
function UndoInstallWsl: String;
begin
  Result := '';
  if GWslMade <> '' then
  begin
    if GNewRan then Result := StopThisWslN8n;
    if Result = '' then Result := WslRemoveOwn(GWslDistro, GWslMade);
    if Result = '' then
    begin
      SaveMark('change_place', '');
      SaveMark('change_distro', '');
    end;
    GNpmHas := '';
  end;
  if GWslStartAgain then GFailureText := BeforeError(GFailureText, StartAgain);
end;

// A few lines for the "Ready to Install" summary: what is going to happen inside Linux. A Node.js from the packages is the one of every user, so
// it is named when a look inside says that it comes from there.
function WslReadyNote(const Space, NewLine: String): String;
var
  Brings, Node: String;
begin
  Node := NewNode + ', if required (other Node.js versions are not changed)';
  if WslLookInside then
    if WslNodeRoute = 'pkg' then
    begin
      Node := NewNode + ' (for all users)';
      if GWslNodeBin = '/usr/bin' then Node := NewNode + ' (for all users, replaces ' + VersionText(GWslNodeVer) + ')';
    end;
  Brings := N8nOf(NpmVersion);
  if not IsRestore then
    Brings := Brings + ' (an existing n8n is replaced; workflows and settings are preserved)'
  else if not SwitchesOption(CutBackslash(WizardDirValue)) then
    Brings := Brings + ' (replaces the installed version)';
  Result := 'Linux distribution:' + NewLine + Space + Cfg.WslDistro + NewLine;
  if ConvertsWsl1 then
    Result := Result + Space + 'Is converted from WSL1 to WSL2 (a backup is created first)' + NewLine
  else if WslDistroIsV1(Cfg.WslDistro) then
    Result := Result + Space + 'Warning: WSL1 is slow and unreliable with n8n.' + NewLine;
  if UpdatesWsl or (ConvertsWsl1 and (GSystem.Wsl = 'inbox')) then
    Result := Result + Space + 'Update WSL2 (administrator rights required)' + NewLine;
  Result := Result + NewLine + 'Software to download and install in ' + Cfg.WslDistro + ':' + NewLine +
    Space + Node + NewLine +
    Space + Brings + NewLine;
end;

// ---------------------------------------------------------------------------
// The update of WSL
// ---------------------------------------------------------------------------

const
  NoRightsForUpdate = 'WSL2 was not updated because administrator rights were not granted.';

// An update has ended without an error, and the version is not a new one.
function StillOldWsl(const Version: String): String;
begin
  Result := 'WSL version ' + Version + ' is still installed.';
  if Version = 'inbox' then Result := 'The WSL version included in Windows is still installed.';
  Result := ErrorMessage('WSL2 could not be updated.', '', Result);
end;

// Returns '' or why WSL2 was not updated. All Linux programs and Docker containers that run are ended, so the user has to agree before. Whether the new
// version is new enough is for the caller to say.
function UpdateWsl2: String;
var
  Before, Version: String;
  Code: Integer;
begin
  Step('Updating WSL2...');
  Before := VersionOfWsl;
  Code := RunAsAdmin(['wsl.exe --update']);
  Result := '';
  if Code = AdminDeclined then
    Result := ErrorMessage(NoRightsForUpdate, 'Click Try again, then click Yes when Windows prompts for permission.', '')
  else if Code <> 0 then
    Result := ErrorMessage('WSL2 could not be updated.', '', ErrorOf('wsl.exe', Code));
  if Result <> '' then Exit;
  GWslUpdated := True;
  Version := VersionOfWsl;
  if (Version <> '') and (Version = Before) then Result := StillOldWsl(Version);
end;

// The chosen distribution needs a newer WSL, see CheckWslIds. Fails when there is none in the end.
procedure NeedNewerWsl;
var
  Why, Version: String;
  Declined: Boolean;
begin
  repeat
    Why := UpdateWsl2;
    Version := VersionOfWsl;
    if (Why = '') and WslIsOlder(WslWithIds) then Why := StillOldWsl(Version);
    if Why = '' then Break;
    Declined := Pos(NoRightsForUpdate, Why) = 1;
    if Declined then Version := Why else Version := BeforeError(Why, ResolveError);
    if SomebodyIsThere and AskTryAgain(Version, '', '') then Continue;
    GCanceled := SomebodyIsThere and Declined;
    if Declined then Why := NoRightsForUpdate;
    Fail(Why);
  until False;
  GUpdatesWsl := False;
end;

// ---------------------------------------------------------------------------
// A new Linux distribution
//
// Setup installs Ubuntu when there is none, and the distribution of a backup when that one is gone. wsl.exe downloads it for the Windows user, so that
// takes no administrator rights. It is not opened: the first start would ask for a name and a password. So Setup creates the Linux user itself. That one
// has no password, and WSL signs it in without one.
// ---------------------------------------------------------------------------

const
  NotOffered = 'WSL_E_DISTRO_NOT_FOUND';       // is in the message of wsl.exe in every language when it does not offer a distribution

procedure ShowDistroNote(const Text: String); forward;

function NoteAboutName(const Wanted: String): String;
begin
  Result := '"' + Wanted + '" is not available for download. Ubuntu is installed as "' + NameForWsl(Wanted) + '".';
end;

// Runs  wsl --install  once, and then the list of the distributions says whether it is there. Said is the error message of wsl.exe, or '' when it has reported
// none. After a click on Cancel, GCancelWait stays True.
// Test mode: /FAKEWSLINSTALL="ok|ok1|failed:<message>|notfound|store|canceled" is how each of them ends. ok1: it uses WSL1. notfound: wsl.exe does not offer it.
// store: wsl.exe reports no error, and it is not there. That is what an app of the Microsoft Store does until it is opened.
function TryWslInstall(const What, Name: String; var Said: String): Boolean;
var
  Fake: String;
  Canceled: Boolean;
  Code: Integer;
begin
  Fake := '';
  if GDryRun then Fake := NextFake('FAKEWSLINSTALL');
  Code := RunTool(WslExe, '--install ' + What, '');
  Canceled := GCancelWait or (Fake = 'canceled');
  Said := '';
  if Code <> 0 then Said := ErrorOf('wsl.exe', Code);
  if Fake = 'notfound' then Said := 'There is no distribution with the supplied name. Error code: Wsl/InstallDistro/' + NotOffered;
  if Copy(Fake, 1, 7) = 'failed:' then Said := Copy(Fake, 8, Length(Fake));
  if GDryRun and (Code = 0) and ((Fake = '') or (Copy(Fake, 1, 2) = 'ok')) then
  begin
    GNewDistro := Name;
    GNewDistroVersion := '2';
    if Fake = 'ok1' then GNewDistroVersion := '1';
  end;
  GCancelWait := False;
  DetectWsl;
  Result := WslHas(Name);
  GCancelWait := Canceled and not Result;
end;

// The first download comes from the Microsoft Store, and a second one without it.
function BringDistro(const What, Name: String; var Said: String): Boolean;
begin
  Result := False;
  if not GWebDownload then
  begin
    Result := TryWslInstall(What, Name, Said);
    if Result or GCancelWait or (Said = '') or (Pos(NotOffered, Said) > 0) then Exit;
  end;
  Result := TryWslInstall(What + ' --web-download', Name, Said);
end;

// The name of a Windows user as Ubuntu suggests it for the Linux user: lower case, an underscore for each space, and only a-z, 0-9, hyphens and underscores,
// beginning with a letter. Linux allows 32 letters. '' when nothing is left.
function LinuxNameOf(const Name: String): String;
var
  Letters: String;
  C: Char;
  I: Integer;
begin
  Result := '';
  Letters := ReplaceAll(Lowercase(Name), ' ', '_');
  for I := 1 to Length(Letters) do
  begin
    C := Letters[I];
    if ((C >= 'a') and (C <= 'z')) or ((Result <> '') and (((C >= '0') and (C <= '9')) or (C = '_') or (C = '-'))) then Result := Result + C;
  end;
  Result := Copy(Result, 1, 32);
end;

function WindowsUserInLinux: String;
begin
  if GDryRun then Result := Switch('FAKEUSERNAME', 'ken') else Result := GetUserNameString;
  Result := LinuxNameOf(Result);
  if Result = 'root' then Result := '';
end;

// The commands that create the Linux user and make it the default one. The first start of Ubuntu waits for cloud-init in the same way, as that can create a user
// too. A user who is there already is taken. Without a name, or when the system has a user or a group of that name, the user gets the ID of the distribution.
// (With root, n8n runs as root, like the n8n of that backup.) IsThere: it is this one, and it exists. In the end they print the name.
function LinuxUserScript(const User: String; const IsThere: Boolean): String;
var
  Which: String;
begin
  Which := 'u=root; ';
  if IsThere then
    Which := 'IFS=; u=' + LinuxQ(User) + '; '
  else if User <> 'root' then
    Which := 'have() { getent passwd | while IFS=: read -r n x i g c h s; do case $s in */nologin|*/false|*/sync) continue;; esac; ' +
      'if [ $i -ge 1000 ] && [ $i -lt 60000 ]; then echo $i $n; fi; done | sort -n | head -n 1 | cut -d'' '' -f2; }; ' +
      'u=$(have); if [ -z $u ]; then u=' + User + '; ' +
      'if [ -z $u ] || getent passwd $u >/dev/null || getent group $u >/dev/null; then u=$(. /etc/os-release; echo $ID); fi; ' +
      'if [ -f /etc/debian_version ] && command -v adduser >/dev/null 2>&1; then ' +
      'adduser --quiet --disabled-password --gecos '''' $u && usermod -aG adm,cdrom,sudo,dip,plugdev $u; ' +
      'else useradd -m -s /bin/bash $u && for g in sudo wheel; do if getent group $g >/dev/null; then usermod -aG $g $u; fi; done; ' +
      'fi || exit 1; echo created=yes; fi; ';
  Result := 'exec </dev/null; cd /; export LC_ALL=C; ' +
    'if [ -f /usr/lib/wsl/wait-for-cloud-init ]; then bash /usr/lib/wsl/wait-for-cloud-init; ' +
    'elif command -v cloud-init >/dev/null 2>&1; then if s=$(LANG=C systemctl is-system-running 2>/dev/null) || [ x$s != xoffline ] && ' +
    'systemctl is-enabled --quiet cloud-init.service 2>/dev/null; then cloud-init status --wait >/dev/null 2>&1; fi; fi; ' + Which +
    'f=/etc/wsl.conf; touch $f; if ! grep -q ''^\[user\]'' $f; then printf ''\n[user]\ndefault=%s\n'' $u >>$f; ' +
    'elif ! sed -n ''/^\[user\]/,/^\[/{/^[[:space:]]*default[[:space:]]*=/p}'' $f | grep -q .; then sed -i ''/^\[user\]/a default=''$u $f; fi; ' +
    'echo user=$u';
end;

// The name of the user that Linux starts with. '' when it does not start, and Why is the error.
function DefaultUserOf(const Distro: String; var Why: String): String;
var
  Lines: TArrayOfString;
  Params: String;
  Code, I: Integer;
begin
  Why := '';
  Params := WslSh(Distro, False, 'sh', WslScriptStart + 'id -un');
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    Result := GNewUser;
    if Result = '' then Result := Switch('FAKEWSLUSER', 'ken');
    Exit;
  end;
  FileLog('> ' + WslExe + ' ' + Params);
  if not CaptureTool(WslExe, Params, Lines, Code) then FileLog('  wsl.exe could not be started');
  Result := Trim(WslNoNul(FirstNonEmpty(Lines)));
  if (Code = 0) and (Result <> '') then Exit;
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    AddLine(Why, Trim(WslNoNul(Lines[I])));
  for I := 0 to GetArrayLength(GCaptureErrors) - 1 do
    AddLine(Why, Trim(WslNoNul(GCaptureErrors[I])));
  FileLog('  ' + ReplaceAll(Why, #13#10, #13#10 + '  '));
  if Why = '' then Why := 'wsl.exe failed with exit code ' + IntToStr(Code) + '.';
end;

// Creates the Linux user of a distribution that was not opened yet. Returns '' or a message.
function CreateLinuxUser(const Distro, User: String): String;
var
  Lines: TArrayOfString;
  Name, Now, Error: String;
  Created: Boolean;
  Code: Integer;
begin
  Result := '';
  Step('Creating the Linux user...');
  GQuiet := True;
  try
    Code := RunTool(WslExe, WslSh(Distro, True, 'sh', LinuxUserScript(User, False)), '');
  finally
    GQuiet := False;
  end;
  Lines := StringSplit(WslLastLines, [#13#10], stExcludeEmpty);
  Name := WslValue(Lines, 'user', '');
  Created := WslValue(Lines, 'created', '') = 'yes';
  if GDryRun then
  begin
    Name := User;
    if Name = '' then Name := 'ubuntu';
    Created := True;
    GNewUser := Name;
  end;
  Error := '';
  if (Code <> 0) or (Name = '') then Error := ErrorOf('wsl.exe', Code);
  if Error = '' then
  begin
    if Name <> 'root' then
      if Created then LogLine('The Linux user "' + Name + '" was created without a password.') else LogLine('The Linux user "' + Name + '" already exists.');
    // The default user counts from the next start of the distribution on.
    RunTool(WslExe, '--terminate ' + Distro, '');
    Now := DefaultUserOf(Distro, Error);
    if (Now <> '') and (Now <> Name) then Error := 'The default user is ' + Now + '.';
  end;
  GWslLooked := '';
  if Error <> '' then Result := ErrorMessage('The Linux user could not be created in ' + Distro + '.', '', Error);
end;

// Why a distribution could not be installed. Said is the error message of wsl.exe.
function DistroProblem(const Name, Said: String): String;
var
  State, ToDo, Error: String;
begin
  State := Name + ' could not be installed in WSL2.';
  ToDo := '';
  Error := Said;
  if Error = '' then Error := 'wsl.exe finished, but the distribution was not found in WSL2.';
  // 0x80370102 is HCS_E_HYPERV_NOT_INSTALLED. These words are the same in every language.
  if (Pos('0x80370102', Said) > 0) or (Pos('HCS_E_HYPERV_NOT_INSTALLED', Said) > 0) then
  begin
    State := 'WSL2 could not be started.';
    ToDo := 'Enable virtualization in the BIOS/UEFI settings, then click Try again.';
  end
  else if Pos('WININET_E_', Said) > 0 then
    ToDo := 'Check the internet connection, then click Try again.';
  Result := ErrorMessage(State, ToDo, Error);
end;

// Installs a Linux distribution under this name, as WSL accepts it, and creates the Linux user. What an earlier try has done already is not done again. Returns ''
// or a message. After a click on Cancel it returns '' and leaves GCancelWait on True.
function InstallDistribution(const Wanted, User: String): String;
var
  Name, Said: String;
  Found: Boolean;
  Code: Integer;
begin
  Result := '';
  Name := NameForWsl(Wanted);
  if not WslHas(Name) then
  begin
    Found := False;
    Said := NotOffered;
    GInstallsDistro := Name;
    GCancelWait := False;
    OfferCancel(True, '');
    try
      if Name = Wanted then
      begin
        Step('Installing ' + Name + ' in WSL2 (this may take several minutes)...');
        Found := BringDistro(Name + ' --no-launch', Name, Said);
      end;
      // WSL does not offer it when somebody has imported it, or has given it that name. The backup finds an Ubuntu under this name too.
      if IsRestore and not Found and not GCancelWait and ((Said = '') or (Pos(NotOffered, Said) > 0)) and (CompareText(Name, 'Ubuntu') <> 0) then
      begin
        ShowDistroNote(NoteAboutName(Wanted));
        Step('Installing Ubuntu in WSL2 (this may take several minutes)...');
        Found := BringDistro('Ubuntu --name ' + Name + ' --no-launch', Name, Said);
      end;
    finally
      OfferCancel(False, '');
      GInstallsDistro := '';
    end;
    if not Found then
    begin
      // Microsoft recommends the other download for one that does not get on.
      if GCancelWait then
        GWebDownload := True
      else if not IsRestore and (GWantDistro <> '') and (Pos(NotOffered, Said) > 0) then
        Result := 'The Linux distribution "' + Wanted + '" (/WSLDISTRO) is not available for download.'
      else
        Result := DistroProblem(Name, Said);
      Exit;
    end;
    GNewDistro := Name;
    GHalfDistro := Name;
    GLookedUp := '';
  end;

  // New ones use WSL1 when that is the default on this computer. Nothing is in it yet, so there is nothing to ask and nothing to back up.
  if WslDistroIsV1(Name) then
  begin
    Step('Converting ' + Name + ' to WSL2 (this may take several minutes)...');
    Code := RunTool(WslExe, '--set-version ' + Name + ' 2', '');
    Said := ErrorOf('wsl.exe', Code);
    if Code = 0 then GNewDistroVersion := '2';
    DetectWsl;
    if WslDistroIsV1(Name) then Result := ErrorMessage(Name + ' could not be converted to WSL2.', '', Said);
    if Result <> '' then Exit;
  end;

  Result := CreateLinuxUser(Name, User);
  if Result = '' then GHalfDistro := '';
end;

// ---------------------------------------------------------------------------
// From WSL1 to WSL2
//
// When the user wants that (see CheckWsl1), Setup converts the distribution after the click on Install, before anything is done for n8n. wsl.exe does it, and it can
// fail and leave a distribution that cannot be started. So there is a backup of the whole distribution first. It is in the folder of Setup, because an installation
// that fails, and the uninstaller, empty the one of n8n. When the distribution runs in the end, with WSL2 or still with WSL1, the backup is deleted. Otherwise it
// stays, and Setup can restore it as a new distribution.
// ---------------------------------------------------------------------------

// The folder of Setup for the current user. (In update-setup.iss.)
function SetupFolder: String; forward;
function WslFolder(const Distro: String): String; forward;

var
  GBackupOf: String;           // the distribution that this run has backed up
  GDistroBackup: String;       // the file, as long as it is there
  GDistroBackupLeft: String;   // the message about one that could not be deleted
  GWslDoesNow: String;         // what cannot be canceled at the moment, for the message about it

// What a message about an installation that has failed later has to say about the distribution, or ''.
function DistroInWords: String;
begin
  Result := '';
  if (GConverted <> '') and (GConverted = GBackupOf) then
    Result := GBackupOf + ' now uses WSL2.'
  else if GConverted <> '' then
    Result := 'The backup of ' + GBackupOf + ' was restored as "' + GConverted + '".';
  if GDistroBackup <> '' then AddLine(Result, 'Backup of ' + GBackupOf + ': ' + GDistroBackup);
  AddLine(Result, GDistroBackupLeft);
end;

procedure DeleteDistroBackup;
var
  Why: String;
begin
  Why := '';
  if GDryRun or FileExists(GDistroBackup) then Why := DeletePaths([GDistroBackup]);
  GDistroBackup := '';
  if Why = '' then Exit;
  Why := 'The backup of ' + GBackupOf + ' could not be deleted:' + #13#10 + Why;
  LogLine('Warning: ' + Why);
  AddLine(GDistroBackupLeft, Why);
  SayAtTheEnd(Why);
end;

// The n8n of other folders that runs in this distribution is closed together with it.
procedure StopOthersIn(const Distro: String);
var
  Dirs: TArrayOfString;
  Exe, BinPath: String;
  Ran: Boolean;
  I: Integer;
begin
  Ran := GN8nRan;                                      // that is about the one of this folder
  Dirs := OtherInstalls(MethodWsl);
  for I := 0 to GetArrayLength(Dirs) - 1 do
  begin
    if CompareText(InstallRecord(Dirs[I], 'wsl_distro'), Distro) <> 0 then Continue;
    Exe := InstallRecord(Dirs[I], 'wsl_n8n');
    BinPath := InstallRecord(Dirs[I], 'wsl_binpath');
    if not WslIsPath(Exe) or not WslArePaths(BinPath) then Continue;
    FailIf(StopWslN8n(Distro, Exe, BinPath));
    CloseStartWindow(Dirs[I]);
  end;
  GN8nRan := Ran;
end;

// How many bytes are in this Linux. 0 when it does not say it.
function SizeOfLinux(const Distro: String): Int64;
var
  Lines: TArrayOfString;
  Params, Size: String;
  Code: Integer;
begin
  Params := WslSh(Distro, True, 'sh', WslScriptStart + 'echo N8NSIZE=$(du -skx / 2>/dev/null | cut -f1)');
  if GDryRun then
  begin
    FileLog('(dry run) would ask: ' + WslExe + ' ' + Params);
    Size := NextFake('FAKEWSLSIZE');
    if Size = '' then Size := '1024';
    Result := StrToInt64Def(Size, 0) * 1048576;
  end
  else
  begin
    FileLog('> ' + WslExe + ' ' + Params);
    if not CaptureTool(WslExe, Params, Lines, Code) then FileLog('  wsl.exe could not be started');
    Size := WslValue(Lines, 'N8NSIZE', '');
    FileLog('  ' + Size + ' KB');
    Result := StrToInt64Def(Size, 0) * 1024;
  end;
  if (Result = 0) and not GCancelWait then LogLine('Warning: The size of ' + Distro + ' could not be determined.');
end;

// '' or that there is no room. At the same time there are the backup, the new disk of the distribution, and its old files.
function NoRoomToConvert(const Distro: String; const Size: Int64): String;
var
  Ours, Theirs: String;
begin
  Ours := ExtractFileDrive(SetupFolder);
  Theirs := ExtractFileDrive(WslFolder(Distro));
  if (Theirs = '') or (CompareText(Theirs, Ours) = 0) then
  begin
    Result := NoRoomOn(Ours, Size + Size, 0);
    Exit;
  end;
  Result := NoRoomOn(Ours, Size, 0);
  if Result = '' then Result := NoRoomOn(Theirs, Size, 0);
end;

// Returns '' or why the distribution could not be backed up. After a click on Cancel, GCancelWait is True.
function BackUpDistro(const Distro: String): String;
var
  Name: String;
  Size: Int64;
  Code: Integer;
begin
  Result := '';
  Step('Backing up ' + Distro + ' (this may take several minutes)...');
  if not GDryRun then ForceDirectories(SetupFolder);
  repeat
    Name := Copy(Distro, 1, 200) + '-' + GetDateTimeString('yyyymmdd-hhnnss', '-', ':') + '.tar';
    if not FileExists(SetupFolder + '\' + Name) then Break;
    Pause(1000);                                        // an older one is never replaced
  until False;
  GBackupOf := Distro;
  GDistroBackup := SetupFolder + '\' + Name;
  RunTool(WslExe, '--terminate ' + Distro, '');         // one that runs cannot be exported
  Code := RunTool(WslExe, '--export ' + Distro + ' ' + Name, SetupFolder);
  if Code <> 0 then
    Result := ErrorOf('wsl.exe', Code)
  else if not GDryRun and (not FileSize64(GDistroBackup, Size) or (Size = 0)) then
    Result := 'wsl.exe finished, but no backup was created.';
  if GCancelWait or (Result <> '') then DeleteDistroBackup;
end;

// The disk of WSL2 is a file in this folder, and it must not be compressed. That is what Windows does with new files in a folder with this attribute.
function IsCompressed(const Folder: String): Boolean;
var
  Found: TFindRec;
begin
  Result := False;
  if (Folder = '') or not FindFirst(Folder, Found) then Exit;
  Result := (Found.Attributes and $800) <> 0;           // FILE_ATTRIBUTE_COMPRESSED
  FindClose(Found);
end;

// Asks until Windows says which distributions there are.
procedure MustDetectWsl;
var
  State, Error: String;
  Again: Boolean;
begin
  State := 'The WSL2 status could not be determined.';
  repeat
    DetectWsl;
    if (GWslCount > 0) or (GWslProblem = 'none') then Exit;
    Error := GWslDetail;
    if (Error = '') and (GWslProblem = 'timeout') then Error := NoResponse;
    if GWslRestarted then Again := RepeatStep(State, ResolveError, Error) else Again := AskRestartWsl(State, '', Error);
  until not Again;
  Fail(ErrorMessage(State, '', Error));
end;

// Converts the distribution once, and looks at what has come of it. Returns:
//   done      it runs with WSL2
//   same      it still runs with WSL1. Text is the message about it
//   broken    it cannot be started. Text is the error
//   canceled  the user has canceled before it was converted
function TryToConvert(const Distro: String; var Text: String): String;
var
  State, ToDo, Error, Why, Folder, Fake, User: String;
  Compressed: Boolean;
  Code: Integer;
begin
  Result := 'same';
  State := Distro + ' could not be converted to WSL2.';
  // The one that is a part of Windows is updated first.
  if GSystem.Wsl = 'inbox' then
  begin
    Text := UpdateWsl2;
    if (Text <> '') and (Pos(NoRightsForUpdate, Text) <> 1) then Text := BeforeError(Text, ResolveError);
    if Text <> '' then Exit;
  end;

  GCancelWait := False;
  OfferCancel(True, '');
  try
    Step('Calculating the size of ' + Distro + '...');
    ToDo := 'Free up disk space, then click Try again.';
    Error := NoRoomToConvert(Distro, SizeOfLinux(Distro));
    if (Error = '') and not GCancelWait then
    begin
      ToDo := 'The distribution was not changed.';
      Error := BackUpDistro(Distro);
    end;
  finally
    OfferCancel(False, '');
  end;
  if GCancelWait then Result := 'canceled';
  GCancelWait := False;
  Text := ErrorMessage(State, ToDo, Error);
  if (Result = 'canceled') or (Error <> '') then Exit;

  GWslDoesNow := 'Setup is converting ' + Distro + '. Wait until the conversion is complete.';
  Step('Converting ' + Distro + ' to WSL2 (this may take several minutes)...');
  Folder := WslFolder(Distro);
  Compressed := IsCompressed(Folder);
  if Compressed then RunTool(ExpandConstant('{sys}\compact.exe'), '/u ' + Q(Folder), '');
  Code := RunTool(WslExe, '--set-version ' + Distro + ' 2', '');
  Fake := '';
  if GDryRun then Fake := NextFake('FAKEWSLCONVERT');
  if Code <> 0 then Error := ErrorOf('wsl.exe', Code);
  if Pos(':', Fake) > 0 then Error := Copy(Fake, 8, Length(Fake));
  if GDryRun and (Error = '') then GConverted := Distro;

  // What counts is what Windows and Linux say, and not only the exit code.
  Step('Verifying ' + Distro + '...');
  GWslLooked := '';
  MustDetectWsl;
  Why := NotInWsl(Distro);
  User := '';
  if WslVersionOf(Distro) <> '' then User := DefaultUserOf(Distro, Why);
  if Pos('broken:', Fake) = 1 then User := '';
  GWslDoesNow := '';
  if User = '' then
  begin
    Result := 'broken';
    Text := Error;
    if Text = '' then Text := Why;
  end
  else if WslVersionOf(Distro) = '2' then
  begin
    Result := 'done';
    GConverted := Distro;
    DeleteDistroBackup;
    if GDistroBackupLeft = '' then LogLine(Distro + ' was converted to WSL2. The backup was deleted.') else LogLine(Distro + ' was converted to WSL2.');
  end
  else
  begin
    if Compressed then RunTool(ExpandConstant('{sys}\compact.exe'), '/c ' + Q(Folder), '');
    DeleteDistroBackup;
    if Error = '' then Error := 'wsl.exe finished, but the distribution still uses WSL1.';
    Text := ErrorMessage(State, ToDo, Error);
  end;
end;

// The name of the distribution that the backup becomes: Ubuntu-restored, or Ubuntu-restored-2 when there is one already.
function NameForRestored(const Distro: String): String;
var
  Start: String;
  N: Integer;
begin
  Start := Copy(Distro, 1, 200) + '-restored';
  Result := Start;
  N := 1;
  while WslHas(Result) or DirExists(SetupFolder + '\' + Result) do
  begin
    N := N + 1;
    Result := Start + '-' + IntToStr(N);
  end;
end;

// A distribution that was restored starts with root, when nothing in it names another user. Returns '' or an error.
function MakeDefaultUser(const Distro, User: String): String;
var
  Now: String;
  Code: Integer;
begin
  if User <> 'root' then
  begin
    GQuiet := True;
    try
      Code := RunTool(WslExe, WslSh(Distro, True, 'sh', LinuxUserScript(User, True)), '');
    finally
      GQuiet := False;
    end;
    Result := ErrorOf('wsl.exe', Code);
    if Code <> 0 then Exit;
    RunTool(WslExe, '--terminate ' + Distro, '');       // the default user counts from the next start on
  end;
  Now := DefaultUserOf(Distro, Result);
  if (Now <> '') and (Now <> User) then Result := 'The default user is ' + Now + '.';
end;

// The distribution cannot be started any more. When the user wants that, its backup becomes a new one, and n8n is installed there. User is the Linux user, and Error
// why it could not be converted.
procedure RestoreDistro(const Distro, User, Error: String);
var
  New, State, Why, Fake: String;
  Code: Integer;
begin
  GWslStartAgain := False;                              // the n8n in it cannot be started either
  New := NameForRestored(Distro);
  State := Distro + ' could not be converted to WSL2 and cannot be started.';
  if AskWithButtons(mbError, MB_OKCANCEL, ErrorMessage(State, 'Setup can restore the backup as a new distribution, "' + New + '", and install n8n in it. ' +
    Distro + ' is not changed.', Error), ['Restore the backup', 'Cancel'], 1) <> 0 then Fail(ErrorMessage(State, '', Error));

  GWslDoesNow := 'Setup is restoring the backup of ' + Distro + '. Wait until the restore is complete.';
  Step('Restoring the backup of ' + Distro + ' (this may take several minutes)...');
  Code := RunTool(WslExe, '--import ' + New + ' ' + New + ' ' + ExtractFileName(GDistroBackup) + ' --version 2', SetupFolder);
  Fake := '';
  if GDryRun then Fake := NextFake('FAKEWSLIMPORT');
  Why := '';
  if Code <> 0 then Why := ErrorOf('wsl.exe', Code);
  if Pos('failed:', Fake) = 1 then Why := Copy(Fake, 8, Length(Fake));
  if GDryRun and (Why = '') then GRestoredDistro := New;
  MustDetectWsl;
  if (Why = '') and not WslHas(New) then Why := 'wsl.exe finished, but the distribution was not found in WSL2.';
  if Why = '' then
  begin
    GConverted := New;
    Why := MakeDefaultUser(New, User);
  end;
  GWslDoesNow := '';
  if Why <> '' then Fail(ErrorMessage(State, '', Why));
  LogLine('The backup of ' + Distro + ' was restored as "' + New + '".');
  SayAtTheEnd('n8n was installed in "' + New + '". Backup of ' + Distro + ': ' + GDistroBackup);

  // From now on it is the one that was chosen, and the n8n of this folder is in it too.
  Cfg.WslDistro := New;
  GWslDistro := New;
  if (LoadState('method', '') = MethodWsl) and (CompareText(LoadState('wsl_distro', ''), Distro) = 0) then SaveMark('wsl_distro', New);
  if (GOldOption <> '') and (GCutOff.Kind = '') then SaveMark('change_distro', New);
  if CompareText(GCutOff.Distro, Distro) = 0 then GCutOff.Distro := New;
end;

// The first step for a distribution that Setup converts. What it needs from the network of WSL2 is known only after it.
procedure ConvertDistribution;
var
  Distro, User, Outcome, Text: String;
  Answer: Integer;
begin
  if not ConvertsWsl1 then Exit;
  Distro := Cfg.WslDistro;
  GWslDistro := Distro;
  Step('Checking ' + Distro + '...');
  WslMustAsk(WslHintFrom(AppDir));
  User := GWslUser;
  StopN8nFirst;
  StopOthersIn(Distro);
  repeat
    Outcome := TryToConvert(Distro, Text);
    Answer := 1;
    if Outcome = 'same' then Answer := AskWithButtons(mbError, MB_ABORTRETRYIGNORE, Text, ['Try again', 'Continue with WSL1', 'Cancel'], 2);
    if (Outcome = 'canceled') or (Answer = 2) then FailCanceled(InstalledVersion(AppDir));
  until Answer = 1;
  if Outcome = 'broken' then RestoreDistro(Distro, User, Text);
  GConverts := '';
  WslAskNetwork;
end;

// ---------------------------------------------------------------------------
// The install
// ---------------------------------------------------------------------------

// Which distribution, and is it fit to use? Fails with a message about what to do.
procedure WslChooseDistro;
var
  I: Integer;
  Names, Why, Help: String;
begin
  if not GDryRun and not FileExists(WslExe) then
    Fail(ErrorMessage('WSL2 is not installed.', 'Run "wsl --install -d Ubuntu" as administrator, restart Windows, then run Setup again. ' +
      'Alternatively, select a different install option.', ''));

  GWslDistro := Cfg.WslDistro;
  // A silent install names its distribution with /WSLDISTRO=. A name that is not in the list must not
  // quietly turn into another distribution.
  if WizardSilent and (GWantDistro <> '') and (CompareText(GWantDistro, GWslDistro) <> 0) then
  begin
    Names := '';
    for I := 0 to GWslCount - 1 do
    begin
      if Names <> '' then Names := Names + ', ';
      Names := Names + GWslName[I];
    end;
    Fail('The Linux distribution "' + GWantDistro + '" (/WSLDISTRO) was not found.' + #13#10#13#10 + 'Available distributions: ' + Names);
  end;
  if GWslDistro = '' then
    Fail(ErrorMessage('No Linux distribution is selected.', 'Select a distribution in Setup or specify its name with /WSLDISTRO=<name>.', ''));
  if WslArg(GWslDistro) = '' then Fail(NotInWsl(GWslDistro));

  if not WslDistroIsV1(GWslDistro) then Exit;
  WhyStaysWsl1(GWslDistro, Why, Help);
  // (In a custom install, the user has decided that.)
  if (Why = '') and ((ModeChoice <> ModeCustom) or not SomebodyIsThere) then Why := 'To convert it to WSL2, run Setup again and select Custom install.';
  LogLine(WithSpace('Warning: ' + GWslDistro + ' uses WSL1, which is slow and unreliable with n8n.', Why));
end;

// Stops what is replaced: the n8n that this folder was set up for, and the one that the look inside found. The new n8n could
// not use the port as long as one of them runs, also when it runs in another distribution, as all of them share one network.
procedure StopEarlierWslN8n;
var
  Distro, Exe, BinPath: String;
begin
  GWslStopped := True;
  Distro := '';
  Exe := '';
  if LoadState('method', '') = MethodWsl then
  begin
    Distro := LoadState('wsl_distro', '');
    Exe := LoadState('wsl_n8n', '');
    BinPath := LoadState('wsl_binpath', '');
    if WslHas(Distro) and (WslArg(Distro) <> '') and WslIsPath(Exe) and WslArePaths(BinPath) then
      FailIf(StopWslN8n(Distro, Exe, BinPath));
  end;
  if WslIsPath(GWslN8nPath) and ((GWslN8nPath <> Exe) or (CompareText(Distro, GWslDistro) <> 0)) then
    FailIf(StopWslN8n(GWslDistro, GWslN8nPath, WslDirOf(GWslN8nPath)));
  // And the one of a run that was cut off, see WslRemoveCutOff.
  if (WslOwnNode(WslDirOf(GCutOff.Place)) <> '') and (GCutOff.Place <> Exe) and (WslArg(GCutOff.Distro) <> '') then
    FailIf(StopWslN8n(GCutOff.Distro, GCutOff.Place, WslDirOf(GCutOff.Place)));
  CloseStartWindow(AppDir);
end;

// The version that npm is going to replace, or '' when there is none in the place of the new one. (In replace.iss.)
function WslInPlace: String; forward;

// Access from other devices: the setup of it, and the test. (In firewall.iss and forwarding.iss.)
procedure SettleNetwork; forward;
procedure TestLan; forward;

procedure InstallWsl;
var
  Version, Problem, Earlier, Route: String;
  Emptied: Boolean;
  Code: Integer;
begin
  GWslNodeAdded := False;

  Step('Checking the Linux distribution...');
  WslChooseDistro;
  GWslPathHint := WslHintFrom(AppDir);
  LogLine('Linux distribution: ' + GWslDistro);
  // The record of this folder can name only one distribution, and the uninstaller removes n8n from that one.
  Earlier := LoadState('wsl_distro', '');
  if (Earlier <> '') and (CompareText(Earlier, GWslDistro) <> 0) and not DistroIsGone(Earlier) then
    LogLine('Note: The previous installation in this folder used ' + Earlier + '. n8n in ' + Earlier +
      ' is not removed. The uninstaller removes n8n in ' + GWslDistro + ' only.');

  Step('Checking ' + GWslDistro + '...');
  WslMustAsk(GWslPathHint);
  if WslNeedsUser then
  begin
    FailIf(CreateLinuxUser(GWslDistro, WindowsUserInLinux));
    WslMustAsk(GWslPathHint);
    GLookedUp := '';
    LookUpData;
  end;
  Problem := WslProblemWithAnswer;
  if Problem <> '' then
    Fail(Problem);
  LogLine('Linux user: ' + GWslUser + ', home folder: ' + GWslHome + ', distribution ID: ' + GWslOsId);
  if WslIsWindowsPath(GWslHome) then
    LogLine('Warning: The home folder is on a Windows drive. The SQLite database of n8n is slow and unreliable on Windows drives.');

  // The n8n from before is the one that this folder was set up with. (One that is not on the PATH, like one from nvm, is only known from
  // there.) Without that it is the one that Linux has found.
  Emptied := WslIsEmptied(AppDir, GWslDistro);
  Version := '';
  GWslOldExe := LoadState('wsl_n8n', '');
  GWslOldBinPath := LoadState('wsl_binpath', '');
  GWslOldRoot := S2B(LoadState('wsl_root', '1'));
  if not Emptied and (LoadState('method', '') = MethodWsl) and (CompareText(Earlier, GWslDistro) = 0) and WslIsPath(GWslOldExe) and
     WslArePaths(GWslOldBinPath) then
    Version := LoadState('n8n_version', '')
  else
  begin
    GWslOldExe := '';
    if WslIsPath(GWslN8nPath) then
    begin
      GWslOldExe := GWslN8nPath;
      GWslOldBinPath := WslDirOf(GWslN8nPath);
      if GWslOldBinPath <> GWslBinPath then GWslOldBinPath := GWslOldBinPath + ':' + GWslBinPath;
      GWslOldRoot := GWslAsRoot;
    end;
  end;
  if (GWslN8nPath = GWslOldExe) and (GWslN8nVer <> 'none') then Version := GWslN8nVer;

  // Nothing is changed before n8n has stopped, and n8n is not stopped for something that cannot work.
  Route := WslCheckNode;
  WslAddTar;
  if SwitchesOption(AppDir) then WslNeedsTar;
  RememberPorts;
  if not SwitchesOption(AppDir) then StopEarlierWslN8n;
  GWslStartAgain := False;
  // The restore into a new distribution can be cut off too. The record says that it is not complete, although there is nothing to go back to.
  GNothingBefore := IsRestore and (GOldOption = '') and
    (Emptied or ((GCutOff.Kind = 'restore') and (GCutOff.FromVersion = '') and (GCutOff.Backup = '')));
  // When an update was cut off, there was an n8n, also when npm has left nothing of it.
  BeginChange(Version, '', (Version <> '') or (GCutOff.Kind <> '') or GNothingBefore);
  // (One that is there now is left from before the n8n of today.)
  if IsRestore and (GOldOption <> '') and WslIsPath(GWslN8nPath) then FailIf(StopWslN8n(GWslDistro, GWslN8nPath, WslDirOf(GWslN8nPath)));
  if GNetworkWaits then SettleNetwork;
  if GCutOff.ToVersion = '' then WslRemoveCutOff;
  if Route <> '' then
    WslAddNode(Route);
  RememberWslPlace;
  WslChooseListen;
  TestLan;

  if (GWslN8nPath = WslNpmExe) and not IsRestore then
    LogLine(WslN8nText + ' is already installed in ' + GWslDistro + '. It is replaced with ' + N8nOf(NpmVersion) + '. Workflows and settings are preserved.');

  RememberInPlace(WslInPlace);
  WslInstallN8n;

  Step('Verifying n8n in ' + GWslDistro + '...');
  if not WslCheckN8n(Version) then
    Fail(ErrorMessage('n8n could not be installed in ' + GWslDistro + '. npm finished, but the n8n command was not found.',
      'See the log file for details, or run "wsl ' + WslArg(GWslDistro) + '" in a terminal and check the installation.', ''));
  GN8nVersion := Version;
  NpmBrought(Version);
  WslRemoveCutOff;
  LogLine(N8nOf(Version) + ' was installed in ' + GWslDistro + ' (' + GWslN8nExe + ').');

  BeginRestoring;
  WriteWslLaunchers;
  RestoreData;
  CheckNewN8n;
  // n8n lets its nodes use the files in this folder only. The icon "n8n files" opens it.
  Code := RunTool(WslExe, WslSh(GWslDistro, False, 'sh', 'mkdir -p ' + WslWord(GWslHome + '/.n8n-files')), '');
  if Code <> 0 then
    LogLine(ErrorLine('Warning: The n8n files folder could not be created.', ErrorOf('wsl.exe', Code)));
  WslRemoveEarlierN8n;
end;

// What the uninstaller needs to find this install again.
procedure SaveWslState;
begin
  SaveState('wsl_distro', GWslDistro);
  SaveState('wsl_user', GWslUser);
  SaveState('wsl_home', GWslHome);
  SaveState('wsl_data', GWslHome + '/.n8n');
  SaveState('wsl_binpath', GWslBinPath);
  SaveState('wsl_n8n', GWslN8nExe);
  SaveState('wsl_root', B2S(GWslAsRoot));
  SaveState('wsl_node', GWslNodeVer);
  if WslOwnNode(GWslNodeBin) <> '' then SaveState('wsl_node_dir', WslOwnNode(GWslNodeBin)) else DeleteIniEntry('install', 'wsl_node_dir', StateFile);
end;

// ---------------------------------------------------------------------------
// Taking it away again. Runs inside the uninstaller: no wizard, no setup-only files.
// ---------------------------------------------------------------------------

function WslRegistered(const Distro: String): Boolean;
begin
  Result := WslKey(Distro) <> '';
end;

// The folder with the file that is the disk of this Linux, or with its files (WSL1). '' when the registry does not say it.
function WslFolder(const Distro: String): String;
var
  Key, Dir: String;
begin
  Result := '';
  Key := WslKey(Distro);
  if Key = '' then Exit;
  if RegQueryStringValue(HKCU, Key, 'BasePath', Dir) then Result := CutBackslash(WithoutLongPathMark(Dir));
end;

// The drive with it, like C:\.
function WslDrive(const Distro: String): String;
begin
  Result := ExtractFileDrive(WslFolder(Distro));
  if Result <> '' then Result := Result + '\';
end;

// How many files (OnlyFiles) or files and folders there are in a folder of Linux (a word of a command, see WslWord). Each has a line that begins with
// its kind.
function WslCount(const Distro: String; const AsRoot: Boolean; const Folder: String; const OnlyFiles: Boolean): Integer;
var
  Lines: TArrayOfString;
  Kinds: String;
  Code: Integer;
begin
  Result := 0;
  if GDryRun then Exit;
  if OnlyFiles then Kinds := '-' else Kinds := '[-dlpcbs]';
  if CaptureTool(WslExe, WslSh(Distro, AsRoot, 'sh', 'echo N8NCOUNT=$(ls -lAnR ' + Folder + ' 2>/dev/null | grep -c ^' + Kinds + ')'), Lines, Code) then
    Result := StrToIntDef(WslValue(Lines, 'N8NCOUNT', ''), 0);
end;

// Deletes a folder of Linux (a word of a command, see WslWord), or everything in it but one file: Stays is its whole path. Count is how many files and
// folders there are. Linux names the file it is at about a thousand times on the way. Naming every one of them would take longer than the deleting.
// Not every Linux has find and awk, like some openSUSE. There rm says what it has deleted: removed '/home/ken/.n8n/config'.
// When the folder is a link, what it points to is left alone. Returns the exit code.
function WslDelete(const Distro: String; const AsRoot: Boolean; const Folder, Stays: String; const Count: Integer): Integer;
var
  Found, Removed, One, Every: String;
begin
  UninstallStep('Deleting files...', '');
  Found := Folder;
  Removed := 'rm -rfv ' + Folder;
  if Stays <> '' then
  begin
    Found := Folder + ' -mindepth 1 ! -path ' + WslPattern(Stays);
    One := '[ $X = ' + WslWord(Stays) + ' ] || rm -rfv $X';
    if not WslSafePath(Stays) then One := 'set -f; ' + One;                // the name of a folder is no pattern
    Removed := 'IFS=; [ -h ' + Folder + ' ] || for X in ' + Folder + '/* ' + Folder + '/.[!.]*; do ' + One + '; done';
  end;
  Every := IntToStr(Count div 1000 + 1);
  GListsFiles := True;
  Result := RunTool(WslExe, WslSh(Distro, AsRoot, 'sh', 'if command -v find >/dev/null && command -v awk >/dev/null; then ' +
    'find ' + Found + ' -print -delete | awk ''NR % ' + Every + ' == 0 { print NR, $0; fflush() }''; else ' +
    '{ ' + Removed + ' | { N=0; while read -r L; do N=$((N+1)); case $((N % ' + Every + ')) in 0) L=/${L#*/}; echo $N ${L%?};; esac; done; }; }; fi'), '');
  GListsFiles := False;
  GItemsDone := GItemsDone + Count;
end;

// Copies the data folder to a new folder on the Desktop. Returns that folder, or '' when it did not work; Why says why.
function WslBackupData(const Distro, Data: String; const Count: Integer; var Why: String): String;
var
  Name, Target: String;
  I, Code: Integer;
begin
  Result := '';
  Name := Distro;
  for I := 1 to Length(Name) do
    if (Ord(Name[I]) < 32) or (Pos(Copy(Name, I, 1), '\/:*?"<>|') > 0) then Name[I] := '-';               // Windows does not allow these in a name
  Target := ExpandConstant('{userdesktop}') + '\n8n-backup-' + Name + '-' + GetDateTimeString('yyyymmdd-hhnnss', '-', ':');
  UninstallStep('Copying files...', '');
  // robocopy prints the full name of every file it copies, and what went wrong.
  // It says 0 to 7 when the copy worked, 8 and up when something was not copied.
  GListsFiles := True;
  Code := RunTool(ExpandConstant('{sys}\robocopy.exe'), Q(WslWinPath(Distro, Data)) + ' ' + Q(Target) +
    ' /E /R:1 /W:1 /FP /NC /NS /NDL /NP /NJH /NJS', '');
  GListsFiles := False;
  GItemsDone := Count;
  if (Code >= 0) and (Code < 8) and (DirExists(Target) or GDryRun) then
    Result := Target
  else
    Why := ErrorOf('robocopy', Code);
end;

// Removes n8n from the distribution. DeleteData: the user chose to delete the workflows and settings too
// (an interactive uninstall offers a copy on the Desktop first, and nothing is deleted if that copy fails).
// It gets False when the user changes their mind, or when that copy fails. Yours: files that stay in either case.
// Only the usual folder is deleted. One that somebody chose can have more in it than what n8n put there.
// (NameData is in uninstall.iss. It says where the data stays.)
procedure NameData(const D: TData; const Usual: String; const Deleted: Boolean); forward;
procedure UninstallWslRun(var DeleteData: Boolean; var Yours: String);
var
  Distro, Home, N8nExe, Own, Place, Data, Aside, Prefix, Folder, Second, Backup, Why, First, Rest: String;
  AsRoot, DoDelete, WantBackup: Boolean;
  Copies, Files, SecondFiles, DataFiles, AsideFiles, Answer, Code: Integer;
  D: TData;
begin
  Distro := LoadState('wsl_distro', '');
  Home := LoadState('wsl_home', '');
  GWslBinPath := LoadState('wsl_binpath', '/usr/local/bin');
  N8nExe := LoadState('wsl_n8n', '');
  AsRoot := S2B(LoadState('wsl_root', '1'));
  if Distro = '' then
  begin
    NotRemoved('n8n in WSL2', 'n8n-installer.ini does not specify the Linux distribution.');
    Exit;
  end;
  if not WslArePaths(GWslBinPath) then GWslBinPath := '/usr/local/bin';
  Own := LoadState('wsl_node_dir', '');
  if WslOwnNode(Own + '/bin') <> Own then Own := '';
  if not WslIsPath(N8nExe) then
  begin
    SplitOnce(GWslBinPath, ':', First, Rest);
    N8nExe := First + '/n8n';
  end;

  UninstallStep('Stopping n8n...', '');
  if not GDryRun and not FileExists(WslExe) then
  begin
    NotRemoved('n8n in ' + Distro, 'WSL2 is not installed.');
    Exit;
  end;
  Code := -1;
  if WslArg(Distro) <> '' then Code := RunTool(WslExe, WslSh(Distro, False, 'sh', 'exit 0'), '');
  if Code <> 0 then
  begin
    First := 'n8n in ' + Distro;
    if DeleteData then First := First + #13#10 + WslPathText(Distro, Home + '/.n8n');
    if WslRegistered(Distro) then
      NotRemoved(First, ErrorLine('Commands could not be run in ' + Distro + '.', ErrorOf('wsl.exe', Code)))
    else
      NothingToRemove('The Linux distribution ' + Distro + ' no longer exists in WSL2.');
    Exit;
  end;

  // nvm has an n8n for each version of Node.js. An update that was cut off has left its new one there too. Somebody's own one stays.
  Place := PathFromRecord(LoadState('change_place', ''));
  if not WslIsPath(Place) or (Place = N8nExe) or (LoadState('change_other', '') <> '') then Place := '';
  Why := StopWslN8n(Distro, N8nExe, GWslBinPath);
  if (Why = '') and (Place <> '') then Why := StopWslN8n(Distro, Place, WslDirOf(Place));
  if Why <> '' then
  begin
    NotRemoved('n8n in ' + Distro, Why);
    Exit;
  end;

  D := DataOf(AppDir, MethodWsl);
  Data := WholePath(Home + '/.n8n', '/');
  DoDelete := DeleteData and (D.Folder = Data) and WslIsPath(Home) and WslFolderExists(Distro, WslWord(Data));

  // The copy is made after n8n has closed its database, so it is complete. The data folder is the standard one
  // of the Linux user, so another n8n that the user runs by hand in this distribution shares it: Cancel is the way out.
  WantBackup := False;
  if DoDelete and not UninstallSilent then
  begin
    Answer := SuppressibleMsgBox(BreakLongWords('Do you want to save a copy of the n8n data on the desktop before it is deleted?' + #13#10#13#10 +
      'Data location: ' + Data + ' (' + Distro + ')' + #13#10 +
      'This is the default n8n folder of the Linux user. Other n8n installations of this user share it.' + #13#10#13#10 +
      'Yes: Save a copy, then delete the data (recommended).' + #13#10 + 'No: Delete the data without a copy.' + #13#10 + 'Cancel: Keep the data.'),
      mbConfirmation, MB_YESNOCANCEL or MB_DEFBUTTON1, IDYES);
    if Answer = IDCANCEL then
    begin
      DoDelete := False;
      DeleteData := False;
      LogLine('The deletion was canceled. The n8n data was kept.');
    end;
    WantBackup := Answer = IDYES;
  end;

  // npm cannot say which file it is at or how far it has got, so nearly all of n8n is deleted without it. npm then does
  // the rest, and needs the package.json in the n8n folder for that. The commands of npm are in <folder>/bin and its
  // packages in <folder>/lib/node_modules.
  // A Node.js that only n8n uses goes with it, and npm is in that folder too.
  Prefix := WslUp(N8nExe, 2);
  Folder := Prefix + '/lib/node_modules/n8n';
  if Own <> '' then Folder := Own;
  Files := WslCount(Distro, AsRoot, WslWord(Folder), False);
  Second := '';
  SecondFiles := 0;
  if Place <> '' then
  begin
    Second := WslOwnNode(WslDirOf(Place));
    if Second = '' then Second := WslUp(Place, 2) + '/lib/node_modules/n8n';
    SecondFiles := WslCount(Distro, True, WslWord(Second), False);
  end;
  Copies := 0;
  if WantBackup then Copies := WslCount(Distro, False, WslWord(Data), True);
  DataFiles := 0;
  if DoDelete then DataFiles := WslCount(Distro, False, WslWord(Data), False);
  // What an update that was cut off had set aside goes together with the data.
  Aside := '';
  if DeleteData then Aside := LoadState('change_aside', '');
  AsideFiles := 0;
  if Aside <> '' then AsideFiles := WslCount(Distro, False, LinuxQ(Aside), False);
  GItemsDone := 0;
  GItems := Copies + Files + SecondFiles + DataFiles + AsideFiles + 1;

  if WantBackup then
  begin
    Backup := WslBackupData(Distro, Data, Copies, Why);
    if Backup = '' then
    begin
      DoDelete := False;
      Aside := '';
      DeleteData := False;
      NotRemoved(WslPathText(Distro, Data), 'Not deleted because the copy on the desktop could not be created.' + #13#10 + Labeled(Why));
    end
    else
      LogLine('Copy of the n8n data: ' + Backup);
  end;

  if Own <> '' then
  begin
    Code := WslDelete(Distro, True, Own, '', Files);
    if not GDryRun and WslFolderExists(Distro, Own) then NotRemoved(Own + ' (' + Distro + ')', ErrorOf('wsl.exe', Code));
  end
  else
    WslDelete(Distro, AsRoot, WslWord(Folder), Folder + '/package.json', Files);
  if Place <> '' then
  begin
    Code := WslDelete(Distro, True, WslWord(Second), '', SecondFiles);
    if not GDryRun and WslFolderExists(Distro, WslWord(Second)) then
      NotRemoved(Second + ' (' + Distro + ')', ErrorOf('wsl.exe', Code));
    if WslOwnNode(WslDirOf(Place)) = '' then RunTool(WslExe, WslSh(Distro, True, 'sh', 'rm -f ' + WslWord(Place)), '');
  end;
  if (Own <> '') or (WslOwnNode(WslDirOf(Place)) <> '') then
    RunTool(WslExe, WslSh(Distro, True, 'sh', 'rmdir ' + OwnFolder + ' 2>/dev/null; exit 0'), '');
  if DoDelete then
  begin
    Code := WslDelete(Distro, False, WslWord(Data), '', DataFiles);
    if not GDryRun and WslFolderExists(Distro, WslWord(Data)) then
      NotRemoved(WslPathText(Distro, Data), ErrorOf('wsl.exe', Code));
  end;
  if Aside <> '' then
  begin
    Code := WslDelete(Distro, False, LinuxQ(Aside), '', AsideFiles);
    if not GDryRun and WslFolderExists(Distro, LinuxQ(Aside)) then
      NotRemoved(WslPathText(Distro, Aside), ErrorOf('wsl.exe', Code));
  end;
  if Own <> '' then
    LogLine('The Linux distribution ' + Distro + ' was not changed.')
  else
  begin
    UninstallStep('Uninstalling the npm package n8n...', '');
    // Node.js, and npm with it, may be gone from Linux already. Then the rest is deleted without it too. An npm under /mnt/
    // is the one of Windows: it would remove another n8n. So would another npm in Linux, unless it is told where n8n is.
    if Files > 0 then Prefix := ' --prefix ' + WslWord(Prefix) else Prefix := '';
    Code := RunTool(WslExe, WslSh(Distro, AsRoot, 'sh', WslScriptStart + WslPathLine(GWslBinPath) + 'case $(command -v npm) in ' +
      '/mnt/* | '''') rm -rf ' + WslWord(Folder) + ' ' + WslWord(N8nExe) + ';; *) npm uninstall -g n8n --no-fund --no-audit --loglevel=error' + Prefix +
      ';; esac'), '');
    if Code <> 0 then
      NotRemoved('n8n in ' + Distro, ErrorOf('npm', Code));
    LogLine('Node.js and the Linux distribution ' + Distro + ' were not changed.');
  end;
  NameData(D, Data, DoDelete);

  // The folder for the files of workflows only goes when it is empty.
  if not WslIsPath(Home) then Exit;
  Data := Home + '/.n8n-files';
  RunTool(WslExe, WslSh(Distro, False, 'sh', 'rmdir ' + WslWord(Data) + ' 2>/dev/null; exit 0'), '');
  if not GDryRun and WslFolderExists(Distro, WslWord(Data)) then
    AddLine(Yours, WslPathText(Distro, Data));
end;
