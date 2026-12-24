// ---------------------------------------------------------------------------
// workflows.iss - what the workflows that "Move to Docker" has migrated use of this computer
//
// In Docker, localhost is the container, and the folders of this computer are not there. scripts\moved-workflows.js runs inside the new
// container. It finds what the workflows use of this computer, and it changes the addresses that are selected on the page after the migration
// (see move.iss). Files, folders and commands have to be changed by a person.
// ---------------------------------------------------------------------------

type
  TFoundWorkflow = record
    Name, Kinds, Parts: String;          // in the words of moved-workflows.js
  end;
  TFoundAddress = record
    Id, Name: String;                    // of the workflow
    Old, New: String;
    Chosen: Boolean;                     // its check box is selected
    Asked: Boolean;                      // the script was told to change it, and has not said yet what has become of it
    State, Why: String;                  // what has become of it, in the words of the script: done, left or offline. '' is nothing yet
  end;
  TFoundWorkflows = record
    Shown: Boolean;                      // there is something to show, so the page comes
    Workflows, Credentials: Integer;     // how many there are, or -1 when nobody knows
    Problem: String;                     // why n8n did not say what its workflows use
    Addresses: array of TFoundAddress;   // those that Setup can change
    Look: array of TFoundWorkflow;       // the workflows with something that it cannot change
  end;

var
  GFound: TFoundWorkflows;
  GWorkflowsBegun: Boolean;              // the script has begun to change workflows
  GWorkflowsProblem: String;             // why it has given up, in its own words
  GLastWorkflow: TFoundAddress;          // the workflow that it has said something about last
  GUpdateProblems: TArrayOfString;       // what went wrong the last time, apart from what is known about each address

// Provided by move.iss: shows on the page what "Update addresses" is doing, and that it has come to one of so many workflows (0: nobody knows how
// many). And the rows of the list as they are now.
procedure ShowUpdating(const Text: String; const Place, All: Integer); forward;
procedure ShowAddressRows; forward;

// '1 workflow', '14 workflows'
function Counted(const Number: Integer; const One, More: String): String;
begin
  Result := IntToStr(Number) + ' ' + More;
  if Number = 1 then Result := '1 ' + One;
end;

// ---------------------------------------------------------------------------
// Finding
// ---------------------------------------------------------------------------

procedure AddFoundAddress(const Line: String);
var
  Parts: TArrayOfString;
  N: Integer;
