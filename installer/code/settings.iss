// ---------------------------------------------------------------------------
// settings.iss - what the user chose, and the fixed choices of this installer
// ---------------------------------------------------------------------------

const
  MethodDocker = 'docker';
  MethodWsl    = 'wsl';
  MethodGlobal = 'global';
  MethodFolder = 'folder';

  DefaultPort = 5678;

  // The line of Node.js for the three install options without Docker: one downloads a copy of its own, and the other two
  // need a Node.js of this line. The newest n8n v2 runs on Node.js v24 and up; on Node.js v22 npm stops at n8n version 2.35.7.
  // Newer lines are not used: the Kafka part of n8n has no ready-made Windows file for Node.js v26, so npm would try to
  // build it, which needs Python and a C++ compiler on the computer.
  PrivateNodeLine = '24';

  // npm installs stay on n8n v2. n8n v3 no longer publishes a runnable package to npm.
  N8nNpmSpec = 'n8n@2';

  // The names that compose.yml has for the two images.
  DockerImage  = 'docker.io/n8nio/n8n';
  RunnersImage = 'ghcr.io/n8n-io/runners';
  // Used only when Docker Hub cannot be asked which release is the newest stable one, for n8n v2 and for n8n v3.
  // Bump them with each release of this installer.
  DockerFallbackTag  = '2.50.20';
  DockerFallbackTag3 = '3.7.6';
  // And for the sandbox of the n8n Assistant (sandbox.iss).
  SandboxFallbackTag = '1.20.0';

  // How long whatever stops n8n waits for it to close by itself. n8n gives running workflows 30 seconds (its setting
  // N8N_GRACEFUL_SHUTDOWN_TIMEOUT) and needs up to 2 more to close. The rest is for a slow computer.
  N8nStopSeconds = 40;

  // Docker Compose prefers a variable of Windows over the line in .env. So before every "docker compose", Setup and the start
  // and stop scripts take these names away for themselves: the ones that compose.yml asks for, and the ones that Docker
  // Compose reads itself (https://docs.docker.com/compose/how-tos/environment-variables/envvars/).
  ComposeNames = 'N8N_VERSION CONTAINER_NAME HOST_IP HOST_PORT DATA_VOLUME N8N_VERSION_NOTIFICATIONS_INFO_URL N8N_PORT ' +
    'N8N_RUNNERS_BROKER_PORT N8N_RUNNERS_AUTH_TOKEN GENERIC_TIMEZONE TZ N8N_RUNNERS_TASK_TIMEOUT N8N_RUNNERS_MAX_CONCURRENCY ' +
    'NODE_FUNCTION_ALLOW_BUILTIN NODE_FUNCTION_ALLOW_EXTERNAL N8N_RUNNERS_STDLIB_ALLOW N8N_RUNNERS_EXTERNAL_ALLOW ' +
    'N8N_SANDBOX_VERSION N8N_SANDBOX_SERVICE_API_KEY SANDBOX_RUNNER_REGISTRATION_TOKEN SANDBOX_RUNNER_API_KEYS SEARXNG_SECRET ' +
    'COMPOSE_FILE COMPOSE_PROJECT_NAME COMPOSE_PROFILES COMPOSE_PATH_SEPARATOR COMPOSE_ENV_FILES COMPOSE_DISABLE_ENV_FILE';

  // Which n8n to install in Docker, as in the list on the Docker page. ChannelCustom is a version that was typed.
  ChannelNewest3 = 0;
  ChannelNewest2 = 1;
  ChannelCustom  = 2;

  // The first n8n that writes its version into its database. Data that has no version there is older.
  FirstWithVersion = '2.17.0';

type
  TConfig = record
    Method: String;
    Port: Integer;
    Lan: Boolean;                 // let other devices on the network connect
    DockerName: String;
    DockerVolume: String;
    DockerChannel: Integer;
    DockerCustomTag: String;
    DockerTz: String;
    Sandbox: Boolean;             // the sandbox of the n8n Assistant, see sandbox.iss
    WslDistro: String;
    AddToPath: Boolean;           // folder install: put the n8n command on the PATH
    Desktop: Boolean;             // a Start n8n shortcut on the desktop
    CheckUpdates: Boolean;        // Start n8n looks for newer versions
    Unverified: Boolean;          // community nodes that n8n has not checked can be installed. It counts when somebody chose
    UnverifiedChosen: Boolean;    // it, see WantsUnverified
  end;

