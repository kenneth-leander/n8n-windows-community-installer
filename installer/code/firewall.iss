// ---------------------------------------------------------------------------
// firewall.iss - access from other devices: the rule for the port of n8n in Windows Firewall
//
// Without a rule Windows asks when n8n starts, and somebody who cancels that prompt has two rules that block n8n from then on. So Setup adds a rule itself, as
// the first step after the click on Install, with one prompt for administrator rights. The record of the n8n has the name of its rule (firewall=), or "declined"
// when the user has answered No. Rules that somebody else has made are never changed.
//
// For other code that needs the rule: AddFirewallRule and RemoveFirewallRule only add their commands to a list, for the one prompt of the place that runs it with
// RunAsAdmin. After that, FirewallRuleAdded and FirewallRuleRemoved look at the rules of Windows, and write the result into the record.
//
// For an n8n in WSL2 Windows also has to forward the port (see forwarding.iss). The commands for both run with the same prompt.
// ---------------------------------------------------------------------------

type
  TFirewall = record              // what firewall.ps1 has found out. What each of them means is explained there
    State: String;                // allowed, closed, blocked, off, or '' when nothing is known
    Rule, Other: String;
    Open: Boolean;
    Ids: TArrayOfString;
    Ours: TArrayOfString;
    AllBlocked, Policy: Boolean;
    IsPublic: Boolean;            // one of the networks is a public one
    Product, Problem: String;
  end;

  TFirewallPlan = record          // what Setup has to do
    Add: Integer;                 // this port gets a rule, or 0
    Remove: Integer;              // the rule for this port goes, or 0
    Ids: TArrayOfString;          // and these, which Windows has made because its prompt was canceled
    Key: String;                  // what the record says when nothing of this is done
    Gone: String;                 // the rule of the record that Windows does not have any more, or ''
    SharedWith: String;           // the folder of another n8n that has the same rule, so it stays. Or ''
    Looked: Boolean;              // False when it does not matter what Windows Firewall does
    Asks: Boolean;                // somebody has chosen the settings of the network in this run. An update takes over the ones that are there
    Refused: Boolean;             // the user has answered No before, and this is only an update
  end;

const
  RuleDeclined = 'declined';
  NetshRule = 'netsh advfirewall firewall ';
  MostIds = 8;                    // in one command, because it may not be too long (see RunAsAdmin)

var
  GFirewall: TFirewall;           // the last look at Windows Firewall
  GFirewallRuns: Integer;         // how many times RunAsAdmin had run by then
  GFirewallPublic: Boolean;       // a new rule is for public networks too. It stays as the summary page has shown it
  GFirewallRule: String;          // what the record of this n8n has to say now
  GFirewallWas: String;           // and what it said before this run
  GFirewallBefore: TArrayOfString;     // the rules of this installer before this run
  GFirewallPorts: TArrayOfInteger;     // the ports whose rules this run wanted to change

function RuleName(const Port: Integer): String;
begin
  Result := 'n8n (port ' + IntToStr(Port) + ')';
end;

// The port in the name of such a rule, or 0 when it is something else.
function PortOfRule(const Name: String): Integer;
begin
  Result := 0;
  if Copy(Name, 1, 10) = 'n8n (port ' then Result := StrToIntDef(Copy(Name, 11, Length(Name) - 11), 0);
  if (Result < 1) or (Result > 65535) or (Name <> RuleName(Result)) then Result := 0;
end;

// The rule for this port in a list like "n8n (port 5678)|public" and "n8n (port 5690)|off", or ''.
function RuleEntry(const Rules: TArrayOfString; const Port: Integer): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Rules) - 1 do
    if Pos(RuleName(Port) + '|', Rules[I] + '|') = 1 then Result := Rules[I];
end;

// Is it the number of a rule, like {1B5D3C2A-0F4E-4D6B-9A7C-8E1F2A3B4C5D}? It goes into a command with administrator rights, so nothing else can be in it.
function IsGuid(const S: String): Boolean;
var
  I: Integer;
  Allowed: String;
begin
  Result := (Length(S) = 38) and (S[1] = '{') and (S[38] = '}');
  if not Result then Exit;
  for I := 2 to 37 do
  begin
    Allowed := '0123456789ABCDEFabcdef';
    if (I = 10) or (I = 15) or (I = 20) or (I = 25) then Allowed := '-';
    if Pos(S[I], Allowed) = 0 then Result := False;
  end;
end;

// ---------------------------------------------------------------------------
// Looking at Windows Firewall
// ---------------------------------------------------------------------------

// The program that has the port of n8n open in Windows. The prompt of Windows makes rules for this program. '' for WSL2, where Windows has it open itself, and
// when it is not known yet.
function ExeOnPort(const Dir: String): String;
var
  Node: TNode;
  Place: String;
begin
  Result := '';
  if Cfg.Method = MethodFolder then
    Result := RealFolder(Dir) + '\node\node.exe'
  else if Cfg.Method = MethodDocker then
  begin
    Place := DockerDesktopFolder;
    if Place <> '' then Result := RealFolder(Place) + '\resources\com.docker.backend.exe';
  end
  else if Cfg.Method = MethodGlobal then
  begin
    Place := GMsiNode.Dir;                                       // Setup installs a new one there
    if FindNode(NodeRecord(Dir), Node) then
    begin
      if Node.Dir = '' then Node.Dir := ExtractFileDir(FileSearch('node.exe', GetEnv('PATH')));
      if Node.Dir <> '' then Place := Node.Dir;
    end
    else if GNvmDir <> '' then
      Place := '';
    if Place <> '' then Result := RealFolder(Place) + '\node.exe';
  end;
end;

function NameOnPort: String;
begin
  if Cfg.Method = MethodDocker then Result := 'Docker Desktop' else Result := 'Node.js';
end;

procedure ForgetFirewall;
begin
  GFirewall.State := '';
  GFirewall.Rule := '';
  GFirewall.Other := '';
  GFirewall.Open := False;
  SetArrayLength(GFirewall.Ids, 0);
  SetArrayLength(GFirewall.Ours, 0);
  GFirewall.AllBlocked := False;
  GFirewall.Policy := False;
  GFirewall.IsPublic := False;
  GFirewall.Product := '';
  GFirewall.Problem := '';
