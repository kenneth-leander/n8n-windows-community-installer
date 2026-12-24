// ---------------------------------------------------------------------------
// list.iss - a list with columns on a page of the wizard
//
// Setup has no control for that, so this is the one that Windows has. It lies in an empty list box of the wizard, which gives it the
// border and passes the keys on: with the arrow keys the wizard goes from one control to the next, except in a list box. The line with
// the names of the columns is made of the wizard's own controls, so it has the colours of the wizard, also in dark mode.
// ---------------------------------------------------------------------------

type
  TWidths = array of Integer;

  TList = record
    Page: TWizardPage;
    Box: TNewListBox;             // the list box around it
    Head: TPanel;                 // the line with the names of the columns
    Heads: TArrayOfString;
    Widths: TWidths;              // of the columns, at 100% display scaling. Below 0: its texts are on the right. The last one takes
                                  // what is left
    Checks: Boolean;              // its rows have check boxes. Set it before the first ClearRows
    Wnd: HWND;                    // Windows' list, or 0 before the first ClearRows
    Row: Integer;                 // the row that was chosen last, or -1
  end;

  // LVCOLUMNW and LVITEMW of commctrl.h
  TListColumn = record
    Mask: UINT;
    Format, Width: Integer;
    Text: String;
    TextMax, SubItem, Image, Order, WidthMin, WidthDefault, WidthIdeal: Integer;
  end;
  TListItem = record
    Mask: UINT;
    Item, SubItem: Integer;
    State, StateMask: UINT;
    Text: String;
    TextMax, Image: Integer;
    Param: Longint;
    Indent, GroupId: Integer;
    Columns: UINT;
    ColumnList, ColumnFormats: Longint;
    Group: Integer;
  end;

  TListRect = record
    Left, Top, Right, Bottom: Integer;
  end;

const
  // The styles and messages of Windows' list, as commctrl.h names them
  LVS_REPORT = 1;
  LVS_SINGLESEL = 4;
  LVS_SHOWSELALWAYS = 8;
  LVS_NOCOLUMNHEADER = $4000;
  LVS_EX_CHECKBOXES = 4;
  LVS_EX_FULLROWSELECT = $20;
  LVS_EX_DOUBLEBUFFER = $10000;
  LVM_SETBKCOLOR = $1001;
  LVM_SETIMAGELIST = $1003;
  LVM_GETITEMCOUNT = $1004;
  LVM_DELETEALLITEMS = $1009;
  LVM_GETNEXTITEM = $100C;
  LVM_GETITEMRECT = $100E;
  LVM_ENSUREVISIBLE = $1013;
  LVM_SETCOLUMNWIDTH = $101E;
  LVM_SETTEXTCOLOR = $1024;
  LVM_SETTEXTBKCOLOR = $1026;
  LVM_SETITEMSTATE = $102B;
  LVM_GETITEMSTATE = $102C;
  LVM_SETEXTENDEDLISTVIEWSTYLE = $1036;
  LVM_INSERTITEM = $104D;
  LVM_INSERTCOLUMN = $1061;
  LVM_SETITEMTEXT = $1074;
  LVNI_SELECTED = 2;
  LVIS_FOCUSED = 1;
  LVIS_SELECTED = 2;
  LVIS_STATEIMAGEMASK = $F000;    // the check box of a row
  LVSCW_AUTOSIZE_USEHEADER = -2;
  WS_CHILD = $40000000;
  WS_VISIBLE = $10000000;
  WS_CLIPCHILDREN = $02000000;
  GWL_STYLE = -16;

function SendListColumn(Wnd: HWND; Msg: UINT; Index: Longint; var Column: TListColumn): Longint;
  external 'SendMessageW@user32.dll stdcall';
function SendListItem(Wnd: HWND; Msg: UINT; Index: Longint; var Item: TListItem): Longint;
  external 'SendMessageW@user32.dll stdcall';
function SendListRect(Wnd: HWND; Msg: UINT; Index: Longint; var Rect: TListRect): Longint;
  external 'SendMessageW@user32.dll stdcall';
function MoveWindow(Wnd: HWND; X, Y, Width, Height: Integer; Repaint: BOOL): BOOL;
  external 'MoveWindow@user32.dll stdcall';
function ImageList_Create(Width, Height: Integer; Flags: UINT; Initial, Grow: Integer): Longint;
  external 'ImageList_Create@comctl32.dll stdcall';
function SetWindowThemeOnly(Wnd: HWND; Theme: String; IdList: Longint): Longint;
  external 'SetWindowTheme@uxtheme.dll stdcall';
function GetWindowLong(Wnd: HWND; Index: Integer): Longint;
  external 'GetWindowLongW@user32.dll stdcall';
function IsWindow(Wnd: HWND): BOOL;
  external 'IsWindow@user32.dll stdcall';
function GetFocus: HWND;
  external 'GetFocus@user32.dll stdcall';
function SetFocus(Wnd: HWND): HWND;
  external 'SetFocus@user32.dll stdcall';

