Option Explicit On
Option Strict On

Imports System.Drawing.Drawing2D
Imports System.Reflection
Imports System.Runtime.CompilerServices
Imports System.Runtime.InteropServices
Imports Microsoft.Win32

Public Enum AppThemeMode
    System = 0
    Light = 1
    Dark = 2
End Enum

''' <summary>
''' Contract-compliant palette role vocabulary per APP-STYLE.
''' </summary>
Public Class ThemePalette
    Public Property WindowBackground As Color       ' surface.window
    Public Property SurfaceRaised As Color          ' surface.raised
    Public Property SurfaceSunken As Color          ' surface.sunken
    Public Property SurfaceSelected As Color        ' surface.selected
    Public Property SurfaceAlternate As Color       ' surface.alternate
    Public Property ControlFace As Color            ' control
    Public Property ControlHover As Color           ' control.hover
    Public Property ControlPressed As Color         ' control.pressed
    Public Property Border As Color                 ' border
    Public Property TextPrimary As Color            ' text.primary
    Public Property TextMuted As Color              ' text.muted
    Public Property TextDisabled As Color           ' text.disabled
    Public Property Accent As Color                 ' accent
    Public Property AccentHover As Color            ' accent.hover
    Public Property AccentText As Color             ' accent.ink
    Public Property StatusDanger As Color           ' status.danger
    Public Property StatusDangerHover As Color
    Public Property StatusDangerText As Color
    Public Property StatusWarning As Color          ' status.warning
    Public Property StatusWarningHover As Color
    Public Property StatusWarningText As Color
    Public Property StatusSuccess As Color          ' status.success
    Public Property StatusInfo As Color             ' info
    Public Property ConsoleBackground As Color      ' console terminal
    Public Property ConsoleText As Color
End Class

''' <summary>
''' Manages application themes, dynamic palette resolution, and OS theme event listening per APP-STYLE and WINDOWS-UI.
''' </summary>
Public Class ThemeService
    Private Shared _mode As AppThemeMode = AppThemeMode.System
    Private Shared _lightPalette As ThemePalette
    Private Shared _darkPalette As ThemePalette
    Private Shared _isSubscribed As Boolean = False
    Private Shared ReadOnly _comboHooks As New ConditionalWeakTable(Of ComboBox, ComboBoxThemeHook)()

    Private Shared ReadOnly _tabHooks As New ConditionalWeakTable(Of TabControl, TabStripThemeHook)()

    Public Shared Event ThemeChanged(sender As Object, e As EventArgs)

    Shared Sub New()
        InitializePalettes()
        EnsureSystemEventHook()
    End Sub

    Public Shared Property Mode As AppThemeMode
        Get
            Return _mode
        End Get
        Set(value As AppThemeMode)
            If _mode <> value Then
                _mode = value
                RaiseEvent ThemeChanged(Nothing, EventArgs.Empty)
            End If
        End Set
    End Property

    Public Shared ReadOnly Property IsDark As Boolean
        Get
            Select Case _mode
                Case AppThemeMode.Dark
                    Return True
                Case AppThemeMode.Light
                    Return False
                Case Else
                    Return DetectWindowsDarkTheme()
            End Select
        End Get
    End Property

    Public Shared ReadOnly Property Palette As ThemePalette
        Get
            Return If(IsDark, _darkPalette, _lightPalette)
        End Get
    End Property

    Private Shared Sub InitializePalettes()
        ' Light Palette (per APP-STYLE role vocabulary)
        _lightPalette = New ThemePalette With {
            .WindowBackground = Color.FromArgb(255, 255, 255),
            .SurfaceRaised = Color.FromArgb(248, 249, 250),
            .SurfaceSunken = Color.FromArgb(240, 243, 246),
            .SurfaceSelected = Color.FromArgb(204, 228, 255),
            .SurfaceAlternate = Color.FromArgb(249, 250, 252),
            .ControlFace = Color.FromArgb(243, 244, 246),
            .ControlHover = Color.FromArgb(229, 231, 235),
            .ControlPressed = Color.FromArgb(209, 213, 219),
            .Border = Color.FromArgb(218, 222, 229),
            .TextPrimary = Color.FromArgb(27, 31, 36),
            .TextMuted = Color.FromArgb(101, 109, 118),
            .TextDisabled = Color.FromArgb(140, 149, 159),
            .Accent = Color.FromArgb(9, 105, 218),
            .AccentHover = Color.FromArgb(3, 84, 180),
            .AccentText = Color.FromArgb(255, 255, 255),
            .StatusDanger = Color.FromArgb(207, 34, 46),
            .StatusDangerHover = Color.FromArgb(164, 15, 25),
            .StatusDangerText = Color.FromArgb(255, 255, 255),
            .StatusWarning = Color.FromArgb(154, 103, 0),
            .StatusWarningHover = Color.FromArgb(124, 82, 0),
            .StatusWarningText = Color.FromArgb(255, 255, 255),
            .StatusSuccess = Color.FromArgb(31, 136, 61),
            .StatusInfo = Color.FromArgb(84, 174, 255),
            .ConsoleBackground = Color.FromArgb(30, 30, 30),
            .ConsoleText = Color.FromArgb(220, 220, 220)
        }

        ' Dark Palette (per APP-STYLE role vocabulary)
        _darkPalette = New ThemePalette With {
            .WindowBackground = Color.FromArgb(18, 21, 26),
            .SurfaceRaised = Color.FromArgb(26, 31, 38),
            .SurfaceSunken = Color.FromArgb(33, 38, 45),
            .SurfaceSelected = Color.FromArgb(41, 62, 94),
            .SurfaceAlternate = Color.FromArgb(24, 29, 36),
            .ControlFace = Color.FromArgb(33, 38, 45),
            .ControlHover = Color.FromArgb(48, 54, 61),
            .ControlPressed = Color.FromArgb(64, 72, 82),
            .Border = Color.FromArgb(48, 54, 61),
            .TextPrimary = Color.FromArgb(240, 246, 252),
            .TextMuted = Color.FromArgb(155, 164, 174),
            .TextDisabled = Color.FromArgb(134, 144, 156),
            .Accent = Color.FromArgb(31, 111, 235),
            .AccentHover = Color.FromArgb(56, 139, 253),
            .AccentText = Color.FromArgb(255, 255, 255),
            .StatusDanger = Color.FromArgb(248, 81, 73),
            .StatusDangerHover = Color.FromArgb(218, 54, 51),
            .StatusDangerText = Color.FromArgb(255, 255, 255),
            .StatusWarning = Color.FromArgb(187, 128, 9),
            .StatusWarningHover = Color.FromArgb(210, 153, 34),
            .StatusWarningText = Color.FromArgb(255, 255, 255),
            .StatusSuccess = Color.FromArgb(46, 160, 67),
            .StatusInfo = Color.FromArgb(88, 166, 255),
            .ConsoleBackground = Color.FromArgb(13, 17, 23),
            .ConsoleText = Color.FromArgb(230, 237, 243)
        }
    End Sub

    Public Shared Function DetectWindowsDarkTheme() As Boolean
        Try
            Dim val = Registry.GetValue("HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1)
            If val IsNot Nothing AndAlso TypeOf val Is Integer Then
                Return CInt(val) = 0
            End If
        Catch
        End Try
        Return False
    End Function

    Private Shared Sub EnsureSystemEventHook()
        If Not _isSubscribed Then
            Try
                AddHandler SystemEvents.UserPreferenceChanged, AddressOf OnUserPreferenceChanged
                _isSubscribed = True
            Catch
            End Try
        End If
    End Sub

    Private Shared Sub OnUserPreferenceChanged(sender As Object, e As UserPreferenceChangedEventArgs)
        If _mode = AppThemeMode.System AndAlso (e.Category = UserPreferenceCategory.General OrElse e.Category = UserPreferenceCategory.Color) Then
            RaiseEvent ThemeChanged(Nothing, EventArgs.Empty)
        End If
    End Sub

    ''' <summary>
    ''' Recursively styles a form and its child controls using the active palette.
    ''' </summary>
    Public Shared Sub ApplyTheme(targetForm As Form)
        Dim p = Palette
        targetForm.BackColor = p.WindowBackground
        targetForm.ForeColor = p.TextPrimary

        ApplyControlTheme(targetForm, p)
    End Sub

    Private Shared Sub ApplyControlTheme(parent As Control, p As ThemePalette)
        For Each ctrl As Control In parent.Controls
            If TypeOf ctrl Is TabControl Then
                Dim tab = CType(ctrl, TabControl)
                ApplyTabControlTheme(tab, p)
            ElseIf TypeOf ctrl Is TabPage Then
                Dim tp = CType(ctrl, TabPage)
                tp.UseVisualStyleBackColor = False
                tp.BackColor = p.WindowBackground
                tp.ForeColor = p.TextPrimary
            ElseIf TypeOf ctrl Is Panel AndAlso Not (TypeOf ctrl Is FlowLayoutPanel) Then
                Dim pnl = CType(ctrl, Panel)
                If pnl.Name = "pnlBanner" Then
                    ' Banner sets its own dynamic status colors in RefreshAll
                ElseIf pnl.Name.StartsWith("pnlLeftHeader") OrElse pnl.Name.StartsWith("pnlWorkersHeader") OrElse pnl.Name.StartsWith("pnlPassesHeader") OrElse pnl.Name.StartsWith("pnlTabHeader") OrElse pnl.Name.StartsWith("pnlDetachedHeader") Then
                    pnl.BackColor = p.SurfaceSunken
                    pnl.ForeColor = p.TextPrimary
                ElseIf pnl.Name = "pnlTopActions" OrElse pnl.Name = "pnlBottom" OrElse pnl.Name = "pnlSteer" Then
                    pnl.BackColor = p.SurfaceRaised
                    pnl.ForeColor = p.TextPrimary
                ElseIf TypeOf ctrl Is TableLayoutPanel OrElse pnl.Name.StartsWith("tbl") OrElse pnl.Name = "pnlContent" Then
                    pnl.BackColor = p.WindowBackground
                    pnl.ForeColor = p.TextPrimary
                Else
                    pnl.BackColor = p.SurfaceRaised
                    pnl.ForeColor = p.TextPrimary
                End If
            ElseIf TypeOf ctrl Is FlowLayoutPanel Then
                If ctrl.Name = "pnlType" Then
                    ctrl.BackColor = p.WindowBackground
                    ctrl.ForeColor = p.TextPrimary
                ElseIf ctrl.Name = "pnlButtons" Then
                    ctrl.BackColor = Color.Transparent
                    ctrl.ForeColor = p.TextPrimary
                ElseIf ctrl.Name.StartsWith("pnlLeftHeader") OrElse ctrl.Name.StartsWith("pnlDetachedHeader") Then
                    ctrl.BackColor = p.SurfaceSunken
                    ctrl.ForeColor = p.TextPrimary
                Else
                    ctrl.BackColor = p.SurfaceRaised
                    ctrl.ForeColor = p.TextPrimary
                End If
            ElseIf TypeOf ctrl Is SplitContainer Then
                Dim split = CType(ctrl, SplitContainer)
                split.BackColor = p.Border
                split.Panel1.BackColor = p.WindowBackground
                split.Panel2.BackColor = p.WindowBackground
            ElseIf TypeOf ctrl Is Splitter Then
                ctrl.BackColor = p.Border
            ElseIf TypeOf ctrl Is Button Then
                Dim btn = CType(ctrl, Button)
                ApplyButtonRank(btn, p)
            ElseIf TypeOf ctrl Is TextBox Then
                Dim txt = CType(ctrl, TextBox)
                If txt.Multiline AndAlso txt.ReadOnly AndAlso txt.Name.Contains("Console") Then
                    txt.BackColor = p.ConsoleBackground
                    txt.ForeColor = p.ConsoleText
                    ThemeScrollBars(txt)
                Else
                    txt.BackColor = If(IsDark, p.SurfaceSunken, p.WindowBackground)
                    txt.ForeColor = p.TextPrimary
                End If
            ElseIf TypeOf ctrl Is RichTextBox Then
                Dim rtb = CType(ctrl, RichTextBox)
                rtb.BackColor = p.ConsoleBackground
                rtb.ForeColor = p.ConsoleText
            ElseIf TypeOf ctrl Is ComboBox Then
                Dim cmb = CType(ctrl, ComboBox)
                ApplyComboBoxTheme(cmb, p)
            ElseIf TypeOf ctrl Is CheckBox OrElse TypeOf ctrl Is RadioButton Then
                ctrl.ForeColor = p.TextPrimary
            ElseIf TypeOf ctrl Is Label Then
                If ctrl.Name = "lblPqPath" OrElse ctrl.Name.StartsWith("lblSub") Then
                    ctrl.ForeColor = p.TextMuted
                ElseIf ctrl.Name = "lblStatus" OrElse ctrl.Name = "lblNextCandidate" OrElse ctrl.Name = "lblHealthBadge" Then
                    ' Banner labels manage their own text colors
                Else
                    ctrl.ForeColor = p.TextPrimary
                End If
            ElseIf TypeOf ctrl Is DataGridView Then
                Dim dgv = CType(ctrl, DataGridView)
                ApplyGridTheme(dgv, p)
            End If

            If ctrl.HasChildren Then
                ApplyControlTheme(ctrl, p)
            End If
        Next
    End Sub

    Private Shared Sub ApplyButtonRank(btn As Button, p As ThemePalette)
        btn.FlatStyle = FlatStyle.Flat
        btn.FlatAppearance.BorderSize = 1
        btn.FlatAppearance.BorderColor = p.Border

        ' Visual Rank mapping per BUTTONS contract
        If btn.Name = "btnStartLoop" OrElse btn.Name = "btnDraft" Then
            ' Primary Action
            btn.BackColor = p.Accent
            btn.ForeColor = p.AccentText
            btn.FlatAppearance.BorderColor = p.Accent
            btn.FlatAppearance.MouseOverBackColor = p.AccentHover
        ElseIf btn.Name = "btnKill" Then
            ' Destructive Action
            btn.BackColor = p.StatusDanger
            btn.ForeColor = p.StatusDangerText
            btn.FlatAppearance.BorderColor = p.StatusDanger
            btn.FlatAppearance.MouseOverBackColor = p.StatusDangerHover
        ElseIf btn.Name = "btnStop" Then
            ' Warning Action
            btn.BackColor = p.StatusWarning
            btn.ForeColor = p.StatusWarningText
            btn.FlatAppearance.BorderColor = p.StatusWarning
            btn.FlatAppearance.MouseOverBackColor = p.StatusWarningHover
        ElseIf btn.Name = "btnTheme" Then
            ' Banner utility button: harmonizes with dark pnlBanner across System/Dark/Light modes
            btn.BackColor = Color.Transparent
            btn.ForeColor = Color.FromArgb(225, 238, 255)
            btn.FlatAppearance.BorderSize = 1
            btn.FlatAppearance.BorderColor = Color.FromArgb(95, 115, 140)
            btn.FlatAppearance.MouseOverBackColor = Color.FromArgb(40, 255, 255, 255)
            btn.FlatAppearance.MouseDownBackColor = Color.FromArgb(70, 255, 255, 255)
        Else
            ' Ordinary / Secondary
            btn.BackColor = p.ControlFace
            btn.ForeColor = p.TextPrimary
            btn.FlatAppearance.MouseOverBackColor = p.ControlHover
            btn.FlatAppearance.MouseDownBackColor = p.ControlPressed
        End If

        ' WinForms FlatStyle.Flat ignores ForeColor when disabled and draws low-contrast embossed gray;
        ' paint disabled state explicitly with palette surface, border, and TextDisabled.
        RemoveHandler btn.Paint, AddressOf OnButtonPaint
        AddHandler btn.Paint, AddressOf OnButtonPaint
    End Sub

    Private Shared Sub OnButtonPaint(sender As Object, e As PaintEventArgs)
        Dim btn = TryCast(sender, Button)
        If btn Is Nothing OrElse btn.Enabled Then Return
        Dim p = Palette
        Dim rect = btn.ClientRectangle
        Using bgBrush As New SolidBrush(p.SurfaceSunken)
            e.Graphics.FillRectangle(bgBrush, rect)
        End Using
        If btn.FlatAppearance.BorderSize > 0 AndAlso rect.Width > 1 AndAlso rect.Height > 1 Then
            Using borderPen As New Pen(p.Border)
                e.Graphics.DrawRectangle(borderPen, 0, 0, rect.Width - 1, rect.Height - 1)
            End Using
        End If
        TextRenderer.DrawText(
            e.Graphics,
            btn.Text,
            btn.Font,
            rect,
            p.TextDisabled,
            TextFormatFlags.HorizontalCenter Or TextFormatFlags.VerticalCenter Or TextFormatFlags.SingleLine Or TextFormatFlags.EndEllipsis)
    End Sub

    Private Shared Sub ApplyComboBoxTheme(cmb As ComboBox, p As ThemePalette)
        cmb.BackColor = If(IsDark, p.SurfaceSunken, p.WindowBackground)
        cmb.ForeColor = p.TextPrimary
        cmb.FlatStyle = FlatStyle.Flat
        Dim hook As ComboBoxThemeHook = Nothing
        If Not _comboHooks.TryGetValue(cmb, hook) Then
            hook = New ComboBoxThemeHook(cmb)
            _comboHooks.Add(cmb, hook)
        End If
        hook.EnsureAttached()
        cmb.Invalidate()
    End Sub

    Public Shared Function GetComboBorderColor(p As ThemePalette, dark As Boolean, focused As Boolean, hovered As Boolean) As Color
        If focused Then Return p.Accent
        If dark Then Return If(hovered, Color.FromArgb(100, 110, 122), Color.FromArgb(72, 80, 90))
        Return If(hovered, Color.FromArgb(120, 126, 134), Color.FromArgb(171, 173, 179))
    End Function

    Private Shared Sub PaintComboBoxChrome(g As Graphics, cmb As ComboBox, hovered As Boolean)
        Dim w = cmb.Width
        Dim h = cmb.Height
        If w <= 2 OrElse h <= 2 Then Return

        Dim p = Palette
        Dim dark = IsDark

        Dim btnLeft As Integer = -1
        If cmb.IsHandleCreated Then
            Dim info As New COMBOBOXINFO()
            info.cbSize = Marshal.SizeOf(Of COMBOBOXINFO)()
            If GetComboBoxInfo(cmb.Handle, info) AndAlso info.rcButton.Left > 1 AndAlso info.rcButton.Left < w - 2 Then
                btnLeft = info.rcButton.Left
            End If
        End If
        If btnLeft < 0 Then
            Dim btnW = Math.Max(18, CInt(Math.Round(18.0 * (cmb.DeviceDpi / 96.0))))
            btnLeft = Math.Max(2, w - btnW - 1)
        End If

        Dim innerBg = If(cmb.Enabled, cmb.BackColor, p.SurfaceSunken)
        Using innerPen As New Pen(innerBg, 1.0F)
            g.DrawLine(innerPen, 1, 1, btnLeft - 1, 1)
            g.DrawLine(innerPen, 1, h - 2, btnLeft - 1, h - 2)
            g.DrawLine(innerPen, 1, 1, 1, h - 2)
        End Using

        Dim btnRect As New Rectangle(btnLeft, 1, Math.Max(1, w - 1 - btnLeft), Math.Max(1, h - 2))
        Dim btnBg = If(Not cmb.Enabled, p.SurfaceSunken, If(cmb.DroppedDown, p.ControlPressed, If(hovered, p.ControlHover, p.ControlFace)))
        Using btnBrush As New SolidBrush(btnBg)
            g.FillRectangle(btnBrush, btnRect)
        End Using

        Dim sepColor = If(dark, p.Border, Color.FromArgb(208, 213, 221))
        Using sepPen As New Pen(sepColor, 1.0F)
            g.DrawLine(sepPen, btnLeft, 1, btnLeft, h - 2)
        End Using

        Dim scale = Math.Max(1.0F, cmb.DeviceDpi / 96.0F)
        Dim cx = btnRect.Left + (btnRect.Width / 2.0F)
        Dim cy = btnRect.Top + (btnRect.Height / 2.0F)
        Dim halfW = 3.5F * scale
        Dim halfH = 1.75F * scale
        Dim arrowColor = If(cmb.Enabled, p.TextPrimary, p.TextDisabled)
        Dim prevSmooth = g.SmoothingMode
        g.SmoothingMode = SmoothingMode.AntiAlias
        Using arrowPen As New Pen(arrowColor, Math.Max(1.25F, 1.35F * scale))
            arrowPen.StartCap = LineCap.Round
            arrowPen.EndCap = LineCap.Round
            arrowPen.LineJoin = LineJoin.Round
            g.DrawLines(arrowPen, {
                New PointF(cx - halfW, cy - halfH),
                New PointF(cx, cy + halfH),
                New PointF(cx + halfW, cy - halfH)
            })
        End Using
        g.SmoothingMode = prevSmooth

        Dim borderColor = GetComboBorderColor(p, dark, cmb.Focused OrElse cmb.DroppedDown, hovered AndAlso cmb.Enabled)
        Using borderPen As New Pen(borderColor, 1.0F)
            g.DrawRectangle(borderPen, 0, 0, w - 1, h - 1)
        End Using
    End Sub

    <StructLayout(LayoutKind.Sequential)>
    Private Structure RECT
        Public Left As Integer
        Public Top As Integer
        Public Right As Integer
        Public Bottom As Integer
    End Structure

    <StructLayout(LayoutKind.Sequential)>
    Private Structure COMBOBOXINFO
        Public cbSize As Integer
        Public rcItem As RECT
        Public rcButton As RECT
        Public stateButton As Integer
        Public hwndCombo As IntPtr
        Public hwndEdit As IntPtr
        Public hwndList As IntPtr
    End Structure

    <DllImport("user32.dll")>
    Private Shared Function GetComboBoxInfo(hwndCombo As IntPtr, ByRef pcbi As COMBOBOXINFO) As Boolean
    End Function

    Private Class ComboBoxThemeHook
        Inherits NativeWindow

        Private Const WM_PAINT As Integer = &HF
        Private Const WM_PRINT As Integer = &H317
        Private Const WM_PRINTCLIENT As Integer = &H318

        Private ReadOnly _cmb As ComboBox
        Private _hovered As Boolean = False
        Private _disposed As Boolean = False

        Public Sub New(cmb As ComboBox)
            _cmb = cmb
            AddHandler _cmb.HandleCreated, AddressOf OnHandleCreated
            AddHandler _cmb.HandleDestroyed, AddressOf OnHandleDestroyed
            AddHandler _cmb.Disposed, AddressOf OnDisposed
            AddHandler _cmb.GotFocus, AddressOf OnStateChanged
            AddHandler _cmb.LostFocus, AddressOf OnStateChanged
            AddHandler _cmb.EnabledChanged, AddressOf OnStateChanged
            AddHandler _cmb.DropDown, AddressOf OnStateChanged
            AddHandler _cmb.DropDownClosed, AddressOf OnStateChanged
            AddHandler _cmb.MouseEnter, AddressOf OnMouseEnter
            AddHandler _cmb.MouseLeave, AddressOf OnMouseLeave
        End Sub

        Public Sub EnsureAttached()
            If Not _disposed AndAlso _cmb.IsHandleCreated AndAlso Me.Handle <> _cmb.Handle Then
                If Me.Handle <> IntPtr.Zero Then ReleaseHandle()
                AssignHandle(_cmb.Handle)
            End If
        End Sub

        Private Sub OnHandleCreated(sender As Object, e As EventArgs)
            EnsureAttached()
        End Sub

        Private Sub OnHandleDestroyed(sender As Object, e As EventArgs)
            If Me.Handle <> IntPtr.Zero Then ReleaseHandle()
        End Sub

        Private Sub OnStateChanged(sender As Object, e As EventArgs)
            If Not _disposed AndAlso Not _cmb.IsDisposed Then _cmb.Invalidate()
        End Sub

        Private Sub OnMouseEnter(sender As Object, e As EventArgs)
            _hovered = True
            OnStateChanged(sender, e)
        End Sub

        Private Sub OnMouseLeave(sender As Object, e As EventArgs)
            _hovered = False
            OnStateChanged(sender, e)
        End Sub

        Private Sub OnDisposed(sender As Object, e As EventArgs)
            If _disposed Then Return
            _disposed = True
            RemoveHandler _cmb.HandleCreated, AddressOf OnHandleCreated
            RemoveHandler _cmb.HandleDestroyed, AddressOf OnHandleDestroyed
            RemoveHandler _cmb.Disposed, AddressOf OnDisposed
            RemoveHandler _cmb.GotFocus, AddressOf OnStateChanged
            RemoveHandler _cmb.LostFocus, AddressOf OnStateChanged
            RemoveHandler _cmb.EnabledChanged, AddressOf OnStateChanged
            RemoveHandler _cmb.DropDown, AddressOf OnStateChanged
            RemoveHandler _cmb.DropDownClosed, AddressOf OnStateChanged
            RemoveHandler _cmb.MouseEnter, AddressOf OnMouseEnter
            RemoveHandler _cmb.MouseLeave, AddressOf OnMouseLeave
            If Me.Handle <> IntPtr.Zero Then ReleaseHandle()
        End Sub

        Protected Overrides Sub WndProc(ByRef m As Message)
            MyBase.WndProc(m)
            If _disposed OrElse _cmb.IsDisposed Then Return
            If m.Msg = WM_PAINT Then
                If _cmb.IsHandleCreated AndAlso _cmb.Width > 2 AndAlso _cmb.Height > 2 Then
                    Using g = Graphics.FromHwnd(_cmb.Handle)
                        PaintComboBoxChrome(g, _cmb, _hovered)
                    End Using
                End If
            ElseIf (m.Msg = WM_PRINT OrElse m.Msg = WM_PRINTCLIENT) AndAlso m.WParam <> IntPtr.Zero Then
                If _cmb.Width > 2 AndAlso _cmb.Height > 2 Then
                    Using g = Graphics.FromHdc(m.WParam)
                        PaintComboBoxChrome(g, _cmb, _hovered)
                    End Using
                End If
            End If
        End Sub
    End Class

    Private Shared Sub ApplyTabControlTheme(tab As TabControl, p As ThemePalette)
        tab.DrawMode = TabDrawMode.OwnerDrawFixed
        tab.Padding = New Point(10, 4)
        tab.BackColor = p.WindowBackground
        tab.ForeColor = p.TextPrimary
        For Each tp As TabPage In tab.TabPages
            tp.UseVisualStyleBackColor = False
            tp.BackColor = p.WindowBackground
            tp.ForeColor = p.TextPrimary
        Next
        RemoveHandler tab.DrawItem, AddressOf OnTabControlDrawItem
        AddHandler tab.DrawItem, AddressOf OnTabControlDrawItem
        Dim hook As TabStripThemeHook = Nothing
        If Not _tabHooks.TryGetValue(tab, hook) Then _tabHooks.Add(tab, New TabStripThemeHook(tab))
        tab.Invalidate()
    End Sub

    ''' <summary>
    ''' The system paints the tab strip, the header borders and the frame around the page light in every theme:
    ''' after it, repaint everything but the page itself.
    ''' </summary>
    Private Class TabStripThemeHook
        Inherits NativeWindow

        Private Const WM_PAINT As Integer = &HF
        Private ReadOnly _tab As TabControl

        Public Sub New(tab As TabControl)
            _tab = tab
            AddHandler _tab.HandleCreated, Sub(s, e) AssignHandle(_tab.Handle)
            AddHandler _tab.HandleDestroyed, Sub(s, e) ReleaseHandle()
            If _tab.IsHandleCreated Then AssignHandle(_tab.Handle)
        End Sub

        Protected Overrides Sub WndProc(ByRef m As Message)
            MyBase.WndProc(m)
            If m.Msg <> WM_PAINT OrElse _tab.IsDisposed OrElse _tab.SelectedTab Is Nothing Then Return
            Using g = Graphics.FromHwnd(_tab.Handle)
                Using free As New Region(_tab.ClientRectangle)
                    free.Exclude(_tab.SelectedTab.Bounds)
                    Using brush As New SolidBrush(Palette.SurfaceRaised)
                        g.FillRegion(brush, free)
                    End Using
                End Using
                For i = 0 To _tab.TabCount - 1
                    DrawTabHeader(g, _tab, i, _tab.GetTabRect(i))
                Next
            End Using
        End Sub
    End Class

    Private Shared Sub OnTabControlDrawItem(sender As Object, e As DrawItemEventArgs)
        Dim tab = TryCast(sender, TabControl)
        If tab Is Nothing OrElse e.Index < 0 OrElse e.Index >= tab.TabPages.Count Then Return
        DrawTabHeader(e.Graphics, tab, e.Index, e.Bounds)
    End Sub

    Private Shared Sub DrawTabHeader(g As Graphics, tab As TabControl, index As Integer, bounds As Rectangle)
        Dim p = Palette
        Dim isSelected = (index = tab.SelectedIndex)
        Using bgBrush As New SolidBrush(If(isSelected, p.SurfaceSunken, p.SurfaceRaised))
            g.FillRectangle(bgBrush, bounds)
        End Using
        If isSelected AndAlso bounds.Width > 0 Then
            Using accentBrush As New SolidBrush(p.Accent)
                g.FillRectangle(accentBrush, bounds.X, bounds.Bottom - 3, bounds.Width, 3)
            End Using
        End If
        TextRenderer.DrawText(
            g,
            tab.TabPages(index).Text,
            tab.Font,
            bounds,
            If(isSelected, p.TextPrimary, p.TextMuted),
            TextFormatFlags.HorizontalCenter Or TextFormatFlags.VerticalCenter Or TextFormatFlags.SingleLine Or TextFormatFlags.EndEllipsis)
    End Sub

    ' Windows draws a control's scroll bars light unless the control takes the dark Explorer theme. A grid creates a
    ' scroll bar's handle when it first shows it, so the theme is set again on every handle.
    Private Shared Sub ThemeScrollBars(ctrl As Control)
        RemoveHandler ctrl.HandleCreated, AddressOf OnScrollHandleCreated
        AddHandler ctrl.HandleCreated, AddressOf OnScrollHandleCreated
        If ctrl.IsHandleCreated Then OnScrollHandleCreated(ctrl, EventArgs.Empty)
    End Sub

    Private Shared Sub OnScrollHandleCreated(sender As Object, e As EventArgs)
        Dim ctrl = DirectCast(sender, Control)
        Dim unused = SetWindowTheme(ctrl.Handle, If(IsDark, "DarkMode_Explorer", "Explorer"), Nothing)
    End Sub

    Private Const WmSetRedraw As Integer = &HB

    <DllImport("user32.dll")>
    Private Shared Function SendMessage(hWnd As IntPtr, msg As Integer, wParam As IntPtr, lParam As IntPtr) As IntPtr
    End Function

    <DllImport("uxtheme.dll", CharSet:=CharSet.Unicode)>
    Private Shared Function SetWindowTheme(hwnd As IntPtr, subAppName As String, subIdList As String) As Integer
    End Function

    Public Shared Sub BeginControlUpdate(ctrl As Control)
        If ctrl Is Nothing OrElse ctrl.IsDisposed OrElse Not ctrl.IsHandleCreated Then Return
        Try
            SendMessage(ctrl.Handle, WmSetRedraw, IntPtr.Zero, IntPtr.Zero)
        Catch
        End Try
    End Sub

    Public Shared Sub EndControlUpdate(ctrl As Control)
        If ctrl Is Nothing OrElse ctrl.IsDisposed OrElse Not ctrl.IsHandleCreated Then Return
        Try
            SendMessage(ctrl.Handle, WmSetRedraw, New IntPtr(1), IntPtr.Zero)
            ctrl.Invalidate(True)
        Catch
        End Try
    End Sub

    Public Shared Sub EnableDoubleBuffering(ctrl As Control)
        If ctrl Is Nothing Then Return
        Try
            Dim prop = GetType(Control).GetProperty("DoubleBuffered", BindingFlags.Instance Or BindingFlags.NonPublic)
            prop?.SetValue(ctrl, True, Nothing)
        Catch
        End Try
    End Sub

    Public Shared Sub ApplyGridTheme(dgv As DataGridView, p As ThemePalette)
        EnableDoubleBuffering(dgv)
        dgv.EnableHeadersVisualStyles = False
        dgv.BackgroundColor = p.WindowBackground
        dgv.GridColor = p.Border
        dgv.BorderStyle = BorderStyle.None
        ' A system-drawn cell button stays light in the dark theme; a flat one takes the cell's colors.
        For Each buttonColumn In dgv.Columns.OfType(Of DataGridViewButtonColumn)()
            buttonColumn.FlatStyle = FlatStyle.Flat
        Next
        For Each bar In dgv.Controls.OfType(Of ScrollBar)()
            ThemeScrollBars(bar)
        Next

        ' Ordinary cell style
        dgv.DefaultCellStyle.BackColor = p.WindowBackground
        dgv.DefaultCellStyle.ForeColor = p.TextPrimary
        dgv.DefaultCellStyle.SelectionBackColor = p.SurfaceSelected
        dgv.DefaultCellStyle.SelectionForeColor = p.TextPrimary

        ' Alternate row cell style (surface.alternate)
        dgv.AlternatingRowsDefaultCellStyle.BackColor = p.SurfaceAlternate
        dgv.AlternatingRowsDefaultCellStyle.ForeColor = p.TextPrimary
        dgv.AlternatingRowsDefaultCellStyle.SelectionBackColor = p.SurfaceSelected
        dgv.AlternatingRowsDefaultCellStyle.SelectionForeColor = p.TextPrimary

        ' Column headers
        dgv.ColumnHeadersDefaultCellStyle.BackColor = p.SurfaceSunken
        dgv.ColumnHeadersDefaultCellStyle.ForeColor = p.TextPrimary
        dgv.ColumnHeadersDefaultCellStyle.SelectionBackColor = p.SurfaceSunken
        dgv.ColumnHeadersDefaultCellStyle.SelectionForeColor = p.TextPrimary
        dgv.ColumnHeadersBorderStyle = DataGridViewHeaderBorderStyle.Single
    End Sub

    Public Shared Sub ApplyMenuTheme(menu As ContextMenuStrip, p As ThemePalette)
        If menu Is Nothing Then Return
        menu.BackColor = p.SurfaceRaised
        menu.ForeColor = p.TextPrimary
        menu.Renderer = New ThemeMenuRenderer(p)
        For Each item As ToolStripItem In menu.Items
            item.ForeColor = p.TextPrimary
        Next
    End Sub

    Private Class ThemeMenuColorTable
        Inherits ProfessionalColorTable
        Private ReadOnly _p As ThemePalette

        Public Sub New(palette As ThemePalette)
            _p = palette
            UseSystemColors = False
        End Sub

        Public Overrides ReadOnly Property ToolStripDropDownBackground As Color
            Get
                Return _p.SurfaceRaised
            End Get
        End Property
        Public Overrides ReadOnly Property ImageMarginGradientBegin As Color
            Get
                Return _p.SurfaceRaised
            End Get
        End Property
        Public Overrides ReadOnly Property ImageMarginGradientMiddle As Color
            Get
                Return _p.SurfaceRaised
            End Get
        End Property
        Public Overrides ReadOnly Property ImageMarginGradientEnd As Color
            Get
                Return _p.SurfaceRaised
            End Get
        End Property
        Public Overrides ReadOnly Property MenuBorder As Color
            Get
                Return _p.Border
            End Get
        End Property
        Public Overrides ReadOnly Property MenuItemBorder As Color
            Get
                Return _p.Border
            End Get
        End Property
        Public Overrides ReadOnly Property MenuItemSelected As Color
            Get
                Return _p.ControlHover
            End Get
        End Property
        Public Overrides ReadOnly Property MenuItemSelectedGradientBegin As Color
            Get
                Return _p.ControlHover
            End Get
        End Property
        Public Overrides ReadOnly Property MenuItemSelectedGradientEnd As Color
            Get
                Return _p.ControlHover
            End Get
        End Property
        Public Overrides ReadOnly Property SeparatorDark As Color
            Get
                Return _p.Border
            End Get
        End Property
        Public Overrides ReadOnly Property SeparatorLight As Color
            Get
                Return _p.Border
            End Get
        End Property
    End Class

    Private Class ThemeMenuRenderer
        Inherits ToolStripProfessionalRenderer
        Private ReadOnly _p As ThemePalette

        Public Sub New(palette As ThemePalette)
            MyBase.New(New ThemeMenuColorTable(palette))
            _p = palette
        End Sub

        Protected Overrides Sub OnRenderItemText(e As ToolStripItemTextRenderEventArgs)
            e.TextColor = If(e.Item IsNot Nothing AndAlso Not e.Item.Enabled, _p.TextDisabled, _p.TextPrimary)
            MyBase.OnRenderItemText(e)
        End Sub
    End Class
End Class