end;

// Test mode: what the commands have changed that RunAsAdmin has pretended to run.
procedure PretendToChange(const Command: String);
var
  Left: TArrayOfString;
  Name, Rest, New: String;
  I: Integer;
begin
  if Pos('Remove-NetFirewallRule', Command) > 0 then
  begin
    for I := 0 to GetArrayLength(GFirewall.Ids) - 1 do
      if Pos(GFirewall.Ids[I], Command) = 0 then AddTo(Left, GFirewall.Ids[I]);
    GFirewall.Ids := Left;
    Exit;
  end;
  if (Pos(NetshRule + 'delete rule ', Command) <> 1) and (Pos(NetshRule + 'add rule ', Command) <> 1) then Exit;
  SplitOnce(Command, ' rule name="', Rest, New);
  SplitOnce(New, '"', Name, Rest);
  for I := 0 to GetArrayLength(GFirewall.Ours) - 1 do
    if Pos(Name + '|', GFirewall.Ours[I] + '|') <> 1 then AddTo(Left, GFirewall.Ours[I]);
  if Pos(NetshRule + 'add rule ', Command) = 1 then
  begin
    New := Name;
    if Pos('profile=private,public', Command) > 0 then New := New + '|public';
    if Pos(' enable=no ', Command) > 0 then New := New + '|off';
    AddTo(Left, New);
  end;
  GFirewall.Ours := Left;
end;

// Test mode: /FAKEFIREWALL= is how it is at the start: closed (when it is not given), allowed, "allowed|<rule>", "blocked|<rule>|<numbers of the rules from a
// canceled prompt>|<rule of somebody>", off, "off|<product>", all-blocked, policy, "error|<message>". /FAKERULES="n8n (port 5678)|public;n8n (port 5690)|off" are the
// rules of this installer, and /FAKENETWORKS="private public" the networks.
procedure PretendToLookAtFirewall(const Port: Integer);
var
  Given: TArrayOfString;
  Own: String;
  I: Integer;
begin
  Given := StringSplit(Switch('FAKEFIREWALL', 'closed') + '|||', ['|'], stAll);
  if Given[0] = 'error' then
  begin
    GFirewall.Problem := Given[1];
    Exit;
  end;
  GFirewall.IsPublic := Pos('public', Switch('FAKENETWORKS', 'private')) > 0;
  GFirewall.Ours := StringSplit(Switch('FAKERULES', ''), [';'], stExcludeEmpty);
  GFirewall.Ids := StringSplit(Given[2], [';'], stExcludeEmpty);
  GFirewall.Other := Given[3];
  if (Given[0] = 'blocked') and (Given[2] = '') then GFirewall.Other := Given[1];
  for I := 0 to GetArrayLength(GAdminDid) - 1 do
    PretendToChange(GAdminDid[I]);

  Own := RuleEntry(GFirewall.Ours, Port);
  GFirewall.Open := (Own <> '') and (Pos('|off', Own) = 0) and (not GFirewall.IsPublic or (Pos('|public', Own) > 0));
  GFirewall.AllBlocked := Given[0] = 'all-blocked';
  GFirewall.Policy := Given[0] = 'policy';
  GFirewall.State := 'closed';
  if (Given[0] = 'off') or (Given[0] = 'allowed') then
    GFirewall.State := Given[0]
  else if (GetArrayLength(GFirewall.Ids) > 0) or (GFirewall.Other <> '') then
    GFirewall.State := 'blocked'
  else if GFirewall.Open then
    GFirewall.State := 'allowed';
  if Given[0] = 'off' then GFirewall.Product := Given[1]
  else if (Given[0] = 'allowed') or (GetArrayLength(GFirewall.Ids) > 0) then GFirewall.Rule := Given[1]
  else if GFirewall.Other <> '' then GFirewall.Rule := GFirewall.Other
  else if GFirewall.Open then GFirewall.Rule := RuleName(Port);
  if GFirewall.State <> 'blocked' then GFirewall.Open := False;
end;

function FirewallAnswer: String;
begin
  Result := ExpandConstant('{tmp}\firewall.ini');
end;

function FirewallSays(const Key: String): String;
begin
  Result := GetIniString('firewall', Key, '', FirewallAnswer);
end;

// What does Windows Firewall do with connections from other devices to the port of n8n, and which rules of this installer are there? It needs no administrator
// rights for that. The answer is in GFirewall. Dir is the folder of this n8n.
procedure LookAtFirewall(const Dir: String);
var
  Lines, Found: TArrayOfString;
  Exe, Args: String;
  Port, Code, I: Integer;
begin
  Exe := '';
  if IsUninstaller then
    Port := PortOfRule(InstallRecord(Dir, 'firewall'))
  else
  begin
    Port := Cfg.Port;
    Exe := ExeOnPort(Dir);
  end;
  Args := '-Port ' + IntToStr(Port);
  if Exe <> '' then Args := Args + ' -Program ' + Q(Exe);
  ForgetFirewall;
  if GDryRun then
  begin
    FileLog('(dry run) would run: ' + PowerShellExe + ' ' + PsParams('firewall.ps1', Args));
    PretendToLookAtFirewall(Port);
  end
  else
  begin
    DeleteFile(FirewallAnswer);
    Code := RunHelperCapture('firewall.ps1', Args + ' -Answer ' + Q(FirewallAnswer), Lines);
    if FileExists(FirewallAnswer) then
    begin
      GFirewall.State := FirewallSays('state');
      GFirewall.Rule := FirewallSays('rule');
      GFirewall.Other := FirewallSays('other');
      GFirewall.Open := FirewallSays('open') = '1';
      Found := StringSplit(FirewallSays('ids'), [';'], stExcludeEmpty);
      for I := 0 to GetArrayLength(Found) - 1 do
        if IsGuid(Found[I]) then AddTo(GFirewall.Ids, Found[I]);
      GFirewall.Ours := StringSplit(FirewallSays('ours'), [';'], stExcludeEmpty);
      GFirewall.AllBlocked := FirewallSays('all_blocked') = '1';
      GFirewall.Policy := FirewallSays('policy') = '1';
      GFirewall.IsPublic := Pos('public', FirewallSays('networks')) > 0;
      GFirewall.Product := FirewallSays('product');
      GFirewall.Problem := FirewallSays('problem');
    end
    else
      GFirewall.Problem := OddAnswer(FirstNonEmpty(Lines), Code);
    if (GFirewall.State = '') and (GFirewall.Problem = '') then GFirewall.Problem := OddAnswer('', Code);
  end;
  GFirewallRuns := GAdminRuns;
  if GetArrayLength(GFirewallPorts) = 0 then
  begin
    GFirewallBefore := GFirewall.Ours;
    GFirewallWas := InstallRecord(Dir, 'firewall');
  end;
