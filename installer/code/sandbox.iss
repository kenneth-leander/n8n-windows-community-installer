// The sandbox of the n8n Assistant, for an n8n in Docker.
//
// The Assistant runs the code that it writes in a sandbox. The four parts of that are in compose.yml for everybody, in the profile
// "sandbox", and .env says whether they run. It is a choice that is off from the start. n8n never waits for it: n8n is started and checked
// first, and when the sandbox does not work, that is a note on the last page.

[Code]
const
  // The first n8n that has the Assistant by itself.
  FirstWithAssistant = '2.35.0';

  // The names in compose.yml. There is nothing of the person in the two volumes.
  SandboxServices = 'sandbox-certs sandbox-api sandbox-runner-1 sandbox-searxng';
  SandboxVolumes = 'sandbox-tls sandbox-api-data';
  SandboxProfile = 'sandbox';
  SandboxProvider = 'n8n-sandbox';
  SandboxAddress = 'http://sandbox-api:8080';
  SandboxApiImage = 'ghcr.io/n8n-io/n8n-sandbox-service-api';
  SandboxRunnerImage = 'ghcr.io/n8n-io/n8n-sandbox-service-runner-dind';
  SearxngImage = 'ghcr.io/searxng/searxng:latest';

type
  TSandbox = record
    Was: Boolean;                      // the n8n that is there has it now
    Before: String;                    // its version there, as it stands in .env
    Version: String;                   // the one that it gets
    LeftAlone: Boolean;                // compose.yml has no sandbox in it, see IsLeftAlone
    Problem: String;                   // why it could not be downloaded
    WhyGone: String;                   // the sentence after "was removed." on the last page
    Images, Ids: TArrayOfString;       // the images of the one that is there: their names, and which images had these names before the download
  end;

var
  GSandbox: TSandbox;

function ImageId(const Name: String): String; forward;
procedure KeepWhatTheyWrote(const Names: String); forward;
function ProjectParts(const Kind, Project: String; const Usual: TArrayOfString): TArrayOfString; forward;

// ---------------------------------------------------------------------------
// The names of its parts in Docker
// ---------------------------------------------------------------------------

// Is this one of the four parts?
function IsSandboxService(const Service: String): Boolean;
begin
  Result := (Service <> '') and (Pos(' ' + Service + ' ', ' ' + SandboxServices + ' ') > 0);
end;

function ImageOfSandbox(const Service, Version: String): String;
begin
  Result := SandboxApiImage + ':' + Version;
  if Service = 'sandbox-runner-1' then Result := SandboxRunnerImage + ':' + Version;
  if Service = 'sandbox-searxng' then Result := SearxngImage;
end;

function IsSandboxImage(const Image: String): Boolean;
begin
  Result := (Pos(SandboxApiImage + ':', Image) = 1) or (Pos(SandboxRunnerImage + ':', Image) = 1) or (Image = SearxngImage);
end;

function IsSandboxVolume(const Project, Volume: String): Boolean;
begin
  Result := (Pos(Project + '_', Volume) = 1) and
    (Pos(' ' + Copy(Volume, Length(Project) + 2, Length(Volume)) + ' ', ' ' + SandboxVolumes + ' ') > 0);
end;

// ---------------------------------------------------------------------------
// Its settings in .env
// ---------------------------------------------------------------------------

// Is it switched on in this .env file? (* stands for all profiles.)
function SandboxIsOn(const Text: AnsiString): Boolean;
var
  Profiles: String;
begin
  EnvValue(Text, 'COMPOSE_PROFILES', Profiles);
  Profiles := ',' + ReplaceAll(Profiles, ' ', '') + ',';
  Result := (Pos(',' + SandboxProfile + ',', Profiles) > 0) or (Pos(',*,', Profiles) > 0);
end;

// Has the n8n in this folder the sandbox now? (An n8n without Docker can have a file .env too.)
function HasSandbox(const Dir: String): Boolean;
var
  Text: AnsiString;
begin
  Result := (InstallRecord(Dir, 'method') = MethodDocker) and LoadEnvFile(Dir, Text) and SandboxIsOn(Text);
end;

// Has the n8n that it will be a sandbox until now? In a restore the settings of the backup say it.
function HadSandbox(const Dir: String): Boolean;
var
  Text: AnsiString;
begin
  Result := LoadEnvFile(SettingsOf(BackupFor(Dir), Dir), Text) and SandboxIsOn(Text);
