// ---------------------------------------------------------------------------
// forwarding.iss - access from other devices: the way through Windows to an n8n in WSL2
//
// WSL2 runs Linux in a virtual machine behind Windows, and makes its ports accessible from this computer only. What listens on :: in Linux is at [::1] in Windows.
// So n8n listens on :: there, and IP Helper, a service of Windows, takes the port for all addresses of this computer and forwards it to [::1]. That address stays the
// same, while the one of the virtual machine changes with each start of WSL2. With the network modes mirrored, consomme and virtioproxy, and with WSL1, other
// devices reach Linux without a forwarding.
//
// The list of Windows (netsh interface portproxy) says which forwardings there are. The record of the n8n says which of them are from Setup (forwarding=, like
// "0.0.0.0 5678 ::1 5678", with ; between several), or "declined" when the user has answered No, or when it did not work. change_forwarding= has the ones that Setup
// has removed and that have to come back. One that somebody else has made is replaced only after a question.
//
// The commands need administrator rights. They run together with the ones for Windows Firewall, so that Windows prompts once (see firewall.iss).
//
// Test hooks for /DRYRUN:
//   /FAKENETSH="0.0.0.0 5678 172.20.1.2 5678;..."   the list of Windows (see detect.iss)
//   /FAKEFORWARDTEST="ok|loopback:<error>|lan:<error>|"   how each test of the connection ends: ok, or no connection to [::1], or to the address in the network
//   /FAKEIPHELPER=stopped     IP Helper does not run (disabled: and it cannot be started)
// ---------------------------------------------------------------------------

type
  TForwardingPlan = record          // what Setup has to do
    Add, Remove: TForwardings;
    Later: TForwardings;            // these were removed by an earlier run that could not restore them
    Gone: TForwardings;             // the ones of the record that Windows does not have any more
    Key: String;                    // what the record says when nothing of this is done
    SharedWith: String;             // the folder of another n8n that needs one of them too, so it stays. Or ''
    Refused: Boolean;               // the user has answered No before, and this is only an update
    Blocks: Boolean;                // n8n cannot start as long as the ones in Remove are there
  end;

const
  NotForwarded = 'declined';

var
  GForwarding: String;              // what the record of this n8n has to say now: forwarding=
  GForwardingLater: String;         // and change_forwarding=, when this run works
  GForwardingBefore: String;        // what they said before this run
  GForwardingWas: String;
  GNetworkSeen: Boolean;            // these four are known
  GForwardingsNew: TForwardings;    // this run has added these
  GForwardingsGone: TForwardings;   // and removed these. They come back when it does not work
  GForwardingAsked: String;         // the ones of somebody else that the last question was about
  GForwardingReplaced: Boolean;     // the answer was Yes
  GForwardingKept: Boolean;         // or No
  GLanTest: Boolean;                // Setup can test whether other devices can connect

// ---------------------------------------------------------------------------
// What n8n needs
// ---------------------------------------------------------------------------

// Has Windows to forward the port, or other devices cannot connect to this n8n? (An address that somebody has given to n8n stays, and with it the way they have set up.)
function IsBehindWindows(const Dir: String): Boolean;
begin
  Result := (Cfg.Method = MethodWsl) and WslIsBehindWindows and (WslOwnListen(Dir) = '');
end;

// The forwardings of this port that lead somewhere else.
function ForeignForwardings(const Port: Integer): TForwardings;
var
  All: TForwardings;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  All := ForwardingsOf(Port);
  for I := 0 to GetArrayLength(All) - 1 do
    if not IsForWsl(All[I]) then NoteForwarding(Result, All[I]);
end;

// Does this run give n8n other settings for the network than it has? Repair looks at all of them again.
function NetworkIsNew(const Dir: String): Boolean;
begin
  Result := GNetworkWaits or IsRepair or not HasInstall(Dir) or (S2B(InstallRecord(Dir, 'lan')) <> Cfg.Lan) or (InstallRecord(Dir, 'port') <> IntToStr(Cfg.Port));
end;

// Has somebody chosen the settings of the network in this run? An update takes over the ones that are there.
function AsksAboutNetwork(const Dir: String): Boolean;
begin
  Result := NetworkIsNew(Dir) or not (ChangesExisting or MovesToDocker(Dir));
end;

// "172.20.1.2:5678"
function TargetsOf(const List: TForwardings): String;
var
  Names: TArrayOfString;
  I: Integer;
begin
  for I := 0 to GetArrayLength(List) - 1 do
    AddTo(Names, HostAndPort(List[I].TargetAddress, List[I].TargetPort));
  Result := AsList(Names);
end;

// Asks about the forwardings of this port that somebody else has made. When they stay, n8n can only be opened on this computer, and through them.
procedure AskAboutForwarding(const Dir: String);
var
  Foreign: TForwardings;
  Text: String;