end;

// Once more, when commands with administrator rights have run since the last look.
procedure LookAgain(const Dir: String);
begin
  if GFirewallRuns <> GAdminRuns then LookAtFirewall(Dir);
end;

procedure LogUnreadRules;
begin
  if (GFirewall.Problem = '') or (GFirewall.State = 'off') then Exit;
  if GFirewall.State = '' then
    LogLine('Warning: ' + WithCause('The rules of Windows Firewall could not be read', GFirewall.Problem))
  else
    LogLine('Warning: ' + WithCause('Some rules of Windows Firewall could not be read', GFirewall.Problem));
end;

// ---------------------------------------------------------------------------
// The commands. They run with administrator rights, so the port and the numbers of rules are the only things in them that change
// ---------------------------------------------------------------------------

procedure TouchRule(const Port: Integer);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(GFirewallPorts) - 1 do
    if GFirewallPorts[I] = Port then Exit;
  SetArrayLength(GFirewallPorts, GetArrayLength(GFirewallPorts) + 1);
  GFirewallPorts[GetArrayLength(GFirewallPorts) - 1] := Port;
end;

function DeleteCommand(const Port: Integer): String;
begin
  Result := NetshRule + 'delete rule name="' + RuleName(Port) + '" dir=in protocol=TCP localport=' + IntToStr(Port);
end;

// Two rules with one name: in the network of a company every address can connect (domain), and in the others only the local network. netsh would add a second
// one of the same name, so an old one goes first. The last command looks whether they are there.
procedure AddRule(var Commands: TArrayOfString; const Port: Integer; const IsPublic, IsOff: Boolean);
var
  New, Networks: String;
begin
  New := NetshRule + 'add rule name="' + RuleName(Port) + '" description="Allows access to n8n from the local network. Added by n8n Windows Community Installer." ' +
    'dir=in action=allow';
  if IsOff then New := New + ' enable=no';
  New := New + ' protocol=TCP localport=' + IntToStr(Port);
  Networks := 'private';
  if IsPublic then Networks := 'private,public';
  TouchRule(Port);
  AddTo(Commands, DeleteCommand(Port) + ' >nul || ver>nul');
  AddTo(Commands, New + ' profile=domain');
  AddTo(Commands, New + ' remoteip=localsubnet profile=' + Networks);
  AddTo(Commands, NetshRule + 'show rule name="' + RuleName(Port) + '"');
end;

procedure AddFirewallRule(var Commands: TArrayOfString; const Port: Integer);
begin
  AddRule(Commands, Port, GFirewallPublic, False);
end;

// The folder of another n8n of this installer than the one in Dir that has the same rule, or ''. What Setup is installing counts as well.
function OtherWithRule(const Rule, Dir: String): String;
var
  Methods, Dirs: TArrayOfString;
  I, J: Integer;
begin
  Result := '';
  if (CompareText(Dir, AppDir) <> 0) and (GFirewallRule = Rule) then Result := AppDir;
  Methods := [MethodFolder, MethodGlobal, MethodDocker, MethodWsl];
  for I := 0 to GetArrayLength(Methods) - 1 do
  begin
    Dirs := OtherInstalls(Methods[I]);
    for J := 0 to GetArrayLength(Dirs) - 1 do
      if (CompareText(Dirs[J], Dir) <> 0) and (InstallRecord(Dirs[J], 'firewall') = Rule) then Result := Dirs[J];
  end;
end;

procedure RemoveRule(var Commands: TArrayOfString; const Port: Integer);
begin
  TouchRule(Port);
  AddTo(Commands, DeleteCommand(Port) + ' || ver>nul');
end;

// The rule in the record of this n8n. Nothing when there is none, or when another n8n needs it too.
procedure RemoveFirewallRule(var Commands: TArrayOfString; const Dir: String);
var
  Rule: String;
begin
  Rule := InstallRecord(Dir, 'firewall');
  if (PortOfRule(Rule) > 0) and (OtherWithRule(Rule, Dir) = '') then RemoveRule(Commands, PortOfRule(Rule));
end;

// The rules that Windows has made because its prompt was canceled. They have a number in their real name. The one for UDP stays: n8n does not use that.
function RemovePromptRules(const Ids: TArrayOfString): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Ids) - 1 do
  begin
    if I = MostIds then Break;
    if Result <> '' then Result := Result + ',';
    Result := Result + '''TCP Query User' + Ids[I] + '*''';
  end;
  Result := 'powershell -NoProfile -NonInteractive -Command "Get-NetFirewallRule -Name ' + Result + ' | Remove-NetFirewallRule"';
end;

// ---------------------------------------------------------------------------
// What has come of them. The rules of Windows count, and not only an exit code
// ---------------------------------------------------------------------------

// GFirewallRule goes into the record. An n8n that is new has none before it is installed (see WriteInstallRecord).
procedure SaveFirewallRule;
begin
  if not HasInstall(AppDir) then Exit;
  if GFirewallRule = '' then FileLog('n8n-installer.ini: no firewall rule');
  SaveMark('firewall', GFirewallRule);
end;

// The n8n in Dir has no rule any more. Setup can have removed it with another n8n than the one it is installing.
procedure ForgetRule(const Dir: String);
begin
  if CompareText(Dir, AppDir) = 0 then
  begin
    GFirewallRule := '';
    SaveFirewallRule;
  end
  else if not GDryRun then
    DeleteIniEntry('install', 'firewall', Dir + '\n8n-installer.ini');
end;