var
  Cfg: TConfig;

// Is version A, like 2.9.0, older than version B, like 2.50.0? False when one of them is not known, or not a plain number
// like these. (StrToVersion takes '' for 0.0.0.0.)
function IsOlder(const A, B: String): Boolean;
var
  NumberA, NumberB: Int64;
begin
  Result := (A <> '') and (B <> '') and StrToVersion(A, NumberA) and StrToVersion(B, NumberB) and
    (ComparePackedVersion(NumberA, NumberB) < 0);
end;

// Is this a whole version of n8n, like 2.50.17? An image can also have a name like "next" or "2", and that does not say which
// n8n it is.
function IsVersion(const S: String): Boolean;
var
  Major, Minor, Patch: String;
begin
  SplitOnce(S, '.', Major, Patch);
  SplitOnce(Patch, '.', Minor, Patch);
  Result := IsAllDigits(Major) and IsAllDigits(Minor) and IsAllDigits(Patch);
end;

// The line of a Node.js version: 24 for v24.11.0 and for 24.11.0. '' when it is not a version.
function NodeLineOf(const Version: String): String;
var
  Rest: String;
begin
  SplitOnce(Version, '.', Result, Rest);
  if Copy(Result, 1, 1) = 'v' then Delete(Result, 1, 1);
  if (Rest = '') or not IsAllDigits(Result) then Result := '';
end;

// ---------------------------------------------------------------------------
// Windows time zone -> the IANA name that n8n and Docker use
// ---------------------------------------------------------------------------

// The pairs come from the list that Unicode keeps for this (CLDR, windowsZones), with the names that are used today.
// Test mode: /FAKEZONE="Greenland Standard Time" is what Windows calls its time zone.
function IanaTimeZone: String;
var
  Win, Table: String;
  P, E: Integer;