begin
  if not Cfg.Lan or WslNoIpv6 or not IsBehindWindows(Dir) or IsForwardedToWsl(Cfg.Port) then Exit;
  if not AsksAboutNetwork(Dir) and (InstallRecord(Dir, 'forwarding') = NotForwarded) then Exit;
  Foreign := ForeignForwardings(Cfg.Port);
  if (GetArrayLength(Foreign) = 0) or (ForwardingsForRecord(Foreign) = GForwardingAsked) then Exit;
  GForwardingAsked := ForwardingsForRecord(Foreign);
  GForwardingReplaced := False;
  GForwardingKept := False;
  Text := 'Port ' + IntToStr(Cfg.Port) + ' is already forwarded to ' + TargetsOf(Foreign) + '.';
  if not SomebodyIsThere or not CanBeAdmin then
  begin
    LogLine(Text + ' This port forwarding was not created by Setup and was not changed.');
    Exit;
  end;
  if GetArrayLength(Foreign) = 1 then
    Text := Text + #13#10#13#10 + 'This port forwarding was not created by Setup. n8n in WSL2 requires its own port forwarding.' + #13#10#13#10 + 'Do you want to replace it?'
  else
    Text := Text + #13#10#13#10 + 'These port forwardings were not created by Setup. n8n in WSL2 requires its own port forwarding.' + #13#10#13#10 + 'Do you want to replace them?';
  GForwardingReplaced := AskYesNo(Text, False);
  GForwardingKept := not GForwardingReplaced;
end;

// For the page of WSL2, when other devices are to have access: how the network of the distribution works, and the question about the forwardings of somebody else.
// True: n8n cannot use the port as long as they are there.
function ForwardingIsInTheWay: Boolean;
begin
  Result := False;
  if not WslLookInside then Exit;
  GForwardingAsked := '';                                        // each click on Next asks
  if WslIsBehindWindows then AskAboutForwarding(CutBackslash(WizardDirValue)) else Result := GetArrayLength(ForeignForwardings(Cfg.Port)) > 0;
end;

// Does this n8n need the forwarding of Setup? Not when one of somebody else stays.
function WantsForwarding(const Dir: String): Boolean;
var
  Foreign: TForwardings;
begin
  Result := False;
  if not Cfg.Lan or WslNoIpv6 or not IsBehindWindows(Dir) then Exit;
  Foreign := ForeignForwardings(Cfg.Port);
  Result := IsForwardedToWsl(Cfg.Port) or (GetArrayLength(Foreign) = 0) or (GForwardingReplaced and (ForwardingsForRecord(Foreign) = GForwardingAsked));
end;

// Is there a way in for other devices, or can this run make one? Without one a firewall rule changes nothing.
function HasWayIn(const Dir: String): Boolean;
begin
  Result := not WslNoIpv6 or not IsBehindWindows(Dir) or (GetArrayLength(ForeignForwardings(Cfg.Port)) > 0);
end;

// Can other devices connect to the n8n that this run has installed? (Behind Windows only a forwarding counts. It can also be one that somebody else has made.)
function IsReached: Boolean;
begin
  Result := Cfg.Lan;
  if (Cfg.Method = MethodWsl) and WslIsBehindWindows then Result := OpenToOthers(ForwardingsOf(Cfg.Port));
end;

// ---------------------------------------------------------------------------
// The plan
// ---------------------------------------------------------------------------

// The folder of another n8n in WSL2 that needs the same forwarding, or ''. What Setup is installing counts as well.
function OtherWithForwarding(const One: TForwarding; const Dir: String): String;
var
  Dirs: TArrayOfString;
  I: Integer;
begin
  Result := '';
  if (CompareText(Dir, AppDir) <> 0) and HasForwarding(ForwardingsIn(GForwarding), One) then Result := AppDir;
  Dirs := OtherInstalls(MethodWsl);
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if (CompareText(Dirs[I], Dir) <> 0) and HasForwarding(ForwardingsIn(InstallRecord(Dirs[I], 'forwarding')), One) then Result := Dirs[I];
end;

// Works out what has to be done, from what Windows has said last. (When netsh does not say which forwardings there are, the ones of the record count as there.)
function ForwardingPlan(const Dir: String): TForwardingPlan;
var
  Ours, Stay, Foreign, Lost: TForwardings;
  Standard, One: TForwarding;
  Key, Other: String;
  Wants, Behind: Boolean;
  I: Integer;
