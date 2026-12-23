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
    Public Property Theme As String = "System"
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
                If data IsNot Nothing Then Return data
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
        Catch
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
        Catch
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

        Dim maxMinW = Math.Max(320, wa.Width - 32)
        Dim maxMinH = Math.Max(240, wa.Height - 32)
        If targetForm.MinimumSize.Width > maxMinW OrElse targetForm.MinimumSize.Height > maxMinH Then
            targetForm.MinimumSize = New Size(
                Math.Min(targetForm.MinimumSize.Width, maxMinW),
                Math.Min(targetForm.MinimumSize.Height, maxMinH))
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
    ''' Clamps saved bounds so the window is guaranteed to be visible on an existing screen.
    ''' </summary>
    Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As UiStateData)
        If targetForm Is Nothing OrElse data Is Nothing Then Return
        ApplyBoundsSafely(targetForm, data.WindowX, data.WindowY, data.WindowWidth, data.WindowHeight, data.WindowMaximized)
    End Sub

    Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As ProviderLimitsUiStateData)
        If targetForm Is Nothing OrElse data Is Nothing Then Return
        ApplyBoundsSafely(targetForm, data.WindowX, data.WindowY, data.WindowWidth, data.WindowHeight, data.WindowMaximized)
    End Sub

    Private Shared Sub ApplyBoundsSafely(targetForm As Form, x As Integer?, y As Integer?, width As Integer?, height As Integer?, maximized As Boolean)
        If width.HasValue AndAlso height.HasValue AndAlso x.HasValue AndAlso y.HasValue Then
            Dim savedRect As New Rectangle(x.Value, y.Value, width.Value, height.Value)
            Dim isVisibleOnAnyScreen As Boolean = False

            For Each s In Screen.AllScreens
                Dim intersection = Rectangle.Intersect(s.WorkingArea, savedRect)
                ' At least 100x100 pixels must be inside a visible screen area
                If intersection.Width >= 100 AndAlso intersection.Height >= 100 Then
                    isVisibleOnAnyScreen = True
                    Exit For
                End If
            Next

            If isVisibleOnAnyScreen Then
                targetForm.StartPosition = FormStartPosition.Manual
                targetForm.Bounds = savedRect
            Else
                ' Center on primary screen if saved position is off-screen
                targetForm.StartPosition = FormStartPosition.CenterScreen
            End If
        ElseIf Screen.PrimaryScreen IsNot Nothing Then
            Dim wa = Screen.PrimaryScreen.WorkingArea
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