end;

// The lines that switch it on, from the template. The first ones say what they are.
function SandboxLines: TArrayOfString;
begin
  ExtractTemporaryFile('sandbox.env');
  if not LoadStringsFromFile(ExpandConstant('{tmp}\sandbox.env'), Result) then
    RaiseException('Setup file is missing: sandbox.env');
end;

// Takes a setting out of an .env file, with the whole line that it is in.
function WithoutEnvLine(const Text: AnsiString; const Name: String): AnsiString;
var
  Line: TEnvLine;
  First, Next: Integer;
begin
  Result := Text;
  Line := FindEnvLine(Result, Name);
  while Line.Found do
  begin
    First := Line.Begins;
    while (First > 1) and (Result[First - 1] <> #10) do
      First := First - 1;
    Next := Line.Ends;
    while (Next <= Length(Result)) and (Result[Next] <> #10) do
      Next := Next + 1;
    Delete(Result, First, Next - First + 1);
    Line := FindEnvLine(Result, Name);
  end;
end;

// Adds the lines that are missing. What somebody has written there stays, for example the address of a web search of their own.
procedure SwitchSandboxOn(var Text: AnsiString);
var
  Lines: TArrayOfString;
  Name, Value, There: String;
  About, Added, LineEnd: AnsiString;
  WasOn, HasPart: Boolean;
  I: Integer;
begin
  Lines := SandboxLines;
  WasOn := SandboxIsOn(Text);
  HasPart := BytePos(Lines[0], Text, 1) > 0;
  if (Pos(#13#10, Text) > 0) or (Pos(#10, Text) = 0) then LineEnd := #13#10 else LineEnd := #10;
  About := LineEnd;
  Added := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    if Copy(Lines[I], 1, 1) = '#' then About := About + Lines[I] + LineEnd;
    if Copy(Lines[I], 1, 1) = '#' then Continue;
    SplitOnce(Lines[I], '=', Name, Value);
    if Value = '@@VERSION@@' then Value := GSandbox.Version;
    if Value = '@@SECRET@@' then Value := NewSecret;
    if not EnvValue(Text, Name, There) and not HasPart then
      Added := Added + Name + '=' + Value + LineEnd
    else if There = '' then
      SetEnvLine(Text, Name, Value)
    else if (Name = 'COMPOSE_PROFILES') and not WasOn then
      SetEnvLine(Text, Name, There + ',' + Value)
    else if (Name = 'N8N_SANDBOX_VERSION') or ((Name = 'N8N_INSTANCE_AI_SANDBOX_ENABLED') and not WasOn) then
      SetEnvLine(Text, Name, Value);
  end;
  if Added = '' then Exit;
  if (Text <> '') and (Text[Length(Text)] <> #10) then Text := Text + LineEnd;
  Text := Text + About + Added;
end;

// Takes the lines of Setup away again. A line with another value than Setup writes belongs to the person.
procedure SwitchSandboxOff(var Text: AnsiString);
var
  Lines: TArrayOfString;
  Name, Value, There, Provider, Profile, Rest, Others: String;
  P, N, I: Integer;
begin
  Lines := SandboxLines;
  EnvValue(Text, 'N8N_INSTANCE_AI_SANDBOX_PROVIDER', Provider);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    if Copy(Lines[I], 1, 1) = '#' then
    begin
      // (Setup has put an empty line in front of the first one.)
      P := BytePos(#10 + Lines[I], Text, 1);
      if P = 0 then Continue;
      N := BytePos(#10, Text, P + 1);
      if N = 0 then N := Length(Text);
      Delete(Text, P + 1, N - P);
      if (I = 0) and (P > 2) and (Text[P - 1] = #10) then Delete(Text, P, 1);
      if (I = 0) and (P > 3) and (Text[P - 1] = #13) and (Text[P - 2] = #10) then Delete(Text, P - 1, 2);
      Continue;
    end;
    SplitOnce(Lines[I], '=', Name, Value);
    if not EnvValue(Text, Name, There) then Continue;
    if Name = 'COMPOSE_PROFILES' then
    begin
      Others := '';
      Rest := There;
      while Rest <> '' do
      begin
        SplitOnce(Rest, ',', Profile, Rest);
        if (Trim(Profile) = '') or (Trim(Profile) = SandboxProfile) or (Trim(Profile) = '*') then Continue;
        if Others <> '' then Others := Others + ',';
        Others := Others + Trim(Profile);
      end;
      if Pos('*', There) > 0 then
        SayAtTheEnd('The value * was removed from COMPOSE_PROFILES in .env because it enables all profiles, including the sandbox.');
      if Others = '' then Text := WithoutEnvLine(Text, Name) else SetEnvLine(Text, Name, Others);
    end
    // (With another provider, n8n still needs the line that says it has a sandbox.)
    else if (Name = 'N8N_INSTANCE_AI_SANDBOX_ENABLED') and (Provider <> '') and (Provider <> SandboxProvider) then
      Continue
    else if (Pos('@@', Value) = 1) or (There = Value) then
      Text := WithoutEnvLine(Text, Name);
  end;
end;

// Brings the choice into the text of an .env file.
procedure SetSandbox(var Text: AnsiString);
begin
  if GSandbox.LeftAlone then Exit;
  if Cfg.Sandbox then SwitchSandboxOn(Text)
  else if SandboxIsOn(Text) then SwitchSandboxOff(Text);
end;

// ---------------------------------------------------------------------------
// Can it be added?
// ---------------------------------------------------------------------------

function HasNoAssistant(const Number: String): String;
begin
  Result := '';
  if IsAllDigits(Copy(Number, 1, 1)) and (CompareDotted(Number, FirstWithAssistant) < 0) then
    Result := N8nOf(Number) + ' does not include the n8n Assistant. ' + N8nOf(FirstWithAssistant) + ' or later is required.';
end;

// Has the compose.yml that will count a sandbox in it? Setup writes a new one, unless somebody has changed the one that is there. In a
// restore it is the one of the backup.
function ComposeHasSandbox(const Dir: String): Boolean;
var
  From, Path: String;
  Text: AnsiString;
begin
  Result := True;
  From := SettingsOf(BackupFor(Dir), Dir);
  Path := From + '\compose.yml';
  if not FileExists(Path) then Exit;
  if (From = Dir) and (GetSHA256OfFile(Path) = InstallRecord(Dir, 'compose_sha256')) then Exit;
  Result := LoadStringFromFile(Path, Text) and (BytePos('sandbox-api:', Text, 1) > 0);
end;

// Somebody has taken the sandbox out of compose.yml by hand. Then its lines in .env do nothing, and Setup leaves them as they are. Was says
// whether .env has them now. (A restore brings both files of the backup, and then the sandbox of today has to go.)
function IsLeftAlone(const Dir: String; const Was: Boolean): Boolean;
begin
  Result := (Cfg.Sandbox or (Was and not IsRestore)) and not ComposeHasSandbox(Dir);
end;

// Why this n8n cannot have it, or ''. Tag is the version that was typed, or ''.
function SandboxWhyNot(const Dir, Tag: String): String;
var
  Text: AnsiString;
  Other: String;
begin
  Result := '';
  if IsVersion(Tag) then Result := HasNoAssistant(Tag);
  if Result <> '' then Exit;
  if not ComposeHasSandbox(Dir) then
  begin
    Result := WithTip('compose.yml was modified and does not include the sandbox.',
      'Setup saves the required services in compose.new.yml in the same folder.');
    Exit;
  end;
  if MovesToDocker(Dir) then
    Other := GOld.Sandbox                                  // read-settings.ps1 knows all places where it can have settings
  else
  begin
    // One that Setup has added can have settings that were changed since.
    if not LoadEnvFile(SettingsOf(BackupFor(Dir), Dir), Text) or SandboxIsOn(Text) then Exit;
    if not EnvValue(Text, 'N8N_INSTANCE_AI_SANDBOX_PROVIDER', Other) or (Other = SandboxProvider) then Other := '';
    if (Other = '') and (not EnvValue(Text, 'N8N_SANDBOX_SERVICE_URL', Other) or (Other = SandboxAddress)) then Other := '';
  end;
  if Other <> '' then Result := 'Another sandbox is already configured: ' + Other;
end;

// ---------------------------------------------------------------------------
// The download
// ---------------------------------------------------------------------------

// The newest sandbox, as Docker Hub says. '' when it did not say, and Problem has the reason then.
function NewestSandbox(var Problem: String): String;
var
  Lines: TArrayOfString;
  Code, I: Integer;
  Head, Tail: String;
begin
  Result := '';
  Problem := '';
  FileLog('Checking Docker Hub for the latest version of the sandbox.');
  // Test mode: the third version in /FAKEHUB=2.50.17;3.6.8;1.20.0 is the newest sandbox. Without one it is the one that is built in, or
  // with /FAKEHUBMSG="..." Docker Hub did not say it, for this reason.
  if GDryRun then
  begin
    Tail := Switch('FAKEHUB', '');
    while Tail <> '' do
    begin
      SplitOnce(Tail, ';', Head, Tail);
      if Copy(Head, 1, 2) = '1.' then Result := Head;
    end;
    if Result = '' then Problem := Switch('FAKEHUBMSG', '');
    if (Result = '') and (Problem = '') then Result := SandboxFallbackTag;
    Exit;
  end;
  Code := RunHelperCapture('docker-tag.ps1', '-ForSandbox', Lines);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Trim(Lines[I]), '=', Head, Tail);
    if (Head = 'sandbox') and IsTagSafe(Tail) then Result := Tail;
    if Head = 'error' then Problem := Tail;
  end;
  if (Result = '') and (Problem = '') then
    Problem := OddAnswer(FirstNonEmpty(Lines), Code);
end;

// Downloads the images of the sandbox, with the names from compose.yml. Returns '', or why that did not work.
function PullSandboxOnce(const Tag: String): String;
var
  Answer: String;
  Code: Integer;
begin
  GUnpackingStep := 'Extracting the n8n Assistant sandbox...';
  GAmount := '';
  ExtractTemporaryFile('docker-tag.ps1');
  ExtractTemporaryFile('common.ps1');
  Answer := ExpandConstant('{tmp}\sandbox-pull.ini');
  DeleteFile(Answer);
  GShowsAmount := True;
  try
    Code := RunHelperLive('docker-pull.ps1', '-Sandbox ' + Tag + ' -Answer ' + Q(Answer));
  finally
    GShowsAmount := False;
  end;
  LogAmount;
  Result := '';
  if GDryRun then
  begin
    if Code <> 0 then Result := Trim(LastLinesText);
    Exit;
  end;
  if GetIniString('pull', 'state', '', Answer) <> 'ok' then
    Result := WhyNotPulled(Answer, Code);
end;

function PullSandbox(const Tag: String): String;
var
  Question: String;
begin
  Result := PullSandboxOnce(Tag);
  while Result <> '' do
  begin
    Question := ErrorMessage('The n8n Assistant sandbox could not be downloaded. n8n is not affected.',
      'Resolve the error, then click Try again, or click Skip to continue.', Result);
    if AskWithButtons(mbError, MB_OKCANCEL, Question, ['Try again', 'Skip'], 1) = 1 then Exit;
    Step('Downloading the n8n Assistant sandbox...');
    Result := PullSandboxOnce(Tag);
  end;
end;

procedure RememberSandboxImage(const Name: String);
var
  N, I: Integer;
begin
  N := GetArrayLength(GSandbox.Images);
  for I := 0 to N - 1 do
    if GSandbox.Images[I] = Name then Exit;
  SetArrayLength(GSandbox.Images, N + 1);
  SetArrayLength(GSandbox.Ids, N + 1);
  GSandbox.Images[N] := Name;
  GSandbox.Ids[N] := ImageId(Name);
end;

// The parts of the sandbox that Docker has for this n8n, one in each line: the service, the name of the container, and its image.
function SandboxContainers: TArrayOfString;
var
  Lines: TArrayOfString;
  Service, Rest, Left: String;
  Code, I, N: Integer;
begin
  SetArrayLength(Result, 0);
  if GDryRun then
  begin
    // Test mode: the names that Docker Compose gives them.
    if not GSandbox.Was then Exit;
    Left := SandboxServices;
    while Left <> '' do
    begin
      SplitOnce(Left, ' ', Service, Left);
      N := GetArrayLength(Result);
      SetArrayLength(Result, N + 1);
      Result[N] := Service + '|' + GProject + '-' + Service + '-1|' + ImageOfSandbox(Service, GSandbox.Before);
    end;
    Exit;
  end;
  if not CaptureTool('docker.exe', 'ps -a --filter "label=com.docker.compose.project=' + GProject + '" ' +
    '--format "{{.Label `com.docker.compose.service`}}|{{.Names}}|{{.Image}}"', Lines, Code) then Exit;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Lines[I], '|', Service, Rest);
    if not IsSandboxService(Service) then Continue;
    N := GetArrayLength(Result);
    SetArrayLength(Result, N + 1);
    Result[N] := Lines[I];
  end;
end;

// What the sandbox of this n8n will be, and its download, while the old n8n still runs. A sandbox that cannot be downloaded does not stop the
// install or the update of n8n. Number is the version that n8n will have.
procedure PrepareSandbox(const Number: String);
var
  Text: AnsiString;
  Parts: TArrayOfString;
  Newest, Problem, Service, Name, Image: String;
  I: Integer;
begin
  // (An uninstall can have left the settings, and nothing else.)
  GSandbox.Was := HasSandbox(AppDir);
  if LoadEnvFile(AppDir, Text) and SandboxIsOn(Text) then EnvValue(Text, 'N8N_SANDBOX_VERSION', GSandbox.Before);
  GSandbox.LeftAlone := IsLeftAlone(AppDir, GSandbox.Was);
  if GSandbox.LeftAlone then
    LogLine('compose.yml was modified and does not include the sandbox. The sandbox settings were not changed.');
  // (Somebody can have deleted the containers, and then only their images are there.)
  if GSandbox.Was and not GSandbox.LeftAlone then
  begin
    RememberSandboxImage(ImageOfSandbox('sandbox-api', GSandbox.Before));
    RememberSandboxImage(ImageOfSandbox('sandbox-runner-1', GSandbox.Before));
    RememberSandboxImage(SearxngImage);
  end;
  Parts := SandboxContainers;
  for I := 0 to GetArrayLength(Parts) - 1 do
  begin
    SplitOnce(Parts[I], '|', Service, Name);
    SplitOnce(Name, '|', Name, Image);
    RememberSandboxImage(Image);
  end;
  if IsRestore then GSandbox.WhyGone := ' The backup does not include it.';
  if GSandbox.LeftAlone then Exit;

  // What a word such as "next" stands for is known now.
  Problem := HasNoAssistant(Number);
  if Problem <> '' then
  begin
    if Cfg.Sandbox and not GSandbox.Was then SayAtTheEnd('The n8n Assistant sandbox was not installed. ' + Problem);
    Cfg.Sandbox := False;
    GSandbox.WhyGone := ' ' + Problem;
  end;
  if not Cfg.Sandbox then Exit;

  Step('Downloading the n8n Assistant sandbox...');
  if IsRestore then
    InstallSetting(SettingsOf(GBackupToRestore, AppDir), 'N8N_SANDBOX_VERSION', GSandbox.Version)
  else
  begin
    Newest := NewestSandbox(Problem);
    GSandbox.Version := Newest;
    // Nothing gets older by itself, and a word that somebody has written there, such as "stable", stays.
    if (GSandbox.Before <> '') and ((Newest = '') or not IsVersion(GSandbox.Before) or (CompareDotted(GSandbox.Before, Newest) > 0)) then
      GSandbox.Version := GSandbox.Before;
    if (Newest = '') and (GSandbox.Before <> '') then
    begin
      SayAtTheEnd(ErrorLine('The n8n Assistant sandbox was not updated (installed version: ' + GSandbox.Before +
        '). The latest version could not be determined.', Problem));
      Exit;
    end;
    if Newest = '' then
      LogLine(ErrorLine('Warning: The latest version of the sandbox could not be determined. Version ' + SandboxFallbackTag + ' is installed instead.', Problem));
  end;
  if GSandbox.Version = '' then GSandbox.Version := SandboxFallbackTag;
  LogLine('  Version: ' + GSandbox.Version);
  GSandbox.Problem := PullSandbox(GSandbox.Version);
  if (GSandbox.Problem = '') or (GSandbox.Before = '') or IsRestore then Exit;
  SayAtTheEnd(ErrorLine('The n8n Assistant sandbox was not updated (installed version: ' + GSandbox.Before + ').', GSandbox.Problem));
  GSandbox.Version := GSandbox.Before;
  GSandbox.Problem := '';
end;

// ---------------------------------------------------------------------------
// Starting and removing it
// ---------------------------------------------------------------------------

// What Docker Compose starts for this n8n: the parts of the sandbox, and all others. With the sandbox off Others is '', and then Docker
// Compose starts everything that there is.
procedure SortServices(const IsOn: Boolean; var Others, Sandbox: String);
var
  Lines: TArrayOfString;
  Code, I: Integer;
begin
  Others := '';
  Sandbox := '';
  if not IsOn or GSandbox.LeftAlone then Exit;
  if GDryRun then
  begin
    Others := ' n8n runners';
    Sandbox := ' ' + SandboxServices;
    Exit;
  end;
  CaptureTool('docker.exe', 'compose --project-directory ' + Q(AppDir) + ' config --services', Lines, Code);
  for I := 0 to GetArrayLength(Lines) - 1 do
    if IsSandboxService(Trim(Lines[I])) then Sandbox := Sandbox + ' ' + Trim(Lines[I])
    else if Trim(Lines[I]) <> '' then Others := Others + ' ' + Trim(Lines[I]);
  if Sandbox = '' then Others := '';
end;

// The names that make Docker Compose leave the sandbox out, so that n8n starts before it and without it.
function AllButSandbox(const IsOn: Boolean): String;
var
  Sandbox: String;
begin
  SortServices(IsOn, Result, Sandbox);
end;

// How many names an image has, or '' when Docker does not have it.
function NamesOfImage(const Id: String): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if CaptureTool('docker.exe', 'image inspect --format "{{len .RepoTags}}" ' + Id, Lines, Code) and (Code = 0) then
    Result := FirstNonEmpty(Lines);
end;

// Are these only containers that could not be deleted? Names has a blank between them.
function AreLeftovers(const Names: String): Boolean;
var
  Name, Rest, Lines: String;
begin
  Result := True;
  Lines := #10 + StringJoin(#10, GLeftovers) + #10;
  Rest := Names;
  while Rest <> '' do
  begin
    SplitOnce(Rest, ' ', Name, Rest);
    if (Pos(#10'container|', Lines) = 0) or (Pos('|' + Name + #10, Lines) = 0) then Result := False;
  end;
end;

// Deletes an image that n8n does not use any more, unless another container uses it. Id says which image it is, because the name can belong to
// another one by now. Then it is deleted with its ID, which is its Name from there on. But when it has got a new name, somebody wants it.
// Returns '', or why it could not be deleted.
function DeleteImage(var Name: String; const Id: String): String;
var
  Others: String;
begin
  Result := '';
  if not GDryRun and ((Name = Id) or (ImageId(Name) <> Id)) then
  begin
    if NamesOfImage(Id) <> '0' then Exit;
    Name := Id;
  end;
  Others := ContainersWith('ancestor=' + Name);
  if (Others <> '') and not AreLeftovers(Others) then
    LogLine('The image ' + Name + ' was not deleted. It is also used by: ' + Others)
  else
    Result := DockerDeletes('rmi ' + Name, 'Docker image ' + Name);
end;

// The same for an image of the version before. Id is which image had this name before the download. With NameStays the new version has the same
// name, and mostly the same image too.
procedure DeleteOldImage(Name: String; const Id: String; const NameStays: Boolean);
var
  Why: String;
begin
  if NameStays and (ImageId(Name) = Id) then Exit;
  Why := DeleteImage(Name, Id);
  if Why = '' then Exit;
  RememberLeftover(AppDir, 'image|' + Id + '|' + Name);
  SayAtTheEnd(StaysForNow('The previous Docker image ' + Name, Why));
end;

procedure DeleteOldSandboxImages;
var
  Name: String;
  I: Integer;
  Stays: Boolean;
begin
  for I := 0 to GetArrayLength(GSandbox.Images) - 1 do
  begin
    Name := GSandbox.Images[I];
    if (GSandbox.Ids[I] = '') and not GDryRun then Continue;
    Stays := Cfg.Sandbox and ((Name = SearxngImage) or (Name = SandboxApiImage + ':' + GSandbox.Version) or (Name = SandboxRunnerImage + ':' + GSandbox.Version));
    DeleteOldImage(Name, GSandbox.Ids[I], Stays);
  end;
end;

// The volumes of the sandbox that Docker has for this n8n.
function VolumesOfSandbox: TArrayOfString;
var
  Usual, Found: TArrayOfString;
  Name, Left: String;
  I: Integer;
begin
  SetArrayLength(Usual, 0);
  Left := '';
  if GDryRun and GSandbox.Was then Left := SandboxVolumes;             // test mode: the names that Docker Compose gives them
  while Left <> '' do
  begin
    SplitOnce(Left, ' ', Name, Left);
    AddTo(Usual, GProject + '_' + Name);
  end;
  Found := ProjectParts('volume', GProject, Usual);
  SetArrayLength(Result, 0);
  for I := 0 to GetArrayLength(Found) - 1 do
    if IsSandboxVolume(GProject, Found[I]) then AddTo(Result, Found[I]);
end;

// Deletes the containers and the volumes of the sandbox that was there. compose.yml may not have them any more, so this goes by the names
// that Docker says, and finds what an earlier run could not delete. What Docker Compose starts without this profile was put into compose.yml by
// somebody else, and stays. The result says whether there was something.
function DeleteSandboxParts: Boolean;
var
  Parts, Lines: TArrayOfString;
  Service, Name, Rest, Names, What, Why, Theirs: String;
  Code, I: Integer;
  HasParts: Boolean;
begin
  Result := False;
  Theirs := '';
  HasParts := False;
  if not Cfg.Sandbox and not GDryRun then
  begin
    CaptureTool('docker.exe', 'compose --project-directory ' + Q(AppDir) + ' config --services', Lines, Code);
    Theirs := #10 + StringJoin(#10, Lines) + #10;
    for I := 0 to GetArrayLength(Lines) - 1 do
      if IsSandboxService(Trim(Lines[I])) then HasParts := True;
  end;

  Parts := SandboxContainers;
  Names := '';
  What := '';
  for I := 0 to GetArrayLength(Parts) - 1 do
  begin
    SplitOnce(Parts[I], '|', Service, Rest);
    SplitOnce(Rest, '|', Name, Rest);
    if Pos(#10 + Service + #10, Theirs) > 0 then Continue;
    Names := Names + ' ' + Name;
    AddLine(What, 'Docker container ' + Name);
  end;
  if Names <> '' then
  begin
    Result := True;
    Why := DockerDeletes('rm -f -v' + Names, What);
    if Why <> '' then
    begin
      SayAtTheEnd(StaysForNow('The containers of the previous n8n Assistant sandbox', Why));
      Exit;
    end;
  end;
  if HasParts then Exit;

  Parts := VolumesOfSandbox;
  if GetArrayLength(Parts) = 0 then Exit;
  Result := True;
  What := '';
  for I := 0 to GetArrayLength(Parts) - 1 do AddLine(What, 'Docker volume ' + Parts[I]);
  Why := DockerDeletes('volume rm ' + StringJoin(' ', Parts), What);
  if Why <> '' then SayAtTheEnd(StaysForNow('The volumes of the previous n8n Assistant sandbox', Why));
end;

// Waits until the sandbox can run code. Returns '', or why it cannot.
function WaitForSandbox: String;
var
  Answer: String;
  Code: Integer;
begin
  ExtractTemporaryFile('common.ps1');
  ExtractTemporaryFile('docker-tag.ps1');
  Answer := ExpandConstant('{tmp}\sandbox.ini');
  DeleteFile(Answer);
  GShowsAmount := True;
  try
    Code := RunHelperLive('wait-sandbox.ps1', '-Compose ' + Q(AppDir) + ' -Answer ' + Q(Answer));
  finally
    GShowsAmount := False;
  end;
  LogAmount;
  Result := '';
  if GDryRun then
  begin
    // Test mode: /FAKESANDBOX=failed means that it does not start, and /FAKESANDBOXMSG="..." is why.
    if Switch('FAKESANDBOX', 'ready') <> 'ready' then Result := Switch('FAKESANDBOXMSG', 'The container stopped without an error message.');
    Exit;
  end;
  if GetIniString('sandbox', 'state', '', Answer) <> 'ready' then
    Result := GetIniString('sandbox', 'reason', ErrorOf('wait-sandbox.ps1', Code), Answer);
end;

// Has the download brought another version? A word such as "stable" can stand for another one now. (Test mode: it does.)
function IsOtherSandbox: Boolean;
var
  I: Integer;
begin
  Result := (GSandbox.Before <> GSandbox.Version) or (GDryRun and not IsVersion(GSandbox.Version));
  for I := 0 to GetArrayLength(GSandbox.Images) - 1 do
    if (GSandbox.Images[I] <> SearxngImage) and (ImageId(GSandbox.Images[I]) <> GSandbox.Ids[I]) then Result := True;
end;

procedure StartSandbox;
var
  Others, Names, Problem: String;
  Code: Integer;
begin
  Step('Starting the n8n Assistant sandbox...');
  // Another version starts from nothing, and so does a repaired one. What is in its volumes is only what it downloads again.
  if IsRepair or IsOtherSandbox then DeleteSandboxParts;
  Problem := GSandbox.Problem;
  if Problem <> '' then
  begin
    SayAtTheEnd(ErrorLine('The n8n Assistant sandbox could not be downloaded. n8n is not affected. Start n8n retries the download.', Problem));
    Exit;
  end;
  SortServices(True, Others, Names);
  Code := RunCompose(AppDir, 'up -d' + Names);
  if Code <> 0 then Problem := ComposeSaid(Code) else Problem := WaitForSandbox;
  if Problem <> '' then
  begin
    SayAtTheEnd(ErrorLine('The n8n Assistant sandbox is not running. n8n is not affected. Start n8n retries the start of the sandbox.', Problem));
    KeepWhatTheyWrote(Names);
  end
  else if not GSandbox.Was then
    SayAtTheEnd('The n8n Assistant sandbox is running. Add an AI model in n8n under Settings > Assistant.')
  else
    LogLine('The n8n Assistant sandbox is running.');
  DeleteOldSandboxImages;
end;

procedure RemoveSandbox;
var
  Path: String;
begin
  if GSandbox.Was then Step('Removing the n8n Assistant sandbox...');
  if not DeleteSandboxParts and not GSandbox.Was then Exit;
  DeleteOldSandboxImages;
  Path := AppDir + '\searxng-settings.yml';
  if FileExists(Path) and (GetSHA256OfFile(Path) = LoadState('searxng_sha256', '')) then DeletePaths([Path]);
  if GSandbox.Was then SayAtTheEnd('The n8n Assistant sandbox was removed.' + GSandbox.WhyGone);
end;

// What the Read me says about the sandbox: how to remove it or how to add it, and nothing when this n8n cannot have it.
function SandboxNotes: String;
begin
  Result := '';
  if Cfg.Sandbox and not GSandbox.LeftAlone then Result := 'readme-sandbox.txt'
  else if SandboxWhyNot(AppDir, GN8nVersion) = '' then Result := 'readme-no-sandbox.txt';
  if Result <> '' then Result := #13#10#13#10 + LoadTemplate(Result);
end;

// When the change of n8n itself is finished: starts the sandbox, or deletes one that is not wanted any more. Whatever goes wrong here, n8n
// stays as it is.
procedure FinishSandbox;
begin
  if GSandbox.LeftAlone and not IsRestore then Exit;
  GRetries := not GSandbox.Was;        // what there is of a sandbox then, an earlier run could not delete
  try
    if Cfg.Sandbox and not GSandbox.LeftAlone then StartSandbox else RemoveSandbox;
  except
    SayAtTheEnd(ErrorLine('The setup of the n8n Assistant sandbox could not be completed.', GetExceptionMessage));
  end;
  GRetries := False;
end;

// The n8n that was there runs again, so its sandbox starts again too. Returns '', or what to say when it does not. Nobody waits here until a
// part that was never downloaded is there: Start n8n does that.
function StartOldSandbox: String;
var
  Others, Names: String;
  Code: Integer;
begin
  Result := '';
  SortServices(HasSandbox(AppDir), Others, Names);
  if Names = '' then Exit;
  Code := RunCompose(AppDir, 'up -d --pull never' + Names);
  if Code <> 0 then
    Result := ErrorLine('The n8n Assistant sandbox is not running. Start n8n retries the start of the sandbox.', ComposeSaid(Code));
end;

// What the page "Ready to install" says about it, or ''.
function SandboxInWords(const Dir: String): String;
var
  Was: Boolean;
begin
  Result := '';
  Was := HasSandbox(Dir);
  if (not Was and not Cfg.Sandbox) or IsLeftAlone(Dir, Was) then Exit;
  if IsRestore and Cfg.Sandbox then Result := 'Restore from the backup'
  else if IsRestore then Result := 'Remove (not included in the backup)'
  else if not Cfg.Sandbox then Result := 'Remove (workflows and Assistant conversations are preserved)'
  else if not Was then Result := 'Install'
  else if IsRepair then Result := 'Reinstall'
  else Result := 'Update';
  Result := 'n8n Assistant sandbox: ' + Result;
end;
