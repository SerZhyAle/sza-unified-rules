Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Threading

''' <summary>
''' Separate modeless window showing subscription plans, quota pools, active limit holds, reset countdowns,
''' cached Claude weekly usage, active workers, and 24h activity for all providers.
''' </summary>
Public Class FormProviderLimits
    Inherits Form
    Implements IManagedWindowLayout

    Private pnlHeader As Panel
    Private lblSummary As Label
    Private lblStatusBadge As Label
    Private splitContent As SplitContainer
    Private dgvProviders As DataGridView
    Private pnlDetailsHeader As Panel
    Private lblDetailsTitle As Label
    Private txtDetails As TextBox
    Private pnlBottom As Panel
    Private pnlButtons As FlowLayoutPanel
    Private btnRefresh As Button
    Private btnClearLimit As Button
    Private btnCheckClaude As Button
    Private btnProviders As Button
    Private chkAutoRefresh As CheckBox
    Private lblActionStatus As Label
    Private btnClose As Button

    Private _savedState As ProviderLimitsUiStateData = Nothing
    Private _restoredSplitterDistance As Integer? = Nothing
    Private _snapshot As New ProviderLimitsSnapshot()
    Private _lastAgentsJson As String = ""
    Private _isCliLoading As Boolean = False
    Private _boldFont As Font = Nothing
    Private _actionTone As String = "muted"
    Private _badgeTone As String = "muted"
    Private _daemonClient As DaemonClient = Nothing
    Private _daemonEventsSubscribed As Boolean = False
    Private _daemonPullQueued As Integer = 0
    Private _lastRenderedLimitsSig As String = ""
    Private _lastDetailsText As String = ""

    Public Event ProvidersChanged As EventHandler
    Public Property OpenProvidersCallback As Action = Nothing

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Subscriptions & Limits"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(980, 620)
        Me.MinimumSize = New Size(720, 440)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True
        Me.Font = New Font("Segoe UI", 9.0F)

        pnlHeader = New Panel With {
            .Name = "pnlHeader",
            .Dock = DockStyle.Top,
            .Height = 44,
            .Padding = New Padding(12, 6, 12, 6)
        }

        lblSummary = New Label With {
            .Name = "lblSummary",
            .Dock = DockStyle.Fill,
            .AutoSize = False,
            .AutoEllipsis = True,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.5F),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Text = "Reading provider states.."
        }

        lblStatusBadge = New Label With {
            .Name = "lblStatusBadge",
            .Dock = DockStyle.Right,
            .Width = 240,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleRight,
            .Text = "● Loading.."
        }

        pnlHeader.Controls.Add(lblSummary)
        pnlHeader.Controls.Add(lblStatusBadge)

        splitContent = New SplitContainer With {
            .Name = "splitContent",
            .Orientation = Orientation.Horizontal,
            .Dock = DockStyle.Fill,
            .SplitterWidth = 5
        }

        dgvProviders = New DataGridView With {
            .Name = "dgvProviders",
            .Dock = DockStyle.Fill,
            .ReadOnly = True,
            .AllowUserToAddRows = False,
            .AllowUserToDeleteRows = False,
            .AllowUserToResizeColumns = True,
            .AllowUserToResizeRows = False,
            .RowHeadersVisible = False,
            .SelectionMode = DataGridViewSelectionMode.FullRowSelect,
            .MultiSelect = False,
            .AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.None,
            .BorderStyle = BorderStyle.None,
            .AccessibleName = "Provider subscriptions and limits"
        }
        ConfigureColumns()
        ThemeService.EnableDoubleBuffering(dgvProviders)
        AddHandler dgvProviders.SelectionChanged, AddressOf DgvProviders_SelectionChanged

        pnlDetailsHeader = New Panel With {
            .Name = "pnlLeftHeaderDetails",
            .Dock = DockStyle.Top,
            .Height = 28,
            .Padding = New Padding(10, 4, 10, 4)
        }

        lblDetailsTitle = New Label With {
            .Name = "lblDetailsTitle",
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Text = "Selected provider details"
        }
        pnlDetailsHeader.Controls.Add(lblDetailsTitle)

        txtDetails = New TextBox With {
            .Name = "txtDetails",
            .Dock = DockStyle.Fill,
            .Multiline = True,
            .ReadOnly = True,
            .ScrollBars = ScrollBars.Vertical,
            .WordWrap = True,
            .BorderStyle = BorderStyle.None,
            .Font = New Font("Consolas", 9.5F),
            .AccessibleName = "Selected provider details"
        }

        splitContent.Panel1.Controls.Add(dgvProviders)
        splitContent.Panel2.Controls.Add(txtDetails)
        splitContent.Panel2.Controls.Add(pnlDetailsHeader)

        pnlBottom = New Panel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .Size = New Size(Me.ClientSize.Width, 48),
            .Padding = New Padding(12, 8, 12, 8)
        }
        pnlBottom.SuspendLayout()

        pnlButtons = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Left,
            .FlowDirection = FlowDirection.LeftToRight,
            .WrapContents = False,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }
        pnlButtons.SuspendLayout()

        btnRefresh = New Button With {
            .Name = "btnRefresh",
            .Text = "↻ &Refresh",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(96, 32),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Refresh provider states",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRefresh.Click, Sub() RequestRefresh()

        btnClearLimit = New Button With {
            .Name = "btnClearLimit",
            .Text = "Clear &limit",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(96, 32),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .Enabled = False,
            .AccessibleName = "Clear the usage limit hold for the selected provider",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClearLimit.Click, AddressOf BtnClearLimit_Click

        btnCheckClaude = New Button With {
            .Name = "btnCheckClaude",
            .Text = "Check Claude &week",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(134, 32),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Check Claude weekly subscription quota now",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCheckClaude.Click, AddressOf BtnCheckClaude_Click

        btnProviders = New Button With {
            .Name = "btnProviders",
            .Text = "Pro&viders..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 32),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Open provider order dialog",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnProviders.Click, AddressOf BtnProviders_Click

        chkAutoRefresh = New CheckBox With {
            .Name = "chkAutoRefresh",
            .Text = "Live updates",
            .AutoSize = True,
            .Checked = True,
            .Margin = New Padding(8, 6, 0, 0),
            .AccessibleName = "Apply live provider updates pushed by the background daemon"
        }
        AddHandler chkAutoRefresh.CheckedChanged, AddressOf ChkAutoRefresh_CheckedChanged

        pnlButtons.Controls.AddRange({btnRefresh, btnClearLimit, btnCheckClaude, btnProviders, chkAutoRefresh})

        lblActionStatus = New Label With {
            .Name = "lblSubActionStatus",
            .Dock = DockStyle.Fill,
            .AutoSize = False,
            .AutoEllipsis = True,
            .UseMnemonic = False,
            .TabStop = False,
            .Padding = New Padding(12, 0, 12, 0),
            .TextAlign = ContentAlignment.MiddleLeft,
            .AccessibleName = "Action status"
        }

        btnClose = New Button With {
            .Name = "btnClose",
            .Text = "Close",
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(88, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Close window",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, Sub() Me.Close()

        ' WinForms docks from the back of Controls forward: btnClose (Right), pnlButtons (Left), lblActionStatus (Fill).
        pnlBottom.Controls.AddRange({lblActionStatus, pnlButtons, btnClose})

        Me.Controls.Add(splitContent)
        Me.Controls.Add(pnlBottom)
        Me.Controls.Add(pnlHeader)

        Me.CancelButton = btnClose

        pnlBottom.TabIndex = 0
        btnRefresh.TabIndex = 0
        btnClearLimit.TabIndex = 1
        btnCheckClaude.TabIndex = 2
        btnProviders.TabIndex = 3
        chkAutoRefresh.TabIndex = 4
        btnClose.TabIndex = 5
        splitContent.TabIndex = 1
        dgvProviders.TabIndex = 0
        txtDetails.TabIndex = 1

        pnlButtons.ResumeLayout(False)
        pnlButtons.PerformLayout()
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub ConfigureColumns()
        dgvProviders.Columns.Clear()
        AddColumn("colOrder", "#", 40, "Position in active provider order")
        AddColumn("colProvider", "Provider", 175, "Provider name")
        AddColumn("colPool", "Pool", 105, "Quota pool / agent record")
        AddColumn("colPlan", "Plan", 95, "Billing type or subscription tier")
        AddColumn("colStatus", "Status", 115, "Current availability state")
        AddColumn("colLimit", "Limit / Quota", 165, "Active limit hold, weekly usage, or reserve")
        AddColumn("colReset", "Resets / Next check", 165, "Estimated reset time or next probe time")
        AddColumn("colWorkers", "Workers", 68, "Live worker passes over max parallel slots")
        AddColumn("colActivity", "Last 24h", 115, "Passes, limit hits, and estimated cost in the last 24 hours")
    End Sub

    Private Sub AddColumn(name As String, header As String, width As Integer, tip As String)
        dgvProviders.Columns.Add(name, header)
        Dim col = dgvProviders.Columns(name)
        col.Width = dgvProviders.LogicalToDeviceUnits(width)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
        col.MinimumWidth = dgvProviders.LogicalToDeviceUnits(32)
        col.ToolTipText = tip
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        _boldFont = New Font(dgvProviders.Font, FontStyle.Bold)
        _savedState = UiState.LoadProviderLimitsState()

        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindProviderLimits) Then
            UiState.ApplyBoundsSafely(Me, _savedState)
            chkAutoRefresh.Checked = _savedState.AutoRefresh

            If _savedState.ColumnWidths IsNot Nothing Then
                For Each kv In _savedState.ColumnWidths
                    If dgvProviders.Columns.Contains(kv.Key) AndAlso kv.Value >= 28 Then
                        dgvProviders.Columns(kv.Key).Width = kv.Value
                    End If
                Next
            End If
            _restoredSplitterDistance = _savedState.SplitterDistance
            ApplySplitterDistance(_restoredSplitterDistance)
        End If
    End Sub

    Public Sub ApplyWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.ApplyWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.ApplyGridColumns(layout, dgvProviders, "dgvProviders", 28)

        Dim savedSplit As Integer = 0
        If layout.SplitterDistances IsNot Nothing AndAlso layout.SplitterDistances.TryGetValue("splitContent", savedSplit) AndAlso savedSplit > 0 Then
            _restoredSplitterDistance = savedSplit
            ApplySplitterDistance(_restoredSplitterDistance)
        End If

        Dim autoText As String = ""
        If layout.ActiveFilters IsNot Nothing AndAlso layout.ActiveFilters.TryGetValue("autoRefresh", autoText) Then
            Dim autoVal As Boolean
            If Boolean.TryParse(autoText, autoVal) Then
                chkAutoRefresh.Checked = autoVal
            End If
        End If
    End Sub

    Public Sub CaptureWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.CaptureWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.CaptureSplitter(layout, splitContent, "splitContent")
        WindowLayoutStore.CaptureGridColumns(layout, dgvProviders, "dgvProviders")
        If layout.ActiveFilters Is Nothing Then
            layout.ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        End If
        layout.ActiveFilters("autoRefresh") = If(chkAutoRefresh.Checked, "true", "false")
    End Sub

    Public Sub AttachDaemonClient(client As DaemonClient)
        If Object.ReferenceEquals(_daemonClient, client) Then Return
        UnsubscribeDaemonEvents()
        _daemonClient = client
        If _daemonClient IsNot Nothing AndAlso Me.IsHandleCreated AndAlso Not IsDisposed Then
            SubscribeDaemonEvents()
        End If
        If _daemonClient IsNot Nothing AndAlso _daemonClient.LastSnapshot IsNot Nothing AndAlso _daemonClient.LastSnapshot.ProviderLimits IsNot Nothing Then
            ApplyDaemonProviderLimits(_daemonClient.LastSnapshot.ProviderLimits)
        End If
    End Sub

    Private Sub SubscribeDaemonEvents()
        If _daemonClient Is Nothing OrElse _daemonEventsSubscribed Then Return
        AddHandler _daemonClient.SnapshotReceived, AddressOf OnDaemonSnapshotReceived
        AddHandler _daemonClient.DeltaReceived, AddressOf OnDaemonDeltaReceived
        _daemonEventsSubscribed = True
    End Sub

    Private Sub UnsubscribeDaemonEvents()
        If _daemonClient Is Nothing OrElse Not _daemonEventsSubscribed Then Return
        RemoveHandler _daemonClient.SnapshotReceived, AddressOf OnDaemonSnapshotReceived
        RemoveHandler _daemonClient.DeltaReceived, AddressOf OnDaemonDeltaReceived
        _daemonEventsSubscribed = False
    End Sub

    Private Sub OnDaemonSnapshotReceived(sender As Object, e As DaemonSnapshotEventArgs)
        If e Is Nothing OrElse e.Snapshot Is Nothing OrElse e.Snapshot.ProviderLimits Is Nothing OrElse IsDisposed Then Return
        If Not chkAutoRefresh.Checked Then Return
        ApplyDaemonProviderLimits(e.Snapshot.ProviderLimits)
    End Sub

    Private Sub OnDaemonDeltaReceived(sender As Object, e As DaemonDeltaEventArgs)
        ' MainForm coalesces daemon deltas and pulls a single shared snapshot raised via SnapshotReceived.
        ' Avoid spawning a competing 60 ms snapshot pull here, which doubled full-snapshot churn and UI redraws.
    End Sub

    Private Sub ScheduleDaemonSnapshotPull()
        Dim client = _daemonClient
        If client Is Nothing OrElse Not client.IsConnected OrElse IsDisposed Then Return
        If Interlocked.CompareExchange(_daemonPullQueued, 1, 0) <> 0 Then Return
        Dim ignored = Task.Run(Async Function() As Task
                                   Try
                                       Await Task.Delay(60).ConfigureAwait(False)
                                       If _daemonClient Is Nothing OrElse Not _daemonClient.IsConnected Then Return
                                       Dim snap = Await _daemonClient.RequestSnapshotAsync(refresh:=False).ConfigureAwait(False)
                                       If IsDisposed Then Return
                                       If snap IsNot Nothing AndAlso snap.ProviderLimits IsNot Nothing Then
                                           ApplyDaemonProviderLimits(snap.ProviderLimits)
                                       End If
                                   Catch
                                   Finally
                                       Interlocked.Exchange(_daemonPullQueued, 0)
                                   End Try
                               End Function)
    End Sub

    Public Sub ApplyDaemonProviderLimits(pushed As ProviderLimitsSnapshot)
        If pushed Is Nothing OrElse IsDisposed Then Return
        Dim apply = Sub()
                        If IsDisposed Then Return
                        Dim snap = pushed
                        If _lastAgentsJson <> "" Then
                            Try
                                snap = PortfolioState.MergeProviderAgentsJson(pushed.Clone(), _lastAgentsJson)
                            Catch
                            End Try
                        End If
                        _snapshot = snap
                        RenderSnapshot()
                    End Sub
        If Me.IsHandleCreated AndAlso Me.InvokeRequired Then
            Try
                Me.BeginInvoke(apply)
            Catch
            End Try
        Else
            apply()
        End If
    End Sub

    Protected Overrides Async Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ApplySplitterDistance(_restoredSplitterDistance)
        ThemeService.ApplyTheme(Me)
        ApplyDynamicColors()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        SubscribeDaemonEvents()
        If _daemonClient IsNot Nothing AndAlso _daemonClient.LastSnapshot IsNot Nothing AndAlso _daemonClient.LastSnapshot.ProviderLimits IsNot Nothing Then
            ApplyDaemonProviderLimits(_daemonClient.LastSnapshot.ProviderLimits)
        Else
            RefreshLocal()
        End If
        Await RefreshCliAsync()
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            RequestRefresh()
            e.Handled = True
        End If
    End Sub

    Protected Overrides Sub OnFormClosing(e As FormClosingEventArgs)
        Dim state As New ProviderLimitsUiStateData With {
            .WindowX = If(WindowState = FormWindowState.Normal, Me.Location.X, Me.RestoreBounds.Location.X),
            .WindowY = If(WindowState = FormWindowState.Normal, Me.Location.Y, Me.RestoreBounds.Location.Y),
            .WindowWidth = If(WindowState = FormWindowState.Normal, Me.Width, Me.RestoreBounds.Width),
            .WindowHeight = If(WindowState = FormWindowState.Normal, Me.Height, Me.RestoreBounds.Height),
            .WindowMaximized = (Me.WindowState = FormWindowState.Maximized),
            .SplitterDistance = splitContent.SplitterDistance,
            .AutoRefresh = chkAutoRefresh.Checked,
            .ColumnWidths = New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        }
        For Each col As DataGridViewColumn In dgvProviders.Columns
            state.ColumnWidths(col.Name) = col.Width
        Next
        UiState.SaveProviderLimitsState(state)
        MyBase.OnFormClosing(e)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        UnsubscribeDaemonEvents()
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        If _boldFont IsNot Nothing Then
            _boldFont.Dispose()
            _boldFont = Nothing
        End If
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyDynamicColors()
        RenderSnapshot()
    End Sub

    Private Sub ApplySplitterDistance(saved As Integer?)
        Try
            If splitContent.Height <= 160 Then Return
            Dim minTop = Math.Min(LogicalToDeviceUnits(140), Math.Max(80, splitContent.Height \ 3))
            Dim minBot = Math.Min(LogicalToDeviceUnits(120), Math.Max(70, splitContent.Height \ 3))
            splitContent.Panel1MinSize = minTop
            splitContent.Panel2MinSize = minBot
            Dim maxDist = Math.Max(minTop, splitContent.Height - splitContent.SplitterWidth - minBot)
            Dim defaultDist = CInt(Math.Round(splitContent.Height * 0.62))
            Dim desired = If(saved.HasValue, saved.Value, defaultDist)
            splitContent.SplitterDistance = Math.Max(minTop, Math.Min(maxDist, desired))
        Catch
        End Try
    End Sub

    Private Sub ApplyDynamicColors()
        Dim p = ThemeService.Palette
        lblSummary.ForeColor = p.TextPrimary
        lblStatusBadge.ForeColor = ToneToColor(_badgeTone, p)
        lblActionStatus.ForeColor = ToneToColor(_actionTone, p)
    End Sub

    Private Shared Function ToneToColor(tone As String, p As ThemePalette) As Color
        Select Case tone
            Case "success" : Return p.StatusSuccess
            Case "warning" : Return p.StatusWarning
            Case "danger" : Return p.StatusDanger
            Case "info" : Return p.Accent
            Case Else : Return p.TextMuted
        End Select
    End Function

    Public Shared Function ClassifyPoolState(pool As ProviderPoolStatus) As (Label As String, Tone As String)
        If pool Is Nothing Then Return ("Unknown", "muted")
        If pool.CliFound.HasValue AndAlso Not pool.CliFound.Value Then Return ("CLI missing", "danger")
        If pool.Stopped Then
            Dim lvl = If(pool.StopLevel <> "", $" ({pool.StopLevel})", "")
            Return ($"Stopped{lvl}", "warning")
        End If
        If pool.Held Then Return ("Limit reached", "warning")
        If pool.ReserveBlocked Then Return ("Owner reserve", "warning")
        If pool.OrderPosition <= 0 Then Return ("Off", "muted")
        If pool.LiveWorkers > 0 Then Return ("Busy", "info")
        Return ("Ready", "success")
    End Function

    Public Shared Function FormatPoolDetails(pool As ProviderPoolStatus, now As DateTimeOffset) As String
        If pool Is Nothing Then Return "Select a provider pool row to inspect its subscription, hold, and activity details."
        Dim st = ClassifyPoolState(pool)
        Dim sb As New StringBuilder()
        sb.AppendLine($"Provider:   {pool.ProviderLabel} ({pool.ProviderId})")
        sb.AppendLine($"Pool:       {pool.Agent}   |   Order: {If(pool.OrderPosition > 0, pool.OrderPosition.ToString(CultureInfo.InvariantCulture), "off")}   |   Ceiling: {pool.Ceiling.ToString(CultureInfo.InvariantCulture)}")
        sb.AppendLine($"Plan:       {FormatPlanText(pool)}")
        sb.AppendLine($"Status:     {st.Label}")

        If pool.CliFound.HasValue Then
            If pool.CliFound.Value Then
                sb.AppendLine("CLI:        installed and ready")
            Else
                Dim hint = If(pool.CliNote <> "", FormProviders.ExtractInstallHint(pool.CliNote), "not found")
                sb.AppendLine($"CLI:        missing - {hint}")
            End If
        End If

        If pool.Stopped Then
            sb.AppendLine($"Stop flag:  active (level: {If(pool.StopLevel <> "", pool.StopLevel, "pass")})")
        End If

        If pool.Held Then
            Dim kindText = If(pool.HoldKind = "probe", "probe hold (no reset time given)", "reset hold")
            sb.AppendLine($"Hold:       {kindText}  (source: {If(pool.ResetSource <> "", pool.ResetSource, "unknown")})")
            If pool.HoldUntil.HasValue Then
                sb.AppendLine($"Back at:    {pool.HoldUntil.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({PortfolioState.FormatCountdown(pool.HoldUntil.Value, now)})")
            End If
            If pool.HoldWrittenAt.HasValue Then
                sb.AppendLine($"Written:    {pool.HoldWrittenAt.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)}")
            End If
            If pool.HoldPass <> "" Then
                sb.AppendLine($"Pass:       {pool.HoldPass}")
            End If
            sb.AppendLine($"Poll wait:  {pool.LimitPollMinutes.ToString(CultureInfo.InvariantCulture)} min")
        End If

        If String.Equals(pool.Agent, "claude", StringComparison.Ordinal) Then
            sb.AppendLine()
            Dim weekLine As String
            If pool.WeeklyUsed.HasValue Then
                Dim resetTxt = If(pool.WeeklyUntil.HasValue, $"{pool.WeeklyUntil.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({PortfolioState.FormatCountdown(pool.WeeklyUntil.Value, now)})", "unknown")
                weekLine = $"{pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}% used, resets {resetTxt}"
            ElseIf pool.WeeklyUnread Then
                weekLine = $"not read ({FormProviderRoutes.FormatWeeklyUnreadReason(pool.WeeklyWhy)})"
            Else
                weekLine = "no cached reading yet (click Check Claude week)"
            End If
            sb.AppendLine($"Weekly:     {weekLine}")
            If pool.WeeklyReadAt.HasValue Then
                Dim ageMin = Math.Max(0, CInt(Math.Floor((now - pool.WeeklyReadAt.Value).TotalMinutes)))
                sb.AppendLine($"Read at:    {pool.WeeklyReadAt.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({ageMin.ToString(CultureInfo.InvariantCulture)} min ago)")
            End If
            Dim reserveTxt = If(pool.ReservePercent > 0, $"{pool.ReservePercent.ToString(CultureInfo.InvariantCulture)}% kept for you (robots stop at {pool.ReserveMark.ToString(CultureInfo.InvariantCulture)}%)", "off")
            sb.AppendLine($"Reserve:    {reserveTxt}   |   No Opus: {If(pool.NoOpus, "on", "off")}")
        End If

        sb.AppendLine()
        Dim workersText = If(pool.HasRecord, $"{pool.LiveWorkers.ToString(CultureInfo.InvariantCulture)} / {pool.MaxParallel.ToString(CultureInfo.InvariantCulture)}", pool.LiveWorkers.ToString(CultureInfo.InvariantCulture))
        If pool.ActiveTargets.Count > 0 Then
            workersText &= $" ({String.Join(", ", pool.ActiveTargets)})"
        End If
        sb.AppendLine($"Workers:    {workersText}")
        Dim costTxt = If(pool.CostUsd24h > 0, $"  (${pool.CostUsd24h.ToString("0.00", CultureInfo.InvariantCulture)})", "")
        sb.AppendLine($"Last 24h:   {pool.Passes24h.ToString(CultureInfo.InvariantCulture)} pass(es), {pool.LimitHits24h.ToString(CultureInfo.InvariantCulture)} limit hit(s){costTxt}")
        Return sb.ToString().TrimEnd()
    End Function

    Private Shared Function FormatPlanText(pool As ProviderPoolStatus) As String
        Return PortfolioState.FormatPlanLabel(pool.CostTier, pool.Agent)
    End Function

    Public Async Sub RequestRefresh()
        RefreshLocal()
        Await RefreshCliAsync()
    End Sub

    Private Sub RefreshLocal()
        If IsDisposed Then Return
        Dim snap = PortfolioState.GetProviderLimitsLocalSnapshot()
        If _lastAgentsJson <> "" Then
            Try
                snap = PortfolioState.MergeProviderAgentsJson(snap, _lastAgentsJson)
            Catch
            End Try
        End If
        _snapshot = snap
        RenderSnapshot()
    End Sub

    Private Async Function RefreshCliAsync() As Task
        If _isCliLoading OrElse IsDisposed Then Return
        _isCliLoading = True
        btnRefresh.Enabled = False
        _actionTone = "muted"
        lblActionStatus.Text = "Reading provider status.."
        ApplyDynamicColors()
        Try
            Dim res As CliResult = Nothing
            Dim client = _daemonClient
            If client IsNot Nothing AndAlso client.IsConnected Then
                Dim daemonRes = Await client.RequestReadAsync("provider-limits", {"-Json"})
                If IsDisposed Then Return
                If daemonRes IsNot Nothing AndAlso Not (Not daemonRes.Ok AndAlso daemonRes.ExitCode = -1 AndAlso String.Equals(daemonRes.ErrorOutput, "Daemon is not connected.", StringComparison.Ordinal)) Then
                    res = New CliResult With {.ExitCode = daemonRes.ExitCode, .Output = If(daemonRes.Output, ""), .ErrorOutput = If(daemonRes.ErrorOutput, "")}
                End If
            End If
            If res Is Nothing Then
                res = Await PqCli.RunSilentAsync("agents", "-Json")
                If IsDisposed Then Return
            End If
            If res.Success AndAlso Not String.IsNullOrWhiteSpace(res.Output) Then
                _lastAgentsJson = res.Output.Trim()
                Dim snap = PortfolioState.GetProviderLimitsLocalSnapshot()
                _snapshot = PortfolioState.MergeProviderAgentsJson(snap, _lastAgentsJson)
                RenderSnapshot()
                _actionTone = "muted"
                lblActionStatus.Text = $"Updated {DateTime.Now.ToString("HH:mm:ss", CultureInfo.InvariantCulture)}"
            Else
                _actionTone = "warning"
                lblActionStatus.Text = If(res.Message <> "", res.Message, "Could not refresh CLI status.")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            _actionTone = "danger"
            lblActionStatus.Text = $"Refresh failed: {ex.Message}"
        Finally
            _isCliLoading = False
            If Not IsDisposed Then
                btnRefresh.Enabled = True
                ApplyDynamicColors()
            End If
        End Try
    End Function

    Private Sub RenderSnapshot()
        If IsDisposed Then Return
        Dim nowUtc = DateTimeOffset.UtcNow
        Dim p = ThemeService.Palette
        Dim isDarkNow = ThemeService.IsDark

        Dim readyCount = 0
        Dim heldCount = 0
        Dim missingCount = 0
        Dim busyCount = 0
        Dim claudeWeeklySnippet = ""

        Dim rowModels As New List(Of (Pool As ProviderPoolStatus, OrderText As String, PlanText As String, StatusLabel As String, StatusTone As String, LimitText As String, ResetText As String, WorkersText As String, ActivityText As String))()
        Dim sigSb As New StringBuilder()
        sigSb.Append(If(isDarkNow, "D", "L")).Append("|"c)

        For Each pool In _snapshot.Pools
            Dim st = ClassifyPoolState(pool)
            If st.Label = "Ready" Then
                readyCount += 1
            ElseIf st.Label = "Busy" Then
                readyCount += 1
                busyCount += 1
            ElseIf st.Label = "Limit reached" OrElse st.Label = "Owner reserve" Then
                heldCount += 1
            ElseIf st.Label = "CLI missing" Then
                missingCount += 1
            End If

            Dim orderText = If(pool.OrderPosition > 0, pool.OrderPosition.ToString(CultureInfo.InvariantCulture), "-")
            Dim planText = FormatPlanText(pool)
            Dim limitText = FormatLimitCell(pool)
            Dim resetText = FormatResetCell(pool, nowUtc)
            Dim workersText = If(pool.HasRecord, $"{pool.LiveWorkers.ToString(CultureInfo.InvariantCulture)} / {pool.MaxParallel.ToString(CultureInfo.InvariantCulture)}", "-")
            Dim activityText = FormatActivityCell(pool)

            If String.Equals(pool.Agent, "claude", StringComparison.Ordinal) AndAlso pool.WeeklyUsed.HasValue Then
                claudeWeeklySnippet = $"  |  Claude week: {pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}%"
            End If

            rowModels.Add((pool, orderText, planText, st.Label, st.Tone, limitText, resetText, workersText, activityText))
            sigSb.Append(pool.Agent).Append(":"c).Append(orderText).Append(":"c).Append(pool.ProviderLabel).Append(":"c) _
                 .Append(planText).Append(":"c).Append(st.Label).Append(":"c).Append(limitText).Append(":"c) _
                 .Append(resetText).Append(":"c).Append(workersText).Append(":"c).Append(activityText).Append(";"c)
        Next

        Dim summaryText = $"{readyCount} ready ({busyCount} busy)  |  {heldCount} held  |  {missingCount} CLI missing{claudeWeeklySnippet}"
        Dim badgeText As String
        If readyCount = 0 AndAlso heldCount > 0 Then
            _badgeTone = "danger"
            badgeText = "● All active pools limited"
        ElseIf missingCount > 0 OrElse heldCount > 0 Then
            _badgeTone = "warning"
            badgeText = $"● {heldCount} limited, {readyCount} ready"
        Else
            _badgeTone = "success"
            badgeText = $"● {readyCount} pool(s) ready"
        End If
        sigSb.Append("|"c).Append(summaryText).Append("|"c).Append(badgeText).Append("|"c).Append(_badgeTone)
        Dim renderSig = sigSb.ToString()

        If String.Equals(renderSig, _lastRenderedLimitsSig, StringComparison.Ordinal) AndAlso dgvProviders.Rows.Count = rowModels.Count Then
            UpdateSelectionDetails()
            Return
        End If
        _lastRenderedLimitsSig = renderSig

        Dim sameOrder = (dgvProviders.Rows.Count = rowModels.Count)
        If sameOrder Then
            For i = 0 To rowModels.Count - 1
                Dim existing = TryCast(dgvProviders.Rows(i).Tag, ProviderPoolStatus)
                If existing Is Nothing OrElse Not String.Equals(existing.Agent, rowModels(i).Pool.Agent, StringComparison.Ordinal) Then
                    sameOrder = False
                    Exit For
                End If
            Next
        End If

        If sameOrder Then
            For i = 0 To rowModels.Count - 1
                Dim m = rowModels(i)
                Dim row = dgvProviders.Rows(i)
                row.Tag = m.Pool
                Dim vals As Object() = {m.OrderText, m.Pool.ProviderLabel, m.Pool.Agent, m.PlanText, m.StatusLabel, m.LimitText, m.ResetText, m.WorkersText, m.ActivityText}
                For c = 0 To vals.Length - 1
                    If Not Object.Equals(row.Cells(c).Value, vals(c)) Then row.Cells(c).Value = vals(c)
                Next
                Dim stColor = ToneToColor(m.StatusTone, p)
                If row.Cells("colStatus").Style.ForeColor <> stColor Then row.Cells("colStatus").Style.ForeColor = stColor
                Dim desiredFont = If((m.StatusTone = "success" OrElse m.StatusTone = "warning" OrElse m.StatusTone = "danger") AndAlso _boldFont IsNot Nothing, _boldFont, Nothing)
                If row.Cells("colStatus").Style.Font IsNot desiredFont Then row.Cells("colStatus").Style.Font = desiredFont
                Dim rowFore = If(m.Pool.OrderPosition <= 0, p.TextMuted, Color.Empty)
                If row.DefaultCellStyle.ForeColor <> rowFore Then row.DefaultCellStyle.ForeColor = rowFore
            Next
        Else
            Dim selectedAgent = ""
            If dgvProviders.CurrentRow IsNot Nothing Then
                Dim cur = TryCast(dgvProviders.CurrentRow.Tag, ProviderPoolStatus)
                If cur IsNot Nothing Then selectedAgent = cur.Agent
            End If
            Dim firstRow = If(dgvProviders.RowCount > 0, dgvProviders.FirstDisplayedScrollingRowIndex, -1)
            Dim horiz = dgvProviders.HorizontalScrollingOffset

            ThemeService.BeginControlUpdate(dgvProviders)
            dgvProviders.SuspendLayout()
            Try
                dgvProviders.Rows.Clear()
                For Each m In rowModels
                    Dim idx = dgvProviders.Rows.Add(m.OrderText, m.Pool.ProviderLabel, m.Pool.Agent, m.PlanText, m.StatusLabel, m.LimitText, m.ResetText, m.WorkersText, m.ActivityText)
                    Dim row = dgvProviders.Rows(idx)
                    row.Tag = m.Pool
                    row.Cells("colStatus").Style.ForeColor = ToneToColor(m.StatusTone, p)
                    If (m.StatusTone = "success" OrElse m.StatusTone = "warning" OrElse m.StatusTone = "danger") AndAlso _boldFont IsNot Nothing Then
                        row.Cells("colStatus").Style.Font = _boldFont
                    End If
                    If m.Pool.OrderPosition <= 0 Then
                        row.DefaultCellStyle.ForeColor = p.TextMuted
                        row.Cells("colStatus").Style.ForeColor = ToneToColor(m.StatusTone, p)
                    End If
                Next

                If selectedAgent <> "" Then
                    For Each row As DataGridViewRow In dgvProviders.Rows
                        Dim pool = TryCast(row.Tag, ProviderPoolStatus)
                        If pool IsNot Nothing AndAlso String.Equals(pool.Agent, selectedAgent, StringComparison.Ordinal) Then
                            row.Selected = True
                            dgvProviders.CurrentCell = row.Cells(0)
                            Exit For
                        End If
                    Next
                ElseIf dgvProviders.RowCount > 0 Then
                    dgvProviders.Rows(0).Selected = True
                    dgvProviders.CurrentCell = dgvProviders.Rows(0).Cells(0)
                End If

                If firstRow >= 0 AndAlso firstRow < dgvProviders.RowCount Then
                    Try
                        dgvProviders.FirstDisplayedScrollingRowIndex = firstRow
                    Catch
                    End Try
                End If
                If horiz > 0 Then
                    Try
                        dgvProviders.HorizontalScrollingOffset = horiz
                    Catch
                    End Try
                End If
            Finally
                dgvProviders.ResumeLayout()
                ThemeService.EndControlUpdate(dgvProviders)
            End Try
        End If

        If Not String.Equals(lblSummary.Text, summaryText, StringComparison.Ordinal) Then lblSummary.Text = summaryText
        If Not String.Equals(lblStatusBadge.Text, badgeText, StringComparison.Ordinal) Then lblStatusBadge.Text = badgeText
        ApplyDynamicColors()
        UpdateSelectionDetails()
    End Sub

    Private Shared Function FormatLimitCell(pool As ProviderPoolStatus) As String
        If pool.Held Then
            If pool.HoldKind = "probe" Then Return "Spent (probing)"
            Return If(pool.ResetSource = "guessed", "Spent (est. reset)", "Spent")
        End If
        If String.Equals(pool.Agent, "claude", StringComparison.Ordinal) Then
            If pool.ReserveBlocked Then
                Return $"Week {If(pool.WeeklyUsed.HasValue, pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture), "?")}%, {pool.ReservePercent}% kept"
            End If
            If pool.WeeklyUsed.HasValue Then
                Dim reserveSuffix = If(pool.ReservePercent > 0, $" (keep {pool.ReservePercent}%)", "")
                Return $"Week {pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}%{reserveSuffix}"
            End If
            If pool.WeeklyUnread Then Return "Week unread"
        End If
        If pool.CliFound.HasValue AndAlso Not pool.CliFound.Value Then Return "Unavailable"
        Return "No active hold"
    End Function

    Private Shared Function FormatResetCell(pool As ProviderPoolStatus, nowUtc As DateTimeOffset) As String
        If pool.Held AndAlso pool.HoldUntil.HasValue Then
            Return $"{pool.HoldUntil.Value.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture)} ({PortfolioState.FormatCountdown(pool.HoldUntil.Value, nowUtc)})"
        End If
        If String.Equals(pool.Agent, "claude", StringComparison.Ordinal) AndAlso pool.WeeklyUntil.HasValue Then
            Return $"{pool.WeeklyUntil.Value.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture)} ({PortfolioState.FormatCountdown(pool.WeeklyUntil.Value, nowUtc)})"
        End If
        Return "-"
    End Function

    Private Shared Function FormatActivityCell(pool As ProviderPoolStatus) As String
        If pool.Passes24h = 0 AndAlso pool.LimitHits24h = 0 Then Return "-"
        Dim text = $"{pool.Passes24h.ToString(CultureInfo.InvariantCulture)}p"
        If pool.LimitHits24h > 0 Then text &= $", {pool.LimitHits24h.ToString(CultureInfo.InvariantCulture)} lim"
        If pool.CostUsd24h > 0 Then text &= $" ${pool.CostUsd24h.ToString("0.00", CultureInfo.InvariantCulture)}"
        Return text
    End Function

    Private Function SelectedPool() As ProviderPoolStatus
        If dgvProviders.CurrentRow Is Nothing Then Return Nothing
        Return TryCast(dgvProviders.CurrentRow.Tag, ProviderPoolStatus)
    End Function

    Private Sub DgvProviders_SelectionChanged(sender As Object, e As EventArgs)
        UpdateSelectionDetails()
    End Sub

    Private Sub UpdateSelectionDetails()
        Dim pool = SelectedPool()
        Dim nextText = FormatPoolDetails(pool, DateTimeOffset.UtcNow)
        If Not String.Equals(_lastDetailsText, nextText, StringComparison.Ordinal) Then
            _lastDetailsText = nextText
            If Not String.Equals(txtDetails.Text, nextText, StringComparison.Ordinal) Then
                txtDetails.Text = nextText
            End If
        End If
        Dim canClear = (pool IsNot Nothing AndAlso pool.Held)
        If btnClearLimit.Enabled <> canClear Then btnClearLimit.Enabled = canClear
    End Sub

    Private Sub ChkAutoRefresh_CheckedChanged(sender As Object, e As EventArgs)
        If chkAutoRefresh.Checked AndAlso _daemonClient IsNot Nothing AndAlso _daemonClient.IsConnected Then
            ScheduleDaemonSnapshotPull()
        End If
    End Sub

    Private Async Sub BtnClearLimit_Click(sender As Object, e As EventArgs)
        Dim pool = SelectedPool()
        If pool Is Nothing OrElse Not pool.Held Then Return
        btnClearLimit.Enabled = False
        _actionTone = "info"
        lblActionStatus.Text = $"Clearing limit hold for {pool.ProviderLabel}.."
        ApplyDynamicColors()
        Dim res As CliResult = Nothing
        Dim client = _daemonClient
        If client IsNot Nothing AndAlso client.IsConnected Then
            Dim daemonRes = Await client.SendMutationAsync("agents-release", {pool.ProviderId})
            If IsDisposed Then Return
            If daemonRes IsNot Nothing AndAlso Not (Not daemonRes.Ok AndAlso daemonRes.ExitCode = -1 AndAlso String.Equals(daemonRes.ErrorOutput, "Daemon is not connected.", StringComparison.Ordinal)) Then
                res = New CliResult With {.ExitCode = daemonRes.ExitCode, .Output = If(daemonRes.Output, ""), .ErrorOutput = If(daemonRes.ErrorOutput, "")}
            End If
        End If
        If res Is Nothing Then
            res = Await PqCli.RunSilentAsync("agents", "-Release", pool.ProviderId)
            If IsDisposed Then Return
        End If
        If res.Success Then
            _actionTone = "success"
            lblActionStatus.Text = $"Cleared limit hold for {pool.ProviderLabel}."
            RaiseEvent ProvidersChanged(Me, EventArgs.Empty)
            RequestRefresh()
        Else
            _actionTone = "danger"
            lblActionStatus.Text = If(res.Message <> "", res.Message, "Could not clear limit hold.")
            UpdateSelectionDetails()
        End If
        ApplyDynamicColors()
    End Sub

    Private Async Sub BtnCheckClaude_Click(sender As Object, e As EventArgs)
        btnCheckClaude.Enabled = False
        _actionTone = "info"
        lblActionStatus.Text = "Checking Claude weekly quota.."
        ApplyDynamicColors()
        Dim res As CliResult = Nothing
        Dim client = _daemonClient
        If client IsNot Nothing AndAlso client.IsConnected Then
            Dim daemonRes = Await client.SendMutationAsync("reserve", {"-Json"})
            If IsDisposed Then Return
            If daemonRes IsNot Nothing AndAlso Not (Not daemonRes.Ok AndAlso daemonRes.ExitCode = -1 AndAlso String.Equals(daemonRes.ErrorOutput, "Daemon is not connected.", StringComparison.Ordinal)) Then
                res = New CliResult With {.ExitCode = daemonRes.ExitCode, .Output = If(daemonRes.Output, ""), .ErrorOutput = If(daemonRes.ErrorOutput, "")}
            End If
        End If
        If res Is Nothing Then
            res = Await PqCli.RunSilentAsync("reserve", "-Json")
            If IsDisposed Then Return
        End If
        btnCheckClaude.Enabled = True
        If Not res.Success Then
            _actionTone = "warning"
            lblActionStatus.Text = If(res.Message <> "", res.Message, "Could not check Claude weekly quota.")
            ApplyDynamicColors()
            Return
        End If
        Try
            Using doc = JsonDocument.Parse(res.Output.Trim())
                Dim root = doc.RootElement
                Dim unreadEl As JsonElement
                If root.TryGetProperty("unread", unreadEl) AndAlso unreadEl.ValueKind = JsonValueKind.True Then
                    Dim whyEl As JsonElement
                    Dim why = If(root.TryGetProperty("why", whyEl) AndAlso whyEl.ValueKind = JsonValueKind.String, If(whyEl.GetString(), ""), "")
                    _actionTone = "warning"
                    lblActionStatus.Text = $"Claude week unread: {FormProviderRoutes.FormatWeeklyUnreadReason(why)}."
                Else
                    Dim usedEl As JsonElement
                    Dim usedText = If(root.TryGetProperty("used", usedEl), usedEl.GetRawText(), "?")
                    _actionTone = "success"
                    lblActionStatus.Text = $"Claude weekly usage: {usedText}%."
                End If
            End Using
        Catch
            _actionTone = "muted"
            lblActionStatus.Text = "Claude weekly check finished."
        End Try
        ApplyDynamicColors()
        RequestRefresh()
    End Sub

    Private Sub BtnProviders_Click(sender As Object, e As EventArgs)
        If OpenProvidersCallback IsNot Nothing Then
            OpenProvidersCallback.Invoke()
            Return
        End If
        Using dlg As New FormProviders()
            If dlg.ShowDialog(Me) = DialogResult.OK Then
                _actionTone = "success"
                lblActionStatus.Text = dlg.ResultText
                ApplyDynamicColors()
                RaiseEvent ProvidersChanged(Me, EventArgs.Empty)
                RequestRefresh()
            End If
        End Using
    End Sub
End Class
