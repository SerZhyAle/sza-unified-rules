Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Threading

Partial Class MainForm
    Private _daemonClient As DaemonClient = Nothing
    Private _daemonSnapshot As DaemonStateSnapshot = Nothing
    Private _repoHealth As New Dictionary(Of String, RepoHealthEntry)(StringComparer.Ordinal)
    Private _daemonHealthState As DaemonHealthState = DaemonHealthState.Syncing
    Private _daemonHealthDetail As String = "Connecting to daemon.."
    Private _daemonLastSyncUtc As DateTime? = Nothing
    Private _daemonPid As Integer = 0
    Private _daemonReconnectAttempt As Integer = 0
    Private _daemonStayAlive As Boolean = False
    Private _suppressStayAliveEvent As Boolean = False
    Private _daemonSnapshotPullQueued As Integer = 0
    Private _daemonSnapshotPullPending As Integer = 0
    Private _lastAppliedInboxSig As String = ""
    Private _lastAppliedWalkSig As String = ""
    Private _lastAppliedReleasesSig As String = ""
    Private _lastAppliedHealthSig As String = ""
    Private _lastAppliedSnapshotSeq As Long = -1L
    Private _lastAppliedSnapshotThemeDark As Boolean? = Nothing
    Private _deferredDaemonHealthPending As Boolean = False
    Private _initialDaemonProbesRequested As Boolean = False
    Private _lastProbedDaemonPid As Integer = 0

    Private Shared ReadOnly DaemonPayloadJsonOptions As New JsonSerializerOptions With {
        .PropertyNameCaseInsensitive = True
    }

    Friend ReadOnly Property ActiveDaemonClient As DaemonClient
        Get
            Return _daemonClient
        End Get
    End Property

    ' WCAG AA (>= 4.5:1) colors for the status bar daemon health indicator in Light and Dark themes.
    Friend Shared ReadOnly DaemonConnectedLightFore As Color = Color.FromArgb(17, 99, 41)
    Friend Shared ReadOnly DaemonConnectedLightBack As Color = Color.FromArgb(218, 251, 225)
    Friend Shared ReadOnly DaemonConnectedDarkFore As Color = Color.FromArgb(126, 231, 135)
    Friend Shared ReadOnly DaemonConnectedDarkBack As Color = Color.FromArgb(18, 56, 30)

    Friend Shared ReadOnly DaemonSyncingLightFore As Color = Color.FromArgb(9, 80, 178)
    Friend Shared ReadOnly DaemonSyncingLightBack As Color = Color.FromArgb(221, 244, 255)
    Friend Shared ReadOnly DaemonSyncingDarkFore As Color = Color.FromArgb(121, 192, 255)
    Friend Shared ReadOnly DaemonSyncingDarkBack As Color = Color.FromArgb(18, 45, 78)

    Friend Shared ReadOnly DaemonUpdatingLightFore As Color = Color.FromArgb(124, 82, 0)
    Friend Shared ReadOnly DaemonUpdatingLightBack As Color = Color.FromArgb(255, 243, 205)
    Friend Shared ReadOnly DaemonUpdatingDarkFore As Color = Color.FromArgb(255, 206, 86)
    Friend Shared ReadOnly DaemonUpdatingDarkBack As Color = Color.FromArgb(68, 48, 12)

    Friend Shared ReadOnly DaemonReconnectingLightFore As Color = Color.FromArgb(164, 14, 38)
    Friend Shared ReadOnly DaemonReconnectingLightBack As Color = Color.FromArgb(255, 235, 233)
    Friend Shared ReadOnly DaemonReconnectingDarkFore As Color = Color.FromArgb(255, 161, 152)
    Friend Shared ReadOnly DaemonReconnectingDarkBack As Color = Color.FromArgb(78, 22, 26)

    ' WCAG AA (>= 4.5:1) colors for Degraded project status cells (unselected & selected) in Light and Dark themes.
    Friend Shared ReadOnly DegradedLightBack As Color = Color.FromArgb(255, 235, 233)
    Friend Shared ReadOnly DegradedLightFore As Color = Color.FromArgb(164, 14, 38)
    Friend Shared ReadOnly DegradedLightSelBack As Color = Color.FromArgb(252, 214, 210)
    Friend Shared ReadOnly DegradedLightSelFore As Color = Color.FromArgb(130, 10, 28)
    Friend Shared ReadOnly DegradedDarkBack As Color = Color.FromArgb(78, 22, 26)
    Friend Shared ReadOnly DegradedDarkFore As Color = Color.FromArgb(255, 161, 152)
    Friend Shared ReadOnly DegradedDarkSelBack As Color = Color.FromArgb(108, 30, 35)
    Friend Shared ReadOnly DegradedDarkSelFore As Color = Color.FromArgb(255, 188, 180)

    Public Shared Function FormatDaemonHealthLabel(state As DaemonHealthState) As String
        Select Case state
            Case DaemonHealthState.Connected
                Return "● Connected"
            Case DaemonHealthState.Syncing
                Return "↻ Syncing"
            Case DaemonHealthState.Updating
                Return "⟳ Updating"
            Case DaemonHealthState.Reconnecting
                Return "⚠ Reconnecting"
            Case Else
                Return "↻ Syncing"
        End Select
    End Function

    Public Shared Function GetDaemonHealthColors(state As DaemonHealthState, isDark As Boolean) As (Fore As Color, Back As Color)
        Select Case state
            Case DaemonHealthState.Connected
                Return If(isDark, (DaemonConnectedDarkFore, DaemonConnectedDarkBack), (DaemonConnectedLightFore, DaemonConnectedLightBack))
            Case DaemonHealthState.Syncing
                Return If(isDark, (DaemonSyncingDarkFore, DaemonSyncingDarkBack), (DaemonSyncingLightFore, DaemonSyncingLightBack))
            Case DaemonHealthState.Updating
                Return If(isDark, (DaemonUpdatingDarkFore, DaemonUpdatingDarkBack), (DaemonUpdatingLightFore, DaemonUpdatingLightBack))
            Case DaemonHealthState.Reconnecting
                Return If(isDark, (DaemonReconnectingDarkFore, DaemonReconnectingDarkBack), (DaemonReconnectingLightFore, DaemonReconnectingLightBack))
            Case Else
                Return If(isDark, (DaemonSyncingDarkFore, DaemonSyncingDarkBack), (DaemonSyncingLightFore, DaemonSyncingLightBack))
        End Select
    End Function

    Public Shared Function BuildDaemonHealthTooltip(
        state As DaemonHealthState,
        detail As String,
        lastSyncUtc As DateTime?,
        daemonPid As Integer,
        reconnectAttempt As Integer,
        stayAlive As Boolean) As String

        Dim sb As New StringBuilder()
        Select Case state
            Case DaemonHealthState.Connected
                sb.Append("Daemon health: Connected - receiving live pushed updates.")
            Case DaemonHealthState.Syncing
                sb.Append("Daemon health: Syncing - exchanging snapshot and event state.")
            Case DaemonHealthState.Updating
                sb.Append("Daemon health: Updating - daemon is restarting cleanly after an update.")
            Case DaemonHealthState.Reconnecting
                sb.Append("Daemon health: Reconnecting - waiting to restore live daemon link.")
            Case Else
                sb.Append("Daemon health: Syncing - exchanging snapshot and event state.")
        End Select

        Dim cleanDetail = If(detail, "").Trim()
        If cleanDetail <> "" Then
            sb.AppendLine().Append("Status: ").Append(cleanDetail)
        End If

        Dim syncText = If(lastSyncUtc.HasValue,
            lastSyncUtc.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture),
            "not yet synced")
        sb.AppendLine().Append("Last sync: ").Append(syncText)

        If daemonPid > 0 Then
            sb.AppendLine().Append("Daemon PID: ").Append(daemonPid.ToString(CultureInfo.InvariantCulture))
        End If
        If state = DaemonHealthState.Reconnecting AndAlso reconnectAttempt > 0 Then
            sb.AppendLine().Append("Reconnect attempt: ").Append(reconnectAttempt.ToString(CultureInfo.InvariantCulture))
        End If

        sb.AppendLine().Append("Stay alive: ").Append(If(stayAlive, "On (daemon stays running after closing)", "Off (stops after last window closes)"))
        Return sb.ToString()
    End Function

    Public Shared Function FormatDegradedRepoStatus(baseStatus As String, health As RepoHealthEntry) As String
        Dim cleanBase = If(baseStatus, "").Trim()
        If health IsNot Nothing AndAlso health.IsDegraded Then
            Return If(cleanBase = "", "⚠ Degraded", $"⚠ Degraded ({cleanBase})")
        End If
        Return cleanBase
    End Function

    Public Shared Function BuildDegradedRepoTooltip(repo As RepoInfo, health As RepoHealthEntry) As String
        Dim key = If(repo IsNot Nothing, repo.Key, If(health IsNot Nothing, health.RepoKey, ""))
        Dim sb As New StringBuilder()
        sb.Append($"⚠ Project '{key}' is degraded")
        If health IsNot Nothing Then
            Dim reason = If(health.Reason, "").Trim()
            If reason <> "" Then
                sb.AppendLine().Append("Reason: ").Append(reason)
            End If
            Dim rawTs = If(health.TimestampUtc, "").Trim()
            If rawTs <> "" Then
                Dim parsed As DateTimeOffset
                If DateTimeOffset.TryParse(rawTs, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, parsed) Then
                    sb.AppendLine().Append("Detected: ").Append(parsed.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture))
                Else
                    sb.AppendLine().Append("Detected: ").Append(rawTs)
                End If
            End If
        End If
        sb.AppendLine().Append("Other projects remain live and interactive.")
        Return sb.ToString()
    End Function

    Private Sub ApplyDegradedStatusCellStyle(statusCell As DataGridViewCell, isDark As Boolean)
        statusCell.Style.BackColor = If(isDark, DegradedDarkBack, DegradedLightBack)
        statusCell.Style.ForeColor = If(isDark, DegradedDarkFore, DegradedLightFore)
        statusCell.Style.SelectionBackColor = If(isDark, DegradedDarkSelBack, DegradedLightSelBack)
        statusCell.Style.SelectionForeColor = If(isDark, DegradedDarkSelFore, DegradedLightSelFore)
        If _boldRepos IsNot Nothing Then statusCell.Style.Font = _boldRepos
    End Sub

    Private Sub ApplyDaemonHealthAppearance()
        If IsDisposed OrElse lblDaemonHealth Is Nothing Then Return
        If IsUserInteractingWithGridMenu() Then
            _deferredDaemonHealthPending = True
            Return
        End If
        Dim isDark = ThemeService.IsDark
        Dim syncMinute = If(_daemonLastSyncUtc.HasValue,
            _daemonLastSyncUtc.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture),
            "none")
        Dim healthSig = String.Join("|", CInt(_daemonHealthState), If(_daemonHealthDetail, ""), syncMinute, _daemonPid, _daemonReconnectAttempt, _daemonStayAlive, isDark)
        If String.Equals(healthSig, _lastAppliedHealthSig, StringComparison.Ordinal) Then Return
        _lastAppliedHealthSig = healthSig

        Dim colors = GetDaemonHealthColors(_daemonHealthState, isDark)
        SetControlTextIfChanged(lblDaemonHealth, FormatDaemonHealthLabel(_daemonHealthState))
        SetControlForeColorIfChanged(lblDaemonHealth, colors.Fore)
        SetControlBackColorIfChanged(lblDaemonHealth, colors.Back)
        If pnlDaemonHealth IsNot Nothing Then
            SetControlBackColorIfChanged(pnlDaemonHealth, ThemeService.Palette.SurfaceRaised)
        End If
        SetToolTipIfChanged(
            lblDaemonHealth,
            BuildDaemonHealthTooltip(_daemonHealthState, _daemonHealthDetail, _daemonLastSyncUtc, _daemonPid, _daemonReconnectAttempt, _daemonStayAlive))
    End Sub

    Private Function IsDaemonConnected() As Boolean
        Return _daemonClient IsNot Nothing AndAlso _daemonClient.IsConnected
    End Function

    Private Sub InitializeDaemonClient(initialStayAlive As Boolean)
        If _daemonClient IsNot Nothing OrElse IsDisposed Then Return
        _daemonStayAlive = initialStayAlive
        _daemonHealthState = DaemonHealthState.Syncing
        _daemonHealthDetail = "Connecting to daemon.."
        _daemonLastSyncUtc = Nothing
        _daemonPid = 0
        _daemonReconnectAttempt = 0
        ApplyDaemonHealthAppearance()

        Dim opts As New DaemonClientOptions With {
            .PortfolioRoot = PortfolioState.PortfolioRoot,
            .AutoStart = True,
            .InitialStayAlive = initialStayAlive
        }
        Dim client As New DaemonClient(opts)
        AddHandler client.HealthChanged, AddressOf OnDaemonHealthChanged
        AddHandler client.SnapshotReceived, AddressOf OnDaemonSnapshotReceived
        AddHandler client.DeltaReceived, AddressOf OnDaemonDeltaReceived
        AddHandler client.ClientError, AddressOf OnDaemonClientError
        _daemonClient = client

        Dim ignored = client.StartAsync()
    End Sub

    Private Sub DisposeDaemonClient()
        Dim client = _daemonClient
        _daemonClient = Nothing
        If client Is Nothing Then Return
        RemoveHandler client.HealthChanged, AddressOf OnDaemonHealthChanged
        RemoveHandler client.SnapshotReceived, AddressOf OnDaemonSnapshotReceived
        RemoveHandler client.DeltaReceived, AddressOf OnDaemonDeltaReceived
        RemoveHandler client.ClientError, AddressOf OnDaemonClientError
        Try
            client.Dispose()
        Catch
        End Try
    End Sub

    Private Sub InvokeOnUiThread(action As Action)
        If action Is Nothing OrElse IsDisposed Then Return
        If Me.IsHandleCreated AndAlso Me.InvokeRequired Then
            Try
                Me.BeginInvoke(action)
            Catch
            End Try
        ElseIf Not IsDisposed Then
            action()
        End If
    End Sub

    Private Sub OnDaemonHealthChanged(sender As Object, e As DaemonHealthChangedEventArgs)
        If e Is Nothing OrElse IsDisposed Then Return
        InvokeOnUiThread(Sub()
                             If IsDisposed Then Return
                             _daemonHealthState = e.CurrentState
                             _daemonHealthDetail = e.Detail
                             _daemonReconnectAttempt = e.ReconnectAttempt
                             If e.DaemonPid > 0 Then _daemonPid = e.DaemonPid
                             If _daemonClient IsNot Nothing Then
                                 _daemonLastSyncUtc = _daemonClient.LastSyncUtc
                                 _daemonStayAlive = _daemonClient.StayAlive
                             End If
                             ApplyDaemonHealthAppearance()
                             If e.CurrentState = DaemonHealthState.Connected Then
                                 TriggerInitialDaemonProbesIfNeeded()
                             End If
                         End Sub)
    End Sub

    Private Sub OnDaemonSnapshotReceived(sender As Object, e As DaemonSnapshotEventArgs)
        If e Is Nothing OrElse e.Snapshot Is Nothing OrElse IsDisposed Then Return
        InvokeOnUiThread(Sub()
                             If IsDisposed Then Return
                             _daemonLastSyncUtc = e.ReceivedUtc
                             If _daemonClient IsNot Nothing AndAlso _daemonClient.DaemonPid > 0 Then
                                 _daemonPid = _daemonClient.DaemonPid
                             End If
                             ApplyDaemonSnapshot(e.Snapshot, forceApply:=Not _initialDaemonProbesRequested OrElse chkAutoRefresh.Checked)
                         End Sub)
    End Sub

    Private Sub OnDaemonDeltaReceived(sender As Object, e As DaemonDeltaEventArgs)
        If e Is Nothing OrElse e.Delta Is Nothing OrElse IsDisposed Then Return
        InvokeOnUiThread(Sub()
                             If IsDisposed Then Return
                             _daemonLastSyncUtc = e.ReceivedUtc
                             If Not chkAutoRefresh.Checked Then Return

                             If String.Equals(e.Delta.Kind, DaemonDeltaKinds.RepoHealthUpdated, StringComparison.Ordinal) AndAlso
                                e.Delta.Payload.HasValue AndAlso e.Delta.Payload.Value.ValueKind = JsonValueKind.Object Then
                                 Try
                                     Dim entry = JsonSerializer.Deserialize(Of RepoHealthEntry)(e.Delta.Payload.Value.GetRawText(), DaemonPayloadJsonOptions)
                                     If entry IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(entry.RepoKey) Then
                                         _repoHealth(entry.RepoKey) = entry
                                     End If
                                 Catch
                                 End Try
                             End If

                             ScheduleDaemonSnapshotPull(immediate:=False)
                         End Sub)
    End Sub

    Private Sub OnDaemonClientError(sender As Object, ex As Exception)
        ' Transient pipe/daemon errors are surfaced through HealthChanged (Reconnecting/Syncing) without closing the window.
    End Sub

    Private Function GetSnapshotPullDelayMs() As Integer
        Dim anyVisible = (Me.Visible AndAlso Me.WindowState <> FormWindowState.Minimized)
        If Not anyVisible Then
            For Each info In _windowManager.GetOpenWindows()
                If info IsNot Nothing AndAlso info.Form IsNot Nothing AndAlso Not info.Form.IsDisposed AndAlso info.Form.Visible AndAlso info.Form.WindowState <> FormWindowState.Minimized Then
                    anyVisible = True
                    Exit For
                End If
            Next
        End If
        Return If(anyVisible, 2000, 5000)
    End Function

    Private Sub ScheduleDaemonSnapshotPull(immediate As Boolean)
        If IsDisposed OrElse Not IsDaemonConnected() Then Return
        If Interlocked.CompareExchange(_daemonSnapshotPullQueued, 1, 0) <> 0 Then
            Interlocked.Exchange(_daemonSnapshotPullPending, 1)
            Return
        End If

        Dim delayMs = If(immediate, 0, GetSnapshotPullDelayMs())
        Dim ignored = Task.Run(Async Function() As Task
                                   Try
                                       If delayMs > 0 Then
                                           Await Task.Delay(delayMs).ConfigureAwait(False)
                                       End If
                                       Dim client = _daemonClient
                                       If client Is Nothing OrElse Not client.IsConnected Then Return
                                       ' RequestSnapshotAsync already invokes ApplySnapshot -> SnapshotReceived -> ApplyDaemonSnapshot once.
                                       Await client.RequestSnapshotAsync(refresh:=False).ConfigureAwait(False)
                                   Catch
                                   Finally
                                       Interlocked.Exchange(_daemonSnapshotPullQueued, 0)
                                       If Interlocked.Exchange(_daemonSnapshotPullPending, 0) <> 0 AndAlso Not IsDisposed Then
                                           ScheduleDaemonSnapshotPull(immediate:=False)
                                       End If
                                   End Try
                               End Function)
    End Sub

    Private Sub ApplyDaemonSnapshot(snap As DaemonStateSnapshot, forceApply As Boolean)
        If snap Is Nothing OrElse IsDisposed Then Return
        Dim isDark = ThemeService.IsDark
        Dim prevInboxSig = _lastAppliedInboxSig
        Dim prevWalkSig = _lastAppliedWalkSig
        Dim prevReleasesSig = _lastAppliedReleasesSig

        _daemonSnapshot = snap

        _repoHealth.Clear()
        If snap.RepoHealth IsNot Nothing Then
            For Each kv In snap.RepoHealth
                If Not String.IsNullOrWhiteSpace(kv.Key) AndAlso kv.Value IsNot Nothing Then
                    _repoHealth(kv.Key) = kv.Value
                End If
            Next
        End If

        Dim inboxChanged = False
        Dim walkChanged = False
        Dim releasesChanged = False
        If snap.Inbox IsNot Nothing AndAlso snap.Inbox.Ok Then
            Dim inboxSig = BuildInboxRenderSignature(snap.Inbox)
            If Not String.Equals(inboxSig, prevInboxSig, StringComparison.Ordinal) Then
                inboxChanged = True
                _inbox = snap.Inbox
                _lastAppliedInboxSig = inboxSig
                _lastInboxStamp = PortfolioState.GetInboxSourceStamp()
            End If
        End If
        If snap.Walk IsNot Nothing AndAlso snap.Walk.Ok Then
            Dim walkSig = BuildWalkRenderSignature(snap.Walk)
            If Not String.Equals(walkSig, prevWalkSig, StringComparison.Ordinal) Then
                walkChanged = True
                _walk = snap.Walk
                _lastAppliedWalkSig = walkSig
                _lastWalkStamp = PortfolioState.GetInboxSourceStamp()
            End If
        End If
        If snap.Releases IsNot Nothing AndAlso snap.Releases.Ok Then
            Dim releasesSig = BuildReleasesRenderSignature(snap.Releases)
            If Not String.Equals(releasesSig, prevReleasesSig, StringComparison.Ordinal) Then
                releasesChanged = True
                _releases = snap.Releases
                _lastAppliedReleasesSig = releasesSig
                _lastReleasesStamp = PortfolioState.GetReleasesSourceStamp()
            End If
        End If

        Dim themeUnchanged = (_lastAppliedSnapshotThemeDark.HasValue AndAlso _lastAppliedSnapshotThemeDark.Value = isDark)
        Dim snapshotUnchanged = (snap.Seq > 0L AndAlso snap.Seq = _lastAppliedSnapshotSeq AndAlso
                                 Not inboxChanged AndAlso Not walkChanged AndAlso Not releasesChanged AndAlso themeUnchanged)

        _lastAppliedSnapshotSeq = snap.Seq
        _lastAppliedSnapshotThemeDark = isDark

        ApplyDaemonHealthAppearance()
        If forceApply AndAlso Not snapshotUnchanged Then
            If IsUserInteractingWithGridMenu() Then
                _deferredRefreshPending = True
                If releasesChanged Then _deferredReleasesPending = True
                Return
            End If
            If releasesChanged Then FillReleasesGrid()
            RefreshAll()
        End If
    End Sub

    Private Sub TriggerInitialDaemonProbesIfNeeded()
        If IsDisposed Then Return
        Dim hasUnhealthy = (_inbox Is Nothing OrElse Not _inbox.Ok) OrElse
                           (_releases Is Nothing OrElse Not _releases.Ok) OrElse
                           (_walk Is Nothing OrElse Not _walk.Ok)
        Dim daemonChanged = (_daemonPid > 0 AndAlso _daemonPid <> _lastProbedDaemonPid)
        If _initialDaemonProbesRequested AndAlso Not (daemonChanged AndAlso hasUnhealthy) Then Return

        _initialDaemonProbesRequested = True
        If _daemonPid > 0 Then _lastProbedDaemonPid = _daemonPid
        Dim snap = _daemonSnapshot
        If (snap Is Nothing OrElse snap.Inbox Is Nothing OrElse Not snap.Inbox.Ok) AndAlso
           (_inbox Is Nothing OrElse Not _inbox.Ok) Then
            RefreshInboxAsync(force:=True)
        End If
        If (snap Is Nothing OrElse snap.Releases Is Nothing OrElse Not snap.Releases.Ok) AndAlso
           (_releases Is Nothing OrElse Not _releases.Ok) Then
            RefreshReleasesAsync(force:=True)
        End If
        If (snap Is Nothing OrElse snap.Walk Is Nothing OrElse Not snap.Walk.Ok) AndAlso
           (_walk Is Nothing OrElse Not _walk.Ok) Then
            RefreshWalkAsync(force:=True)
        End If
    End Sub

    Private Async Sub ChkKeepDaemonAlive_CheckedChanged(sender As Object, e As EventArgs)
        If _suppressStayAliveEvent OrElse IsDisposed Then Return
        Dim enabled = chkKeepDaemonAlive.Checked
        _daemonStayAlive = enabled
        SaveMainWindowUiState()
        ApplyDaemonHealthAppearance()

        Dim client = _daemonClient
        If client Is Nothing Then Return

        Dim ok = Await client.SetStayAliveAsync(enabled)
        If IsDisposed Then Return
        If ok Then
            LogConsole(If(enabled,
                "Keep daemon alive enabled: the background control daemon will stay running after closing PQShell.",
                "Keep daemon alive disabled: the background control daemon will stop shortly after the last window closes."))
        ElseIf Not client.IsConnected Then
            LogConsole("Saved Keep daemon alive preference; it will apply automatically once the daemon reconnects.")
        Else
            LogConsole("Could not update daemon stay-alive setting.")
        End If
    End Sub

    ' ---- daemon priority-lane command routing ----

    Private Shared Function TryResolveActionLane(verb As String) As DaemonCommandLane?
        Dim lane As DaemonCommandLane
        If ActionQueue.TryClassifyLane(verb, lane) Then
            Return lane
        End If
        Return Nothing
    End Function

    Private Shared Function ConvertActionResultToCliResult(result As DaemonActionResult) As CliResult
        If result Is Nothing Then
            Return New CliResult With {.ExitCode = -1, .ErrorOutput = "Daemon returned no result."}
        End If
        Return New CliResult With {
            .ExitCode = result.ExitCode,
            .Output = If(result.Output, ""),
            .ErrorOutput = If(result.ErrorOutput, "")
        }
    End Function

    Private Shared Function IsDaemonDisconnectedResult(result As DaemonActionResult) As Boolean
        Return result Is Nothing OrElse
               (Not result.Ok AndAlso (result.Rejected OrElse result.ExitCode = -2 OrElse
                (result.ExitCode = -1 AndAlso
                 String.Equals(result.ErrorOutput, "Daemon is not connected.", StringComparison.Ordinal))))
    End Function

    Private Shared Function IsDaemonTransientReadFailure(result As DaemonActionResult) As Boolean
        If IsDaemonDisconnectedResult(result) Then Return True
        Dim err = If(result.ErrorOutput, "")
        Return Not result.Ok AndAlso (
            String.Equals(err, "Daemon connection closed.", StringComparison.Ordinal) OrElse
            String.Equals(err, "Daemon client stopped.", StringComparison.Ordinal) OrElse
            err.StartsWith("Serialized frame exceeds maximum allowed size", StringComparison.OrdinalIgnoreCase))
    End Function

    Friend Async Function RunDaemonUrgentOrCliAsync(verb As String, daemonArgs As String(), fallbackCliArgs As String()) As Task(Of CliResult)
        Dim client = _daemonClient
        If client IsNot Nothing AndAlso client.IsConnected Then
            Dim daemonRes = Await client.SendUrgentAsync(verb, daemonArgs)
            If IsDisposed Then Return ConvertActionResultToCliResult(daemonRes)
            If Not IsDaemonDisconnectedResult(daemonRes) Then
                Return ConvertActionResultToCliResult(daemonRes)
            End If
        End If
        Dim cliRes = Await PqCli.RunSilentAsync(fallbackCliArgs)
        If IsDisposed Then Return cliRes
        Return cliRes
    End Function

    Friend Async Function RunDaemonMutationOrCliAsync(verb As String, daemonArgs As String(), targetRepoKey As String, fallbackCliArgs As String()) As Task(Of CliResult)
        Dim client = _daemonClient
        If client IsNot Nothing AndAlso client.IsConnected Then
            Dim daemonRes = Await client.SendMutationAsync(verb, daemonArgs, targetRepoKey)
            If IsDisposed Then Return ConvertActionResultToCliResult(daemonRes)
            If Not IsDaemonDisconnectedResult(daemonRes) Then
                Return ConvertActionResultToCliResult(daemonRes)
            End If
        End If
        Dim cliRes = Await PqCli.RunSilentAsync(fallbackCliArgs)
        If IsDisposed Then Return cliRes
        Return cliRes
    End Function

    Friend Async Function RunDaemonReadOrCliAsync(verb As String, daemonArgs As String(), fallbackCliArgs As String()) As Task(Of CliResult)
        Dim client = _daemonClient
        If client IsNot Nothing AndAlso client.IsConnected Then
            Dim daemonRes = Await client.RequestReadAsync(verb, daemonArgs)
            If IsDisposed Then Return ConvertActionResultToCliResult(daemonRes)
            If Not IsDaemonTransientReadFailure(daemonRes) Then
                Return ConvertActionResultToCliResult(daemonRes)
            End If
        End If
        Dim cliRes = Await PqCli.RunSilentAsync(fallbackCliArgs)
        If IsDisposed Then Return cliRes
        Return cliRes
    End Function
End Class