begin
  SetArrayLength(Result.Add, 0);
  SetArrayLength(Result.Remove, 0);
  SetArrayLength(Result.Later, 0);
  SetArrayLength(Result.Gone, 0);
  Result.Key := '';
  Result.SharedWith := '';
  Result.Refused := False;
  Result.Blocks := False;
  Key := InstallRecord(Dir, 'forwarding');
  Ours := ForwardingsIn(Key);
  Lost := ForwardingsIn(InstallRecord(Dir, 'change_forwarding'));
  Behind := IsBehindWindows(Dir);
  if (GetArrayLength(Ours) = 0) and not (Behind and (Cfg.Lan or (GetArrayLength(Lost) > 0))) then Exit;

  ReadForwardings;
  Wants := WantsForwarding(Dir);
  Standard := ForwardingFor(Cfg.Port);
  // (The last run can have added it, and been cut off before it could write that down.)
  if Wants and IsForwardedToWsl(Cfg.Port) then NoteForwarding(Ours, Standard);
  for I := 0 to GetArrayLength(Ours) - 1 do
  begin
    One := Ours[I];
    if (GForwardingsError = '') and not HasForwarding(GForwardings, One) then
      NoteForwarding(Result.Gone, One)
    else if Behind and (One.ListenPort = Cfg.Port) and (IsForWsl(One) = Wants) then
      NoteForwarding(Stay, One)
    else
    begin
      Other := OtherWithForwarding(One, Dir);
      if Other <> '' then
        Result.SharedWith := Other
      else
      begin
        NoteForwarding(Result.Remove, One);
        if (not Behind or WslNoIpv6) and (One.ListenPort = Cfg.Port) then Result.Blocks := True;
      end;
    end;
  end;

  // After a No, one that had to go is still in the record, and does not fit the other settings there.
  Result.Refused := not AsksAboutNetwork(Dir) and not Result.Blocks and ((Key = NotForwarded) or (GetArrayLength(Result.Remove) > 0));
  Foreign := ForeignForwardings(Cfg.Port);
  if Behind and not Wants and (GetArrayLength(Foreign) = 0) then
    for I := 0 to GetArrayLength(Lost) - 1 do
      if (Lost[I].ListenPort = Cfg.Port) and not IsForWsl(Lost[I]) then NoteForwarding(Result.Later, Lost[I]);
  if Result.Refused then
  begin
    for I := 0 to GetArrayLength(Result.Remove) - 1 do
      NoteForwarding(Stay, Result.Remove[I]);
    SetArrayLength(Result.Remove, 0);
  end
  else if Wants and not HasForwarding(Stay, Standard) then
  begin
    NoteForwarding(Result.Add, Standard);
    for I := 0 to GetArrayLength(Foreign) - 1 do
      NoteForwarding(Result.Remove, Foreign[I]);
  end
  else
    Result.Add := Result.Later;
  Result.Key := ForwardingsForRecord(Stay);
  if (Result.Key = '') and Behind and ((Key = NotForwarded) and (Result.Refused or Cfg.Lan) or (Cfg.Lan and GForwardingKept)) then Result.Key := NotForwarded;
end;

// Can other devices connect when this run has done what it is going to do?
function WillBeReached(const Dir: String): Boolean;
var
  Plan: TForwardingPlan;
begin
  Result := Cfg.Lan;
  if (Cfg.Method <> MethodWsl) or not WslIsBehindWindows then Exit;
  Plan := ForwardingPlan(Dir);
  Result := (CanBeAdmin and OpenToOthers(Plan.Add)) or ((GetArrayLength(Plan.Remove) = 0) and OpenToOthers(ForwardingsOf(Cfg.Port)));
end;

// The part of the summary page about it. '' when nothing has to be done, or when Setup cannot do it.
function ForwardingInWords(const Dir, Space, NewLine: String): String;
var
  Plan: TForwardingPlan;
  New, Old: TForwarding;
  Names: TArrayOfString;
  I: Integer;
begin
  Result := '';
  Plan := ForwardingPlan(Dir);
  if not CanBeAdmin or (GetArrayLength(Plan.Add) + GetArrayLength(Plan.Remove) = 0) then Exit;
  if GetArrayLength(Plan.Add) = 0 then
  begin
    for I := 0 to GetArrayLength(Plan.Remove) - 1 do
      AddTo(Names, 'port ' + IntToStr(Plan.Remove[I].ListenPort));
    Result := 'Remove the forwarding of ' + AsList(Names);
  end
  else
  begin
    New := Plan.Add[0];
    Result := 'Forward port ' + IntToStr(New.ListenPort) + ' to WSL2';
    if not IsForWsl(New) then Result := 'Forward port ' + IntToStr(New.ListenPort) + ' to ' + TargetsOf(Plan.Add);
    for I := 0 to GetArrayLength(Plan.Remove) - 1 do
    begin
      Old := Plan.Remove[I];
      if Old.ListenPort = New.ListenPort then AddTo(Names, HostAndPort(Old.TargetAddress, Old.TargetPort)) else AddTo(Names, 'port ' + IntToStr(Old.ListenPort));
    end;
    if GetArrayLength(Names) > 0 then Result := Result + ' instead of ' + AsList(Names);
  end;
  Result := 'Port forwarding:' + NewLine + Space + Result + ' (administrator rights required)' + NewLine + NewLine;
end;