begin
  Parts := StringSplit(Line + #9#9#9#9#9, [#9], stAll);
  N := GetArrayLength(GFound.Addresses);
  SetArrayLength(GFound.Addresses, N + 1);
  GFound.Addresses[N].Id := Parts[1];
  GFound.Addresses[N].Name := Parts[2];
  GFound.Addresses[N].Old := Parts[3];
  GFound.Addresses[N].New := Parts[4];
  GFound.Addresses[N].Chosen := Parts[5] = 'A';
end;

// Asks the new n8n which workflows name something of this computer.
procedure FindWorkflows;
var
  Lines, Parts: TArrayOfString;
  Command, Script: String;
  I, N, Code: Integer;
begin
  Step('Checking workflows for local addresses and folders...');
  GFound.Workflows := -1;
  GFound.Credentials := -1;
  ExtractTemporaryFile('moved-workflows.js');
  Script := ExpandConstant('{tmp}\moved-workflows.js');
  Command := 'docker exec -i ' + Cfg.DockerName + ' node - ' + IntToStr(GOld.Port);
  if GOld.Method = MethodWsl then Command := Command + ' wsl';
  Command := Command + ' < ' + Q(Script);
  Code := 0;
  if GDryRun then
  begin
    // Test mode: /FAKEFOUND=file has the lines that it prints.
    LogLine('  (dry run) would run: ' + Command);
    if SwitchGiven('FAKEFOUND') then LoadStringsFromFile(Switch('FAKEFOUND', ''), Lines);
  end
  else
  begin
    FileLog('> ' + Command);
    CaptureCmd(Command, Lines, Code);
  end;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    FileLog('  ' + Lines[I]);
    if Pos('workflows=', Lines[I]) = 1 then
      GFound.Workflows := StrToIntDef(Copy(Lines[I], 11, 20), -1)
    else if Pos('credentials=', Lines[I]) = 1 then
      GFound.Credentials := StrToIntDef(Copy(Lines[I], 13, 20), -1)
    else if Pos('problem=', Lines[I]) = 1 then
      GFound.Problem := Copy(Lines[I], 9, Length(Lines[I]))
    else if Pos('change'#9, Lines[I]) = 1 then
      AddFoundAddress(Lines[I])
    else if Pos('look'#9, Lines[I]) = 1 then
    begin
      Parts := StringSplit(Lines[I] + #9#9#9, [#9], stAll);
      N := GetArrayLength(GFound.Look);
      SetArrayLength(GFound.Look, N + 1);
      GFound.Look[N].Name := Parts[1];
      GFound.Look[N].Kinds := Parts[2];
      GFound.Look[N].Parts := Parts[3];
    end;
  end;
  if (GFound.Problem = '') and ((Code <> 0) or (not GDryRun and (GFound.Workflows < 0))) then
    GFound.Problem := JoinText(FirstNonEmpty(GCaptureErrors), OddAnswer(FirstNonEmpty(Lines), Code));
end;

function HasKind(const Kind: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to GetArrayLength(GFound.Look) - 1 do
    if Pos(' ' + Kind + ' ', ' ' + GFound.Look[I].Kinds + ' ') > 0 then Result := True;
end;

// ---------------------------------------------------------------------------
// Changing
// ---------------------------------------------------------------------------

// The script prints a line for the workflow that it has come to, and one for what has become of it.
function ShowWorkflowLine(const S: String): Boolean;
var
  Parts: TArrayOfString;
  Text: String;
  I, Place: Integer;
begin
  Result := True;
  Parts := StringSplit(S + #9#9#9, [#9], stAll);
  if Pos('at=', S) = 1 then
  begin
    GWorkflowsBegun := True;
    Place := StrToIntDef(Copy(Parts[0], 4, 10), 1);
    Text := 'Updating workflow ' + IntToStr(Place) + ' of ' + Parts[1] + ': ' + Parts[2];
    LogLine('  ' + Text);
    ShowUpdating(Text, Place, StrToIntDef(Parts[1], 1));
  end
  else if (Parts[0] = 'done') or (Parts[0] = 'left') or (Parts[0] = 'offline') then
  begin
    FileLog('  ' + S);
    GWorkflowsBegun := True;
    GLastWorkflow.Id := Parts[1];
    GLastWorkflow.Name := Parts[2];
    GLastWorkflow.State := Parts[0];
    GLastWorkflow.Why := Parts[3];
    for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
      if GFound.Addresses[I].Asked and (GFound.Addresses[I].Id = Parts[1]) then
      begin
        GFound.Addresses[I].State := Parts[0];
        GFound.Addresses[I].Why := Parts[3];
        GFound.Addresses[I].Chosen := False;
      end;
    ShowAddressRows;
  end
  else if Pos('problem=', S) = 1 then
  begin
    FileLog('  ' + S);
    GWorkflowsProblem := Copy(S, 9, Length(S));
  end
  else
    Result := False;
end;

// Lets the script change workflows. Returns why it did not come to its end, or ''.
function ChangeWorkflows(const Params, Script: String): String;
var
  Lines: TArrayOfString;
  Before: String;
  I, Code: Integer;
begin
  GWorkflowsBegun := False;
  GWorkflowsProblem := '';
  GLastWorkflow.State := '';
  Before := LoadState('addresses', '');
  SaveMark('addresses', '1');
  GShowsWorkflows := True;
  try
    Code := RunCmd('docker exec -i ' + Cfg.DockerName + ' node - ' + Params + ' < ' + Q(Script), '');
    // Test mode: /FAKECHANGED=file has the lines that it prints.
    if GDryRun and SwitchGiven('FAKECHANGED') and LoadStringsFromFile(Switch('FAKECHANGED', ''), Lines) then
      for I := 0 to GetArrayLength(Lines) - 1 do OnToolOutput(Lines[I]);
  finally
    GShowsWorkflows := False;
  end;
  Result := GWorkflowsProblem;
  // When it was cut off, the workflow that it was changing can be offline. The mark lets the next update complete that one (see FinishAddresses).
  if (Code = 0) or ((Before = '') and ((Result <> '') or not GWorkflowsBegun)) then SaveMark('addresses', '');
  if (Code <> 0) and (Result = '') then Result := ErrorOf('The docker command', Code);
end;

// n8n uses the new addresses in all workflows only after a restart. Returns what went wrong, or ''.
function RestartN8n: String;
var
  Start: TStart;
  Said: String;
  Code: Integer;
begin
  Result := '';
  Step('Restarting n8n...');
  Code := RunCompose(AppDir, 'restart n8n');
  if Code <> 0 then
  begin
    Result := ErrorMessage(N8nNow + ' could not be restarted.', '', ComposeSaid(Code));
    Exit;
  end;
  Start := WaitForN8n('-Compose ' + Q(AppDir));
  Said := AsSentence(Start.Reason);
  if Said = '' then Said := 'No error message available.';
  if Start.State = 'failed' then Result := ErrorMessage(N8nNow + ' did not start.', '', Said)
  else if Start.State = 'late' then Result := N8nNow + ' has not responded yet.'
  else if Start.State = 'runners' then Result := ErrorMessage('The task runner of ' + N8nNow + ' did not start. Code nodes do not work.', '', Said)
  else if Start.State <> 'ready' then Result := ErrorMessage('The n8n status could not be determined.', '', Said);
end;

// Changes the addresses that are selected. What has become of each one is in GFound, and the rest that went wrong in GUpdateProblems.
procedure UpdateAddresses;
var
  Script: AnsiString;
  Changer, Chosen, Problem: String;
  I: Integer;
begin
  LogStep('Updating addresses in workflows...');
  ShowUpdating('Updating addresses in workflows...', 0, 0);
  SetArrayLength(GUpdateProblems, 0);
  GWorkflowsBegun := False;
  Chosen := '';
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
    if GFound.Addresses[I].Chosen then
    begin
      GFound.Addresses[I].Asked := True;
      GFound.Addresses[I].State := '';
      FileLog('  Selected: ' + GFound.Addresses[I].Name + ' | ' + GFound.Addresses[I].Old + ' | ' + GFound.Addresses[I].New);
      if Chosen <> '' then Chosen := Chosen + ', ';
      Chosen := Chosen + '["' + GFound.Addresses[I].Id + '", "' + GFound.Addresses[I].Old + '", "' + GFound.Addresses[I].New + '"]';
    end;
  try
    ExtractTemporaryFile('moved-workflows.js');
    LoadStringFromFile(ExpandConstant('{tmp}\moved-workflows.js'), Script);
    Changer := ExpandConstant('{tmp}\change-workflows.js');
    if SaveStringToFile(Changer, '''use strict'';' + #10 + 'const chosen = [' + Chosen + '];' + #10 + Script, False) then
      Problem := ChangeWorkflows(IntToStr(GOld.Port), Changer)
    else
      Problem := 'Could not write to ' + Changer + '.';
  except
    Problem := GetExceptionMessage;
  end;

  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    // A workflow that the script says nothing about has been deleted since the page was opened.
    if GFound.Addresses[I].Asked and (GFound.Addresses[I].State = '') and (Problem = '') then
    begin
      GFound.Addresses[I].State := 'left';
      GFound.Addresses[I].Why := 'The workflow no longer exists.';
      GFound.Addresses[I].Chosen := False;
    end;
    if GFound.Addresses[I].State <> '' then GFound.Addresses[I].Asked := False;
  end;
  if Problem <> '' then
  begin
    if GWorkflowsBegun then
      AddTo(GUpdateProblems, ErrorMessage('The remaining addresses could not be updated.', '', Problem))
    else
      AddTo(GUpdateProblems, ErrorMessage('The addresses could not be updated. The workflows were not changed.', '', Problem));
  end;
  if not GWorkflowsBegun then Exit;
  ShowUpdating('Restarting n8n...', 0, 0);
  Problem := RestartN8n;
  if Problem <> '' then AddTo(GUpdateProblems, Problem);
end;

// Is there no other row above it with the same workflow and the same result?
function IsFirstRow(const Row: Integer): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to Row - 1 do
    if (GFound.Addresses[I].Id = GFound.Addresses[Row].Id) and (GFound.Addresses[I].State = GFound.Addresses[Row].State) then Result := False;
end;

function NotPublished(const Name, Why: String): String;
begin
  Result := ErrorMessage('The workflow "' + Name + '" is not published. Publish it in n8n.', '', Why);
end;

// What has become of the addresses, as messages: the first paragraph is the state. Most is how many workflows that were left as they are come with
// the reason (0: all of them).
function UpdateResults(const Most: Integer): TArrayOfString;
var
  A: TFoundAddress;
  Text, Reasons: String;
  I, Changed, Updated, Left: Integer;
  CannotPublish: Boolean;
begin
  SetArrayLength(Result, 0);
  Changed := 0;
  Updated := 0;
  Left := 0;
  Reasons := '';
  CannotPublish := True;
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
  begin
    A := GFound.Addresses[I];
    if A.State = 'done' then Changed := Changed + 1;
    if (A.State = '') or not IsFirstRow(I) then Continue;
    if A.State = 'done' then Updated := Updated + 1;
    if A.State <> 'left' then Continue;
    Left := Left + 1;
    if (Most = 0) or (Left <= Most) then AddLine(Reasons, A.Name + ': ' + AsSentence(A.Why));
    Text := Lowercase(A.Why);
    if (Pos('publish', Text) = 0) and (Pos('credential', Text) = 0) then CannotPublish := False;
  end;
  Text := Counted(Changed, 'address', 'addresses') + ' in ' + Counted(Updated, 'workflow', 'workflows');
  if Changed = 1 then AddTo(Result, Text + ' was updated.');
  if Changed > 1 then AddTo(Result, Text + ' were updated.');
  for I := 0 to GetArrayLength(GFound.Addresses) - 1 do
    if (GFound.Addresses[I].State = 'offline') and IsFirstRow(I) then AddTo(Result, NotPublished(GFound.Addresses[I].Name, GFound.Addresses[I].Why));
  if Left > 0 then
  begin
    Text := Counted(Left, 'workflow was', 'workflows were') + ' not updated';
    if CannotPublish and (Left = 1) then Text := Text + ' because n8n cannot publish it again';
    if CannotPublish and (Left > 1) then Text := Text + ' because n8n cannot publish them again';
    if (Most > 0) and (Left > Most) then AddLine(Reasons, 'and ' + IntToStr(Left - Most) + ' more');
    AddTo(Result, Text + '.' + #13#10#13#10 + Reasons);
  end;
  for I := 0 to GetArrayLength(GUpdateProblems) - 1 do AddTo(Result, GUpdateProblems[I]);
end;

// An update or repair after "Update addresses" was cut off: the script completes the workflow that it was changing then.
procedure FinishAddresses;
var
  Problem, Text: String;
begin
  if (LoadState('addresses', '') = '') or GNotSure then Exit;
  Step('Completing the interrupted update of the addresses in the workflows...');
  ExtractTemporaryFile('moved-workflows.js');
  Problem := ChangeWorkflows('finish', ExpandConstant('{tmp}\moved-workflows.js'));
  Text := '';
  if GLastWorkflow.State = 'done' then
    Text := 'The interrupted update of the workflow "' + GLastWorkflow.Name + '" was completed.'
  else if GLastWorkflow.State = 'left' then
    Text := ErrorMessage('The workflow "' + GLastWorkflow.Name + '" was not updated.', '', GLastWorkflow.Why)
  else if GLastWorkflow.State = 'offline' then
    Text := NotPublished(GLastWorkflow.Name, GLastWorkflow.Why)
  else if Problem <> '' then
    Text := ErrorMessage('The interrupted update of the addresses in the workflows could not be completed.', '', Problem);
  if Text <> '' then SayAtTheEnd(ReplaceAll(Text, #13#10#13#10, ' '));
  if not GWorkflowsBegun then Exit;
  Problem := RestartN8n;
  if Problem <> '' then SayAtTheEnd(ReplaceAll(Problem, #13#10#13#10, ' '));
end;