function RowHeight: Integer;
begin
  Result := LineHeight + ScaleY(7);
end;

// The width of a column on this screen. Below 0 it stands for a column with its texts on the right.
function ColumnWidth(const Width: Integer): Integer;
begin
  Result := ScaleX(Width);
  if Width < 0 then Result := ScaleX(-Width);
end;

// Puts an empty list on a page, over its whole width. Its rows come with ClearRows and AddRow, when the page opens.
function NewList(const Page: TWizardPage; const Top, Height: Integer; const Heads: TArrayOfString; const Widths: TWidths): TList;
var
  Text: TNewStaticText;
  I, Left, Width: Integer;
begin
  Result.Page := Page;
  Result.Heads := Heads;
  Result.Widths := Widths;
  Result.Checks := False;
  Result.Wnd := 0;
  Result.Row := -1;

  Result.Box := TNewListBox.Create(Page);
  Result.Box.Parent := Page.Surface;
  Result.Box.SetBounds(0, Top, Page.SurfaceWidth, Height);

  Result.Head := TPanel.Create(Page);
  Result.Head.Parent := Result.Box;
  Result.Head.BevelOuter := bvNone;
  Result.Head.ParentBackground := False;
  Result.Head.Color := clBtnFace;
  Result.Head.SetBounds(0, 0, Result.Box.ClientWidth, RowHeight + 1);
  Left := 0;
  for I := 0 to GetArrayLength(Heads) - 1 do
  begin
    Width := ColumnWidth(Widths[I]);
    if I = GetArrayLength(Heads) - 1 then Width := Result.Head.Width - Left;
    Text := TNewStaticText.Create(Page);
    Text.Parent := Result.Head;
    Text.AutoSize := False;
    Text.WordWrap := False;
    if Widths[I] < 0 then Text.Alignment := taRightJustify;
    Text.Caption := Heads[I];
    // Windows leaves this much room at both sides of a cell.
    Text.SetBounds(Left + ScaleX(6), (Result.Head.Height - LineHeight) div 2, Width - ScaleX(12), LineHeight);
    Left := Left + Width;
  end;
end;

// Makes the window of Windows' list, with its columns. The wizard can make the window of a control of its own once more, and what lies
// in it goes with the old one. So this comes as late as possible, and again when it is gone.
procedure MakeListWindow(var L: TList);
var
  Column: TListColumn;
  I: Integer;
begin
  if L.Wnd <> 0 then
    if IsWindow(L.Wnd) then Exit;
  InitCommonControls;
  SetWindowLong(L.Box.Handle, GWL_STYLE, GetWindowLong(L.Box.Handle, GWL_STYLE) or WS_CLIPCHILDREN);
  // The box is hidden behind what lies in it. When it gets the keyboard it would draw its focus over that.
  SendMessageW(L.Box.Handle, WM_SETREDRAW, 0, 0);
  L.Wnd := CreateWindowEx(0, 'SysListView32', L.Page.Caption,
    WS_CHILD or WS_VISIBLE or LVS_REPORT or LVS_SINGLESEL or LVS_SHOWSELALWAYS or LVS_NOCOLUMNHEADER,
    0, L.Head.Height, L.Box.ClientWidth, L.Box.ClientHeight - L.Head.Height, L.Box.Handle, 0, 0, 0);
  if L.Wnd = 0 then
    RaiseException('The list on the page "' + L.Page.Caption + '" could not be created. ' + SysErrorMessage(DLLGetLastError));
  SendMessageW(L.Wnd, LVM_SETEXTENDEDLISTVIEWSTYLE, LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER, LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER);
  SendMessageW(L.Wnd, WM_SETFONT, WizardForm.Font.Handle, 0);
  // The rows are as high as the pictures in them would be. The list deletes the pictures itself. (Check boxes are pictures already.)
  if not L.Checks then SendMessageW(L.Wnd, LVM_SETIMAGELIST, 1, ImageList_Create(1, RowHeight, 0, 1, 1));
  if IsDarkInstallMode then
  begin
    SetWindowThemeOnly(L.Wnd, 'DarkMode_Explorer', 0);
    SendMessageW(L.Wnd, LVM_SETBKCOLOR, 0, ListColor);
    SendMessageW(L.Wnd, LVM_SETTEXTBKCOLOR, 0, ListColor);
    SendMessageW(L.Wnd, LVM_SETTEXTCOLOR, 0, ListTextColor);
  end;
  // Windows draws the check boxes now, for the background that the list has.
  if L.Checks then SendMessageW(L.Wnd, LVM_SETEXTENDEDLISTVIEWSTYLE, LVS_EX_CHECKBOXES, LVS_EX_CHECKBOXES);
  for I := 0 to GetArrayLength(L.Heads) - 1 do
  begin
    Column.Mask := 7;                                    // it has a format, a width and a text
    Column.Format := 0;
    if L.Widths[I] < 0 then Column.Format := 1;          // on the right
    Column.Width := ColumnWidth(L.Widths[I]);
    Column.Text := L.Heads[I];
    SendListColumn(L.Wnd, LVM_INSERTCOLUMN, I, Column);
  end;