// What the log says when nothing has to be done, and why.
procedure LogForwardingPlan(const Plan: TForwardingPlan);
var
  Gone: TForwardings;
  I: Integer;
begin
  for I := 0 to GetArrayLength(Plan.Gone) - 1 do
    if not HasForwarding(GForwardingsGone, Plan.Gone[I]) then NoteForwarding(Gone, Plan.Gone[I]);
  if GetArrayLength(Gone) > 0 then LogLine('Windows no longer has the port forwarding ' + FromAndTo(Gone) + '.');
  if Plan.SharedWith <> '' then LogLine('The port forwarding was not removed because the installation in ' + Plan.SharedWith + ' also uses it.');
  if Plan.Refused and (Plan.Key = NotForwarded) then
    FileLog('No port forwarding was added for port ' + IntToStr(Cfg.Port) + ' because it was declined or did not work earlier. Setup adds it if Repair n8n is selected.')
  else if Plan.Refused then
    FileLog('The port forwarding was not removed because administrator rights were not granted earlier. Setup prompts again if Repair n8n is selected.');
  if (Cfg.Method = MethodWsl) and Cfg.Lan and WslIsBehindWindows and (WslOwnListen(AppDir) <> '') then
    LogLine('The listen address ' + WslOwnListen(AppDir) + ' (N8N_LISTEN in n8n-env.cmd) was not changed. No port forwarding was added.');
end;

// ---------------------------------------------------------------------------
// Doing it (PlanIsDone in firewall.iss runs the commands)
// ---------------------------------------------------------------------------

// Does the service run that forwards? When Windows does not say it, the test of the connection shows it.
function IpHelperRuns: Boolean;
var
  I: Integer;
begin
  Result := not SwitchGiven('FAKEIPHELPER');
  for I := 0 to GetArrayLength(GAdminDid) - 1 do
    if (Switch('FAKEIPHELPER', '') = 'stopped') and (Pos('net start iphlpsvc ', GAdminDid[I]) = 1) then Result := True;
  if not GDryRun then Result := ProcessOfService('iphlpsvc') <> 0;
end;

// The commands of the plan. netsh replaces nothing, so one that is there without a target that fits goes first.
procedure AddForwardingPlan(var Commands: TArrayOfString; const Plan: TForwardingPlan);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(Plan.Remove) - 1 do
    AddTo(Commands, PortProxy('delete', Plan.Remove[I]));
  if (GetArrayLength(Plan.Add) > 0) and not IpHelperRuns then AddTo(Commands, 'net start iphlpsvc >nul 2>&1 || ver>nul');
  for I := 0 to GetArrayLength(Plan.Add) - 1 do
  begin
    if IsForWsl(Plan.Add[I]) then AddTo(Commands, PortProxy('delete', Plan.Add[I]) + ' >nul || ver>nul');
    AddTo(Commands, PortProxy('add', Plan.Add[I]));
  end;
end;

// An n8n that runs has the port, in Linux and on this computer. So it is stopped before Windows takes the port, and before the connection can be tested.
procedure StopForForwarding(const Plan: TForwardingPlan);
var
  I: Integer;
begin
  if (GetArrayLength(Plan.Add) = 0) or GWslStopped or (GOldOption <> '') then Exit;
  if (InstallRecord(AppDir, 'method') <> MethodWsl) and not WslIsPath(GWslN8nPath) then Exit;
  RememberPorts;
  StopEarlierWslN8n;
  GWslStartAgain := GN8nRan;
  if GDryRun or not GN8nRan then Exit;
  for I := 1 to 7 do                                             // 15 seconds, as for every answer of WSL2
    if WhoListens(Cfg.Port) <> '' then Pause(2000);
end;

// For a message about ones that should be gone.
function StillForwards(const List: TForwardings): String;
begin
  Result := 'Windows still forwards port ' + IntToStr(List[0].ListenPort) + ' ' + FromAndTo(List) + '.';
end;

// Is it in the list of Windows now? Otherwise is what counts when netsh does not say it.
function IsThere(const One: TForwarding; const Otherwise: Boolean): Boolean;
begin
  Result := Otherwise;
  if GForwardingsError = '' then Result := HasForwarding(GForwardings, One);
end;

// What has come of the plan. The list of Windows counts, and not only an exit code. Missing and Left are what was not done. GForwarding and GForwardingLater say
// after that what the record has to say.
procedure SeeForwardings(const Plan: TForwardingPlan; const Code: Integer; var Missing, Left: TForwardings);
var
  Ours, Kept, Removed, Restored, Later: TForwardings;
  One: TForwarding;
  I: Integer;
