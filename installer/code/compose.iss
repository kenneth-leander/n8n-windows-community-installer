// ---------------------------------------------------------------------------
// compose.iss - the files of a Docker install, in the install folder
//
//   compose.yml              the two containers: n8n, and the one that runs its Code nodes. And the sandbox of the n8n Assistant,
//                            which runs only when .env says so (sandbox.iss)
//   .env                     the settings, for people to change
//   n8n-task-runners.json    what Code nodes may use: n8n's own file, changed so that .env decides
//   searxng-settings.yml     only with the sandbox: how the Assistant searches the web
//   compose.override.yml     only when somebody had added a folder, a port and so on to the container by hand
// ---------------------------------------------------------------------------

var
  GProject: String;               // the name of this install in Docker Compose
  GComposeHash: String;           // the SHA-256 of compose.yml as Setup wrote it, for the record
  GRunnersHash: String;           // and the one of n8n-task-runners.json
  GSearxngHash: String;           // and the one of searxng-settings.yml, or '' when Setup never wrote it
  GOtherPlace: String;            // where n8n would look for its data with the additions to compose.yml that are in the backup which is
                                  // being restored, or '' when it is the place of today (see CheckPlaceInDocker)

// This one is in sandbox.iss.
procedure SetSandbox(var Text: AnsiString); forward;

// ---------------------------------------------------------------------------
// Settings of Windows must not get in the way
// ---------------------------------------------------------------------------

function RemoveEnvironmentVariable(Name: String; Nothing: Longword): Boolean;
  external 'SetEnvironmentVariableW@kernel32.dll stdcall';

// Takes the names away that would win over the lines in .env, for Setup and the programs it starts (see ComposeNames). An
// empty value would win too, so they are removed.
procedure ForgetComposeNames;
var
  Names, Name: String;
begin
  Names := ComposeNames;
  while Names <> '' do
  begin
    SplitOnce(Names, ' ', Name, Names);
    RemoveEnvironmentVariable(Name, 0);
  end;
end;

// ---------------------------------------------------------------------------
// The text of the files
// ---------------------------------------------------------------------------

// Takes a part out of a text: from the first FromText up to the next ToText, which stays.
function WithoutPart(const Text, FromText, ToText: String): String;
var
  P, N: Integer;
begin
  P := Pos(FromText, Text);
  N := Pos(ToText, Copy(Text, P, Length(Text)));
  if (P = 0) or (N = 0) then
    RaiseException('A file of Setup is not as expected: "' + Trim(FromText) + '" or "' + Trim(ToText) + '" is missing.');
  Result := Copy(Text, 1, P - 1) + Copy(Text, P + N - 1, Length(Text));
end;