begin
  Result := 'UTC';
  Win := '';
  RegQueryStringValue(HKLM, 'SYSTEM\CurrentControlSet\Control\TimeZoneInformation', 'TimeZoneKeyName', Win);
  if GDryRun then Win := Switch('FAKEZONE', Win);
  // Windows can leave the end of an older, longer name behind this one.
  if Pos(#0, Win) > 0 then Win := Copy(Win, 1, Pos(#0, Win) - 1);
  Win := Trim(Win);
  Table :=
    '|Pacific Standard Time=America/Los_Angeles|Mountain Standard Time=America/Denver|Central Standard Time=America/Chicago' +
    '|Eastern Standard Time=America/New_York|Atlantic Standard Time=America/Halifax|GMT Standard Time=Europe/London' +
    '|W. Europe Standard Time=Europe/Amsterdam|Central Europe Standard Time=Europe/Budapest|Central European Standard Time=Europe/Warsaw' +
    '|Romance Standard Time=Europe/Paris|FLE Standard Time=Europe/Kiev|Russian Standard Time=Europe/Moscow' +
    '|India Standard Time=Asia/Kolkata|China Standard Time=Asia/Shanghai|Tokyo Standard Time=Asia/Tokyo' +
    '|Singapore Standard Time=Asia/Singapore|AUS Eastern Standard Time=Australia/Sydney|New Zealand Standard Time=Pacific/Auckland' +
    '|Alaskan Standard Time=America/Anchorage|Hawaiian Standard Time=Pacific/Honolulu|US Mountain Standard Time=America/Phoenix' +
    '|US Eastern Standard Time=America/Indianapolis|Canada Central Standard Time=America/Regina|Newfoundland Standard Time=America/St_Johns' +
    '|Central Standard Time (Mexico)=America/Mexico_City|Mountain Standard Time (Mexico)=America/Mazatlan|Pacific Standard Time (Mexico)=America/Tijuana' +
    '|SA Pacific Standard Time=America/Bogota|SA Western Standard Time=America/La_Paz|SA Eastern Standard Time=America/Cayenne' +
    '|E. South America Standard Time=America/Sao_Paulo|Argentina Standard Time=America/Argentina/Buenos_Aires|Pacific SA Standard Time=America/Santiago' +
    '|Venezuela Standard Time=America/Caracas|Central America Standard Time=America/Guatemala|Greenwich Standard Time=Atlantic/Reykjavik' +
    '|Azores Standard Time=Atlantic/Azores|Cape Verde Standard Time=Atlantic/Cape_Verde|Morocco Standard Time=Africa/Casablanca' +
    '|W. Central Africa Standard Time=Africa/Lagos|South Africa Standard Time=Africa/Johannesburg|Egypt Standard Time=Africa/Cairo' +
    '|E. Africa Standard Time=Africa/Nairobi|Namibia Standard Time=Africa/Windhoek|GTB Standard Time=Europe/Bucharest' +
    '|E. Europe Standard Time=Europe/Chisinau|Belarus Standard Time=Europe/Minsk|Turkey Standard Time=Europe/Istanbul' +
    '|Kaliningrad Standard Time=Europe/Kaliningrad|Israel Standard Time=Asia/Jerusalem|Middle East Standard Time=Asia/Beirut' +
    '|Jordan Standard Time=Asia/Amman|Arab Standard Time=Asia/Riyadh|Arabic Standard Time=Asia/Baghdad|Arabian Standard Time=Asia/Dubai' +
    '|Iran Standard Time=Asia/Tehran|Azerbaijan Standard Time=Asia/Baku|Georgian Standard Time=Asia/Tbilisi|Caucasus Standard Time=Asia/Yerevan' +
    '|Afghanistan Standard Time=Asia/Kabul|West Asia Standard Time=Asia/Tashkent|Pakistan Standard Time=Asia/Karachi' +
    '|Sri Lanka Standard Time=Asia/Colombo|Nepal Standard Time=Asia/Kathmandu|Central Asia Standard Time=Asia/Bishkek' +
    '|Bangladesh Standard Time=Asia/Dhaka|Myanmar Standard Time=Asia/Yangon|SE Asia Standard Time=Asia/Bangkok' +
    '|Taipei Standard Time=Asia/Taipei|Korea Standard Time=Asia/Seoul|W. Australia Standard Time=Australia/Perth' +
    '|AUS Central Standard Time=Australia/Darwin|Cen. Australia Standard Time=Australia/Adelaide|E. Australia Standard Time=Australia/Brisbane' +
    '|Tasmania Standard Time=Australia/Hobart|West Pacific Standard Time=Pacific/Port_Moresby|Fiji Standard Time=Pacific/Fiji' +
    '|Samoa Standard Time=Pacific/Apia|Tonga Standard Time=Pacific/Tongatapu|Ulaanbaatar Standard Time=Asia/Ulaanbaatar' +
    '|N. Central Asia Standard Time=Asia/Novosibirsk|North Asia Standard Time=Asia/Krasnoyarsk|North Asia East Standard Time=Asia/Irkutsk' +
    '|Yakutsk Standard Time=Asia/Yakutsk|Vladivostok Standard Time=Asia/Vladivostok|Ekaterinburg Standard Time=Asia/Yekaterinburg' +
    '|Magadan Standard Time=Asia/Magadan' +
    '|Alberta Standard Time=America/Edmonton|Aleutian Standard Time=America/Adak|Altai Standard Time=Asia/Barnaul' +
    '|Astrakhan Standard Time=Europe/Astrakhan|Aus Central W. Standard Time=Australia/Eucla' +
    '|Bahia Standard Time=America/Bahia|Bougainville Standard Time=Pacific/Bougainville' +
    '|British Columbia Standard Time=America/Vancouver|Central Brazilian Standard Time=America/Cuiaba' +
    '|Central Pacific Standard Time=Pacific/Guadalcanal|Chatham Islands Standard Time=Pacific/Chatham' +
    '|Cuba Standard Time=America/Havana|Dateline Standard Time=Etc/GMT+12|Easter Island Standard Time=Pacific/Easter' +
    '|Eastern Standard Time (Mexico)=America/Cancun|Greenland Standard Time=America/Nuuk' +
    '|Haiti Standard Time=America/Port-au-Prince|Libya Standard Time=Africa/Tripoli' +
    '|Line Islands Standard Time=Pacific/Kiritimati|Lord Howe Standard Time=Australia/Lord_Howe' +
    '|Magallanes Standard Time=America/Punta_Arenas|Manitoba Standard Time=America/Winnipeg' +
    '|Marquesas Standard Time=Pacific/Marquesas|Mauritius Standard Time=Indian/Mauritius' +
    '|Montevideo Standard Time=America/Montevideo|Norfolk Standard Time=Pacific/Norfolk' +
    '|North Korea Standard Time=Asia/Pyongyang|Omsk Standard Time=Asia/Omsk|Paraguay Standard Time=America/Asuncion' +
    '|Qyzylorda Standard Time=Asia/Qyzylorda|Russia Time Zone 10=Asia/Srednekolymsk|Russia Time Zone 11=Asia/Kamchatka' +
    '|Russia Time Zone 3=Europe/Samara|Saint Pierre Standard Time=America/Miquelon|Sakhalin Standard Time=Asia/Sakhalin' +
    '|Sao Tome Standard Time=Africa/Sao_Tome|Saratov Standard Time=Europe/Saratov|South Sudan Standard Time=Africa/Juba' +
    '|Sudan Standard Time=Africa/Khartoum|Syria Standard Time=Asia/Damascus|Tocantins Standard Time=America/Araguaina' +
    '|Tomsk Standard Time=Asia/Tomsk|Transbaikal Standard Time=Asia/Chita|Turks And Caicos Standard Time=America/Grand_Turk' +
    '|UTC+12=Etc/GMT-12|UTC+13=Etc/GMT-13|UTC-02=Etc/GMT+2|UTC-08=Etc/GMT+8|UTC-09=Etc/GMT+9|UTC-11=Etc/GMT+11' +
    '|Volgograd Standard Time=Europe/Volgograd|W. Mongolia Standard Time=Asia/Hovd|West Bank Standard Time=Asia/Hebron' +
    '|Yukon Standard Time=America/Whitehorse' +
    '|UTC=Etc/UTC|';
  P := Pos('|' + Win + '=', Table);
  if P = 0 then
  begin
    FileLogOnce('Warning: Unknown Windows time zone: ' + Win + '. Using UTC.');
    Exit;
  end;
  Table := Copy(Table, P + Length(Win) + 2, Length(Table));
  E := Pos('|', Table);
  if E > 1 then
    Result := Copy(Table, 1, E - 1);
end;

// ---------------------------------------------------------------------------
// Where things go
// ---------------------------------------------------------------------------

// The address n8n answers on, as typed in a browser on this computer.
function LocalUrl(const Port: Integer): String;
begin
  Result := 'http://localhost:' + IntToStr(Port);
end;

// What the install options are called, on every page and in every text.
function MethodTitle(const Method: String): String;
begin
  if Method = MethodDocker then Result := 'Docker'
  else if Method = MethodWsl then Result := 'WSL2'
  else if Method = MethodGlobal then Result := 'npm global install'
  else Result := 'npm folder install';
end;

// The default install folder name for each method, so two methods never share a folder by accident.
function DefaultFolderName(const Method: String): String;
begin
  if Method = MethodDocker then Result := 'n8n-docker'
  else if Method = MethodWsl then Result := 'n8n-wsl'
  else if Method = MethodGlobal then Result := 'n8n-global'
  else Result := 'n8n';
end;

// ---------------------------------------------------------------------------
// The settings of an n8n that is there
//
// People change its settings file by hand, so what that says counts. The record is what the last install set. It counts for
// what the settings file does not say, and for an n8n in Docker that was installed up to version 0.3.1: that one has none.
// ---------------------------------------------------------------------------

// Provided by pages.iss: the install option that is chosen now.
function ChosenMethod: String; forward;

// The install option that the settings in a folder are read for: that of the n8n in it. An uninstall that keeps the data leaves
// the settings behind too, so without an n8n it is the one that is chosen now.
function OptionIn(const Dir: String): String;
begin
  if HasInstall(Dir) then
    Result := InstallRecord(Dir, 'method')
  else
    Result := ChosenMethod;
end;

// Does the n8n in this folder run with Docker Compose? Up to version 0.3.1 it was one container without it.
function IsCompose(const Dir: String): Boolean;
begin
  Result := (InstallRecord(Dir, 'method') = MethodDocker) and (InstallRecord(Dir, 'compose_sha256') <> '');
end;

function EnvFile(const Dir: String): String;
begin
  Result := Dir + '\.env';
end;

// Is this the text of a settings file from this installer? Other projects can have a file of that name. This one has the names
// that compose.yml asks for.
function IsOurEnv(const Text: AnsiString): Boolean;
var
  Value: String;
begin
  Result := EnvValue(Text, 'COMPOSE_PROJECT_NAME', Value) and EnvValue(Text, 'DATA_VOLUME', Value) and EnvValue(Text, 'N8N_VERSION', Value);
end;

// Reads the settings file of an n8n in Docker.
function LoadEnvFile(const Dir: String; var Text: AnsiString): Boolean;
begin
  Result := (OptionIn(Dir) = MethodDocker) and LoadStringFromFile(EnvFile(Dir), Text) and (IsCompose(Dir) or IsOurEnv(Text));
end;

function SettingsFile(const Dir: String): String;
begin
  Result := Dir + '\n8n-env.cmd';
end;

function StartScript(const Dir: String): String;
begin
  Result := Dir + '\start-n8n.cmd';
end;

// Up to version 0.3.1 an n8n in WSL2 had its settings at the top of its start script: after the title, and before the line that
// works out the second port. Text gets that part, byte for byte, with what the person added to it. When one of those two lines
// is gone, the part goes from the first to the last line that sets one of the three settings.
// False when this n8n is not such a one: a start script that calls the settings file has no settings of its own.
function WslSettingsFromStartScript(const Dir: String; var Text: AnsiString): Boolean;
var
  Line, Value: String;
  P, Start, First, Last, From, Count: Integer;
begin
  Result := False;
  if (InstallRecord(Dir, 'method') <> MethodWsl) or not LoadStringFromFile(StartScript(Dir), Text) or
     (Pos(ExtractFileName(SettingsFile(Dir)), Text) > 0) then Exit;
  First := 0;
  Last := 0;
  P := 1;
  while P <= Length(Text) do
  begin
    Start := P;
    Line := Trim(NextLine(Text, P));
    if (First = 0) and (Pos('title ', Line) = 1) then
      First := P
    else if Pos('set /a N8N_BROKER_PORT=', Line) = 1 then
    begin
      Last := Start;
      Break;
    end
    else if SettingIn(Line, 'N8N_PORT', Value, From, Count) or SettingIn(Line, 'N8N_EXTRA', Value, From, Count) or
      SettingIn(Line, 'N8N_LISTEN', Value, From, Count) then
    begin
      if First = 0 then First := Start;
      Last := P;
    end;
  end;
  Result := (First > 0) and (Last > First);
  if not Result then Exit;
  Delete(Text, Last, Length(Text));
  Delete(Text, 1, First - 1);
end;

// The settings of the n8n in a folder, and the file that they are in. False when they cannot be read.
function LoadSettings(const Dir: String; var Text: AnsiString; var Path: String): Boolean;
begin
  Path := StartScript(Dir);
  Result := WslSettingsFromStartScript(Dir, Text);
  if Result then Exit;
  Path := SettingsFile(Dir);
  Result := LoadStringFromFile(Path, Text);
end;

type
  // An n8n container that Docker Compose did not make: Setup did not use it up to version 0.3.1, and people make containers of their
  // own. This is what docker-settings.ps1 says about it (see container.iss, and for the words the top of that script).
  TPlain = record
    Name: String;               // '' when there is none, or when Docker has not been asked about it yet
    Dir: String;                // the install folder that it belongs to, or that it is taken over into
    Version: String;            // the n8n in it, or '' when that cannot be known
    Port: String;               // '' when no browser of this computer reaches it
    Lan: Boolean;
    TimeZone: String;
    Unverified: String;         // its setting for community nodes that n8n has not checked
    Restart: String;            // when Docker starts it by itself: unless-stopped, always, no, on-failure:5
    Temporary: Boolean;         // made with "docker run --rm": Docker deletes it as soon as it stops
    ComposeDir: String;         // the folder of the compose.yml that it is from, when a person made it with Docker Compose
    CodeInside: Boolean;        // Code nodes have to go on running inside n8n
    InnerFiles: Boolean;        // files of its workflows are only inside it, so they have to be copied
    Inside: Boolean;            // its data goes away together with it, so that is copied into a new volume (see LookInside)
    InnerDatabase: String;      // n8n's database when it is in another folder than the rest and goes away too, otherwise ''
    Copied: Boolean;            // a run that was cut off has copied the data already, so what is in the new volume counts
  end;

var
  GPlain: TPlain;
  GTemporaryGone: Boolean;      // it was made with "docker run --rm", so Docker has deleted it when it stopped
  GTakeOver: Boolean;           // Docker: that container is an n8n that this installer did not make, and it is taken over

// Is it known what the container of the n8n in this folder was made with?
function HasPlain(const Dir: String): Boolean;
begin
  Result := (GPlain.Name <> '') and (CompareText(GPlain.Dir, Dir) = 0);
end;

// Is the data of the n8n that this run changes copied out of its container into a new volume?
function CopiesData(const Dir: String): Boolean;
begin
  Result := (Cfg.Method = MethodDocker) and HasPlain(Dir) and GPlain.Inside;
end;

// ---------------------------------------------------------------------------
// An n8n that moves to Docker (see move.iss)
// ---------------------------------------------------------------------------

type
  // The n8n of another install option, in the words of read-settings.ps1.
  TOldN8n = record
    Dir: String;                       // its folder. '' when Setup has not looked at it yet
    Method, Version: String;           // Version is '' when that is not known
    Port: Integer;
    Ip: String;                        // where a browser reaches it: 127.0.0.1 is this computer only, '' every device
    TimeZone, Unverified: String;      // its settings for schedules and for community nodes that n8n has not checked
    Address: String;                   // the web address that it made of its port itself, when that has to be a setting in Docker
    Later: String;                     // its settings that name a folder or an address of this computer
    Sandbox: String;                   // the sandbox of the n8n Assistant that they name, or '': see SandboxWhyNot
    OpenedByHand: Boolean;             // N8N_SECURE_COOKIE=false: somebody has opened it to other devices
    CodeInside: Boolean;               // Code nodes have to go on running inside n8n
  end;

var
  GOld: TOldN8n;
  GNewVolume: String;                  // the Docker volume that this move has made, or ''
  GMoved: Boolean;                     // it has moved: from here on, the n8n of this folder is the one in Docker
  // Another install option takes the folder of an n8n, or a backup brings another one back (see move.iss too):
  GOldOption: String;                  // the install option of the n8n that is there, or '' when that is not going on
  GOldOptionRan: Boolean;              // that one ran until now

// Provided by pages.iss: "Restore a backup" is chosen.
function IsRestore: Boolean; forward;

// Docker for a folder that has an n8n of another install option means that this one moves there, with its data and its settings.
function MovesToDocker(const Dir: String): Boolean;
begin
  Result := not IsUninstaller and not GMoved and (ChosenMethod = MethodDocker) and HasInstall(Dir) and
    (InstallRecord(Dir, 'method') <> MethodDocker) and not IsRestore;
end;

// The backup that is restored is from another install option than the n8n of today, for example from before the move to Docker. So n8n gets
// that option back (see SwitchOption in move.iss). As soon as the record has it this is False, and GOldOption says what was there.
function SwitchesOption(const Dir: String): Boolean;
begin
  Result := not IsUninstaller and HasInstall(Dir) and (InstallRecord(Dir, 'method') <> ChosenMethod) and IsRestore;
end;

// The folder with the settings that count: the one in this backup. Without a backup it is Dir, and also when the backup has none for the
// chosen install option, because somebody has copied only its data.
function SettingsOf(const Backup, Dir: String): String;
var
  Text: AnsiString;
  From: String;
  HasThem: Boolean;
begin
  Result := Dir;
  if Backup = '' then Exit;
  From := Backup + '\settings';
  if ChosenMethod = MethodDocker then
    HasThem := LoadEnvFile(From, Text)
  else
    HasThem := FileExists(SettingsFile(From)) or WslSettingsFromStartScript(From, Text);
  if HasThem then Result := From;
end;

// Has an uninstall left settings of the chosen install option in this folder? A new install goes on with them then.
function HasKeptSettings(const Dir: String): Boolean;
var
  Text: AnsiString;
  Value: String;
begin
  Result := False;
  if HasInstall(Dir) then Exit;
  if ChosenMethod = MethodDocker then
    Result := LoadEnvFile(Dir, Text)
  else if not LoadStringFromFile(SettingsFile(Dir), Text) then
    Exit
  else if ChosenMethod = MethodWsl then
    Result := ReadSetting(Text, 'N8N_LISTEN', Value)
  else if ReadSetting(Text, 'N8N_USER_FOLDER', Value) then
    // Only an n8n in a folder of its own has its own Node.js. Its settings file puts that one first.
    Result := (Pos('%N8N_HOME%\node', Text) > 0) = (ChosenMethod = MethodFolder);
end;

// What the settings of an n8n give to Name. False when they do not say.
function InstallSetting(const Dir, Name: String; var Value: String): Boolean;
var
  Text: AnsiString;
  Path: String;
begin
  if LoadEnvFile(Dir, Text) then
    Result := EnvValue(Text, Name, Value)
  else
    Result := (OptionIn(Dir) <> MethodDocker) and LoadSettings(Dir, Text, Path) and ReadSetting(Text, Name, Value);
end;

// The time zone that the settings of an n8n in Docker give to its schedules. Without one n8n goes by the time of New York.
function TimeZoneIn(const Text: AnsiString): String;
begin
  if not EnvValue(Text, 'GENERIC_TIMEZONE', Result) or (Result = '') then
    Result := 'America/New_York';
end;

// The names that an n8n in Docker has there. Its settings file says them; up to version 0.3.1 only its record does. False when
// neither does.
function DockerNamesOf(const Dir: String; var Container, Volume: String): Boolean;
begin
  if not InstallSetting(Dir, 'CONTAINER_NAME', Container) or (Container = '') then
    Container := InstallRecord(Dir, 'docker_name');
  if not InstallSetting(Dir, 'DATA_VOLUME', Volume) or (Volume = '') then
    Volume := InstallRecord(Dir, 'docker_volume');
  Result := (Container <> '') and (Volume <> '');
end;

// Writes in the log that the settings of an n8n do not say what Name is, in a way that Setup can read. The line can be inside an
// if, for example.
procedure LogNoLine(const Path, Name, GoesOnWith: String);
begin
  FileLogOnce('Warning: ' + Name + ' was not found in ' + Path + '. Using ' + GoesOnWith + '.');
end;

// The port of an n8n that is there, or 0 when it is not known.
function InstallPort(const Dir: String): Integer;
var
  Text: AnsiString;
  Path, Name, Value: String;
begin
  Result := StrToIntDef(InstallRecord(Dir, 'port'), 0);
  Name := '';
  if LoadEnvFile(Dir, Text) then
  begin
    Path := EnvFile(Dir);
    Name := 'HOST_PORT';
  end
  else if LoadSettings(Dir, Text, Path) then
    Name := 'N8N_PORT';
  if Name = '' then Exit;
  if not InstallSetting(Dir, Name, Value) then
    LogNoLine(Path, Name, IntToStr(Result))
  else if IsAllDigits(Value) and (StrToIntDef(Value, 0) > 0) and (StrToIntDef(Value, 0) <= 65534) then
    Result := StrToInt(Value)
  else
    FileLogOnce('Warning: Invalid value of ' + Name + ' in ' + Path + ': "' + Value + '". Using ' + IntToStr(Result) + '.');
end;

// Can other devices connect to it? n8n answers all of them when its settings do not name an address. (An n8n in WSL2 is behind Windows, so it
// has to have been chosen as well.)
function InstallLan(const Dir: String): Boolean;
var
  Method, Address: String;
  Text: AnsiString;
begin
  Method := OptionIn(Dir);
  Result := S2B(InstallRecord(Dir, 'lan'));
  if LoadEnvFile(Dir, Text) then
    InstallSetting(Dir, 'HOST_IP', Address)
  else if (Method = MethodWsl) and Result then
    InstallSetting(Dir, 'N8N_LISTEN', Address)
  else if (Method = MethodDocker) or (Method = MethodWsl) or not LoadStringFromFile(SettingsFile(Dir), Text) then
    Exit
  else
    InstallSetting(Dir, 'N8N_LISTEN_ADDRESS', Address);
  Result := (Address <> '127.0.0.1') and (Address <> '::1') and (Address <> '[::1]') and (CompareText(Address, 'localhost') <> 0);
end;

// Does its Start n8n look for newer versions? It does, unless that was switched off.
function InstallChecksUpdates(const Dir: String): Boolean;
var
  Value: String;
begin
  Result := not InstallSetting(Dir, 'N8N_CHECK_UPDATES', Value) or (Value <> '0');
end;

const
  UnverifiedSetting = 'N8N_UNVERIFIED_PACKAGES_ENABLED';

// Does an n8n let people install community nodes that n8n has not checked? Value is what its settings say about it. Without a
// word that n8n knows, n8n v2 does and n8n v3 does not.
function AllowsUnverified(const Value, Version: String): Boolean;
begin
  if (CompareText(Value, 'true') = 0) or (Value = '1') then Result := True
  else if (CompareText(Value, 'false') = 0) or (Value = '0') then Result := False
  else Result := CompareDotted(Version, '3') < 0;
end;

// ---------------------------------------------------------------------------
// Data folder of a global install
// ---------------------------------------------------------------------------

function FolderInScript(const Dir: String): String; forward;

// Where n8n keeps its data for a global install. The old .bat installer pointed n8n at
// %USERPROFILE%\.n8n, which made n8n use %USERPROFILE%\.n8n\.n8n. Anyone who installed with
// it keeps their workflows by keeping that setting. Somebody can also have set another folder in Windows, with the variable N8N_USER_FOLDER. The n8n that
// they installed with npm uses that one. (The uninstaller deletes the usual folder only, so there it does not count.)
function GlobalDataDir: String;
var
  Own: String;
begin
  Result := GetEnv('USERPROFILE') + '\.n8n';
  Own := CutBackslash(ReplaceAll(GetEnv('N8N_USER_FOLDER'), '/', '\'));
  if DirExists(Result + '\.n8n') then
    Result := Result + '\.n8n'
  else if not IsUninstaller and ((Copy(Own, 2, 2) = ':\') or (Copy(Own, 1, 2) = '\\')) then
    Result := AddBackslash(Own) + '.n8n';
end;

// The folder around it, as the settings file says it. One with letters that a script cannot have is left to the variable of Windows.
function GlobalUserFolder: String;
var
  Folder: String;
begin
  Folder := ExtractFileDir(GlobalDataDir);
  if CompareText(Folder, GetEnv('USERPROFILE')) = 0 then
    Result := '%USERPROFILE%'
  else
    Result := FolderInScript(Folder);
  if Result = '' then Result := '%N8N_USER_FOLDER%';
end;