begin
  SetArrayLength(Missing, 0);
  SetArrayLength(Left, 0);
  if GetArrayLength(Plan.Add) + GetArrayLength(Plan.Remove) = 0 then Exit;
  GForwardingsKnown := False;
  ReadForwardings;
  Ours := ForwardingsIn(InstallRecord(AppDir, 'forwarding'));
  Kept := ForwardingsIn(Plan.Key);
  for I := 0 to GetArrayLength(Plan.Remove) - 1 do
  begin
    One := Plan.Remove[I];
    if not IsThere(One, Code <> 0) then
    begin
      NoteForwarding(Removed, One);
      NoteForwarding(GForwardingsGone, One);
      Continue;
    end;
    NoteForwarding(Left, One);
    if HasForwarding(Ours, One) then NoteForwarding(Kept, One);
  end;
  if GetArrayLength(Removed) > 0 then LogLine('The port forwarding ' + FromAndTo(Removed) + ' was removed.');
  for I := 0 to GetArrayLength(Plan.Add) - 1 do
  begin
    One := Plan.Add[I];
    if not IsThere(One, Code = 0) then
    begin
      NoteForwarding(Missing, One);
      if HasForwarding(Plan.Later, One) then NoteForwarding(Later, One);
      Continue;
    end;
    NoteForwarding(Kept, One);
    if HasForwarding(Plan.Later, One) then
      NoteForwarding(Restored, One)
    else
    begin
      NoteForwarding(GForwardingsNew, One);
      LogLine('Port ' + IntToStr(One.ListenPort) + ' is forwarded to WSL2.');
    end;
  end;
  if GetArrayLength(Restored) > 0 then LogLine('The port forwarding ' + FromAndTo(Restored) + ' was restored.');
  GForwardingLater := ForwardingsForRecord(Later);
  GForwarding := ForwardingsForRecord(Kept);
  if (GForwarding = '') and (Code = AdminDeclined) and (GetArrayLength(Missing) > 0) then GForwarding := NotForwarded;
end;

// Setup does not run as administrator, and nobody is there to answer the prompt of Windows. Says what is not done. True: other devices cannot connect.
function WithoutForwarding(const Plan: TForwardingPlan): Boolean;
var
  State: String;
begin
  Result := False;
  State := ' because Setup does not run as administrator.';
  if GetArrayLength(Plan.Later) > 0 then
    LogLine('The port forwarding ' + FromAndTo(Plan.Later) + ' was not restored' + State)
  else if GetArrayLength(Plan.Add) > 0 then
  begin
    LogLine('No port forwarding was added for port ' + IntToStr(Cfg.Port) + State + ' Other devices cannot access n8n.');
    Result := True;
  end;
  if (GetArrayLength(Plan.Remove) = 0) or Result then Exit;
  State := 'The port forwarding ' + FromAndTo(Plan.Remove) + ' was not removed' + State;
  if Plan.Blocks then Fail(ErrorMessage(State, 'n8n cannot be started with it. Run Setup as administrator.', ''));
  LogLine(State);
end;

// What a command with administrator rights has said, for a message.
function ErrorOfNetsh(const Code: Integer; const Otherwise: String): String;
begin
  if Code = 0 then Result := Otherwise
  else if Code = -1 then Result := ErrorOf('cmd.exe', Code)
  else Result := ErrorOf('netsh', Code);
end;

// Writes both keys into the record. As long as this run can fail, change_forwarding also has the ones of somebody else that it has removed. (Its own comes back
// with the next update, because n8n needs it.) A new n8n has no record before it is installed, see WriteInstallRecord. A move to Docker writes the keys itself,
// see RemoveForwardings in move.iss.
procedure SaveForwarding;
var
  Later: TForwardings;
  I: Integer;
begin
  if not GNetworkSeen or not HasInstall(AppDir) or MovesToDocker(AppDir) then Exit;
  Later := ForwardingsIn(GForwardingLater);
  for I := 0 to GetArrayLength(GForwardingsGone) - 1 do
    if not IsForWsl(GForwardingsGone[I]) then NoteForwarding(Later, GForwardingsGone[I]);
  if InstallRecord(AppDir, 'forwarding') <> GForwarding then SaveMark('forwarding', GForwarding);
  if InstallRecord(AppDir, 'change_forwarding') <> ForwardingsForRecord(Later) then SaveMark('change_forwarding', ForwardingsForRecord(Later));
end;

// The plan is carried out. What has to be said when other devices still cannot connect, and whether the connection can be tested. An update with the same settings is
// not tested: the start of the new n8n shows it.
procedure LookAtWayIn;
var
  IsForwarded, Added: Boolean;
  Text: String;