function WasAdded(const Dir: String; const Port: Integer): Boolean;
begin
  LookAgain(Dir);
  if GFirewall.State = '' then
    Result := GAdminCode = 0
  else
  begin
    Result := (GAdminCode >= 0) and (RuleEntry(GFirewall.Ours, Port) <> '');
    // A command has failed, but it can be a later one. When only a part of the rule is there, it does not allow the port.
    if GAdminCode > 0 then Result := Result and ((GFirewall.State = 'allowed') or GFirewall.Open);
  end;
  if Result then LogLine('The firewall rule "' + RuleName(Port) + '" was added.');
end;

function WasRemoved(const Dir: String; const Port: Integer): Boolean;
begin
  LookAgain(Dir);
  if GFirewall.State = '' then
    Result := GAdminCode = 0
  else
    Result := (GAdminCode >= 0) and (RuleEntry(GFirewall.Ours, Port) = '');
  if Result then LogLine('The firewall rule "' + RuleName(Port) + '" was removed.');
end;

function FirewallRuleAdded(const Port: Integer): Boolean;
begin
  Result := WasAdded(AppDir, Port);
  if not Result then Exit;
  GFirewallRule := RuleName(Port);
  SaveFirewallRule;
end;

function FirewallRuleRemoved(const Dir: String): Boolean;
var
  Rule: String;
begin
  Rule := InstallRecord(Dir, 'firewall');
  Result := (PortOfRule(Rule) = 0) or (OtherWithRule(Rule, Dir) <> '');
  if not Result then Result := WasRemoved(Dir, PortOfRule(Rule));
  if Result then ForgetRule(Dir);
end;

// ---------------------------------------------------------------------------
// Setup: what has to be done, the summary page, and doing it
// ---------------------------------------------------------------------------

// Works out what has to be done. It looks at Windows Firewall each time, because something can have changed there since the last time.
function FirewallPlan(const Dir: String): TFirewallPlan;
var
  Old: Integer;
  Lan, HadLan, Mine, Reached: Boolean;
begin
  Result.Add := 0;
  Result.Remove := 0;
  SetArrayLength(Result.Ids, 0);
  Result.Key := InstallRecord(Dir, 'firewall');
  Result.Gone := '';
  Result.SharedWith := '';
  Result.Looked := False;
  Result.Asks := False;
  Result.Refused := False;
  Old := PortOfRule(Result.Key);
  Lan := Cfg.Lan and HasWayIn(Dir);
  if not Lan and (Old = 0) then
  begin
    Result.Key := '';
    Exit;
  end;

  HadLan := S2B(InstallRecord(Dir, 'lan'));
  Result.Asks := AsksAboutNetwork(Dir);
  // After a No, a rule that had to go is still in the record, and does not fit the other settings there.
  Result.Refused := not Result.Asks and ((Result.Key = RuleDeclined) or ((Old > 0) and (not HadLan or (Old <> Cfg.Port))));
  if Result.Refused then Exit;

  LookAtFirewall(Dir);
  Result.Looked := True;
  if GFirewall.State = 'off' then Exit;
  if GFirewall.State = '' then
  begin
    // Nobody knows which rules there are. An update leaves everything as it is.
    if not Result.Asks then Exit;
    if Lan and (Old <> Cfg.Port) then Result.Add := Cfg.Port;
  end
  else if (Old > 0) and (RuleEntry(GFirewall.Ours, Old) = '') then
  begin
    Result.Gone := Result.Key;
    Result.Key := '';
    Old := 0;
  end;

  // The rule for another port, or for an access that is not allowed any more
  if (Old > 0) and not (Lan and (Old = Cfg.Port)) then
  begin
    Result.SharedWith := OtherWithRule(RuleName(Old), Dir);
    if Result.SharedWith = '' then Result.Remove := Old else Result.Key := '';
  end;
  if not Lan or (GFirewall.State = '') then Exit;

  Mine := RuleEntry(GFirewall.Ours, Cfg.Port) <> '';
  Reached := (GFirewall.State = 'allowed') or GFirewall.Open;
  if not Reached and (Result.Asks or not Mine) then Result.Add := Cfg.Port;
  if (GFirewall.State = 'blocked') and (Result.Asks or not Mine) then Result.Ids := GFirewall.Ids;
  // (The last run can have added it, and been cut off before it could write that down.)
  if Result.Remove > 0 then Exit;
  if Mine then Result.Key := RuleName(Cfg.Port)
  else if Reached then Result.Key := '';
end;

// The part of the summary page about it. '' when nothing has to be done, or when Setup cannot do it.
function FirewallInWords(const Dir, Space, NewLine: String): String;
var
  Plan: TFirewallPlan;
  Why: String;
begin
  Result := '';
  Plan := FirewallPlan(Dir);
  GFirewallPublic := Plan.Looked and GFirewall.IsPublic;
  if not CanBeAdmin then Exit;
  if Plan.Add > 0 then
  begin
    Result := Space + 'Allow access to port ' + IntToStr(Plan.Add);
    if Plan.Remove > 0 then Result := Result + ' instead of port ' + IntToStr(Plan.Remove);
    if GFirewallPublic then Result := Result + ' on private and public networks' else Result := Result + ' on private networks';
    Result := Result + ' (administrator rights required)' + NewLine;
  end
  else if Plan.Remove > 0 then
    Result := Space + 'Remove the rule for port ' + IntToStr(Plan.Remove) + ' (administrator rights required)' + NewLine;
  if GetArrayLength(Plan.Ids) > 0 then
  begin
    Why := 'created by Windows when its prompt was canceled';
    if Result = '' then Why := Why + ', administrator rights required';
    Result := Result + Space + 'Remove the rules that block ' + NameOnPort + ' (' + Why + ')' + NewLine;
  end;
  if Result <> '' then Result := 'Windows Firewall:' + NewLine + Result + NewLine;
end;

// What the log says when nothing has to be done, and why.
procedure LogFirewallPlan(const Plan: TFirewallPlan);
var
  Port, Again: String;