// The settings of a container that Docker Compose did not make are written into this folder of the temporary one first: 'before' has them
// with the version that the container has, for the backup, and 'after' with the new one (container.iss).
function ContainerFiles(const When: String): String;
begin
  Result := ExpandConstant('{tmp}\') + When;
end;

// compose.yml, with or without the container for Code nodes. (Setup also asks before the install, when there is no {app} yet.)
function ComposeText(const WithRunners: Boolean): String;
begin
  ClearVars;
  SetVar('UPDATE_URL', '{#UpdateUrl}');
  Result := Fill(LoadTemplate('compose.yml'));
  if WithRunners then Exit;
  Result := WithoutPart(Result, '      N8N_RUNNERS_MODE:', '      N8N_VERSION_NOTIFICATIONS_INFO_URL:');
  Result := WithoutPart(Result, '  # Task runner for JavaScript and Python in Code nodes.', '  # n8n Assistant sandbox: the four services below.');
end;

type
  TSecret = record
    Bytes: array [0..31] of Byte;
  end;

function RtlGenRandom(var Buffer: TSecret; Count: DWORD): Boolean;
  external 'SystemFunction036@advapi32.dll stdcall';

// The secret that n8n and the container for Code nodes share: 32 random bytes from Windows, in hexadecimal so that it needs no
// quotes in .env.
function NewSecret: String;
var
  Secret: TSecret;
  I: Integer;
begin
  if not RtlGenRandom(Secret, 32) then
    RaiseException('The shared secret for the task runner could not be generated. Windows returned no random data.');
  Result := '';
  for I := 0 to 31 do
    Result := Result + Format('%.2x', [Secret.Bytes[I]]);
  Result := Lowercase(Result);
end;

// The name of n8n's setting for its own web address. It got a new one in n8n version 2.30.0.
function WebAddressName(const Number: String): String;
begin
  if CompareDotted(Number, '2.30.0') >= 0 then Result := 'N8N_WEBHOOK_URL' else Result := 'WEBHOOK_URL';
end;

const
  CodeTimeSetting = 'N8N_RUNNERS_TASK_TIMEOUT';     // the seconds that one Code node may run
  CodeTimeOf2 = '300';                              // what n8n v2 gives it by itself. n8n v3 stops it after 60

// The settings file without what an n8n needs to be reached at its address: a container that was there before has settings of its own
// for that, or did without them. Tag is the name that the images have. It can be a word such as "next", and Number is the version of
// n8n that it stands for. (Setup also asks before the install, when there is no {app} yet.)
function EnvTemplate(const Tag, Number: String): String;
var
  Is3: Boolean;
begin
  Is3 := CompareDotted(Number, '3') >= 0;
  ClearVars;
  SetVar('PROJECT', GProject);
  SetVar('DOCKER_NAME', Cfg.DockerName);
  SetVar('DOCKER_VOLUME', Cfg.DockerVolume);
  SetVar('N8N_TAG', Tag);
  if Cfg.Lan then SetVar('HOST_IP', '') else SetVar('HOST_IP', '127.0.0.1');
  SetVar('PORT', IntToStr(Cfg.Port));
  SetVar('TZ', Cfg.DockerTz);
  SetVar('CHECK_UPDATES', B2S(Cfg.CheckUpdates));
  SetVar('UNVERIFIED', TrueOrFalse(WantsUnverified(Number)));
  if Is3 then SetVar('CODE_LIMIT', ' (n8n v3 default: 60)') else SetVar('CODE_LIMIT', '');
  SetVar('RUNNERS_TOKEN', NewSecret);
  Result := Fill(LoadTemplate('compose.env'));
  // The container for Code nodes stops them after 60 seconds by itself, also with n8n v2. The line reaches both containers.
  if not Is3 or GoesFrom2To3(Number) then
    Result := ChangeEnvValue(Result, CodeTimeSetting, CodeTimeOf2);
end;

// The settings file of a new install.
function EnvText(const Tag, Number: String): String;
begin
  Result := EnvTemplate(Tag, Number);
  if Cfg.Port <> DefaultPort then
    Result := ChangeEnvValue(Result, WebAddressName(Number), LocalUrl(Cfg.Port) + '/');
  if Cfg.Lan then
    Result := ChangeEnvValue(Result, 'N8N_SECURE_COOKIE', 'false');
end;

// ---------------------------------------------------------------------------
// Writing the files. When the install fails, they are as before again
// ---------------------------------------------------------------------------

procedure WriteComposeFile(const Path: String; const Text: AnsiString);
begin
  RememberFile(Path, Path);
  SaveAsciiFile(Path, Text);
end;

// Writes compose.yml or n8n-task-runners.json into its place. NewName is what an earlier update may have put next to it.
procedure PutOwnFile(const Name, NewName: String; const Text: AnsiString);
begin
  ShowFileInLog(Name, Text);
  if not GDryRun then
  begin
    RemoveDir(AppDir + '\' + Name);           // Docker makes an empty folder of that name when the file is not there
    DeleteFile(AppDir + '\' + NewName);
  end;
  WriteComposeFile(AppDir + '\' + Name, Text);
end;

// Writes compose.yml or n8n-task-runners.json. Every update writes them again. When somebody has changed the file, it stays, and
// the new one goes next to it. HashKey is where n8n-installer.ini has the SHA-256 of what Setup wrote last. Returns what
// belongs there now.
//
// While a backup is restored, the file in the backup takes the place of the one that is there. A restore leaves it as it is, and an
// update that goes on with a restore writes it again, as above.
function WriteOwnFile(const Name: String; const Text: AnsiString; const HashKey: String): String;
var
  NewName, Before, Known, Changed: String;
  FromBackup: AnsiString;
begin
  NewName := ChangeFileExt(Name, '.new' + ExtractFileExt(Name));
  Result := GetSHA256OfString(Text);
  Before := '';
  if BackupHas(Name) then
  begin
    FromBackup := TextInBackup(Name);
    Before := GetSHA256OfString(FromBackup);
    Known := InstallRecord(FilesOfBackup, HashKey);
    if Known = '' then Known := Before;       // a record from before Docker Compose. There was no such file then, so it is Setup's
  end
  else if FileExists(AppDir + '\' + Name) then
  begin
    Before := GetSHA256OfFile(AppDir + '\' + Name);
    Known := LoadState(HashKey, '');
  end;

  if IsRestore and BackupHas(Name) then
  begin
    PutOwnFile(Name, NewName, FromBackup);
    LogLine('Restored from the backup: ' + Name);
    Result := Known;
    Exit;
  end;
  if (Before = '') or (Before = Known) or (Before = Result) then
  begin
    PutOwnFile(Name, NewName, Text);
    Exit;
  end;
  if BackupHas(Name) then
  begin
    PutOwnFile(Name, NewName, FromBackup);
    ShowFileInLog(NewName, Text);
  end
  else
    ShowFileInLog(Name, Text);
  WriteComposeFile(AppDir + '\' + NewName, Text);
  Changed := Name + ' was modified and was not replaced. The new version was saved as ' + NewName + '.';
  LogLine(Changed);
  SayAtTheEnd(Changed);
end;

// The one that counts in a folder, or '' when there is none.
function OverrideIn(const Dir: String): String;
var
  Names: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Names := OverrideNames;
  for I := GetArrayLength(Names) - 1 downto 0 do
    if FileExists(Dir + '\' + Names[I]) then Result := Names[I];
end;

// When the settings come from a backup, so do these additions. But they can also say where the data is. When those of the backup
// name another place than today, the ones of today stay.
procedure RestoreOverrides;
var
  Names: TArrayOfString;
  Today, InBackup, Place: String;
  I: Integer;
begin
  if FilesOfBackup = '' then Exit;
  if GOtherPlace = '' then
  begin
    Names := OverrideNames;
    for I := 0 to GetArrayLength(Names) - 1 do
      RestoreOwnFile(Names[I]);
    Exit;
  end;
  Today := OverrideIn(AppDir);
  InBackup := OverrideIn(FilesOfBackup);
  Place := FilesOfBackup + '\' + InBackup;
  if Today = '' then
    SayAtTheEnd(InBackup + ' was not restored because it uses a different data location: ' + AsSentence(GOtherPlace) + #13#10 +
      'File in the backup: ' + Place)
  else if InBackup = '' then
    SayAtTheEnd(Today + ' was not changed because it defines the data location.')
  else
    SayAtTheEnd(Today + ' was not changed because it defines the data location.' + #13#10 + 'File in the backup: ' + Place);
end;

// Which modules Code nodes may use, for n8n-task-runners.json: n8n's own file from the container for Code nodes, changed so
// that .env decides it.
function RunnersConfig(const Tag: String): AnsiString;
var
  Target: String;
  Code: Integer;
begin
  ExtractTemporaryFile('runners-config.js');
  Target := ExpandConstant('{tmp}\n8n-task-runners.json');
  DeleteFile(Target);
  Code := RunCmd('docker run --rm -i --network none --entrypoint node ' + RunnersImage + ':' + Tag + ' - < ' +
    Q(ExpandConstant('{tmp}\runners-config.js')) + ' > ' + Q(Target), '');
  if GDryRun and (Code = 0) then
    Result := '(what docker run prints)'
  // 3: n8n has built this file in another way than so far. It is used as it is then.
  else if ((Code <> 0) and (Code <> 3)) or not LoadStringFromFile(Target, Result) or (Result = '') then
    Fail(ErrorMessage('The module settings of the task runner could not be read.', '', ErrorOf('docker run', Code)));
end;

// Puts a value into the text of an .env file, unless it is there already.
procedure SetEnvLine(var Text: AnsiString; const Name, Value: String);
var
  There: String;
begin
  if not EnvValue(Text, Name, There) or (There <> Value) then
    Text := ChangeEnvValue(Text, Name, Value);
end;

// n8n's own web address goes along with the port when Setup wrote it. One that the person wrote stays, under whichever name.
procedure SetWebAddress(var Text: AnsiString; const OldPort: Integer; const Number: String);
var
  Own, Name, Value: String;
  P: Integer;
begin
  Own := LocalUrl(OldPort) + '/';
  Name := WebAddressName(Number);
  if not EnvValue(Text, 'N8N_WEBHOOK_URL', Value) and EnvValue(Text, 'WEBHOOK_URL', Value) then
  begin
    P := BytePos(#10 + 'WEBHOOK_URL=' + Own, Text, 1);
    if (Value = Own) and (Name <> 'WEBHOOK_URL') and (P > 0) then
    begin
      Insert('N8N_', Text, P + 1);
      LogLine('WEBHOOK_URL was renamed to N8N_WEBHOOK_URL in .env, as in n8n.');
    end
    else
      Name := 'WEBHOOK_URL';
  end;
  if (Value = Own) or ((Value = '') and (Cfg.Port <> OldPort) and (Cfg.Port <> DefaultPort)) then
    SetEnvLine(Text, Name, LocalUrl(Cfg.Port) + '/');
end;

// The names of this n8n in Docker.
procedure SetDockerNames(var Text: AnsiString);
begin
  SetEnvLine(Text, 'COMPOSE_PROJECT_NAME', GProject);
  SetEnvLine(Text, 'CONTAINER_NAME', Cfg.DockerName);
  SetEnvLine(Text, 'DATA_VOLUME', Cfg.DockerVolume);
end;

// The folder inside the container that has the data. In a backup it can be another one than today.
procedure KeepUserFolder(var Text: AnsiString; const Dir: String);
var
  Today: AnsiString;
begin
  if not LoadStringFromFile(EnvFile(Dir), Today) then Exit;
  CorrectFolders(Today, 'env', FoldersSince(Dir, Dir), Dir);
  Text := TakeEnvLine(Text, 'N8N_USER_FOLDER', Today);
end;

// Writes the settings file. A new install gets it from the template. One that is there belongs to the person, so only what was
// chosen differently now is changed in it, each in its own line. What compose.yml needs is added when it is missing. The one in a
// backup that is restored is written in the same way, and what belongs to this computer stays as it is today: the names in Docker, the
// port, who can connect to it, the secret of the two containers, and where the data is.
procedure WriteEnvFile(const Tag, Number: String);
var
  Old, Text, NewVersion: AnsiString;
  Path, From, Value, Address: String;
  OldPort: Integer;
  IsNew, Restored, Other, Moves, LanBefore: Boolean;
begin
  Path := EnvFile(AppDir);
  From := SettingsOf(GBackupToRestore, AppDir);
  Moves := MovesToDocker(AppDir);
  // (In test mode the settings of a container, and of an n8n that moves, are only in the temporary folder, see PutContainerFiles.)
  IsNew := not FileExists(Path) or (GDryRun and (HasPlain(AppDir) or Moves));
  Restored := From <> AppDir;
  if not Restored and (GBackupToRestore <> '') and (HasPlain(AppDir) or not IsNew) then
    SayAtTheEnd('The backup does not include .env. The current settings were kept.');
  if IsNew and not Restored then
  begin
    Text := EnvText(Tag, Number);
    SetSandbox(Text);
    ShowFileInLog('.env', Text);
    WriteComposeFile(Path, Text);
    ForOwnerOnly(Path);
    Exit;
  end;
  FailIf(ReadNeededFile('The settings file', EnvFile(From), Old));
  Text := Old;
  CorrectText(Text, '.env', From);
  if not Restored then Old := Text;                      // (That was done before, see CorrectPaths, but not in test mode.)
  SetEnvLine(Text, 'N8N_VERSION', Tag);
  NewVersion := Text;

  // When the n8n in this folder runs without Docker, its settings do not say what this file has. (When it moves, PutContainerFiles has
  // put them there.)
  Other := not Restored and HasInstall(AppDir) and (InstallRecord(AppDir, 'method') <> MethodDocker);
  OldPort := InstallPort(From);
  EnvValue(Text, 'HOST_PORT', Value);
  if Other then OldPort := StrToIntDef(Value, 0);
  SetWebAddress(Text, OldPort, Number);
  if (Cfg.Port <> OldPort) or (Value = '') then
    Text := ChangeEnvValue(Text, 'HOST_PORT', IntToStr(Cfg.Port));
  if Cfg.Lan then Address := '' else Address := '127.0.0.1';
  LanBefore := InstallLan(From);
  if Moves then LanBefore := GOld.Ip <> '127.0.0.1';
  if (Other and not Moves) or (Cfg.Lan <> LanBefore) or not EnvValue(Text, 'HOST_IP', Value) then
  begin
    SetEnvLine(Text, 'HOST_IP', Address);
    if Cfg.Lan or EnvValue(Text, 'N8N_SECURE_COOKIE', Value) then
      SetEnvLine(Text, 'N8N_SECURE_COOKIE', SecureCookie);
  end;
  if Restored then
  begin
    // Other devices can connect to one address of this computer only, and that is not in a backup from another computer.
    if (Cfg.Lan = InstallLan(AppDir)) and InstallSetting(AppDir, 'HOST_IP', Value) then Address := Value;
    SetEnvLine(Text, 'HOST_IP', Address);
    if InstallSetting(AppDir, 'N8N_RUNNERS_AUTH_TOKEN', Value) and (Value <> '') then
      SetEnvLine(Text, 'N8N_RUNNERS_AUTH_TOKEN', Value);
    KeepUserFolder(Text, AppDir);
  end;
  if Other or (Cfg.CheckUpdates <> InstallChecksUpdates(From)) then
    SetEnvLine(Text, 'N8N_CHECK_UPDATES', B2S(Cfg.CheckUpdates));
  EnvValue(Text, UnverifiedSetting, Value);
  if AllowsUnverified(Value, Number) <> WantsUnverified(Number) then
  begin
    SetEnvLine(Text, UnverifiedSetting, TrueOrFalse(WantsUnverified(Number)));
    if not Cfg.UnverifiedChosen and not Other then
      LogLine('n8n v2 allows unverified community nodes by default, n8n v3 does not. To keep the current behavior, ' +
        UnverifiedSetting + '=' + TrueOrFalse(WantsUnverified(Number)) + ' was added to .env.');
  end;
  if GoesFrom2To3(Number) and not EnvValue(Text, CodeTimeSetting, Value) then
  begin
    SetEnvLine(Text, CodeTimeSetting, CodeTimeOf2);
    LogLine('The default timeout of Code nodes is ' + CodeTimeOf2 + ' seconds in n8n v2 and 60 seconds in n8n v3. To keep the current behavior, ' +
      CodeTimeSetting + '=' + CodeTimeOf2 + ' was added to .env.');
  end;
  if TimeZoneIn(Text) <> Cfg.DockerTz then
  begin
    SetEnvLine(Text, 'GENERIC_TIMEZONE', Cfg.DockerTz);
    SetEnvLine(Text, 'TZ', Cfg.DockerTz);
  end;
  SetDockerNames(Text);
  if not EnvValue(Text, 'N8N_RUNNERS_AUTH_TOKEN', Value) or (Value = '') then
    Text := ChangeEnvValue(Text, 'N8N_RUNNERS_AUTH_TOKEN', NewSecret);
  SetSandbox(Text);

  if (Text = Old) and not Restored then
  begin
    LogLine('Settings preserved. .env was not changed.');
    Exit;
  end;
  ShowFileInLog('.env', Text);
  WriteComposeFile(Path, Text);
  if IsNew then ForOwnerOnly(Path);
  if Restored and (Text = Old) then
    LogLine('Restored from the backup: .env')
  else if Restored then
    LogLine('Restored from the backup: .env. Settings of this computer and changed options were updated.')
  else if Text = NewVersion then
    LogLine('Settings preserved. Only the n8n version was changed in .env.')
  else if Text = TakeEnvLine(NewVersion, 'N8N_SANDBOX_VERSION', Text) then
    LogLine('Settings preserved. Only the n8n and sandbox versions were changed in .env.')
  else
    LogLine('Settings preserved. Changed options were updated in .env.');
end;

// ---------------------------------------------------------------------------
// The download
// ---------------------------------------------------------------------------

// Why docker-pull.ps1 did not bring an image. Answer is the file that it has written.
function WhyNotPulled(const Answer: String; const Code: Integer): String;
begin
  Result := Trim(GetIniString('pull', 'problem', '', Answer));
  if Result = '' then Result := ErrorOf('docker-pull.ps1', Code);
end;

// Downloads the image of n8n and, unless WithRunners is off already, the one of the container for its Code nodes. Both have
// the names from compose.yml then. WithRunners says afterwards whether there is one, and Number which n8n it is, also when
// Tag is a word such as "next". Returns '', or why it did not work.
function PullOnce(const Tag: String; var WithRunners: Boolean; var Number: String): String;
var
  Answer, Params: String;
  Code: Integer;
begin
  Step('Downloading the Docker image of ' + N8nOf(Tag) + '...');
  GUnpackingStep := 'Extracting the Docker image of ' + N8nOf(Tag) + '...';
  GAmount := '';
  ExtractTemporaryFile('docker-tag.ps1');
  ExtractTemporaryFile('common.ps1');
  Answer := ExpandConstant('{tmp}\docker-pull.ini');
  DeleteFile(Answer);
  Params := '-Version ' + Tag + ' -Answer ' + Q(Answer);
  if not WithRunners then Params := Params + ' -NoRunner';
  GShowsAmount := True;
  try
    Code := RunHelperLive('docker-pull.ps1', Params);
  finally
    GShowsAmount := False;
  end;
  LogAmount;
  if GDryRun then
  begin
    // Test mode: /FAKEPULL=norunner pretends that this n8n has no image for Code nodes.
    if not PretendsToFail('docker-pull.ps1') then SetIniString('pull', 'state', 'ok', Answer);
    if Switch('FAKEPULL', '') <> 'norunner' then SetIniString('pull', 'runners', B2S(WithRunners), Answer);
    SetIniString('pull', 'number', Switch('FAKENUMBER', Tag), Answer);
  end;
  if GetIniString('pull', 'state', '', Answer) <> 'ok' then
  begin
    Result := WhyNotPulled(Answer, Code);
    Exit;
  end;
  Result := '';
  WithRunners := GetIniString('pull', 'runners', '0', Answer) = '1';
  Number := GetIniString('pull', 'number', Tag, Answer);
end;

procedure PullImages(const Tag: String; var WithRunners: Boolean; var Number: String);
var
  State, Problem: String;
begin
  State := 'The Docker image of ' + N8nOf(Tag) + ' could not be downloaded.';
  repeat
    Problem := PullOnce(Tag, WithRunners, Number);
    if Problem = '' then Exit;
  until not AskTryAgain(State, ResolveError, Problem);
  Fail(ErrorMessage(State, '', Problem));
end;

// ---------------------------------------------------------------------------
// Docker Compose at work
// ---------------------------------------------------------------------------

// Runs Docker Compose for the n8n in a folder. It reads compose.yml, compose.override.yml and .env there by itself.
function RunCompose(const Dir, Args: String): Integer;
begin
  Result := RunCmd('docker compose ' + Args, Dir);
end;

// The error message of Docker Compose. The lines that begin with a space only name each container, network and volume it was working on.
function ComposeWords: String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 9 do
    if (Trim(GLastLines[I]) <> '') and (GLastLines[I][1] <> ' ') then
      Result := Result + GLastLines[I] + #13#10;
  Result := Trim(Result);
end;

// Why Docker Compose did not do what it was asked.
function ComposeSaid(const Code: Integer): String;
begin
  Result := ComposeWords;
  if Result = '' then Result := ErrorOf('The docker command', Code);
end;

// Is it from compose.yml, and not from what the person added to it?
function IsOurService(const Service: String): Boolean;
begin
  Result := (Service = 'n8n') or (Service = 'runners');
end;