begin
  if (Cfg.Method <> MethodWsl) or not Cfg.Lan or (WslOwnListen(AppDir) <> '') then Exit;
  Added := GetArrayLength(GForwardingsNew) > 0;
  IsForwarded := WslIsBehindWindows and IsForwardedToWsl(Cfg.Port);
  Text := '';
  if IsForwarded and not IpHelperRuns then
    Text := 'Other devices cannot access n8n because the Windows service "IP Helper" is not running.'
  else if WslNoIpv6 and not HasWayIn(AppDir) then
    Text := 'Other devices cannot access n8n because IPv6 is disabled in ' + Cfg.WslDistro + '.';
  if (Text <> '') and (Added or AsksAboutNetwork(AppDir)) then SayAtTheEnd(Text) else if Text <> '' then LogLine(Text);
  if WslIsBehindWindows and (GetArrayLength(ForwardingsOf(Cfg.Port)) = 0) then Exit;
  // (With mirrored networking a computer cannot connect to its own address in the network. And a forwarding that does not work has to be removed.)
  GLanTest := (Added or NetworkIsNew(AppDir)) and (GWslNetMode <> 'mirrored') and (CanBeAdmin or not IsForwarded);
end;

// ---------------------------------------------------------------------------
// The test of the connection
// ---------------------------------------------------------------------------

// The small server that takes the place of n8n in Linux: the same Node.js, address and port. It ends when Setup closes its input, and after 45 seconds in any
// case. That is three times the time that WSL2 gets for an answer.
function TestServer: String;
begin
  Result := WslSh(GWslDistro, False, 'sh', 'cd /; PATH=' + WslRunPath(GWslBinPath) + '; export PATH; exec node -e ''' +
    'const s=require(`http`).createServer((q,r)=>r.end(`n8n-installer`));s.on(`error`,e=>{console.log(`ERROR=`+e.message);process.exit(1)});' +
    's.listen(' + IntToStr(Cfg.Port) + ',`' + GWslListen + '`,()=>console.log(`READY`));process.stdin.resume().on(`end`,()=>process.exit());' +
    'setTimeout(()=>process.exit(),45000)''');
end;

// Opens the test server from Windows. Loopback and Lan are why it cannot be opened at [::1] and at the address of this computer in the network, or ''. Url is that
// address. Result is why nothing could be tested, or ''.
function TryConnection(const WithLoopback, WithLan: Boolean; var Loopback, Url, Lan: String): String;
var
  Lines: TArrayOfString;
  Path, Args, Kind, State, Rest: String;
  Code, I: Integer;
begin
  Result := '';
  Loopback := '';
  Lan := '';
  Url := '';
  if GDryRun then
  begin
    FileLog('(dry run) would run: ' + WslExe + ' ' + TestServer);
    SplitOnce(NextFake('FAKEFORWARDTEST'), ':', Kind, Rest);
    if WithLan then Url := 'http://192.168.1.10:' + IntToStr(Cfg.Port);
    if WithLoopback and (Kind = 'loopback') then Loopback := Rest;
    if WithLan and (Kind = 'lan') then Lan := Rest;
    Exit;
  end;
  UnpackScript('common.ps1');
  Path := ExpandConstant('{tmp}\test-server.txt');
  if not SaveStringToFile(Path, Utf8Encode(TestServer), False) then
  begin
    Result := SysErrorMessage(DLLGetLastError);
    Exit;
  end;
  Args := '-ArgumentsFile ' + Q(Path) + ' -Port ' + IntToStr(Cfg.Port);
  if WithLoopback then Args := Args + ' -Loopback';
  if WithLan then Args := Args + ' -Lan';
  Code := RunHelperCapture('forwarding.ps1', Args, Lines);
  if (Code <> 0) or (GetArrayLength(Lines) = 0) then Result := OddAnswer(FirstNonEmpty(Lines), Code);
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    SplitOnce(Lines[I], '|', Kind, Rest);
    if Kind = 'server' then Result := Rest;
    if Kind = 'lan' then SplitOnce(Rest, '|', Url, Rest);
    SplitOnce(Rest, '|', State, Rest);
    if State <> 'failed' then Continue;
    if Kind = 'loopback' then Loopback := Rest else Lan := Rest;
  end;
end;

// n8n cannot be opened through the forwarding, and not on this computer either as long as it is there. So it goes again.
procedure RemoveForwardingAgain;
var
  One: TForwarding;
  Ours, New: TForwardings;
  State, ToDo, Error: String;
  Code, I: Integer;
begin
  Step('Removing the port forwarding...');
  One := ForwardingFor(Cfg.Port);
  NoteForwarding(Ours, One);
  repeat
    Code := RunAsAdmin([PortProxy('delete', One)]);
    GForwardingsKnown := False;
    ReadForwardings;
    if not IsThere(One, Code <> 0) then Break;
    ToDo := 'n8n cannot be started with it. ' + ResolveError;
    State := 'The port forwarding could not be removed.';
    Error := ErrorOfNetsh(Code, StillForwards(Ours));
    if Code = AdminDeclined then
    begin
      State := 'The port forwarding was not removed because administrator rights were not granted.';
      ToDo := 'n8n cannot be started with it. Click Try again, then click Yes when Windows prompts for permission.';
      Error := '';
    end;
    if SomebodyIsThere and AskTryAgain(State, ToDo, Error) then Continue;
    GCanceled := SomebodyIsThere;
    if GCanceled then Fail('The installation was canceled.');
    Fail(ErrorMessage(State, '', Error));
  until False;
  LogLine('The port forwarding ' + FromAndTo(Ours) + ' was removed.');
  // When this run fails later, one that was there before it comes back.
  if not HasForwarding(GForwardingsNew, One) then NoteForwarding(GForwardingsGone, One);
  for I := 0 to GetArrayLength(GForwardingsNew) - 1 do
    if not IsForWsl(GForwardingsNew[I]) then NoteForwarding(New, GForwardingsNew[I]);
  GForwardingsNew := New;
  GForwarding := NotForwarded;
  SaveForwarding;