end;

procedure ClearRows(var L: TList);
begin
  MakeListWindow(L);
  SendMessageW(L.Wnd, LVM_DELETEALLITEMS, 0, 0);
  L.Row := -1;
end;

procedure AddRow(var L: TList; const Cells: TArrayOfString);
var
  Item: TListItem;
  I, Row: Integer;
begin
  Item.Mask := 1;                                        // it has a text
  Item.Item := SendMessageW(L.Wnd, LVM_GETITEMCOUNT, 0, 0);
  Item.SubItem := 0;
  Item.Text := Cells[0];
  Row := SendListItem(L.Wnd, LVM_INSERTITEM, 0, Item);
  for I := 1 to GetArrayLength(Cells) - 1 do
  begin
    Item.SubItem := I;
    Item.Text := Cells[I];
    SendListItem(L.Wnd, LVM_SETITEMTEXT, Row, Item);
  end;
  // The last column gets what is left. That is less when the list has a scroll bar.
  SendMessageW(L.Wnd, LVM_SETCOLUMNWIDTH, GetArrayLength(L.Heads) - 1, LVSCW_AUTOSIZE_USEHEADER);
end;

procedure SetCell(const L: TList; const Row, Column: Integer; const Text: String);
var
  Item: TListItem;
begin
  Item.SubItem := Column;
  Item.Text := Text;
  SendListItem(L.Wnd, LVM_SETITEMTEXT, Row, Item);
end;

// The check box of a row: 2 is with a check mark, 1 without one, and 0 is a row that has no box.
function CheckOf(const L: TList; const Row: Integer): Integer;
begin
  Result := SendMessageW(L.Wnd, LVM_GETITEMSTATE, Row, LVIS_STATEIMAGEMASK) shr 12;
end;

procedure SetCheck(const L: TList; const Row, Check: Integer);
var
  Item: TListItem;
begin
  Item.StateMask := LVIS_STATEIMAGEMASK;
  Item.State := Check shl 12;
  SendListItem(L.Wnd, LVM_SETITEMSTATE, Row, Item);
end;

// Makes the list, which has rows already, as high as this many of them. With more rows than that it has a scroll bar.
procedure SetVisibleRows(const L: TList; const Rows: Integer);
var
  Rect: TListRect;
begin
  Rect.Left := 0;                                        // LVIR_BOUNDS: the whole row
  SendListRect(L.Wnd, LVM_GETITEMRECT, 0, Rect);
  L.Box.ClientHeight := L.Head.Height + (Rect.Bottom - Rect.Top) * Rows + ScaleY(2);
  MoveWindow(L.Wnd, 0, L.Head.Height, L.Box.ClientWidth, L.Box.ClientHeight - L.Head.Height, True);
  SendMessageW(L.Wnd, LVM_SETCOLUMNWIDTH, GetArrayLength(L.Heads) - 1, LVSCW_AUTOSIZE_USEHEADER);
end;

// The row that is chosen: 0 is the first one, and -1 none.
function SelectedRow(const L: TList): Integer;
begin
  Result := -1;
  if L.Wnd <> 0 then Result := SendMessageW(L.Wnd, LVM_GETNEXTITEM, -1, LVNI_SELECTED);
end;

procedure SelectRow(var L: TList; const Row: Integer);
var
  Item: TListItem;
begin
  Item.StateMask := LVIS_FOCUSED or LVIS_SELECTED;
  Item.State := LVIS_FOCUSED or LVIS_SELECTED;
  SendListItem(L.Wnd, LVM_SETITEMSTATE, Row, Item);
  SendMessageW(L.Wnd, LVM_ENSUREVISIBLE, Row, 0);
  L.Row := SelectedRow(L);
end;

// Has the person chosen another row? The wizard cannot be told that by a list that it did not make, so the page asks this again and
// again while it is open. The keyboard goes on to the list too when the wizard has given it to the list box around it.
function ListChanged(var L: TList): Boolean;
var
  Row: Integer;
begin
  Result := False;
  if (L.Wnd = 0) or (GetCapture <> 0) then Exit;         // not while a button of the mouse is held down
  if (GetFocus = L.Wnd) and (WizardForm.ActiveControl <> L.Box) then WizardForm.ActiveControl := L.Box;
  if L.Box.Focused then
  begin
    SetFocus(L.Wnd);
    RedrawWindow(L.Box.Handle, 0, 0, RDW_INVALIDATE or RDW_ALLCHILDREN);   // the list box can have drawn its focus over the heads
  end;

  // A click below the last row leaves none chosen. The last one stays chosen then.
  Row := SelectedRow(L);
  if (Row < 0) and (L.Row >= 0) then
  begin
    SelectRow(L, L.Row);
    Exit;
  end;
  Result := Row <> L.Row;
  L.Row := Row;
end;
