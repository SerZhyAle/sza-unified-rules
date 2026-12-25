Option Explicit On
Option Strict On

Imports System.ComponentModel
Imports System.Drawing.Drawing2D
Imports System.Linq
Imports System.Runtime.InteropServices

''' <summary>
''' Status color state rendered by the PQShell Windows system tray icon.
''' </summary>
Public Enum TrayIconState
    Idle = 0
    Active = 1
    PausedOrAlert = 2
    StoppedOrRedNightly = 3
End Enum

''' <summary>
''' Immutable-style snapshot of portfolio state reflected in the tray icon and tooltip.
''' </summary>
Public Class TrayStatusSnapshot
    Public Property State As TrayIconState = TrayIconState.Idle
    Public Property LiveWorkers As Integer = 0
    Public Property Paused As Boolean = False
    Public Property Stopped As Boolean = False
    Public Property StopLevel As String = ""
    Public Property RedNightlyCount As Integer = 0
    Public Property RedNightlyRepos As New List(Of String)()
    Public Property StaleNightlyCount As Integer = 0
    Public Property AlertCount As Integer = 0
    Public Property HealthActionableCount As Integer = 0
    Public Property HealthCrashCount As Integer = 0
    Public Property HealthUnrepliedReviewCount As Integer = 0
    Public Property HealthDailyWatchOverdue As Boolean = False
    Public Property HealthUnreadableCount As Integer = 0
    Public Property HealthStuckExternalCount As Integer = 0
    Public Property OpenSecondaryWindows As Integer = 0
    Public Property AutoRefreshEnabled As Boolean = True
    Public Property TooltipText As String = ""
End Class