begin
  Port := IntToStr(Cfg.Port);
  if Plan.Refused then
  begin
    Again := ' because administrator rights were not granted earlier. Setup prompts again if Repair n8n is selected.';
    if Cfg.Lan then
      FileLog('No firewall rule was added for port ' + Port + Again)
    else
      FileLog('The firewall rule "' + Plan.Key + '" was not removed' + Again);
  end;
  if not Plan.Looked then Exit;
  LogUnreadRules;
  if Plan.Gone <> '' then LogLine('Windows Firewall no longer has the rule "' + Plan.Gone + '".');
  if Plan.SharedWith <> '' then
    LogLine('The firewall rule "' + InstallRecord(AppDir, 'firewall') + '" was not removed because the installation in ' + Plan.SharedWith + ' also uses it.');
  if GFirewall.State = 'off' then
  begin
    if GFirewall.Product <> '' then Again := GFirewall.Product + ' is used instead of Windows Firewall. '
    else Again := 'Windows Firewall is turned off. ';
    if Cfg.Lan then LogLine(Again + 'No rule was added.')
    else LogLine(Again + 'The firewall rule "' + Plan.Key + '" was not removed.');
  end
  else if Cfg.Lan and (GFirewall.State = 'allowed') then
  begin
    Again := '';
    if GFirewall.Rule <> '' then Again := ' (rule: ' + GFirewall.Rule + ')';
    LogLine('Windows Firewall already allows access to port ' + Port + Again + '.');
  end;
end;

// The commands of the plan.
procedure AddPlan(var Commands: TArrayOfString; const Plan: TFirewallPlan);
begin
  if Plan.Remove > 0 then RemoveFirewallRule(Commands, AppDir);
  if Plan.Add > 0 then AddFirewallRule(Commands, Plan.Add);
  if GetArrayLength(Plan.Ids) > 0 then AddTo(Commands, RemovePromptRules(Plan.Ids));
end;

// For a step that has a prompt of its own (see RemoveForwardings in move.iss). SettleNetwork comes after it. That writes the rule down, and asks about one that is
// still missing.
procedure AddFirewallCommands(var Commands: TArrayOfString);
var
  Plan: TFirewallPlan;
begin
  Plan := FirewallPlan(AppDir);
  AddPlan(Commands, Plan);
end;

// Asks what to do when something of the plan was not done. True: try again.
function AskAboutRule(const State, ToDo, Error, GoOn: String): Boolean;
begin
  Result := False;
  if SomebodyIsThere then
    Result := AskWithButtons(mbError, MB_OKCANCEL, ErrorMessage(State, ToDo, Error), ['Try again', GoOn], 1) = 0
  else
    LogLine('Warning: ' + ErrorLine(State, Error));
end;

// "The port forwarding and the firewall rule were not added because administrator rights were not granted." Done is added, or removed.
function NetworkNot(const Forwarding, Rule, Declined: Boolean; const Done: String): String;
begin
  Result := 'The port forwarding';
  if not Forwarding then Result := 'The firewall rule'
  else if Rule then Result := Result + ' and the firewall rule';
  if not Declined then
  begin
    Result := Result + ' could not be ' + Done + '.';
    Exit;
  end;
  if Forwarding and Rule then Result := Result + ' were not ' else Result := Result + ' was not ';
  Result := Result + Done + ' because administrator rights were not granted.';
end;

// Carries out both plans, with one prompt of Windows for all of it. False: the user wants to try again. After that, GFirewallRule, GForwarding and
// GForwardingLater say what the record has to say.
function PlanIsDone(const Plan: TFirewallPlan; const Forwards: TForwardingPlan): Boolean;
var
  Commands: TArrayOfString;
  Missing, Left: TForwardings;
  State, ToDo, Error, GoOn, Rights: String;
  Code, Count: Integer;
  No, Added, Removed, Unblocked: Boolean;
