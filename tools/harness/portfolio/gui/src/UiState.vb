Option Explicit On
Option Strict On

Imports System.Text.Json.Serialization

''' <summary>
''' Represents persistent user interface layout state and preferences per APP-BEHAVIOUR Rule 9.
''' </summary>
Public Class UiStateData
    Public Property WindowX As Integer?
    Public Property WindowY As Integer?
    Public Property WindowWidth As Integer?
    Public Property WindowHeight As Integer?
    Public Property WindowMaximized As Boolean = False
    Public Property MainSplitterDistance As Integer?
    Public Property MonitorSplitterDistance As Integer?
    Public Property ConsoleHeight As Integer = 140
    Public Property ConsoleCollapsed As Boolean = False
    Public Property AutoRefresh As Boolean = True
    Public Property KeepDaemonAlive As Boolean = False
    Public Property Theme As String = "System"
    Public Property NotificationsEnabled As Boolean = True
    Public Property MuteNonCritical As Boolean = False
    Public Property QuietHoursEnabled As Boolean = False
    Public Property QuietStartHour As Integer = 22
    Public Property QuietEndHour As Integer = 8
    Public Property VoiceGlobalHotkeyEnabled As Boolean = False
    Public Property VoiceHotkeySpec As String = "Ctrl+Shift+V"
    Public Property GlobalPaletteHotkeyEnabled As Boolean = False
    Public Property GlobalPaletteHotkeySpec As String = "Ctrl+Alt+P"
End Class

Public Class ProviderLimitsUiStateData
    Public Property WindowX As Integer?
    Public Property WindowY As Integer?
    Public Property WindowWidth As Integer?
    Public Property WindowHeight As Integer?
    Public Property WindowMaximized As Boolean = False
    Public Property SplitterDistance As Integer?
    Public Property AutoRefresh As Boolean = True
    Public Property ColumnWidths As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
End Class

Public Class UiState
    Public Const MinConsoleExpandedHeight As Integer = 140
    Private Const FileName As String = "ui-state.json"
    Private Const ProviderLimitsFileName As String = "provider-limits-ui.json"

    Private Shared Function GetStatePath() As String
        Return Path.Combine(PortfolioState.PortfolioRoot, FileName)
    End Function

    Private Shared Function GetProviderLimitsStatePath() As String
        Return Path.Combine(PortfolioState.PortfolioRoot, ProviderLimitsFileName)
    End Function

    Public Shared Function Load() As UiStateData
        Dim filePath = GetStatePath()
        If File.Exists(filePath) Then
            Try
                Dim json = FileDoCli.ReadAllText(filePath)
                Dim data = JsonSerializer.Deserialize(Of UiStateData)(json)
                If data IsNot Nothing Then
                    If String.IsNullOrWhiteSpace(data.GlobalPaletteHotkeySpec) Then
                        data.GlobalPaletteHotkeySpec = GlobalHotkeyService.DefaultHotkeySpec
                    End If
                    Return data
                End If
            Catch
            End Try
        End If
        Return New UiStateData()
    End Function

    Public Shared Sub Save(data As UiStateData)
        If data Is Nothing Then Return
        Try
            Dim filePath = GetStatePath()
            Dim dir = Path.GetDirectoryName(filePath)
            If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                FileDoCli.CreateDirectory(dir, permanent:=True)
            End If
            Dim options As New JsonSerializerOptions With {.WriteIndented = True}
            Dim json = JsonSerializer.Serialize(data, options)
            FileDoCli.WriteAllText(filePath, json, replace:=True)
        Catch ex As Exception
            Diagnostics.Trace.TraceWarning("UiState.Save failed: " & ex.Message)
        End Try
    End Sub

    Public Shared Function LoadProviderLimitsState() As ProviderLimitsUiStateData
        Dim filePath = GetProviderLimitsStatePath()
        If File.Exists(filePath) Then
            Try
                Dim json = FileDoCli.ReadAllText(filePath)
                Dim data = JsonSerializer.Deserialize(Of ProviderLimitsUiStateData)(json)
                If data IsNot Nothing Then
                    If data.ColumnWidths Is Nothing Then data.ColumnWidths = New Dictionary(Of String, Integer)(StringComparer.Ordinal)
                    Return data
                End If
            Catch
            End Try
        End If
        Return New ProviderLimitsUiStateData()
    End Function

    Public Shared Sub SaveProviderLimitsState(data As ProviderLimitsUiStateData)
        If data Is Nothing Then Return
        Try
            Dim filePath = GetProviderLimitsStatePath()
            Dim dir = Path.GetDirectoryName(filePath)
            If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                FileDoCli.CreateDirectory(dir, permanent:=True)
            End If
            Dim options As New JsonSerializerOptions With {.WriteIndented = True}
            Dim json = JsonSerializer.Serialize(data, options)
            FileDoCli.WriteAllText(filePath, json, replace:=True)
        Catch ex As Exception
            Diagnostics.Trace.TraceWarning("UiState.SaveProviderLimitsState failed: " & ex.Message)
        End Try
    End Sub

    ''' <summary>
    ''' Ensures a dialog's minimum size, size, and position fit inside its owner's (or primary) screen working area.
    ''' </summary>
    Public Shared Sub ClampDialogToWorkingArea(targetForm As Form)
        If targetForm Is Nothing Then Return
        Dim scr = If(targetForm.Owner IsNot Nothing, Screen.FromControl(targetForm.Owner), Screen.PrimaryScreen)
        If scr Is Nothing Then Return
        Dim wa = scr.WorkingArea
        If wa.Width <= 0 OrElse wa.Height <= 0 Then Return

        Dim clampedMin = ClampMinimumSizeToWorkingArea(targetForm.MinimumSize, wa)
        If clampedMin <> targetForm.MinimumSize Then
            targetForm.MinimumSize = clampedMin
        End If

        Dim w = Math.Min(targetForm.Width, wa.Width)
        Dim h = Math.Min(targetForm.Height, wa.Height)
        If w <> targetForm.Width OrElse h <> targetForm.Height Then
            targetForm.Size = New Size(w, h)
            Dim x = Math.Max(wa.Left, Math.Min(targetForm.Left, wa.Right - w))
            Dim y = Math.Max(wa.Top, Math.Min(targetForm.Top, wa.Bottom - h))
            targetForm.Location = New Point(x, y)
        End If
    End Sub

    ''' <summary>
    ''' Caps a form's minimum size so it fits comfortably within the target screen working area across mixed DPI scales.
    ''' </summary>
    Public Shared Function ClampMinimumSizeToWorkingArea(currentMinSize As Size, workingArea As Rectangle) As Size
        If workingArea.Width <= 0 OrElse workingArea.Height <= 0 Then Return currentMinSize
        Dim maxMinW = Math.Min(workingArea.Width, Math.Max(320, workingArea.Width - 32))
        Dim maxMinH = Math.Min(workingArea.Height, Math.Max(240, workingArea.Height - 32))
        Dim w = If(currentMinSize.Width > 0, Math.Min(currentMinSize.Width, maxMinW), 0)
        Dim h = If(currentMinSize.Height > 0, Math.Min(currentMinSize.Height, maxMinH), 0)
        Return New Size(w, h)
    End Function

    ''' <summary>
    ''' Clamps a saved window rectangle safely inside a visible working area, respecting minimum size and centering
    ''' when the rectangle is completely off-screen (for example after a monitor disconnect).
    ''' </summary>
    Public Shared Function ClampRectToWorkingArea(savedRect As Rectangle, workingArea As Rectangle, Optional minSize As Size = Nothing) As Rectangle
        If workingArea.Width <= 0 OrElse workingArea.Height <= 0 Then Return savedRect

        Dim effMin = ClampMinimumSizeToWorkingArea(minSize, workingArea)
        Dim minW = Math.Max(0, Math.Min(effMin.Width, workingArea.Width))
        Dim minH = Math.Max(0, Math.Min(effMin.Height, workingArea.Height))
        Dim w = Math.Max(minW, Math.Min(Math.Max(1, savedRect.Width), workingArea.Width))
        Dim h = Math.Max(minH, Math.Min(Math.Max(1, savedRect.Height), workingArea.Height))

        Dim intersection = Rectangle.Intersect(workingArea, savedRect)
        Dim x As Integer
        Dim y As Integer
        If intersection.Width >= 60 AndAlso intersection.Height >= 40 Then
            x = Math.Max(workingArea.Left, Math.Min(savedRect.X, Math.Max(workingArea.Left, workingArea.Right - w)))
            y = Math.Max(workingArea.Top, Math.Min(savedRect.Y, Math.Max(workingArea.Top, workingArea.Bottom - h)))
        Else
            x = workingArea.Left + Math.Max(0, (workingArea.Width - w) \ 2)
            y = workingArea.Top + Math.Max(0, (workingArea.Height - h) \ 2)
        End If

        Return New Rectangle(x, y, w, h)
    End Function

    ''' <summary>
    ''' Chooses the target monitor by saved device name, largest visible intersection (>= 100x100), or primary screen.
    ''' </summary>
    Public Shared Function ResolveTargetScreen(savedRect As Rectangle, Optional monitorDeviceName As String = Nothing) As Screen
        Dim screens = Screen.AllScreens
        If screens Is Nothing OrElse screens.Length = 0 Then Return Screen.PrimaryScreen

        If Not String.IsNullOrWhiteSpace(monitorDeviceName) Then
            Dim targetName = monitorDeviceName.Trim()
            For Each s In screens
                If s IsNot Nothing AndAlso String.Equals(s.DeviceName, targetName, StringComparison.OrdinalIgnoreCase) Then
                    Return s
                End If
            Next
        End If

        Dim bestScreen As Screen = Nothing
        Dim bestArea As Long = -1
        If savedRect.Width > 0 AndAlso savedRect.Height > 0 Then
            For Each s In screens
                If s Is Nothing Then Continue For
                Dim inter = Rectangle.Intersect(s.WorkingArea, savedRect)
                If inter.Width >= 100 AndAlso inter.Height >= 100 Then
                    Dim area As Long = CLng(inter.Width) * CLng(inter.Height)
                    If area > bestArea Then
                        bestArea = area
                        bestScreen = s
                    End If
                End If
            Next
        End If

        If bestScreen IsNot Nothing Then Return bestScreen
        If Screen.PrimaryScreen IsNot Nothing Then Return Screen.PrimaryScreen
        Return screens(0)
    End Function

    ''' <summary>
    ''' Clamps saved bounds so the window is guaranteed to be visible on an existing screen.
    ''' </summary>
    Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As UiStateData)
        If targetForm Is Nothing OrElse data Is Nothing Then Return
        ApplyWindowBoundsSafely(targetForm, data.WindowX, data.WindowY, data.WindowWidth, data.WindowHeight, data.WindowMaximized, Nothing)
    End Sub

    Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As ProviderLimitsUiStateData)
        If targetForm Is Nothing OrElse data Is Nothing Then Return
        ApplyWindowBoundsSafely(targetForm, data.WindowX, data.WindowY, data.WindowWidth, data.WindowHeight, data.WindowMaximized, Nothing)
    End Sub

    ''' <summary>
    ''' Applies persisted per-window layout bounds safely across disconnected monitors and mixed DPI (100%-200%).
    ''' </summary>
    Public Shared Sub ApplyWindowBoundsSafely(targetForm As Form, layout As WindowLayoutData)
        If targetForm Is Nothing Then Return
        If layout Is Nothing Then
            ApplyWindowBoundsSafely(targetForm, Nothing, Nothing, Nothing, Nothing, False, Nothing)
        Else
            ApplyWindowBoundsSafely(targetForm, layout.X, layout.Y, layout.Width, layout.Height, layout.Maximized, layout.MonitorDeviceName)
        End If
    End Sub

    Public Shared Sub ApplyWindowBoundsSafely(targetForm As Form, x As Integer?, y As Integer?, width As Integer?, height As Integer?, maximized As Boolean, Optional monitorDeviceName As String = Nothing)
        If targetForm Is Nothing Then Return

        If width.HasValue AndAlso height.HasValue AndAlso x.HasValue AndAlso y.HasValue AndAlso width.Value > 0 AndAlso height.Value > 0 Then
            Dim savedRect As New Rectangle(x.Value, y.Value, width.Value, height.Value)
            Dim targetScreen = ResolveTargetScreen(savedRect, monitorDeviceName)
            If targetScreen IsNot Nothing Then
                Dim wa = targetScreen.WorkingArea
                If wa.Width > 0 AndAlso wa.Height > 0 Then
                    Dim clampedMin = ClampMinimumSizeToWorkingArea(targetForm.MinimumSize, wa)
                    If clampedMin <> targetForm.MinimumSize Then
                        targetForm.MinimumSize = clampedMin
                    End If

                    Dim clampedRect = ClampRectToWorkingArea(savedRect, wa, targetForm.MinimumSize)
                    targetForm.StartPosition = FormStartPosition.Manual
                    targetForm.Bounds = clampedRect

                    ' Re-clamp after moving in case PerMonitorV2 DPI scaling adjusted MinimumSize or Bounds.
                    Dim currentScreen = If(Screen.FromControl(targetForm), targetScreen)
                    If currentScreen IsNot Nothing AndAlso currentScreen.WorkingArea.Width > 0 AndAlso currentScreen.WorkingArea.Height > 0 Then
                        Dim postWa = currentScreen.WorkingArea
                        Dim postMin = ClampMinimumSizeToWorkingArea(targetForm.MinimumSize, postWa)
                        If postMin <> targetForm.MinimumSize Then
                            targetForm.MinimumSize = postMin
                        End If
                        Dim postRect = ClampRectToWorkingArea(targetForm.Bounds, postWa, targetForm.MinimumSize)
                        If postRect <> targetForm.Bounds Then
                            targetForm.Bounds = postRect
                        End If
                    End If
                End If
            End If
        ElseIf Screen.PrimaryScreen IsNot Nothing Then
            Dim wa = Screen.PrimaryScreen.WorkingArea
            If wa.Width > 0 AndAlso wa.Height > 0 Then
                Dim clampedMin = ClampMinimumSizeToWorkingArea(targetForm.MinimumSize, wa)
                If clampedMin <> targetForm.MinimumSize Then
                    targetForm.MinimumSize = clampedMin
                End If
            End If
            Dim w = Math.Min(targetForm.Width, wa.Width)
            Dim h = Math.Min(targetForm.Height, wa.Height)
            If w <> targetForm.Width OrElse h <> targetForm.Height Then
                targetForm.Size = New Size(w, h)
            End If
        End If

        If maximized Then
            targetForm.WindowState = FormWindowState.Maximized
        End If
    End Sub
End Class