''' <summary>
''' Callbacks connecting TrayService menu actions and double-click restore to MainForm.
''' </summary>
Public Class TrayHostCallbacks
    Public Property ShowMainWindow As Action
    Public Property OpenCommandPalette As Action
    Public Property RestoreWorkspace As Action(Of String)
    Public Property OpenNewSpec As Action
    Public Property TogglePauseResume As Action(Of Boolean)
    Public Property StopWorkers As Action
    Public Property OpenLimits As Action
    Public Property OpenHealthHub As Action
    Public Property ExitApplication As Action
    Public Property IsPauseToggleBusy As Func(Of Boolean)
    Public Property CanStopWorkers As Func(Of Boolean)
End Class

''' <summary>
''' Hosts the PQShell Windows NotifyIcon with programmatic status-colored icons, dynamic quick-actions
''' menu, extensible voice-task hook (CANONR-0935), and safe icon-handle and menu disposal.
''' </summary>
Public Class TrayService
    Implements IDisposable

    Public Const MaxTooltipLength As Integer = 63

    <DllImport("user32.dll", SetLastError:=True)>
    Private Shared Function DestroyIcon(hIcon As IntPtr) As Boolean
    End Function

    Private ReadOnly _callbacks As TrayHostCallbacks
    Private _notifyIcon As NotifyIcon
    Private _contextMenu As ContextMenuStrip
    Private _currentIcon As Icon = Nothing
    Private _currentState As TrayIconState = TrayIconState.Idle
    Private _latestSnapshot As New TrayStatusSnapshot()
    Private _boldMenuFont As Font = Nothing
    Private _disposed As Boolean = False

    ''' <summary>
    ''' Optional voice dictation callback (e.g. registered by CANONR-0935).
    ''' Dictate Voice Task appears in the tray menu only when this handler is non-Nothing.
    ''' </summary>
    Public Property DictateVoiceTaskHandler As Action = Nothing

    ''' <summary>
    ''' Optional provider for extension menu items (e.g. CANONR-0968 alert mute toggle).
    ''' </summary>
    Public Property ExtraMenuItemsProvider As Func(Of IEnumerable(Of ToolStripItem)) = Nothing

    Public Event BalloonTipClicked As EventHandler

    Public ReadOnly Property CurrentState As TrayIconState
        Get
            Return _currentState
        End Get
    End Property

    Public ReadOnly Property LatestSnapshot As TrayStatusSnapshot
        Get
            Return _latestSnapshot
        End Get
    End Property

    Public Sub New(callbacks As TrayHostCallbacks)
        If callbacks Is Nothing Then Throw New ArgumentNullException(NameOf(callbacks))
        _callbacks = callbacks

        _contextMenu = New ContextMenuStrip() With {
            .ShowImageMargin = True
        }
        AddHandler _contextMenu.Opening, AddressOf OnContextMenuOpening

        _notifyIcon = New NotifyIcon() With {
            .ContextMenuStrip = _contextMenu,
            .Visible = False
        }
        AddHandler _notifyIcon.MouseDoubleClick, AddressOf OnNotifyIconMouseDoubleClick
        AddHandler _notifyIcon.BalloonTipClicked, AddressOf OnNotifyIconBalloonTipClicked

        UpdateIconIfNeeded(TrayIconState.Idle, force:=True)
        _latestSnapshot = New TrayStatusSnapshot With {
            .State = TrayIconState.Idle,
            .TooltipText = "PQShell - Idle"
        }
        _notifyIcon.Text = _latestSnapshot.TooltipText
        ApplyTheme()
        _notifyIcon.Visible = True
    End Sub

    Public Shared Function ComputeTrayState(
        stopped As Boolean,
        paused As Boolean,
        liveWorkers As Integer,
        redNightlyCount As Integer,
        alertCount As Integer,
        Optional healthActionableCount As Integer = 0,
        Optional healthCriticalCount As Integer = 0
    ) As TrayIconState
        If stopped OrElse redNightlyCount > 0 OrElse healthCriticalCount > 0 Then Return TrayIconState.StoppedOrRedNightly
        If paused OrElse alertCount > 0 OrElse healthActionableCount > 0 Then Return TrayIconState.PausedOrAlert
        If liveWorkers > 0 Then Return TrayIconState.Active
        Return TrayIconState.Idle
    End Function

    Public Shared Function TruncateTooltip(text As String) As String
        Dim clean = If(text, "").Replace(vbCr, " ").Replace(vbLf, " ").Trim()
        If clean.Length <= MaxTooltipLength Then Return clean
        Return clean.Substring(0, MaxTooltipLength - 2).TrimEnd() & ".."
    End Function

    Public Shared Function FormatTooltipText(snapshot As TrayStatusSnapshot) As String
        If snapshot Is Nothing Then Return "PQShell - Idle"

        Dim parts As New List(Of String)()
        If snapshot.Stopped Then
            Dim levelText = If(String.IsNullOrWhiteSpace(snapshot.StopLevel), "active", snapshot.StopLevel.Trim())
            Dim baseText = $"PQShell - Stopped ({levelText})"
            If snapshot.LiveWorkers > 0 Then parts.Add($"{snapshot.LiveWorkers} draining")
            If snapshot.RedNightlyCount > 0 Then parts.Add($"{snapshot.RedNightlyCount} red nightly")
            If parts.Count > 0 Then baseText &= $", {String.Join(", ", parts)}"
            Return TruncateTooltip(baseText)
        End If

        If snapshot.RedNightlyCount > 0 Then
            Dim repoSummary As String
            If snapshot.RedNightlyRepos IsNot Nothing AndAlso snapshot.RedNightlyRepos.Count > 0 Then
                Dim shown = snapshot.RedNightlyRepos.Take(2).ToList()
                repoSummary = String.Join(", ", shown)
                If snapshot.RedNightlyRepos.Count > 2 Then
                    repoSummary &= $" +{snapshot.RedNightlyRepos.Count - 2}"
                End If
            Else
                repoSummary = $"{snapshot.RedNightlyCount}"
            End If
            Dim baseText = $"PQShell - Red nightly ({repoSummary})"
            If snapshot.LiveWorkers > 0 Then baseText &= $", {snapshot.LiveWorkers} running"
            Return TruncateTooltip(baseText)
        End If

        If snapshot.Paused Then
            If snapshot.LiveWorkers > 0 Then
                Return TruncateTooltip($"PQShell - Paused ({snapshot.LiveWorkers} worker(s) finishing)")
            End If
            Return TruncateTooltip("PQShell - Paused")
        End If

        If snapshot.AlertCount > 0 Then
            If snapshot.LiveWorkers > 0 Then
                Return TruncateTooltip($"PQShell - Alert ({snapshot.AlertCount} item(s), {snapshot.LiveWorkers} worker(s))")
            End If
            Return TruncateTooltip($"PQShell - Alert ({snapshot.AlertCount} item(s))")
        End If

        If snapshot.HealthActionableCount > 0 Then
            If snapshot.LiveWorkers > 0 Then
                Return TruncateTooltip($"PQShell - Health {snapshot.HealthActionableCount} ({snapshot.LiveWorkers} worker(s))")
            End If
            Return TruncateTooltip($"PQShell - Health: {snapshot.HealthActionableCount} actionable")
        End If

        If snapshot.LiveWorkers > 0 Then
            Return TruncateTooltip($"PQShell - Active ({snapshot.LiveWorkers} worker(s))")
        End If

        Return "PQShell - Idle"
    End Function

    Public Shared Function ShouldMinimizeToTrayOnClose(
        closeReason As CloseReason,
        explicitExitRequested As Boolean,
        liveWorkerCount As Integer,
        openSecondaryWindowCount As Integer,
        autoRefreshEnabled As Boolean
    ) As Boolean
        If explicitExitRequested Then Return False

        Select Case closeReason
            Case CloseReason.ApplicationExitCall, CloseReason.WindowsShutDown, CloseReason.TaskManagerClosing
                Return False
        End Select

        Return liveWorkerCount > 0 OrElse openSecondaryWindowCount > 0 OrElse autoRefreshEnabled
    End Function

    Public Shared Function GetStatusColor(state As TrayIconState) As Color
        Select Case state
            Case TrayIconState.Active
                Return Color.FromArgb(46, 160, 67)
            Case TrayIconState.PausedOrAlert
                Return Color.FromArgb(217, 155, 22)
            Case TrayIconState.StoppedOrRedNightly
                Return Color.FromArgb(224, 58, 50)
            Case Else
                Return Color.FromArgb(132, 142, 156)
        End Select
    End Function

    Public Shared Function CreateStatusIcon(state As TrayIconState, Optional sizePx As Integer = 32) As Icon
        Dim dimPx = Math.Max(16, Math.Min(64, sizePx))
        Dim hIcon As IntPtr = IntPtr.Zero
        Using bmp As New Bitmap(dimPx, dimPx, System.Drawing.Imaging.PixelFormat.Format32bppArgb)
            Using g = Graphics.FromImage(bmp)
                g.SmoothingMode = SmoothingMode.AntiAlias
                g.Clear(Color.Transparent)

                Dim pad = Math.Max(1.0F, CSng(dimPx) * 0.06F)
                Dim outerRect As New RectangleF(pad, pad, dimPx - pad * 2.0F, dimPx - pad * 2.0F)
                Using ringBrush As New SolidBrush(Color.FromArgb(225, 24, 28, 34))
                    g.FillEllipse(ringBrush, outerRect)
                End Using

                Dim ringThickness = Math.Max(1.5F, CSng(dimPx) * 0.08F)
                Dim fillRect As New RectangleF(
                    outerRect.X + ringThickness,
                    outerRect.Y + ringThickness,
                    outerRect.Width - ringThickness * 2.0F,
                    outerRect.Height - ringThickness * 2.0F)
                Using statusBrush As New SolidBrush(GetStatusColor(state))
                    g.FillEllipse(statusBrush, fillRect)
                End Using

                Dim cx = CSng(dimPx) / 2.0F
                Dim cy = CSng(dimPx) / 2.0F
                Using glyphBrush As New SolidBrush(Color.FromArgb(245, 255, 255, 255))
                    Select Case state
                        Case TrayIconState.Active
                            Dim r = fillRect.Width * 0.24F
                            Dim tri = New PointF() {
                                New PointF(cx - r * 0.65F, cy - r),
                                New PointF(cx - r * 0.65F, cy + r),
                                New PointF(cx + r * 0.95F, cy)
                            }
                            g.FillPolygon(glyphBrush, tri)
                        Case TrayIconState.PausedOrAlert
                            Dim barW = Math.Max(2.0F, fillRect.Width * 0.14F)
                            Dim barH = fillRect.Height * 0.44F
                            Dim gap = Math.Max(1.5F, fillRect.Width * 0.10F)
                            g.FillRectangle(glyphBrush, cx - gap / 2.0F - barW, cy - barH / 2.0F, barW, barH)
                            g.FillRectangle(glyphBrush, cx + gap / 2.0F, cy - barH / 2.0F, barW, barH)
                        Case TrayIconState.StoppedOrRedNightly
                            Dim sq = fillRect.Width * 0.36F
                            g.FillRectangle(glyphBrush, cx - sq / 2.0F, cy - sq / 2.0F, sq, sq)
                        Case Else
                            Dim innerR = fillRect.Width * 0.20F
                            Using innerPen As New Pen(Color.FromArgb(230, 255, 255, 255), Math.Max(1.5F, CSng(dimPx) * 0.08F))
                                g.DrawEllipse(innerPen, cx - innerR, cy - innerR, innerR * 2.0F, innerR * 2.0F)
                            End Using
                    End Select
                End Using
            End Using

            Try
                hIcon = bmp.GetHicon()
                Using rawIcon = Icon.FromHandle(hIcon)
                    Return DirectCast(rawIcon.Clone(), Icon)
                End Using
            Finally
                If hIcon <> IntPtr.Zero Then
                    DestroyIcon(hIcon)
                End If
            End Try
        End Using
    End Function

    Public Sub UpdateStatus(
        stopInfo As StopInfo,
        liveWorkers As Integer,
        nightly As PortfolioNightlySummary,
        alertCount As Integer,
        openSecondaryWindows As Integer,
        autoRefreshEnabled As Boolean
    )
        If _disposed OrElse _notifyIcon Is Nothing Then Return

        Dim isStopped = (stopInfo IsNot Nothing AndAlso stopInfo.Present)
        Dim isPaused = (stopInfo IsNot Nothing AndAlso stopInfo.Paused)
        Dim stopLevel = If(stopInfo IsNot Nothing AndAlso stopInfo.Present, stopInfo.Level, "")
        Dim redNightlyCount = If(nightly IsNot Nothing, nightly.RedCount, 0)
        Dim staleNightlyCount = If(nightly IsNot Nothing, nightly.StaleCount, 0)
        Dim redRepos As New List(Of String)()
        If nightly IsNot Nothing AndAlso nightly.RedRepos IsNot Nothing Then
            redRepos.AddRange(nightly.RedRepos)
        End If

        Dim safeWorkers = Math.Max(0, liveWorkers)
        Dim safeAlerts = Math.Max(0, alertCount)
        Dim prevHealthActionable = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthActionableCount, 0)
        Dim prevHealthCrash = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthCrashCount, 0)
        Dim prevHealthReviews = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthUnrepliedReviewCount, 0)
        Dim prevHealthOverdue = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthDailyWatchOverdue, False)
        Dim prevHealthUnreadable = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthUnreadableCount, 0)
        Dim prevHealthExternal = If(_latestSnapshot IsNot Nothing, _latestSnapshot.HealthStuckExternalCount, 0)
        Dim safeState = ComputeTrayState(isStopped, isPaused, safeWorkers, redNightlyCount, safeAlerts, prevHealthActionable, prevHealthCrash)

        Dim snapshot As New TrayStatusSnapshot With {
            .State = safeState,
            .LiveWorkers = safeWorkers,
            .Paused = isPaused,
            .Stopped = isStopped,
            .StopLevel = stopLevel,
            .RedNightlyCount = redNightlyCount,
            .RedNightlyRepos = redRepos,
            .StaleNightlyCount = staleNightlyCount,
            .AlertCount = safeAlerts,
            .HealthActionableCount = prevHealthActionable,
            .HealthCrashCount = prevHealthCrash,
            .HealthUnrepliedReviewCount = prevHealthReviews,
            .HealthDailyWatchOverdue = prevHealthOverdue,
            .HealthUnreadableCount = prevHealthUnreadable,
            .HealthStuckExternalCount = prevHealthExternal,
            .OpenSecondaryWindows = Math.Max(0, openSecondaryWindows),
            .AutoRefreshEnabled = autoRefreshEnabled
        }
        snapshot.TooltipText = FormatTooltipText(snapshot)
        _latestSnapshot = snapshot

        UpdateIconIfNeeded(snapshot.State, force:=False)
        If Not String.Equals(_notifyIcon.Text, snapshot.TooltipText, StringComparison.Ordinal) Then
            _notifyIcon.Text = snapshot.TooltipText
        End If
    End Sub

    ''' <summary>
    ''' Applies actionable Portfolio Health Hub badge parity (Section 7.3) to the tray icon and tooltip.
    ''' </summary>
    Public Sub UpdateHealthBadge(health As PortfolioHealthBadgeSummary)
        If _disposed OrElse _notifyIcon Is Nothing OrElse _latestSnapshot Is Nothing Then Return
        Dim safeActionable = If(health IsNot Nothing, Math.Max(0, health.PrimaryActionableCount), 0)
        Dim safeCrash = If(health IsNot Nothing, Math.Max(0, health.ActiveStoreCrashCount), 0)
        Dim safeReviews = If(health IsNot Nothing, Math.Max(0, health.ActiveUnrepliedReviewCount), 0)
        Dim safeOverdue = (health IsNot Nothing AndAlso health.IsDailyWatchOverdue)
        Dim safeUnreadable = If(health IsNot Nothing, Math.Max(0, health.UnreadableSourceCount), 0)
        Dim safeExternal = If(health IsNot Nothing, Math.Max(0, health.StuckExternalWaitCount), 0)

        _latestSnapshot.HealthActionableCount = safeActionable
        _latestSnapshot.HealthCrashCount = safeCrash
        _latestSnapshot.HealthUnrepliedReviewCount = safeReviews
        _latestSnapshot.HealthDailyWatchOverdue = safeOverdue
        _latestSnapshot.HealthUnreadableCount = safeUnreadable
        _latestSnapshot.HealthStuckExternalCount = safeExternal
        _latestSnapshot.State = ComputeTrayState(
            _latestSnapshot.Stopped,
            _latestSnapshot.Paused,
            _latestSnapshot.LiveWorkers,
            _latestSnapshot.RedNightlyCount,
            _latestSnapshot.AlertCount,
            safeActionable,
            safeCrash)
        _latestSnapshot.TooltipText = FormatTooltipText(_latestSnapshot)

        UpdateIconIfNeeded(_latestSnapshot.State, force:=False)
        If Not String.Equals(_notifyIcon.Text, _latestSnapshot.TooltipText, StringComparison.Ordinal) Then
            _notifyIcon.Text = _latestSnapshot.TooltipText
        End If
    End Sub

    Public Sub ShowBalloonTip(timeoutMs As Integer, title As String, text As String, Optional tipIcon As ToolTipIcon = ToolTipIcon.Info)
        If _disposed OrElse _notifyIcon Is Nothing Then Return
        Dim safeTitle = If(title, "").Trim()
        Dim safeText = If(text, "").Trim()
        If safeTitle.Length = 0 AndAlso safeText.Length = 0 Then Return
        Try
            _notifyIcon.ShowBalloonTip(Math.Max(1000, timeoutMs), safeTitle, safeText, tipIcon)
        Catch
        End Try
    End Sub

    Public Sub ApplyTheme()
        If _disposed OrElse _contextMenu Is Nothing Then Return
        ThemeService.ApplyMenuTheme(_contextMenu, ThemeService.Palette)
    End Sub

    Private Sub UpdateIconIfNeeded(targetState As TrayIconState, force As Boolean)
        If _disposed OrElse _notifyIcon Is Nothing Then Return
        If Not force AndAlso _currentIcon IsNot Nothing AndAlso _currentState = targetState Then Return

        Dim newIcon = CreateStatusIcon(targetState)
        Dim oldIcon = _currentIcon
        _currentIcon = newIcon
        _currentState = targetState
        _notifyIcon.Icon = newIcon
        oldIcon?.Dispose()
    End Sub

    Private Sub OnNotifyIconMouseDoubleClick(sender As Object, e As MouseEventArgs)
        If _disposed Then Return
        If e.Button = MouseButtons.Left Then
            _callbacks.ShowMainWindow?.Invoke()
        End If
    End Sub

    Private Sub OnNotifyIconBalloonTipClicked(sender As Object, e As EventArgs)
        If _disposed Then Return
        RaiseEvent BalloonTipClicked(Me, EventArgs.Empty)
    End Sub

    Private Sub OnContextMenuOpening(sender As Object, e As CancelEventArgs)
        If _disposed OrElse _contextMenu Is Nothing Then Return

        ClearAndDisposeMenuItems(_contextMenu.Items)

        If _boldMenuFont Is Nothing Then
            _boldMenuFont = New Font(_contextMenu.Font, FontStyle.Bold)
        End If

        ' 1. Show Main Window
        Dim miShow As New ToolStripMenuItem("Show Main Window") With {
            .Name = "miShowMainWindow",
            .Font = _boldMenuFont
        }
        AddHandler miShow.Click, Sub() _callbacks.ShowMainWindow?.Invoke()
        _contextMenu.Items.Add(miShow)

        ' 1b. Command Palette..
        Dim miPalette As New ToolStripMenuItem("Command Palette..") With {
            .Name = "miCommandPalette",
            .ToolTipText = "Opens the Portfolio Command Palette (Ctrl+K or Ctrl+Shift+P)"
        }
        AddHandler miPalette.Click, Sub() _callbacks.OpenCommandPalette?.Invoke()
        _contextMenu.Items.Add(miPalette)

        ' 2. Restore Workspace (dynamic submenu backed by WorkspacePresetStore from CANONR-0966)
        Dim miWorkspaces As New ToolStripMenuItem("Restore Workspace") With {
            .Name = "miRestoreWorkspace"
        }
        PopulateWorkspacesSubmenu(miWorkspaces)
        _contextMenu.Items.Add(miWorkspaces)

        _contextMenu.Items.Add(New ToolStripSeparator())

        ' 3. New Spec..
        Dim miNewSpec As New ToolStripMenuItem("New Spec..") With {
            .Name = "miNewSpec"
        }
        AddHandler miNewSpec.Click, Sub() _callbacks.OpenNewSpec?.Invoke()
        _contextMenu.Items.Add(miNewSpec)

        ' 4. Dictate Voice Task (extensibility hook for CANONR-0935; hidden unless registered)
        If DictateVoiceTaskHandler IsNot Nothing Then
            Dim voiceHandler = DictateVoiceTaskHandler
            Dim miVoice As New ToolStripMenuItem("Dictate Voice Task") With {
                .Name = "miDictateVoiceTask"
            }
            AddHandler miVoice.Click, Sub() voiceHandler.Invoke()
            _contextMenu.Items.Add(miVoice)
        End If

        _contextMenu.Items.Add(New ToolStripSeparator())

        ' 5. Pause / Resume
        Dim currentlyPaused = _latestSnapshot.Paused
        Dim pauseBusy = If(_callbacks.IsPauseToggleBusy IsNot Nothing, _callbacks.IsPauseToggleBusy.Invoke(), False)
        Dim miPauseResume As New ToolStripMenuItem(If(currentlyPaused, "Resume Workers", "Pause Workers")) With {
            .Name = "miPauseResume",
            .Enabled = Not pauseBusy
        }
        AddHandler miPauseResume.Click, Sub() _callbacks.TogglePauseResume?.Invoke(currentlyPaused)
        _contextMenu.Items.Add(miPauseResume)

        ' 6. Stop Workers
        Dim canStop = If(_callbacks.CanStopWorkers IsNot Nothing, _callbacks.CanStopWorkers.Invoke(), True)
        Dim miStop As New ToolStripMenuItem("Stop Workers") With {
            .Name = "miStopWorkers",
            .Enabled = canStop
        }
        AddHandler miStop.Click, Sub() _callbacks.StopWorkers?.Invoke()
        _contextMenu.Items.Add(miStop)

        ' 7. Open Limits
        Dim miLimits As New ToolStripMenuItem("Open Limits") With {
            .Name = "miOpenLimits"
        }
        AddHandler miLimits.Click, Sub() _callbacks.OpenLimits?.Invoke()
        _contextMenu.Items.Add(miLimits)

        ' 7b. Open Health Hub (Section 7.3 actionable count parity)
        Dim healthLabel = If(_latestSnapshot.HealthActionableCount > 0, $"Open Health Hub ({_latestSnapshot.HealthActionableCount})", "Open Health Hub")
        Dim miHealthHub As New ToolStripMenuItem(healthLabel) With {
            .Name = "miOpenHealthHub",
            .ToolTipText = "Opens the Portfolio Health Hub for nightly runs and Daily Watch alerts"
        }
        AddHandler miHealthHub.Click, Sub() _callbacks.OpenHealthHub?.Invoke()
        _contextMenu.Items.Add(miHealthHub)

        ' Optional extension items (e.g. CANONR-0968 mute toggle)
        If ExtraMenuItemsProvider IsNot Nothing Then
            Dim extras = ExtraMenuItemsProvider.Invoke()
            If extras IsNot Nothing Then
                Dim extraList = extras.Where(Function(item) item IsNot Nothing).ToList()
                If extraList.Count > 0 Then
                    _contextMenu.Items.Add(New ToolStripSeparator())
                    For Each extra In extraList
                        _contextMenu.Items.Add(extra)
                    Next
                End If
            End If
        End If

        _contextMenu.Items.Add(New ToolStripSeparator())

        ' 8. Exit
        Dim miExit As New ToolStripMenuItem("Exit") With {
            .Name = "miExit"
        }
        AddHandler miExit.Click, Sub() _callbacks.ExitApplication?.Invoke()
        _contextMenu.Items.Add(miExit)

        ThemeService.ApplyMenuTheme(_contextMenu, ThemeService.Palette)
        For Each topItem As ToolStripItem In _contextMenu.Items
            Dim topMenu = TryCast(topItem, ToolStripMenuItem)
            If topMenu IsNot Nothing AndAlso topMenu.HasDropDownItems Then
                StyleDropDownRecursive(topMenu, ThemeService.Palette, _contextMenu.Renderer)
            End If
        Next
    End Sub

    Private Sub PopulateWorkspacesSubmenu(parent As ToolStripMenuItem)
        Dim savedPresets = WorkspacePresetStore.GetSavedPresets()
        Dim starters = WorkspacePresetStore.GetStarterPresets()
        Dim lastActive = WorkspacePresetStore.LoadCatalog().LastActivePreset
        Dim savedNames As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        For Each preset In savedPresets
            If preset Is Nothing OrElse String.IsNullOrWhiteSpace(preset.Name) Then Continue For
            savedNames.Add(preset.Name)
            Dim presetName = preset.Name
            Dim item As New ToolStripMenuItem(EscapeMenuMnemonic(presetName)) With {
                .Checked = String.Equals(presetName, lastActive, StringComparison.OrdinalIgnoreCase)
            }
            AddHandler item.Click, Sub() _callbacks.RestoreWorkspace?.Invoke(presetName)
            parent.DropDownItems.Add(item)
        Next

        Dim nonOverriddenStarters = starters.Where(Function(s) s IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(s.Name) AndAlso Not savedNames.Contains(s.Name)).ToList()
        If savedPresets.Count > 0 AndAlso nonOverriddenStarters.Count > 0 Then
            parent.DropDownItems.Add(New ToolStripSeparator())
        End If

        For Each starter In nonOverriddenStarters
            Dim starterName = starter.Name
            Dim item As New ToolStripMenuItem(EscapeMenuMnemonic(starterName)) With {
                .Checked = String.Equals(starterName, lastActive, StringComparison.OrdinalIgnoreCase)
            }
            AddHandler item.Click, Sub() _callbacks.RestoreWorkspace?.Invoke(starterName)
            parent.DropDownItems.Add(item)
        Next

        If parent.DropDownItems.Count = 0 Then
            parent.Enabled = False
        End If
    End Sub

    Private Shared Sub StyleDropDownRecursive(item As ToolStripMenuItem, p As ThemePalette, renderer As ToolStripRenderer)
        If item Is Nothing OrElse p Is Nothing Then Return
        Dim dd = item.DropDown
        If dd IsNot Nothing Then
            dd.BackColor = p.SurfaceRaised
            dd.ForeColor = p.TextPrimary
            If renderer IsNot Nothing Then dd.Renderer = renderer
            For Each subItem As ToolStripItem In dd.Items
                subItem.ForeColor = p.TextPrimary
                Dim subMenu = TryCast(subItem, ToolStripMenuItem)
                If subMenu IsNot Nothing AndAlso subMenu.HasDropDownItems Then
                    StyleDropDownRecursive(subMenu, p, renderer)
                End If
            Next
        End If
    End Sub

    Private Shared Function EscapeMenuMnemonic(text As String) As String
        Return If(text, "").Replace("&", "&&")
    End Function

    Private Shared Sub ClearAndDisposeMenuItems(items As ToolStripItemCollection)
        If items Is Nothing OrElse items.Count = 0 Then Return
        Dim copy As New List(Of ToolStripItem)(items.Count)
        For Each item As ToolStripItem In items
            copy.Add(item)
        Next
        items.Clear()
        For Each item In copy
            Dim mi = TryCast(item, ToolStripMenuItem)
            If mi IsNot Nothing AndAlso mi.HasDropDownItems Then
                ClearAndDisposeMenuItems(mi.DropDownItems)
            End If
            item?.Dispose()
        Next
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True

        If _notifyIcon IsNot Nothing Then
            RemoveHandler _notifyIcon.MouseDoubleClick, AddressOf OnNotifyIconMouseDoubleClick
            RemoveHandler _notifyIcon.BalloonTipClicked, AddressOf OnNotifyIconBalloonTipClicked
            _notifyIcon.Visible = False
            _notifyIcon.Icon = Nothing
            _notifyIcon.ContextMenuStrip = Nothing
            _notifyIcon.Dispose()
            _notifyIcon = Nothing
        End If

        _currentIcon?.Dispose()
        _currentIcon = Nothing

        If _contextMenu IsNot Nothing Then
            RemoveHandler _contextMenu.Opening, AddressOf OnContextMenuOpening
            ClearAndDisposeMenuItems(_contextMenu.Items)
            _contextMenu.Dispose()
            _contextMenu = Nothing
        End If

        _boldMenuFont?.Dispose()
        _boldMenuFont = Nothing
    End Sub
End Class
