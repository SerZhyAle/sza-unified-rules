Option Explicit On
Option Strict On

Imports System.Runtime.InteropServices

''' <summary>
''' Parsed Windows global hotkey chord combining one or more modifiers and one virtual key.
''' </summary>
Public NotInheritable Class GlobalHotkeyChord
    Public Property Modifiers As UInteger = 0UI
    Public Property Key As Keys = Keys.None
    Public Property DisplayText As String = ""
End Class

''' <summary>
''' Outcome returned when applying or toggling the optional global palette hotkey.
''' Conflicts report a non-fatal warning so in-app shortcuts keep working normally.
''' </summary>
Public NotInheritable Class GlobalHotkeyApplyResult
    Public Property Enabled As Boolean = False
    Public Property Registered As Boolean = False
    Public Property Conflict As Boolean = False
    Public Property HotkeySpec As String = GlobalHotkeyService.DefaultHotkeySpec
    Public Property Message As String = ""
End Class

''' <summary>
''' Optional Win32 RegisterHotKey / UnregisterHotKey coordinator for summoning PQShell and
''' opening the Command Palette from another application. Strictly OFF by default, uses a
''' dedicated message-only NativeWindow handle (surviving ShowInTaskbar tray toggles),
''' requires zero elevation and zero network ports, and guarantees UnregisterHotKey on
''' toggle-off, Dispose, and ApplicationExit.
''' </summary>
Public NotInheritable Class GlobalHotkeyService
    Implements IDisposable

    Public Const DefaultHotkeySpec As String = "Ctrl+Alt+P"
    Public Const WmHotkey As Integer = &H312

    Public Const ModAlt As UInteger = &H1UI
    Public Const ModControl As UInteger = &H2UI
    Public Const ModShift As UInteger = &H4UI
    Public Const ModWin As UInteger = &H8UI
    Public Const ModNoRepeat As UInteger = &H4000UI

    Public Const ErrorHotKeyAlreadyRegistered As Integer = 1409
    Public Const DefaultHotkeyId As Integer = &H5051
    Private Const SwRestore As Integer = 9

    <DllImport("user32.dll", SetLastError:=True)>
    Private Shared Function RegisterHotKey(hWnd As IntPtr, id As Integer, fsModifiers As UInteger, vk As UInteger) As Boolean
    End Function

    <DllImport("user32.dll", SetLastError:=True)>
    Private Shared Function UnregisterHotKey(hWnd As IntPtr, id As Integer) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function SetForegroundWindow(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function ShowWindowAsync(hWnd As IntPtr, nCmdShow As Integer) As Boolean
    End Function

    ''' <summary>
    ''' Dedicated NativeWindow receiving WM_HOTKEY independently of MainForm's handle so
    ''' hiding to the tray or toggling ShowInTaskbar never drops the registration.
    ''' </summary>
    Private NotInheritable Class HotkeyMessageWindow
        Inherits NativeWindow
        Implements IDisposable

        Private ReadOnly _hotkeyId As Integer
        Private ReadOnly _onHotkey As Action
        Private _disposed As Boolean = False

        Public Sub New(hotkeyId As Integer, onHotkey As Action)
            _hotkeyId = hotkeyId
            _onHotkey = onHotkey
            Dim cp As New CreateParams()
            CreateHandle(cp)
        End Sub

        Protected Overrides Sub WndProc(ByRef m As Message)
            If Not _disposed AndAlso m.Msg = WmHotkey AndAlso m.WParam.ToInt32() = _hotkeyId Then
                _onHotkey?.Invoke()
                Return
            End If
            MyBase.WndProc(m)
        End Sub

        Public Sub Dispose() Implements IDisposable.Dispose
            If _disposed Then Return
            _disposed = True
            If Handle <> IntPtr.Zero Then
                Try
                    DestroyHandle()
                Catch
                End Try
            End If
        End Sub
    End Class

    Private ReadOnly _marshalControl As Control
    Private ReadOnly _onHotkeyPressed As Action
    Private ReadOnly _hotkeyId As Integer

    Private _messageWindow As HotkeyMessageWindow = Nothing
    Private _enabled As Boolean = False
    Private _isRegistered As Boolean = False
    Private _hotkeySpec As String = DefaultHotkeySpec
    Private _lastWarning As String = ""
    Private _exitHooked As Boolean = False
    Private _disposed As Boolean = False

    Public Event HotkeyPressed As EventHandler

    Public ReadOnly Property IsEnabled As Boolean
        Get
            Return _enabled
        End Get
    End Property

    Public ReadOnly Property IsRegistered As Boolean
        Get
            Return _isRegistered
        End Get
    End Property

    Public ReadOnly Property HotkeySpec As String
        Get
            Return _hotkeySpec
        End Get
    End Property

    Public ReadOnly Property LastWarning As String
        Get
            Return _lastWarning
        End Get
    End Property

    ''' <summary>
    ''' Creates the coordinator in the disabled state without registering any system hotkey.
    ''' </summary>
    Public Sub New(
        Optional marshalControl As Control = Nothing,
        Optional onHotkeyPressed As Action = Nothing,
        Optional hotkeyId As Integer = DefaultHotkeyId)

        _marshalControl = marshalControl
        _onHotkeyPressed = onHotkeyPressed
        _hotkeyId = hotkeyId

        AddHandler Application.ApplicationExit, AddressOf OnApplicationExit
        _exitHooked = True
    End Sub

    ''' <summary>
    ''' Parses a hotkey chord such as "Ctrl+Alt+P". Requires at least one modifier and exactly one key.
    ''' </summary>
    Public Shared Function TryParseChord(spec As String, ByRef chord As GlobalHotkeyChord, ByRef errorMessage As String) As Boolean
        chord = Nothing
        errorMessage = ""

        Dim raw = If(spec, "").Trim()
        If raw.Length = 0 Then
            errorMessage = "Global hotkey chord cannot be empty."
            Return False
        End If

        Dim parts = raw.Split("+"c, StringSplitOptions.RemoveEmptyEntries)
        If parts.Length < 2 Then
            errorMessage = $"Global hotkey '{raw}' must include at least one modifier (Ctrl, Alt, Shift, or Win) and one key."
            Return False
        End If

        Dim mods As UInteger = 0UI
        Dim keyValue As Keys = Keys.None
        Dim hasKey As Boolean = False

        For Each part In parts
            Dim token = part.Trim()
            If token.Length = 0 Then Continue For

            Select Case token.ToUpperInvariant()
                Case "CTRL", "CONTROL"
                    mods = mods Or ModControl
                Case "ALT"
                    mods = mods Or ModAlt
                Case "SHIFT"
                    mods = mods Or ModShift
                Case "WIN", "WINDOWS"
                    mods = mods Or ModWin
                Case Else
                    If hasKey Then
                        errorMessage = $"Global hotkey '{raw}' names more than one primary key."
                        Return False
                    End If

                    Dim keyToken = token
                    If keyToken.Length = 1 AndAlso Char.IsDigit(keyToken(0)) Then
                        keyToken = "D" & keyToken
                    End If

                    Dim parsedKey As Keys = Keys.None
                    If Not [Enum].TryParse(Of Keys)(keyToken, ignoreCase:=True, result:=parsedKey) OrElse
                       parsedKey = Keys.None OrElse
                       IsModifierKey(parsedKey) Then
                        errorMessage = $"Global hotkey '{raw}' uses an unrecognized key '{token}'."
                        Return False
                    End If

                    keyValue = parsedKey
                    hasKey = True
            End Select
        Next

        If mods = 0UI Then
            errorMessage = $"Global hotkey '{raw}' must include at least one modifier (Ctrl, Alt, Shift, or Win)."
            Return False
        End If

        If Not hasKey Then
            errorMessage = $"Global hotkey '{raw}' is missing its primary key."
            Return False
        End If

        Dim displayParts As New List(Of String)(5)
        If (mods And ModControl) <> 0UI Then displayParts.Add("Ctrl")
        If (mods And ModAlt) <> 0UI Then displayParts.Add("Alt")
        If (mods And ModShift) <> 0UI Then displayParts.Add("Shift")
        If (mods And ModWin) <> 0UI Then displayParts.Add("Win")
        displayParts.Add(FormatKeyToken(keyValue))

        chord = New GlobalHotkeyChord With {
            .Modifiers = mods,
            .Key = keyValue,
            .DisplayText = String.Join("+", displayParts)
        }
        Return True
    End Function

    Public Shared Function NormalizeSpec(spec As String) As String
        Dim parsed As GlobalHotkeyChord = Nothing
        Dim err As String = ""
        If TryParseChord(spec, parsed, err) AndAlso parsed IsNot Nothing Then
            Return parsed.DisplayText
        End If
        Return DefaultHotkeySpec
    End Function

    Private Shared Function IsModifierKey(key As Keys) As Boolean
        Select Case key
            Case Keys.ControlKey, Keys.LControlKey, Keys.RControlKey, Keys.Control,
                 Keys.Menu, Keys.LMenu, Keys.RMenu, Keys.Alt,
                 Keys.ShiftKey, Keys.LShiftKey, Keys.RShiftKey, Keys.Shift,
                 Keys.LWin, Keys.RWin
                Return True
            Case Else
                Return False
        End Select
    End Function

    Private Shared Function FormatKeyToken(key As Keys) As String
        Dim name = key.ToString()
        If name.Length = 2 AndAlso name(0) = "D"c AndAlso Char.IsDigit(name(1)) Then
            Return name.Substring(1)
        End If
        Return name
    End Function

    ''' <summary>
    ''' Applies the desired opt-in hotkey state. Always unregisters any prior chord first.
    ''' Registration conflicts never throw and leave in-app shortcuts working.
    ''' </summary>
    Public Function Apply(enabled As Boolean, Optional spec As String = Nothing) As GlobalHotkeyApplyResult
        If _disposed Then
            Return New GlobalHotkeyApplyResult With {
                .Enabled = False,
                .Registered = False,
                .HotkeySpec = _hotkeySpec,
                .Message = "Global hotkey service is disposed."
            }
        End If

        Unregister()

        Dim candidateSpec = If(String.IsNullOrWhiteSpace(spec), _hotkeySpec, spec.Trim())
        If Not enabled Then
            _enabled = False
            _hotkeySpec = NormalizeSpec(candidateSpec)
            _lastWarning = ""
            Return New GlobalHotkeyApplyResult With {
                .Enabled = False,
                .Registered = False,
                .Conflict = False,
                .HotkeySpec = _hotkeySpec,
                .Message = "Global palette hotkey is off."
            }
        End If

        Dim chord As GlobalHotkeyChord = Nothing
        Dim parseError As String = ""
        If Not TryParseChord(candidateSpec, chord, parseError) Then
            _enabled = False
            _isRegistered = False
            _lastWarning = $"{parseError} In-app Ctrl+K still works."
            Return New GlobalHotkeyApplyResult With {
                .Enabled = False,
                .Registered = False,
                .Conflict = False,
                .HotkeySpec = _hotkeySpec,
                .Message = _lastWarning
            }
        End If

        _hotkeySpec = chord.DisplayText

        Try
            If _messageWindow Is Nothing Then
                _messageWindow = New HotkeyMessageWindow(_hotkeyId, AddressOf OnMessageWindowHotkey)
            End If

            Dim ok = RegisterHotKey(_messageWindow.Handle, _hotkeyId, chord.Modifiers Or ModNoRepeat, CUInt(CInt(chord.Key)))
            If Not ok Then
                Dim win32Err = Marshal.GetLastWin32Error()
                Dim isConflict = (win32Err = ErrorHotKeyAlreadyRegistered)
                _enabled = False
                _isRegistered = False
                _lastWarning = If(isConflict,
                    $"Could not register global hotkey '{chord.DisplayText}' because another application is already using it. In-app Ctrl+K still works.",
                    $"Could not register global hotkey '{chord.DisplayText}' (Windows error {win32Err}). In-app Ctrl+K still works.")
                Return New GlobalHotkeyApplyResult With {
                    .Enabled = False,
                    .Registered = False,
                    .Conflict = isConflict,
                    .HotkeySpec = chord.DisplayText,
                    .Message = _lastWarning
                }
            End If

            _enabled = True
            _isRegistered = True
            _lastWarning = ""
            Return New GlobalHotkeyApplyResult With {
                .Enabled = True,
                .Registered = True,
                .Conflict = False,
                .HotkeySpec = chord.DisplayText,
                .Message = $"Global palette hotkey enabled ({chord.DisplayText})."
            }
        Catch ex As Exception
            _enabled = False
            _isRegistered = False
            _lastWarning = $"Could not register global hotkey '{chord.DisplayText}': {ex.Message}. In-app Ctrl+K still works."
            Return New GlobalHotkeyApplyResult With {
                .Enabled = False,
                .Registered = False,
                .Conflict = False,
                .HotkeySpec = chord.DisplayText,
                .Message = _lastWarning
            }
        End Try
    End Function

    ''' <summary>
    ''' Releases the currently registered global hotkey if active. Safe to call repeatedly.
    ''' </summary>
    Public Sub Unregister()
        If Not _isRegistered Then Return
        Dim hwnd = If(_messageWindow IsNot Nothing, _messageWindow.Handle, IntPtr.Zero)
        If hwnd <> IntPtr.Zero Then
            Try
                UnregisterHotKey(hwnd, _hotkeyId)
            Catch
            End Try
        End If
        _isRegistered = False
    End Sub

    ''' <summary>
    ''' Restores a hidden or minimized PQShell form and attempts to bring it to the foreground.
    ''' </summary>
    Public Shared Sub SummonAndForeground(targetForm As Form)
        If targetForm Is Nothing OrElse targetForm.IsDisposed Then Return
        Try
            targetForm.ShowInTaskbar = True
            If Not targetForm.Visible Then
                targetForm.Show()
            End If
            If targetForm.WindowState = FormWindowState.Minimized Then
                targetForm.WindowState = FormWindowState.Normal
                If targetForm.IsHandleCreated Then
                    ShowWindowAsync(targetForm.Handle, SwRestore)
                End If
            End If
            targetForm.BringToFront()
            targetForm.Activate()
            If targetForm.IsHandleCreated Then
                SetForegroundWindow(targetForm.Handle)
            End If
        Catch
        End Try
    End Sub

    Private Sub OnMessageWindowHotkey()
        If _disposed Then Return
        Dim dispatch = Sub()
                           If _disposed Then Return
                           If _marshalControl IsNot Nothing AndAlso _marshalControl.IsDisposed Then Return
                           _onHotkeyPressed?.Invoke()
                           RaiseEvent HotkeyPressed(Me, EventArgs.Empty)
                       End Sub

        If _marshalControl IsNot Nothing AndAlso _marshalControl.IsHandleCreated AndAlso _marshalControl.InvokeRequired Then
            Try
                _marshalControl.BeginInvoke(dispatch)
            Catch
            End Try
        Else
            dispatch()
        End If
    End Sub

    Private Sub OnApplicationExit(sender As Object, e As EventArgs)
        Dispose()
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True

        If _exitHooked Then
            RemoveHandler Application.ApplicationExit, AddressOf OnApplicationExit
            _exitHooked = False
        End If

        Unregister()
        _enabled = False

        If _messageWindow IsNot Nothing Then
            _messageWindow.Dispose()
            _messageWindow = Nothing
        End If
    End Sub
End Class
