// ---------------------------------------------------------------------------
// tips.iss - tooltips on the pages of the wizard
//
// The controls of Setup have a hint of their own, but it goes away after 2.5 seconds, and Windows sends no mouse messages to a control that is
// greyed out. So these are the tooltips of Windows. Each one belongs to its control, and also to the place of the control on the page: that
// is where the messages go while the control is greyed out.
// ---------------------------------------------------------------------------

type
  // TOOLINFOW of commctrl.h
  TToolInfo = record
    Size, Flags: UINT;
    Wnd: HWND;
    Id: Longint;
    Left, Top, Right, Bottom: Integer;
    Instance: Longint;
    Text: String;
    Param: Longint;
  end;

  TTip = record
    Control: TControl;
    Text: String;
    PageWnd, OwnWnd: HWND;        // the windows that the tooltip was given to, or 0
  end;

const
  // The styles and messages of Windows' tooltips, as commctrl.h names them
  WS_POPUP = $80000000;
  WS_EX_TOPMOST = 8;
  TTS_ALWAYSTIP = 1;
  TTS_NOPREFIX = 2;
  TTF_IDISHWND = 1;
  TTF_SUBCLASS = $10;
  TTDT_AUTOPOP = 2;
  TTM_SETDELAYTIME = $403;
  TTM_SETTIPBKCOLOR = $413;
  TTM_SETTIPTEXTCOLOR = $414;
  TTM_SETMAXTIPWIDTH = $418;
  TTM_ADDTOOL = $432;
  TTM_DELTOOL = $433;
  GWL_WNDPROC = -4;
  GCL_WNDPROC = -24;
  WM_SETFONT = $30;

  TipBackColor = $002B2B2B;       // in dark mode
  TipTextColor = $00FFFFFF;

procedure InitCommonControls;
  external 'InitCommonControls@comctl32.dll stdcall';
function CreateWindowEx(ExStyle: DWORD; ClassName, Title: String; Style: DWORD; X, Y, Width, Height: Integer; Parent: HWND;
  Menu, Instance, Param: Longint): HWND;
  external 'CreateWindowExW@user32.dll stdcall';
function SendTool(Wnd: HWND; Msg: UINT; Index: Longint; var Tool: TToolInfo): Longint;
  external 'SendMessageW@user32.dll stdcall';
function SetWindowTheme(Wnd: HWND; Theme, IdList: String): Longint;
  external 'SetWindowTheme@uxtheme.dll stdcall';
function SetWindowLong(Wnd: HWND; Index: Integer; Value: Longint): Longint;
  external 'SetWindowLongW@user32.dll stdcall';
function GetClassLong(Wnd: HWND; Index: Integer): Longint;
  external 'GetClassLongW@user32.dll stdcall';

var
  GTips: array of TTip;
  GTipWnd: HWND;                  // the window that shows them, or 0 before the first one

// The place of a control in GTips, or -1.
function TipIndex(const Control: TControl): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to GetArrayLength(GTips) - 1 do
    if GTips[I].Control = Control then Result := I;
end;

// The tooltip of a control, or ''.
function TipOf(const Control: TControl): String;
begin
  Result := '';
  if TipIndex(Control) >= 0 then Result := GTips[TipIndex(Control)].Text;
end;

// Gives a control its tooltip, or takes it away (''). It comes up after the next PlaceTips.
procedure SetTip(const Control: TControl; const Text: String);
var
  I: Integer;
begin
  I := TipIndex(Control);
  if I < 0 then
  begin
    if Text = '' then Exit;
    I := GetArrayLength(GTips);
    SetArrayLength(GTips, I + 1);
    GTips[I].Control := Control;
    GTips[I].PageWnd := 0;
    GTips[I].OwnWnd := 0;
  end;
  GTips[I].Text := Text;
end;

procedure MakeTipWindow;
begin
  if GTipWnd <> 0 then Exit;
  InitCommonControls;
  GTipWnd := CreateWindowEx(WS_EX_TOPMOST, 'tooltips_class32', '', WS_POPUP or TTS_ALWAYSTIP or TTS_NOPREFIX, 0, 0, 0, 0, WizardForm.Handle, 0, 0, 0);
  if GTipWnd = 0 then
  begin
    FileLog('Warning: Tooltips are not available. ' + SysErrorMessage(DLLGetLastError));
    Exit;
  end;
  SendMessageW(GTipWnd, WM_SETFONT, WizardForm.Font.Handle, 0);
  SendMessageW(GTipWnd, TTM_SETMAXTIPWIDTH, 0, ScaleX(420));        // a longer text goes on in the next line
  SendMessageW(GTipWnd, TTM_SETDELAYTIME, TTDT_AUTOPOP, 32767);     // as long as Windows allows
  if not IsDarkInstallMode then Exit;
  // The dark style of the wizard would draw them with every line in the middle. So Windows draws them, in these colours.
  SetWindowLong(GTipWnd, GWL_WNDPROC, GetClassLong(GTipWnd, GCL_WNDPROC));
  SetWindowTheme(GTipWnd, ' ', ' ');
  SendMessageW(GTipWnd, TTM_SETTIPBKCOLOR, TipBackColor, 0);
  SendMessageW(GTipWnd, TTM_SETTIPTEXTCOLOR, TipTextColor, 0);
end;

// Puts the tooltips where their controls are now. Every procedure that moves controls on a page or changes their texts ends with this.
procedure PlaceTips;
var
  Tool: TToolInfo;
  C: TControl;
  I: Integer;
begin
  if WizardSilent then Exit;
  MakeTipWindow;
  if GTipWnd = 0 then Exit;
  Tool.Size := 44;                                       // without the last field, which only newer versions of the control know
  for I := 0 to GetArrayLength(GTips) - 1 do
  begin
    C := GTips[I].Control;
    if GTips[I].PageWnd <> 0 then
    begin
      Tool.Flags := 0;
      Tool.Wnd := GTips[I].PageWnd;
      Tool.Id := I + 1;
      SendTool(GTipWnd, TTM_DELTOOL, 0, Tool);
      if GTips[I].OwnWnd <> 0 then
      begin
        Tool.Flags := TTF_IDISHWND;
        Tool.Id := GTips[I].OwnWnd;
        SendTool(GTipWnd, TTM_DELTOOL, 0, Tool);
      end;
      GTips[I].PageWnd := 0;
      GTips[I].OwnWnd := 0;
    end;
    if (GTips[I].Text = '') or not C.Visible then Continue;
    GTips[I].PageWnd := C.Parent.Handle;
    Tool.Flags := TTF_SUBCLASS;
    Tool.Wnd := C.Parent.Handle;
    Tool.Id := I + 1;
    Tool.Left := C.Left;
    Tool.Top := C.Top;
    Tool.Right := C.Left + C.Width;
    Tool.Bottom := C.Top + C.Height;
    Tool.Text := GTips[I].Text;
    SendTool(GTipWnd, TTM_ADDTOOL, 0, Tool);
    if C is TWinControl then
    begin
      GTips[I].OwnWnd := TWinControl(C).Handle;
      Tool.Flags := TTF_SUBCLASS or TTF_IDISHWND;
      Tool.Id := GTips[I].OwnWnd;
      Tool.Text := GTips[I].Text;
      SendTool(GTipWnd, TTM_ADDTOOL, 0, Tool);
    end;
  end;
end;