end;

// Can other devices connect? Setup finds out before it downloads n8n, as soon as Linux has Node.js. (Windows Firewall is no part of this test: it lets a computer
// connect to itself.)
procedure TestLan;
var
  Loopback, Lan, Url, Problem: String;
  IsForwarded: Boolean;
begin
  if not GLanTest then Exit;
  Step('Testing access from other devices...');
  IsForwarded := WslIsBehindWindows and IsForwardedToWsl(Cfg.Port);
  Problem := TryConnection(IsForwarded, not IsForwarded or IpHelperRuns, Loopback, Url, Lan);
  if Problem <> '' then
  begin
    LogLine('Warning: ' + ErrorLine('The connection could not be tested.', Problem));
    Exit;
  end;
  if Loopback <> '' then
  begin
    LogLine('Warning: ' + ErrorLine('The connection test failed (http://' + HostAndPort('::1', Cfg.Port) + ').', Loopback));
    RemoveForwardingAgain;
    WslChooseListen;
    SayAtTheEnd('Other devices cannot access n8n because the port forwarding to WSL2 does not work. The port forwarding was removed.');
  end
  else if Lan <> '' then
    SayAtTheEnd(ErrorLine('The connection test for access from other devices failed (' + Url + ').', Lan))
  else
  begin
    if (Url = '') and IsForwarded then Url := 'http://' + HostAndPort('::1', Cfg.Port);        // this computer is in no network at the moment
    if Url <> '' then LogLine('The connection test succeeded: ' + Url);
  end;
end;

// ---------------------------------------------------------------------------
// The installation has failed. (For NetworkAsBefore, which does this with the firewall rules in one prompt.)
// ---------------------------------------------------------------------------

// What has come of it: Left are new ones that are still there, and Lost are removed ones that are still missing. The record says again what it said before this
// run, as far as that is true. IsDone counts when netsh does not say which forwardings there are.
procedure CountForwardingsBack(const IsDone: Boolean; var Left, Lost: TForwardings);
var
  Ours, Kept: TForwardings;
  I: Integer;
begin
  SetArrayLength(Left, 0);
  SetArrayLength(Lost, 0);
  for I := 0 to GetArrayLength(GForwardingsNew) - 1 do
    if IsThere(GForwardingsNew[I], not IsDone) then NoteForwarding(Left, GForwardingsNew[I]);
  for I := 0 to GetArrayLength(GForwardingsGone) - 1 do
    if not IsThere(GForwardingsGone[I], IsDone) then NoteForwarding(Lost, GForwardingsGone[I]);

  Ours := ForwardingsIn(GForwardingBefore + ';' + GForwarding);
  for I := 0 to GetArrayLength(Ours) - 1 do
    if not HasForwarding(Lost, Ours[I]) and (HasForwarding(Left, Ours[I]) or not HasForwarding(GForwardingsNew, Ours[I])) and IsThere(Ours[I], True) then
      NoteForwarding(Kept, Ours[I]);
  GForwarding := ForwardingsForRecord(Kept);
  if (GForwarding = '') and (GForwardingBefore = NotForwarded) then GForwarding := NotForwarded;
  GForwardingLater := ForwardingsForRecord(ForwardingsLost(ForwardingsIn(GForwardingWas)));
  GForwardingsNew := Left;
  GForwardingsGone := Lost;
  // A move has written down which ones it has removed, and that stays as long as one of them is missing.
  if MovesToDocker(AppDir) and (GetArrayLength(Lost) = 0) then SaveMark('change_forwarding', GForwardingLater);
end;

// The commands that take the new forwardings away, and that put the ones back that this run has removed.
procedure AddForwardingsBack(var Commands: TArrayOfString);
var
  Left, Lost: TForwardings;
  Count, I: Integer;
begin
  if GetArrayLength(GForwardingsNew) + GetArrayLength(GForwardingsGone) = 0 then Exit;
  Count := GetArrayLength(Commands);
  GForwardingsKnown := False;
  ReadForwardings;
  for I := 0 to GetArrayLength(GForwardingsNew) - 1 do
    if IsThere(GForwardingsNew[I], True) then AddTo(Commands, PortProxy('delete', GForwardingsNew[I]));
  Lost := ForwardingsLost(GForwardingsGone);
  for I := 0 to GetArrayLength(Lost) - 1 do
    AddTo(Commands, PortProxy('add', Lost[I]));
  if GetArrayLength(Commands) = Count then CountForwardingsBack(True, Left, Lost);
