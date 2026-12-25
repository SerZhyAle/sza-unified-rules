Option Explicit On
Option Strict On

Imports System.Runtime.InteropServices

''' <summary>
''' Parsed representation of a configurable dictation hotkey combination.
''' </summary>
Public Structure ParsedVoiceHotkey
    Public Control As Boolean
    Public Alt As Boolean
    Public Shift As Boolean
    Public Win As Boolean
    Public Key As Keys
    Public CanonicalSpec As String
    Public Win32Modifiers As UInteger
    Public VirtualKey As UInteger
End Structure

''' <summary>
''' Outcome of applying in-app and optional global Windows dictation hotkey settings.
''' </summary>
Public Class VoiceHotkeyRegistrationResult
    Public Property Succeeded As Boolean = False
    Public Property GlobalRegistered As Boolean = False
    Public Property ConflictDetected As Boolean = False
    Public Property EffectiveSpec As String = ""
    Public Property Message As String = ""
    Public Property Win32ErrorCode As Integer = 0
End Class

''' <summary>
''' Manages the configurable in-app dictation hotkey (Ctrl+Shift+V default) and optional
''' off-by-default global Windows hotkey via Win32 RegisterHotKey / UnregisterHotKey
''' with guaranteed cleanup on dispose and plain-language conflict reporting.
''' </summary>
Public Class VoiceHotkeyManager
    Implements IDisposable

    Public Const DefaultHotkeySpec As String = "Ctrl+Shift+V"
    Public Const WmHotkey As Integer = &H312
    Public Const DefaultHotkeyId As Integer = &H5156

    Public Const ModAlt As UInteger = &H1UI
    Public Const ModControl As UInteger = &H2UI
    Public Const ModShift As UInteger = &H4UI
    Public Const ModWin As UInteger = &H8UI
    Public Const ModNoRepeat As UInteger = &H4000UI

    Public Const ErrorHotKeyAlreadyRegistered As Integer = 1409

    <DllImport("user32.dll", SetLastError:=True)>
    Private Shared Function RegisterHotKey(hWnd As IntPtr, id As Integer, fsModifiers As UInteger, vk As UInteger) As Boolean
    End Function

    <DllImport("user32.dll", SetLastError:=True)>
    Private Shared Function UnregisterHotKey(hWnd As IntPtr, id As Integer) As Boolean
    End Function

    Private NotInheritable Class HotkeyMessageWindow
        Inherits NativeWindow

        Private ReadOnly _hotkeyId As Integer
        Private ReadOnly _callback As Action

        Public Sub New(hotkeyId As Integer, callback As Action)
            _hotkeyId = hotkeyId
            _callback = callback
        End Sub

        Public Sub EnsureHandle()
            If Me.Handle <> IntPtr.Zero Then Return
            Dim cp As New CreateParams With {
                .Caption = "PQShellVoiceHotkeySink"
            }
            Me.CreateHandle(cp)
        End Sub

        Protected Overrides Sub WndProc(ByRef m As Message)
            If m.Msg = WmHotkey AndAlso m.WParam.ToInt32() = _hotkeyId Then
                _callback?.Invoke()
                Return
            End If
            MyBase.WndProc(m)
        End Sub
    End Class

    Private ReadOnly _hotkeyId As Integer
    Private _messageWindow As HotkeyMessageWindow = Nothing
    Private _activeSpec As String = DefaultHotkeySpec
    Private _isGlobalRegistered As Boolean = False
    Private _lastStatusMessage As String = ""
    Private _disposed As Boolean = False

    Public Event GlobalHotkeyPressed As EventHandler

    Public Sub New(Optional hotkeyId As Integer = DefaultHotkeyId)
        _hotkeyId = hotkeyId
    End Sub

    Public ReadOnly Property ActiveSpec As String
        Get
            Return _activeSpec
        End Get
    End Property

    Public ReadOnly Property IsGlobalRegistered As Boolean
        Get
            Return _isGlobalRegistered
        End Get
    End Property

    Public ReadOnly Property LastStatusMessage As String
        Get
            Return _lastStatusMessage
        End Get
    End Property

    ''' <summary>
    ''' Parses a '+'-delimited hotkey specification such as Ctrl+Shift+V or F9.
    ''' Requires at least one modifier unless the key is a function key (F1..F12).
    ''' </summary>
    Public Shared Function TryParseHotkeySpec(rawSpec As String, ByRef parsed As ParsedVoiceHotkey) As Boolean
        parsed = New ParsedVoiceHotkey()
        If String.IsNullOrWhiteSpace(rawSpec) Then Return False

        Dim parts = rawSpec.Trim().Split("+"c)
        Dim hasCtrl = False
        Dim hasAlt = False
        Dim hasShift = False
        Dim hasWin = False
        Dim keyToken = Keys.None
        Dim canonicalKey = ""

        For Each rawPart In parts
            Dim token = rawPart.Trim()
            If token.Length = 0 Then Return False

            Dim upper = token.ToUpperInvariant()
            Select Case upper
                Case "CTRL", "CONTROL"
                    hasCtrl = True
                Case "ALT"
                    hasAlt = True
                Case "SHIFT"
                    hasShift = True
                Case "WIN", "WINDOWS"
                    hasWin = True
                Case Else
                    If keyToken <> Keys.None Then Return False
                    If Not TryParseKeyToken(upper, keyToken, canonicalKey) Then
                        Return False
                    End If
            End Select
        Next

        If keyToken = Keys.None Then Return False
        Dim isFunctionKey = (keyToken >= Keys.F1 AndAlso keyToken <= Keys.F12)
        If Not hasCtrl AndAlso Not hasAlt AndAlso Not hasShift AndAlso Not hasWin AndAlso Not isFunctionKey Then
            Return False
        End If

        Dim ordered As New List(Of String)(5)
        Dim mods As UInteger = ModNoRepeat
        If hasCtrl Then
            ordered.Add("Ctrl")
            mods = mods Or ModControl
        End If
        If hasAlt Then
            ordered.Add("Alt")
            mods = mods Or ModAlt
        End If
        If hasShift Then
            ordered.Add("Shift")
            mods = mods Or ModShift
        End If
        If hasWin Then
            ordered.Add("Win")
            mods = mods Or ModWin
        End If
        ordered.Add(canonicalKey)

        parsed = New ParsedVoiceHotkey With {
            .Control = hasCtrl,
            .Alt = hasAlt,
            .Shift = hasShift,
            .Win = hasWin,
            .Key = keyToken,
            .CanonicalSpec = String.Join("+", ordered),
            .Win32Modifiers = mods,
            .VirtualKey = CUInt(keyToken)
        }
        Return True
    End Function

    Private Shared Function TryParseKeyToken(upper As String, ByRef keyValue As Keys, ByRef canonicalName As String) As Boolean
        keyValue = Keys.None
        canonicalName = ""
        If String.IsNullOrEmpty(upper) Then Return False

        If upper.Length = 1 Then
            Dim ch = upper(0)
            If ch >= "A"c AndAlso ch <= "Z"c Then
                keyValue = CType(AscW(ch), Keys)
                canonicalName = upper
                Return True
            End If
            If ch >= "0"c AndAlso ch <= "9"c Then
                keyValue = CType(AscW(ch), Keys)
                canonicalName = upper
                Return True
            End If
            Return False
        End If

        If upper.Length = 2 AndAlso upper(0) = "D"c AndAlso upper(1) >= "0"c AndAlso upper(1) <= "9"c Then
            keyValue = CType(AscW(upper(1)), Keys)
            canonicalName = upper(1).ToString()
            Return True
        End If

        If upper = "SPACE" Then
            keyValue = Keys.Space
            canonicalName = "Space"
            Return True
        End If

        If upper.StartsWith("F", StringComparison.Ordinal) Then
            Dim fnNum As Integer = 0
            If Integer.TryParse(upper.Substring(1), fnNum) AndAlso fnNum >= 1 AndAlso fnNum <= 12 Then
                keyValue = CType(CInt(Keys.F1) + (fnNum - 1), Keys)
                canonicalName = $"F{fnNum}"
                Return True
            End If
        End If

        Return False
    End Function

    Public Shared Function NormalizeHotkeySpec(rawSpec As String) As String
        Dim parsed As ParsedVoiceHotkey = Nothing
        If TryParseHotkeySpec(rawSpec, parsed) Then
            Return parsed.CanonicalSpec
        End If
        Return DefaultHotkeySpec
    End Function

    ''' <summary>
    ''' Checks whether a WinForms KeyDown event matches the configured in-app hotkey.
    ''' Win-modifier combinations are reserved for global registration because KeyEventArgs carries no Win flag.
    ''' </summary>
    Public Shared Function MatchesKeyDown(spec As String, e As KeyEventArgs) As Boolean
        If e Is Nothing Then Return False
        Dim parsed As ParsedVoiceHotkey = Nothing
        If Not TryParseHotkeySpec(spec, parsed) Then Return False
        If parsed.Win Then Return False
        Return e.Control = parsed.Control AndAlso
               e.Alt = parsed.Alt AndAlso
               e.Shift = parsed.Shift AndAlso
               e.KeyCode = parsed.Key
    End Function

    Public Shared Function FormatConflictMessage(spec As String, win32ErrorCode As Integer) As String
        Dim label = If(String.IsNullOrWhiteSpace(spec), DefaultHotkeySpec, spec.Trim())
        If win32ErrorCode = ErrorHotKeyAlreadyRegistered Then
            Return $"Global hotkey '{label}' is already in use by another app. Choose a different key combination in Voice Settings, or keep using the in-app hotkey inside PQShell."
        End If
        Return $"Could not register global hotkey '{label}' (Windows error {win32ErrorCode}). The in-app hotkey inside PQShell still works."
    End Function

    ''' <summary>
    ''' Applies the desired hotkey specification and optional global registration.
    ''' Always unregisters any prior global hotkey before attempting re-registration.
    ''' </summary>
    Public Function Configure(globalEnabled As Boolean, hotkeySpec As String) As VoiceHotkeyRegistrationResult
        If _disposed Then
            Return New VoiceHotkeyRegistrationResult With {
                .Succeeded = False,
                .GlobalRegistered = False,
                .EffectiveSpec = _activeSpec,
                .Message = "Voice hotkey manager is disposed."
            }
        End If

        UnregisterGlobal()

        Dim parsed As ParsedVoiceHotkey = Nothing
        If Not TryParseHotkeySpec(hotkeySpec, parsed) Then
            Dim msg = $"Invalid dictation hotkey '{If(hotkeySpec, "").Trim()}'. Use modifiers like Ctrl+Shift+V or a function key (F1..F12)."
            _lastStatusMessage = msg
            Return New VoiceHotkeyRegistrationResult With {
                .Succeeded = False,
                .GlobalRegistered = False,
                .EffectiveSpec = _activeSpec,
                .Message = msg
            }
        End If

        _activeSpec = parsed.CanonicalSpec

        If Not globalEnabled Then
            Dim msg = $"In-app dictation hotkey active ({parsed.CanonicalSpec}). Global hotkey is off."
            _lastStatusMessage = msg
            Return New VoiceHotkeyRegistrationResult With {
                .Succeeded = True,
                .GlobalRegistered = False,
                .EffectiveSpec = parsed.CanonicalSpec,
                .Message = msg
            }
        End If

        Try
            If _messageWindow Is Nothing Then
                _messageWindow = New HotkeyMessageWindow(_hotkeyId, AddressOf OnGlobalHotkeyMessage)
            End If
            _messageWindow.EnsureHandle()

            Dim ok = RegisterHotKey(_messageWindow.Handle, _hotkeyId, parsed.Win32Modifiers, parsed.VirtualKey)
            If ok Then
                _isGlobalRegistered = True
                Dim msg = $"Global dictation hotkey active ({parsed.CanonicalSpec})."
                _lastStatusMessage = msg
                Return New VoiceHotkeyRegistrationResult With {
                    .Succeeded = True,
                    .GlobalRegistered = True,
                    .EffectiveSpec = parsed.CanonicalSpec,
                    .Message = msg
                }
            End If

            Dim errCode = Marshal.GetLastWin32Error()
            Dim conflict = (errCode = ErrorHotKeyAlreadyRegistered)
            Dim conflictMsg = FormatConflictMessage(parsed.CanonicalSpec, errCode)
            _lastStatusMessage = conflictMsg
            Return New VoiceHotkeyRegistrationResult With {
                .Succeeded = False,
                .GlobalRegistered = False,
                .ConflictDetected = conflict,
                .EffectiveSpec = parsed.CanonicalSpec,
                .Win32ErrorCode = errCode,
                .Message = conflictMsg
            }
        Catch ex As Exception
            Dim msg = $"Could not register global hotkey '{parsed.CanonicalSpec}': {ex.Message}. The in-app hotkey inside PQShell still works."
            _lastStatusMessage = msg
            Return New VoiceHotkeyRegistrationResult With {
                .Succeeded = False,
                .GlobalRegistered = False,
                .EffectiveSpec = parsed.CanonicalSpec,
                .Message = msg
            }
        End Try
    End Function

    Public Sub UnregisterGlobal()
        If _isGlobalRegistered AndAlso _messageWindow IsNot Nothing AndAlso _messageWindow.Handle <> IntPtr.Zero Then
            Try
                UnregisterHotKey(_messageWindow.Handle, _hotkeyId)
            Catch
            End Try
        End If
        _isGlobalRegistered = False
    End Sub

    Private Sub OnGlobalHotkeyMessage()
        If _disposed Then Return
        RaiseEvent GlobalHotkeyPressed(Me, EventArgs.Empty)
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True
        UnregisterGlobal()
        If _messageWindow IsNot Nothing Then
            Try
                If _messageWindow.Handle <> IntPtr.Zero Then
                    _messageWindow.DestroyHandle()
                End If
            Catch
            End Try
            _messageWindow = Nothing
        End If
    End Sub
End Class