begin
  Result := True;
  GFirewallRule := Plan.Key;
  GForwarding := Forwards.Key;
  GForwardingLater := ForwardingsForRecord(Forwards.Later);
  AddPlan(Commands, Plan);
  Count := GetArrayLength(Commands);
  AddForwardingPlan(Commands, Forwards);
  if GetArrayLength(Commands) = 0 then Exit;

  if not CanBeAdmin then
  begin
    Rights := ' because Setup does not run as administrator.';
    // (Without the forwarding a rule changes nothing.)
    if not WithoutForwarding(Forwards) and (Plan.Add > 0) then
      LogLine('No firewall rule was added for port ' + IntToStr(Plan.Add) + Rights + ' Windows Firewall may prompt for permission when n8n starts.');
    if Plan.Remove > 0 then LogLine('The firewall rule "' + RuleName(Plan.Remove) + '" was not removed' + Rights);
    Exit;
  end;

  if GetArrayLength(Commands) = Count then
  begin
    if Plan.Add > 0 then Step('Adding the firewall rule...') else Step('Removing the firewall rule...');
  end
  else if Count > 0 then Step('Configuring port forwarding and Windows Firewall...')
  else if GetArrayLength(Forwards.Add) > 0 then Step('Configuring port forwarding...')
  else Step('Removing the port forwarding...');
  StopForForwarding(Forwards);
  Code := RunAsAdmin(Commands);
  No := Code = AdminDeclined;
  Removed := (Plan.Remove = 0) or WasRemoved(AppDir, Plan.Remove);
  Added := (Plan.Add = 0) or WasAdded(AppDir, Plan.Add);
  Unblocked := True;
  if Count > 0 then
  begin
    LookAgain(AppDir);
    Unblocked := (GetArrayLength(Plan.Ids) = 0) or ((Code >= 0) and (GetArrayLength(GFirewall.Ids) = 0));
    if Unblocked and (GetArrayLength(Plan.Ids) > 0) then LogLine('The rules that block ' + NameOnPort + ' were removed.');
    // The record has room for one rule: the one that n8n needs, or the old one as long as it is still there.
    if Cfg.Lan and ((RuleEntry(GFirewall.Ours, Cfg.Port) <> '') or Added and (Plan.Add > 0)) then GFirewallRule := RuleName(Cfg.Port)
    else if not Removed then GFirewallRule := RuleName(Plan.Remove)
    else if No and not Added then GFirewallRule := RuleDeclined
    else if (Plan.Add > 0) or (Plan.Remove > 0) then GFirewallRule := '';
  end;
  SeeForwardings(Forwards, Code, Missing, Left);
  if Added and Removed and Unblocked and (GetArrayLength(Missing) + GetArrayLength(Left) = 0) then Exit;

  ToDo := ResolveError;
  if No then ToDo := 'Click Try again, then click Yes when Windows prompts for permission.';
  GoOn := 'Continue';
  Error := '';
  Rights := ' because administrator rights were not granted.';
  if Forwards.Blocks and (GetArrayLength(Left) > 0) then
  begin
    State := NetworkNot(True, False, No, 'removed');
    if not No then Error := ErrorOfNetsh(Code, StillForwards(Left));
    ToDo := 'n8n cannot be started with it. ' + ToDo;
    Result := not SomebodyIsThere or not AskTryAgain(State, ToDo, Error);
    if not Result then Exit;
    GCanceled := SomebodyIsThere;
    if GCanceled then Fail('The installation was canceled. No changes were made.');
    Fail(ErrorMessage(State, 'n8n cannot be started with it.', Error));
  end
  else if (GetArrayLength(Missing) > 0) and IsForWsl(Missing[0]) then
  begin
    State := NetworkNot(True, not Added, No, 'added');
    GoOn := 'Continue without access from other devices';
    Error := 'Windows does not forward port ' + IntToStr(Cfg.Port) + ' to WSL2.';
  end
  else if GetArrayLength(Missing) > 0 then
  begin
    State := 'The port forwarding of port ' + IntToStr(Cfg.Port);
    if No then State := State + ' was not restored' + Rights else State := State + ' could not be restored.';
    Error := 'Windows does not forward port ' + IntToStr(Cfg.Port) + ' ' + FromAndTo(Missing) + '.';
  end
  else if not Added then
  begin
    GoOn := 'Continue without the rule';
    State := NetworkNot(False, True, No, 'added');
    Error := 'Windows Firewall has no rule "' + RuleName(Plan.Add) + '".';
  end
  else if GetArrayLength(Left) > 0 then
  begin
    State := NetworkNot(True, not Removed, No, 'removed');
    Error := StillForwards(Left);
  end
  else if not Removed then
  begin
    State := NetworkNot(False, True, No, 'removed');
    Error := 'Windows Firewall still has the rule "' + RuleName(Plan.Remove) + '".';
  end
  else
  begin
    State := 'The rules that block ' + NameOnPort;
    if No then State := State + ' were not removed' + Rights else State := State + ' could not be removed.';
    Error := 'Windows Firewall still has rules that block ' + NameOnPort + '.';
  end;
  if No then Error := '' else Error := ErrorOfNetsh(Code, Error);
  Result := not AskAboutRule(State, ToDo, Error, GoOn);
  if not Result then Exit;

  // Setup goes on without it, and the last page says what is missing.
  if GetArrayLength(Missing) > 0 then
  begin
    if IsForWsl(Missing[0]) then
      SayAtTheEnd('Other devices cannot access n8n because the port forwarding was not added. To add it, run Setup again and select Repair n8n.')
    else
      SayAtTheEnd(State + ' To restore it, run Setup again and select Repair n8n.');
  end
  else if not Added then
    SayAtTheEnd('Windows Firewall may block access from other devices because the firewall rule was not added. To add it, run Setup again and select Repair n8n.');
  if (GetArrayLength(Left) > 0) and not Cfg.Lan then
  begin
    State := 'Other devices can still access n8n because the port forwarding was not removed. To remove it';
    if not Removed then State := 'Other devices can still access n8n because the port forwarding and the firewall rule were not removed. To remove them';
    SayAtTheEnd(State + ', run Setup again and select Repair n8n.');
    if not Removed then Exit;
  end
  else if GetArrayLength(Left) > 0 then
  begin
    State := 'The port forwarding of port ' + IntToStr(Left[0].ListenPort);
    if No then State := State + ' was not removed' + Rights else State := State + ' could not be removed.';
    SayAtTheEnd(State + ' To remove it, run Setup again and select Repair n8n.');
  end;
  if not Removed then
  begin
    State := 'The firewall rule "' + RuleName(Plan.Remove) + '"';
    if No then State := State + ' was not removed' + Rights else State := State + ' could not be removed.';
    if GFirewallRule = RuleName(Plan.Remove) then
      SayAtTheEnd(State + ' To remove it, run Setup again and select Repair n8n.')
    else
      SayAtTheEnd(State + ' To remove it, run this command in a Command Prompt that was started as administrator:' + #13#10 + DeleteCommand(Plan.Remove));
  end;
end;

// What the last page has to say when the rule is there, and yet other devices cannot connect.
procedure NoteWhatBlocks(const OnLastPage: Boolean);
var
  Notes: TArrayOfString;
  Start: String;
  I: Integer;
begin
  Start := 'The firewall rule "';
  if GFirewall.State = 'blocked' then
  begin
    AddTo(Notes, Start + GFirewall.Rule + '" blocks access from other devices. It was not created by Setup and was not changed.');
    if (GFirewall.Other <> '') and (GFirewall.Other <> GFirewall.Rule) then
      AddTo(Notes, Start + GFirewall.Other + '" blocks access from other devices. It was not created by Setup and was not changed.');
  end;
  if GFirewall.AllBlocked then AddTo(Notes, 'Windows Firewall blocks all incoming connections. Other devices cannot access n8n.');
  if GFirewall.Policy then AddTo(Notes, 'Windows Firewall is managed by Group Policy. The firewall rule may have no effect.');
  for I := 0 to GetArrayLength(Notes) - 1 do
    if OnLastPage then SayAtTheEnd(Notes[I]) else FileLog(Notes[I]);
end;

// In move.iss: the port forwardings that a move to Docker removes.
function ForwardingsInTheWay(const Dir: String; const Port: Integer): TForwardings; forward;

// How the network of the distribution works decides what has to be done. The pages have usually asked for it.
procedure AskAboutWslNetwork;
begin
  if (Cfg.Method <> MethodWsl) or not (Cfg.Lan or (GForwarding <> '') or (GForwardingLater <> '')) then Exit;
  if WslLookInside or (WslArg(Cfg.WslDistro) = '') or not (GDryRun or FileExists(WslExe)) then Exit;          // (InstallWsl says what is wrong)
  Step('Checking ' + GWslDistro + '...');
  WslMustAsk(WslHintFrom(AppDir));
end;

// The first step after the click on Install, because the user is still there to answer the prompt of Windows. And the rule has to be there before n8n starts, or
// Windows shows its own prompt. (A move that has to remove a port forwarding does that after the download. It adds the rule with the same prompt.)
procedure SettleNetwork;
var
  Plan: TFirewallPlan;
  Forwards: TForwardingPlan;
  Before: String;
begin
  Before := InstallRecord(AppDir, 'firewall');
  GFirewallRule := Before;
  GForwarding := InstallRecord(AppDir, 'forwarding');
  GForwardingLater := InstallRecord(AppDir, 'change_forwarding');
  if not GNetworkSeen then
  begin
    GNetworkSeen := True;
    GForwardingBefore := GForwarding;
    GForwardingWas := GForwardingLater;
  end;
  if MovesToDocker(AppDir) and (GetArrayLength(ForwardingsInTheWay(AppDir, Cfg.Port)) > 0) then Exit;
  AskAboutWslNetwork;
  // The n8n of another install option still has the port. It is closed before n8n is installed in WSL2, and then this comes again (see InstallWsl).
  if SwitchesOption(AppDir) and Cfg.Lan and IsBehindWindows(AppDir) then
  begin
    GNetworkWaits := True;
    Exit;
  end;
  GForwardingsKnown := False;
  AskAboutForwarding(AppDir);
  Plan := FirewallPlan(AppDir);
  Forwards := ForwardingPlan(AppDir);
  LogFirewallPlan(Plan);
  LogForwardingPlan(Forwards);
  while not PlanIsDone(Plan, Forwards) do
  begin
    Plan := FirewallPlan(AppDir);
    Forwards := ForwardingPlan(AppDir);
  end;
  if (GFirewallRule <> Before) or (GetArrayLength(GFirewallPorts) > 0) and CanBeAdmin then SaveFirewallRule;
  SaveForwarding;
  if Cfg.Lan and Plan.Looked then NoteWhatBlocks(Plan.Asks or (Plan.Add > 0));
  LookAtWayIn;
end;

// The installation has failed: the rules of this installer become again what they were before it, and a port forwarding that it has removed comes back. This comes
// before the previous n8n starts again, or Windows would prompt for it. Returns '' or what is left, for the message. (The rules of a canceled prompt do not come back.)
function NetworkAsBefore: String;
var
  Commands, Now: TArrayOfString;
  Was, Left, Missing, Rights: String;
  Code, Count, I, Port: Integer;
begin
  Result := '';
  if GetArrayLength(GFirewallPorts) > 0 then LookAgain(AppDir);
  Now := GFirewall.Ours;
  if GFirewall.State = '' then
  begin
    // The rules cannot be read, so the record says what was there, and what this run has done.
    if PortOfRule(GFirewallWas) > 0 then GFirewallBefore := [GFirewallWas];
    if PortOfRule(GFirewallRule) > 0 then Now := [GFirewallRule];
  end;
  for I := 0 to GetArrayLength(GFirewallPorts) - 1 do
  begin
    Port := GFirewallPorts[I];
    if (RuleEntry(GFirewallBefore, Port) = '') and (RuleEntry(Now, Port) <> '') then
    begin
      RemoveRule(Commands, Port);
      Left := RuleName(Port);
    end;
  end;
  for I := 0 to GetArrayLength(GFirewallPorts) - 1 do
  begin
    Port := GFirewallPorts[I];
    Was := RuleEntry(GFirewallBefore, Port);
    if (Was <> '') and (Was <> RuleEntry(Now, Port)) then
    begin
      AddRule(Commands, Port, Pos('|public', Was) > 0, Pos('|off', Was) > 0);
      Missing := RuleName(Port);
    end;
  end;
  Count := GetArrayLength(Commands);
  AddForwardingsBack(Commands);
  if GetArrayLength(Commands) = 0 then Exit;

  if (GetArrayLength(Commands) > Count) and (GetArrayLength(GForwardingsGone) > 0) then Step('Restoring the port forwarding...')
  else if GetArrayLength(Commands) > Count then Step('Removing the port forwarding...')
  else if Left <> '' then Step('Removing the firewall rule...') else Step('Adding the firewall rule...');
  Code := RunAsAdmin(Commands);
  Result := ForwardingsNotBack(Code);
  if GetArrayLength(GFirewallPorts) = 0 then Exit;
  LookAgain(AppDir);
  if (GFirewall.State <> '') or (Code = 0) then
  begin
    if (Left <> '') and (RuleEntry(GFirewall.Ours, PortOfRule(Left)) = '') then
    begin
      LogLine('The firewall rule "' + Left + '" was removed.');
      Left := '';
    end;
    if (Missing <> '') and ((GFirewall.State = '') or (RuleEntry(GFirewall.Ours, PortOfRule(Missing)) = RuleEntry(GFirewallBefore, PortOfRule(Missing)))) then
    begin
      LogLine('The firewall rule "' + Missing + '" was added.');
      Missing := '';
    end;
  end;
  GFirewallRule := GFirewallWas;
  if Missing <> '' then GFirewallRule := '';
  if Left <> '' then GFirewallRule := Left;
  if (Left = '') and (Missing = '') then Exit;

  Rights := ' because administrator rights were not granted.';
  Was := '';
  if Left <> '' then
  begin
    Was := '"' + Left + '" could not be removed';
    if Code = AdminDeclined then Was := '"' + Left + '" was not removed';
    if Missing <> '' then Was := Was + ' and ';
  end;
  if (Missing <> '') and (Code = AdminDeclined) then Was := Was + '"' + Missing + '" was not added'
  else if Missing <> '' then Was := Was + '"' + Missing + '" could not be added';
  Was := 'The firewall rule ' + Was;
  if Code = AdminDeclined then Was := Was + Rights else Was := WithCause(Was, ErrorOf('netsh', Code));
  LogLine(Was);
  AddLine(Result, Was);
end;

// ---------------------------------------------------------------------------
// The Read me file
// ---------------------------------------------------------------------------

// NETWORK ACCESS for an n8n in WSL2. It names what the record has, because that is what the uninstaller removes.
function WslNetworkInReadme: String;
var
  Ours, Foreign: TForwardings;
  Rule, Added: String;
  I: Integer;
begin
  Rule := '';
  if PortOfRule(GFirewallRule) > 0 then Rule := 'firewall rule "' + GFirewallRule + '"';
  Ours := ForwardingsIn(GForwarding);
  Added := '';
  if GetArrayLength(Ours) > 0 then
  begin
    Added := 'The installer added a port forwarding (' + HostAndPort(Ours[0].ListenAddress, Ours[0].ListenPort) + ' to ' + TargetsOf(Ours) + ')';
    if Rule <> '' then
      Added := Added + ' and the' + #13#10 + Rule + '. The uninstaller removes both.'
    else
      Added := Added + '. The' + #13#10 + 'uninstaller removes it.';
  end
  else if Rule <> '' then
    Added := 'The installer added the ' + Rule + '. The uninstaller' + #13#10 + 'removes it.';
  if Added <> '' then Added := #13#10#13#10 + Added;
  Foreign := ForeignForwardings(Cfg.Port);
  for I := 0 to GetArrayLength(Foreign) - 1 do
    if not HasForwarding(Ours, Foreign[I]) then
      Added := Added + #13#10#13#10 + 'The port forwarding to ' + HostAndPort(Foreign[I].TargetAddress, Foreign[I].TargetPort) + ' was not created by the' + #13#10 +
        'installer. The uninstaller does not remove it.';
  SetVar('NETWORK_ADDED', Added);
  if IsReached then Result := Fill(LoadTemplate('readme-wsl-network.txt')) else Result := Fill(LoadTemplate('readme-wsl-no-network.txt'));
end;

// How to remove the forwarding by hand. It is a step of its own, before the last one.
procedure SetForwardingStep;
var
  Ours: TForwardings;
  Text: String;
  I: Integer;
begin
  Ours := ForwardingsIn(GForwarding);
  Text := '';
  for I := 0 to GetArrayLength(Ours) - 1 do
    Text := Text + '         ' + PortProxy('delete', Ours[I]) + #13#10;
  if Text = '' then SetVar('WSL_LAST_STEP', '3') else SetVar('WSL_LAST_STEP', '4');
  if Text <> '' then
    Text := '   3. Remove the port forwarding. Run this command in a Command Prompt that was' + #13#10 + '      started as administrator:' + #13#10 + Text;
  SetVar('WSL_UNFORWARD', Text);
end;

// How to remove the rule by hand. '' without a rule.
function FirewallInReadme: String;
begin
  Result := '';
  if PortOfRule(GFirewallRule) = 0 then Exit;
  Result := #13#10#13#10 + 'If n8n cannot be uninstalled in Windows Settings > Apps, remove the firewall' + #13#10 +
    'rule manually. Run this command in a Command Prompt that was started as' + #13#10 + 'administrator:' + #13#10#13#10 +
    '   ' + NetshRule + 'delete rule name="' + GFirewallRule + '"';
end;

// ---------------------------------------------------------------------------
// The uninstaller
// ---------------------------------------------------------------------------

// Removes the rule in the record of the n8n in Dir, and its forwarding to WSL2, with one prompt of Windows. Setup uses it too, for an n8n that it replaces.
procedure RemoveNetwork(const Dir: String);
var
  Commands: TArrayOfString;
  Ports: TArrayOfInteger;
  Forwards, Left: TForwardings;
  Rule, What, Other, State, ToDo, Error, GoOn: String;
  Code, I: Integer;
  Again: Boolean;
begin
  Rule := InstallRecord(Dir, 'firewall');
  if PortOfRule(Rule) = 0 then Rule := '';
  What := 'The firewall rule "' + Rule + '"';
  Other := '';
  if Rule <> '' then Other := OtherWithRule(Rule, Dir);
  if Other <> '' then
  begin
    LogLine(What + ' was not removed because the installation in ' + Other + ' also uses it.');
    Rule := '';
  end;
  Forwards := ForwardingsToRemove(Dir);
  if GetArrayLength(Forwards) > 0 then UninstallStep('Removing the port forwarding...', '')
  else if Rule <> '' then UninstallStep('Removing the firewall rule...', '');
  if Rule <> '' then
  begin
    LookAtFirewall(Dir);
    LogUnreadRules;
    if (GFirewall.State <> '') and (RuleEntry(GFirewall.Ours, PortOfRule(Rule)) = '') then
    begin
      // Without its service Windows does not say which rules there are.
      if (GFirewall.State = 'off') and (GFirewall.Problem <> '') then NotRemoved(What, GFirewall.Problem)
      else LogLine('Windows Firewall no longer has the rule "' + Rule + '".');
      Rule := '';
    end;
  end;
  repeat
    Again := False;
    SetArrayLength(Commands, 0);
    Ports := GFirewallPorts;
    if Rule <> '' then RemoveFirewallRule(Commands, Dir);
    GFirewallPorts := Ports;                                             // the rule does not come back when something else fails later
    for I := 0 to GetArrayLength(Forwards) - 1 do
      AddTo(Commands, PortProxy('delete', Forwards[I]));
    if GetArrayLength(Commands) = 0 then Exit;
    Code := AdminDeclined;
    if CanBeAdmin then Code := RunAsAdmin(Commands);
    Left := ForwardingsLeft(Dir, Forwards, Code);
    Forwards := Left;
    if (Rule <> '') and (Code <> AdminDeclined) and WasRemoved(Dir, PortOfRule(Rule)) then
    begin
      ForgetRule(Dir);
      Rule := '';
    end;
    if (Rule = '') and (GetArrayLength(Forwards) = 0) then Exit;
    State := NetworkNot(GetArrayLength(Forwards) > 0, Rule <> '', Code = AdminDeclined, 'removed');
    ToDo := 'Click Try again, then click Yes when Windows prompts for permission.';
    Error := '';
    if Code <> AdminDeclined then
    begin
      ToDo := ResolveError;
      Error := 'Windows Firewall still has the rule "' + Rule + '".';
      if GetArrayLength(Forwards) > 0 then Error := StillForwards(Forwards);
      Error := ErrorOfNetsh(Code, Error);
    end;
    GoOn := 'Cancel';
    if not IsUninstaller then GoOn := 'Continue';
    if CanBeAdmin and SomebodyIsThere then Again := AskAboutRule(State, ToDo, Error, GoOn);
  until not Again;
  if Error = '' then Error := 'Administrator rights were not granted.';
  if GetArrayLength(Forwards) > 0 then NotRemoved(ForwardingInMessage(Forwards), Error);
  if Rule <> '' then NotRemoved(What, Error);
end;