end;

// What has come of them. Returns '' or what the last message has to say.
function ForwardingsNotBack(const Code: Integer): String;
var
  New, Gone, Left, Lost: TForwardings;
  Rights, Port: String;
begin
  Result := '';
  New := GForwardingsNew;
  Gone := GForwardingsGone;
  if GetArrayLength(New) + GetArrayLength(Gone) = 0 then Exit;
  GForwardingsKnown := False;
  ReadForwardings;
  CountForwardingsBack(Code = 0, Left, Lost);
  if (GetArrayLength(New) > 0) and (GetArrayLength(Left) = 0) then LogLine('The port forwarding ' + FromAndTo(New) + ' was removed.');
  if (GetArrayLength(Gone) > 0) and (GetArrayLength(Lost) = 0) then LogLine('The port forwarding ' + FromAndTo(Gone) + ' was restored.');

  Rights := ' because administrator rights were not granted.';
  if GetArrayLength(Left) > 0 then
  begin
    Port := IntToStr(Left[0].ListenPort);
    Result := 'The port forwarding of port ' + Port;
    if Code = AdminDeclined then
      Result := Result + ' was not removed' + Rights
    else
      Result := WithCause(Result + ' could not be removed', ErrorOfNetsh(Code, StillForwards(Left)));
    LogLine(Result);
  end;
  if GetArrayLength(Lost) = 0 then Exit;
  Port := IntToStr(Lost[0].ListenPort);
  if Code = AdminDeclined then
    Port := 'The port forwarding of port ' + Port + ' was not restored' + Rights
  else
    Port := WithCause('The port forwarding of port ' + Port + ' could not be restored', ErrorOfNetsh(Code, 'Windows does not forward port ' + Port + ' ' + FromAndTo(Lost) + '.'));
  if OpenToOthers(Lost) and not OpenToOthers(ForwardingsOf(Lost[0].ListenPort)) then
    Port := Port + #13#10 + 'n8n is accessible from this computer only. To restore the port forwarding, run Setup again and select Repair n8n.';
  LogLine(Port);
  AddLine(Result, Port);
end;

// ---------------------------------------------------------------------------
// The uninstaller (RemoveNetwork in firewall.iss runs the commands)
// ---------------------------------------------------------------------------

// The forwardings of the n8n in Dir that have to go with it.
function ForwardingsToRemove(const Dir: String): TForwardings;
var
  Ours, Gone: TForwardings;
  Other: String;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  Ours := ForwardingsIn(InstallRecord(Dir, 'forwarding'));
  if GetArrayLength(Ours) = 0 then Exit;
  GForwardingsKnown := False;
  ReadForwardings;
  for I := 0 to GetArrayLength(Ours) - 1 do
  begin
    Other := OtherWithForwarding(Ours[I], Dir);
    if Other <> '' then
      LogLine('The port forwarding was not removed because the installation in ' + Other + ' also uses it.')
    else if IsThere(Ours[I], True) then
      NoteForwarding(Result, Ours[I])
    else
      NoteForwarding(Gone, Ours[I]);
  end;
  if GetArrayLength(Gone) > 0 then LogLine('Windows no longer has the port forwarding ' + FromAndTo(Gone) + '.');
end;

// The ones that are still there after the commands. The record of the n8n in Dir keeps them.
function ForwardingsLeft(const Dir: String; const List: TForwardings; const Code: Integer): TForwardings;
var
  Gone: TForwardings;
  I: Integer;
begin
  SetArrayLength(Result, 0);
  if GetArrayLength(List) = 0 then Exit;
  GForwardingsKnown := False;
  ReadForwardings;
  for I := 0 to GetArrayLength(List) - 1 do
    if IsThere(List[I], Code <> 0) then NoteForwarding(Result, List[I]) else NoteForwarding(Gone, List[I]);
  if GetArrayLength(Gone) = 0 then Exit;
  LogLine('The port forwarding ' + FromAndTo(Gone) + ' was removed.');
  if CompareText(Dir, AppDir) = 0 then
  begin
    GForwarding := ForwardingsForRecord(Result);
    SaveMark('forwarding', GForwarding);
  end
  else if not GDryRun then
    SetIniString('install', 'forwarding', ForwardingsForRecord(Result), Dir + '\n8n-installer.ini');
end;

// "The forwarding of port 5678 to WSL2"
function ForwardingInMessage(const List: TForwardings): String;
begin
  Result := 'The forwarding of port ' + IntToStr(List[0].ListenPort) + ' to ';
  if IsForWsl(List[0]) then Result := Result + 'WSL2' else Result := Result + TargetsOf(List);
end;
