Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

''' <summary>
''' High-signal desktop notification categories supported by PQShell.
''' Routine pass completions remain silent by default per CANONR-0927 Section 7.
''' </summary>
Public Enum NotificationKind
    WorkerStall = 0
    ProviderLimit = 1
    RedNightly = 2
    BuildDelivered = 3
    SessionWaiting = 4
    RoutinePass = 5
End Enum

''' <summary>
''' Alert severity governing single-click non-critical muting from the system tray.
''' </summary>
Public Enum NotificationSeverity
    NonCritical = 0
    Critical = 1
End Enum

''' <summary>
''' User notification and quiet-hours preferences persisted inside ui-state.json.
''' </summary>
Public Class NotificationSettings
    Public Property NotificationsEnabled As Boolean = True
    Public Property MuteNonCritical As Boolean = False
    Public Property QuietHoursEnabled As Boolean = False
    Public Property QuietStartHour As Integer = NotificationService.DefaultQuietStartHour
    Public Property QuietEndHour As Integer = NotificationService.DefaultQuietEndHour
    Public Property RoutinePassNotifications As Boolean = False
    Public Property WorkerStallMinutes As Integer = NotificationService.DefaultWorkerStallMinutes

    Public Function Clone() As NotificationSettings
        Return New NotificationSettings With {
            .NotificationsEnabled = NotificationsEnabled,
            .MuteNonCritical = MuteNonCritical,
            .QuietHoursEnabled = QuietHoursEnabled,
            .QuietStartHour = NotificationService.NormalizeHour(QuietStartHour),
            .QuietEndHour = NotificationService.NormalizeHour(QuietEndHour),
            .RoutinePassNotifications = RoutinePassNotifications,
            .WorkerStallMinutes = Math.Max(1, WorkerStallMinutes)
        }
    End Function

    Public Shared Function FromUiState(state As UiStateData) As NotificationSettings
        If state Is Nothing Then Return New NotificationSettings()
        Return New NotificationSettings With {
            .NotificationsEnabled = state.NotificationsEnabled,
            .MuteNonCritical = state.MuteNonCritical,
            .QuietHoursEnabled = state.QuietHoursEnabled,
            .QuietStartHour = NotificationService.NormalizeHour(state.QuietStartHour),
            .QuietEndHour = NotificationService.NormalizeHour(state.QuietEndHour)
        }
    End Function

    Public Sub CopyToUiState(state As UiStateData)
        If state Is Nothing Then Return
        state.NotificationsEnabled = NotificationsEnabled
        state.MuteNonCritical = MuteNonCritical
        state.QuietHoursEnabled = QuietHoursEnabled
        state.QuietStartHour = NotificationService.NormalizeHour(QuietStartHour)
        state.QuietEndHour = NotificationService.NormalizeHour(QuietEndHour)
    End Sub
End Class

''' <summary>
''' Active or recently fired notification record tracked for deduplication and click routing.
''' </summary>
Public Class NotificationRecord
    Public Property AlertKey As String = ""
    Public Property Kind As NotificationKind = NotificationKind.WorkerStall
    Public Property Severity As NotificationSeverity = NotificationSeverity.NonCritical
    Public Property Title As String = ""
    Public Property Message As String = ""
    Public Property TargetRepo As String = ""
    Public Property TargetTicket As String = ""
    Public Property TargetWorkerSlot As Integer? = Nothing
    Public Property TargetProvider As String = ""
    Public Property TargetVersion As String = ""
    Public Property TargetSessionId As String = ""
    Public Property FirstSeenUtc As DateTimeOffset = DateTimeOffset.UtcNow
    Public Property LastSeenUtc As DateTimeOffset = DateTimeOffset.UtcNow
    Public Property TriggerCount As Integer = 1
    Public Property WasDeliveredToOs As Boolean = False
    Public Property SuppressedReason As String = ""

    Public Function Clone() As NotificationRecord
        Return New NotificationRecord With {
            .AlertKey = AlertKey,
            .Kind = Kind,
            .Severity = Severity,
            .Title = Title,
            .Message = Message,
            .TargetRepo = TargetRepo,
            .TargetTicket = TargetTicket,
            .TargetWorkerSlot = TargetWorkerSlot,
            .TargetProvider = TargetProvider,
            .TargetVersion = TargetVersion,
            .TargetSessionId = TargetSessionId,
            .FirstSeenUtc = FirstSeenUtc,
            .LastSeenUtc = LastSeenUtc,
            .TriggerCount = TriggerCount,
            .WasDeliveredToOs = WasDeliveredToOs,
            .SuppressedReason = SuppressedReason
        }
    End Function
End Class

''' <summary>
''' Resolved WindowManager navigation destination for a clicked notification.
''' </summary>
Public Class NotificationRouteTarget
    Public Property WindowKind As String = ""
    Public Property InstanceKey As String = ""
    Public Property WorkerSlot As Integer? = Nothing
    Public Property RepoKey As String = ""
    Public Property TicketId As String = ""
    Public Property Provider As String = ""
    Public Property SessionId As String = ""
End Class

''' <summary>
''' Summary of one notification evaluation pass over live portfolio snapshots.
''' </summary>
Public Class NotificationEvaluationResult
    Public Property NewAlerts As New List(Of NotificationRecord)()
    Public Property DeliveredAlerts As New List(Of NotificationRecord)()
    Public Property DeduplicatedKeys As New List(Of String)()
    Public Property ClearedKeys As New List(Of String)()
    Public Property SuppressedCount As Integer = 0
End Class

''' <summary>
''' Manages high-signal Windows desktop notifications via TrayService with alert deduplication,
''' quiet hours, single-click tray mute toggle, and click routing to the exact relevant window.
''' </summary>
Public Class NotificationService
    Implements IDisposable

    Public Const DefaultWorkerStallMinutes As Integer = 15
    Public Const DefaultQuietStartHour As Integer = 22
    Public Const DefaultQuietEndHour As Integer = 8
    Public Const DefaultBalloonTimeoutMs As Integer = 6000
    Public Const MaxDeliveredBuildMemory As Integer = 500

    Private ReadOnly _trayService As TrayService
    Private ReadOnly _balloonSender As Action(Of Integer, String, String, ToolTipIcon)
    Private ReadOnly _syncRoot As New Object()
    Private ReadOnly _activeAlerts As New Dictionary(Of String, NotificationRecord)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _knownLastBuilds As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _deliveredBuildKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _deliveredBuildOrder As New Queue(Of String)()

    Private _settings As NotificationSettings
    Private _hasReleaseBaseline As Boolean = False
    Private _lastDisplayedNotification As NotificationRecord = Nothing
    Private _disposed As Boolean = False

    Public Event SettingsChanged As EventHandler(Of NotificationSettings)
    Public Event NotificationClicked As EventHandler(Of NotificationRecord)

    Public Sub New(
        trayService As TrayService,
        Optional initialSettings As NotificationSettings = Nothing,
        Optional balloonSender As Action(Of Integer, String, String, ToolTipIcon) = Nothing
    )
        _trayService = trayService
        _settings = If(initialSettings IsNot Nothing, initialSettings.Clone(), New NotificationSettings())
        _balloonSender = balloonSender
        If _trayService IsNot Nothing Then
            AddHandler _trayService.BalloonTipClicked, AddressOf OnTrayBalloonTipClicked
        End If
    End Sub

    Public ReadOnly Property Settings As NotificationSettings
        Get
            SyncLock _syncRoot
                Return _settings.Clone()
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property ActiveAlertCount As Integer
        Get
            SyncLock _syncRoot
                Return _activeAlerts.Count
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LastDisplayedNotification As NotificationRecord
        Get
            SyncLock _syncRoot
                Return If(_lastDisplayedNotification IsNot Nothing, _lastDisplayedNotification.Clone(), Nothing)
            End SyncLock
        End Get
    End Property

    Public Function GetActiveAlerts() As List(Of NotificationRecord)
        SyncLock _syncRoot
            Return _activeAlerts.Values.Select(Function(r) r.Clone()).ToList()
        End SyncLock
    End Function

    Public Shared Function NormalizeHour(hour As Integer) As Integer
        Dim modVal = hour Mod 24
        If modVal < 0 Then modVal += 24
        Return modVal
    End Function

    Public Shared Function IsInQuietHours(localHour As Integer, startHour As Integer, endHour As Integer) As Boolean
        Dim h = NormalizeHour(localHour)
        Dim s = NormalizeHour(startHour)
        Dim e = NormalizeHour(endHour)
        If s = e Then Return False
        If s < e Then Return h >= s AndAlso h < e
        Return h >= s OrElse h < e
    End Function

    Public Shared Function FormatQuietHoursWindow(startHour As Integer, endHour As Integer) As String
        Dim s = NormalizeHour(startHour)
        Dim e = NormalizeHour(endHour)
        Return $"{s.ToString("00", CultureInfo.InvariantCulture)}:00-{e.ToString("00", CultureInfo.InvariantCulture)}:00"
    End Function

    Public Shared Function GetSeverity(kind As NotificationKind) As NotificationSeverity
        Select Case kind
            Case NotificationKind.WorkerStall, NotificationKind.RedNightly
                Return NotificationSeverity.Critical
            Case Else
                Return NotificationSeverity.NonCritical
        End Select
    End Function

    Public Shared Function GetBalloonIcon(kind As NotificationKind) As ToolTipIcon
        Select Case kind
            Case NotificationKind.RedNightly
                Return ToolTipIcon.Error
            Case NotificationKind.WorkerStall, NotificationKind.ProviderLimit
                Return ToolTipIcon.Warning
            Case Else
                Return ToolTipIcon.Info
        End Select
    End Function

    Public Shared Function ShouldSuppressDelivery(
        severity As NotificationSeverity,
        settings As NotificationSettings,
        localHour As Integer,
        ByRef reason As String
    ) As Boolean
        reason = ""
        If settings Is Nothing Then Return False
        If Not settings.NotificationsEnabled Then
            reason = "disabled"
            Return True
        End If
        If settings.QuietHoursEnabled AndAlso IsInQuietHours(localHour, settings.QuietStartHour, settings.QuietEndHour) Then
            reason = "quiet-hours"
            Return True
        End If
        If settings.MuteNonCritical AndAlso severity <> NotificationSeverity.Critical Then
            reason = "muted-non-critical"
            Return True
        End If
        Return False
    End Function

    Public Shared Function BuildWorkerStallKey(slot As Integer, ticket As String) As String
        Dim cleanTicket = If(ticket, "").Trim()
        If cleanTicket.Length = 0 Then cleanTicket = "unknown"
        Return $"stall:{slot.ToString(CultureInfo.InvariantCulture)}:{cleanTicket}"
    End Function

    Public Shared Function BuildProviderLimitKey(provider As String) As String
        Dim cleanProvider = If(provider, "").Trim()
        If cleanProvider.Length = 0 Then cleanProvider = "unknown"
        Return $"limit:{cleanProvider}"
    End Function

    Public Shared Function BuildNightlyKey(repoKey As String) As String
        Dim cleanRepo = If(repoKey, "").Trim()
        If cleanRepo.Length = 0 Then cleanRepo = "portfolio"
        Return $"nightly:{cleanRepo}"
    End Function

    Public Shared Function BuildDeliveryKey(repoKey As String, version As String) As String
        Dim cleanRepo = If(repoKey, "").Trim()
        If cleanRepo.Length = 0 Then cleanRepo = "portfolio"
        Dim cleanVer = If(version, "").Trim()
        If cleanVer.Length = 0 Then cleanVer = "unknown"
        Return $"delivery:{cleanRepo}:{cleanVer}"
    End Function

    Public Shared Function BuildWaitingSessionKey(sessionId As String) As String
        Dim cleanId = If(sessionId, "").Trim()
        If cleanId.Length = 0 Then cleanId = "unknown"
        Return $"waiting:{cleanId}"
    End Function

    Public Shared Function ExtractBuildVersion(lastBuild As String) As String
        Dim text = If(lastBuild, "").Trim()
        If text.Length = 0 Then Return ""
        Dim parts = text.Split(New Char() {" "c, ControlChars.Tab}, StringSplitOptions.RemoveEmptyEntries)
        Return If(parts.Length > 0, parts(0).Trim(), text)
    End Function

    Public Shared Function ResolveRouteTarget(record As NotificationRecord) As NotificationRouteTarget
        Dim route As New NotificationRouteTarget()
        If record Is Nothing Then Return route

        route.RepoKey = If(record.TargetRepo, "").Trim()
        route.TicketId = If(record.TargetTicket, "").Trim()
        route.WorkerSlot = record.TargetWorkerSlot
        route.Provider = If(record.TargetProvider, "").Trim()
        route.SessionId = If(record.TargetSessionId, "").Trim()

        Select Case record.Kind
            Case NotificationKind.WorkerStall
                route.WindowKind = WindowManager.KindPanelWorkers
            Case NotificationKind.ProviderLimit
                route.WindowKind = WindowManager.KindProviderLimits
            Case NotificationKind.BuildDelivered
                route.WindowKind = WindowManager.KindPanelReleases
            Case NotificationKind.RedNightly
                If route.RepoKey.Length > 0 Then
                    route.WindowKind = WindowManager.KindProjectWorkspace
                    route.InstanceKey = route.RepoKey
                Else
                    route.WindowKind = WindowManager.KindOpenProblems
                End If
            Case NotificationKind.SessionWaiting
                route.WindowKind = WindowManager.KindSessions
            Case Else
                route.WindowKind = WindowManager.KindPanelPasses
        End Select

        Return route
    End Function

    Public Sub UpdateSettings(newSettings As NotificationSettings)
        If _disposed OrElse newSettings Is Nothing Then Return
        Dim copy As NotificationSettings
        SyncLock _syncRoot
            _settings = newSettings.Clone()
            copy = _settings.Clone()
        End SyncLock
        RaiseEvent SettingsChanged(Me, copy)
    End Sub

    Public Function ToggleMuteNonCritical() As Boolean
        Dim copy As NotificationSettings
        SyncLock _syncRoot
            _settings.MuteNonCritical = Not _settings.MuteNonCritical
            copy = _settings.Clone()
        End SyncLock
        RaiseEvent SettingsChanged(Me, copy)
        Return copy.MuteNonCritical
    End Function

    Public Function ToggleNotificationsEnabled() As Boolean
        Dim copy As NotificationSettings
        SyncLock _syncRoot
            _settings.NotificationsEnabled = Not _settings.NotificationsEnabled
            copy = _settings.Clone()
        End SyncLock
        RaiseEvent SettingsChanged(Me, copy)
        Return copy.NotificationsEnabled
    End Function

    Public Function ToggleQuietHoursEnabled() As Boolean
        Dim copy As NotificationSettings
        SyncLock _syncRoot
            _settings.QuietHoursEnabled = Not _settings.QuietHoursEnabled
            copy = _settings.Clone()
        End SyncLock
        RaiseEvent SettingsChanged(Me, copy)
        Return copy.QuietHoursEnabled
    End Function

    Public Function Evaluate(
        workers As IEnumerable(Of WorkerInfo),
        limitHolds As IEnumerable(Of ProviderLimitHoldInfo),
        nightly As PortfolioNightlySummary,
        releases As ReleasesSnapshot,
        activeSessions As IEnumerable(Of SessionRecord),
        Optional recentPasses As IEnumerable(Of PassInfo) = Nothing,
        Optional nowLocal As DateTimeOffset? = Nothing
    ) As NotificationEvaluationResult
        Dim result As New NotificationEvaluationResult()
        If _disposed Then Return result

        Dim nowVal = If(nowLocal.HasValue, nowLocal.Value, DateTimeOffset.Now)
        Dim nowUtc = nowVal.ToUniversalTime()
        Dim localHour = nowVal.Hour

        Dim activeSettings As NotificationSettings
        SyncLock _syncRoot
            activeSettings = _settings.Clone()
        End SyncLock

        Dim candidates As New List(Of NotificationRecord)()
        Dim presentStateKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        ' 1. Stalled live workers
        Dim stallThreshold = Math.Max(1, activeSettings.WorkerStallMinutes)
        If workers IsNot Nothing Then
            For Each w In workers
                If w Is Nothing OrElse Not w.Alive Then Continue For
                If Not w.SeenMinutes.HasValue OrElse w.SeenMinutes.Value < stallThreshold Then Continue For

                Dim repoKey = If(w.Repository, "").Trim()
                Dim ticketId = If(w.Ticket, "").Trim()
                If repoKey.Length = 0 AndAlso ticketId.Length = 0 AndAlso Not String.IsNullOrWhiteSpace(w.DrainCarry) Then
                    Dim colon = w.DrainCarry.IndexOf(":"c)
                    If colon > 0 Then
                        repoKey = w.DrainCarry.Substring(0, colon).Trim()
                        ticketId = w.DrainCarry.Substring(colon + 1).Trim()
                    End If
                End If
                If ticketId.Length = 0 Then ticketId = If(repoKey.Length > 0, repoKey, "idle")

                Dim key = BuildWorkerStallKey(w.Slot, ticketId)
                presentStateKeys.Add(key)
                Dim targetText = If(repoKey.Length > 0 AndAlso ticketId <> repoKey, $"{repoKey}:{ticketId}", ticketId)
                candidates.Add(New NotificationRecord With {
                    .AlertKey = key,
                    .Kind = NotificationKind.WorkerStall,
                    .Severity = GetSeverity(NotificationKind.WorkerStall),
                    .Title = $"Worker {w.Slot} stalled",
                    .Message = $"{targetText} has no activity for {w.SeenMinutes.Value} min. Click to inspect workers.",
                    .TargetRepo = repoKey,
                    .TargetTicket = If(w.Ticket, "").Trim(),
                    .TargetWorkerSlot = w.Slot,
                    .FirstSeenUtc = nowUtc,
                    .LastSeenUtc = nowUtc
                })
            Next
        End If

        ' 2. Active provider limit holds
        If limitHolds IsNot Nothing Then
            For Each h In limitHolds
                If h Is Nothing OrElse String.IsNullOrWhiteSpace(h.Provider) Then Continue For
                Dim prov = h.Provider.Trim()
                Dim key = BuildProviderLimitKey(prov)
                presentStateKeys.Add(key)
                Dim detail = If(String.IsNullOrWhiteSpace(h.Summary), "limit hold active", h.Summary.Trim())
                candidates.Add(New NotificationRecord With {
                    .AlertKey = key,
                    .Kind = NotificationKind.ProviderLimit,
                    .Severity = GetSeverity(NotificationKind.ProviderLimit),
                    .Title = $"Provider limit: {prov}",
                    .Message = $"{prov} is held ({detail}). Click to open Limits.",
                    .TargetProvider = prov,
                    .FirstSeenUtc = nowUtc,
                    .LastSeenUtc = nowUtc
                })
            Next
        End If

        ' 3. Red nightly checks
        If nightly IsNot Nothing AndAlso nightly.RedRepos IsNot Nothing Then
            For Each rawRepo In nightly.RedRepos
                Dim repoKey = If(rawRepo, "").Trim()
                If repoKey.Length = 0 Then Continue For
                Dim key = BuildNightlyKey(repoKey)
                presentStateKeys.Add(key)
                candidates.Add(New NotificationRecord With {
                    .AlertKey = key,
                    .Kind = NotificationKind.RedNightly,
                    .Severity = GetSeverity(NotificationKind.RedNightly),
                    .Title = $"Red nightly: {repoKey}",
                    .Message = $"Nightly check is red for '{repoKey}'. Click to open project view.",
                    .TargetRepo = repoKey,
                    .FirstSeenUtc = nowUtc,
                    .LastSeenUtc = nowUtc
                })
            Next
        End If

        ' 4. Delivered release builds (silent baseline on first valid snapshot)
        If releases IsNot Nothing AndAlso releases.Ok AndAlso releases.Repos IsNot Nothing Then
            SyncLock _syncRoot
                If Not _hasReleaseBaseline Then
                    For Each r In releases.Repos
                        If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.Key) Then Continue For
                        Dim ver = ExtractBuildVersion(r.LastBuild)
                        If ver.Length > 0 Then
                            _knownLastBuilds(r.Key.Trim()) = ver
                        End If
                    Next
                    _hasReleaseBaseline = True
                Else
                    For Each r In releases.Repos
                        If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.Key) Then Continue For
                        Dim repoKey = r.Key.Trim()
                        Dim ver = ExtractBuildVersion(r.LastBuild)
                        If ver.Length = 0 Then Continue For

                        Dim prevVer = ""
                        _knownLastBuilds.TryGetValue(repoKey, prevVer)
                        If Not String.Equals(prevVer, ver, StringComparison.OrdinalIgnoreCase) Then
                            _knownLastBuilds(repoKey) = ver
                            Dim delivKey = BuildDeliveryKey(repoKey, ver)
                            If RememberDeliveredBuildLocked(delivKey) Then
                                candidates.Add(New NotificationRecord With {
                                    .AlertKey = delivKey,
                                    .Kind = NotificationKind.BuildDelivered,
                                    .Severity = GetSeverity(NotificationKind.BuildDelivered),
                                    .Title = $"Build delivered: {repoKey}",
                                    .Message = $"Release build {ver} is ready for '{repoKey}'. Click to open Releases.",
                                    .TargetRepo = repoKey,
                                    .TargetVersion = ver,
                                    .FirstSeenUtc = nowUtc,
                                    .LastSeenUtc = nowUtc
                                })
                            End If
                        End If
                    Next
                End If
            End SyncLock
        End If

        ' 5. Interactive sessions waiting for input
        If activeSessions IsNot Nothing Then
            For Each s In activeSessions
                If s Is Nothing OrElse s.State <> SessionState.WaitingForInput Then Continue For
                If String.IsNullOrWhiteSpace(s.SessionId) Then Continue For
                Dim rec = BuildWaitingSessionRecord(s, nowUtc)
                presentStateKeys.Add(rec.AlertKey)
                candidates.Add(rec)
            Next
        End If

        ' 6. Routine pass completions stay silent by default per CANONR-0927 Section 7
        If activeSettings.RoutinePassNotifications AndAlso recentPasses IsNot Nothing Then
            ' Deliberately omitted from default high-signal alerts unless explicitly enabled by caller.
        End If

        Dim toDeliver As New List(Of NotificationRecord)()
        SyncLock _syncRoot
            ' Clear resolved state-based alerts so future re-occurrences fire cleanly
            Dim staleKeys As New List(Of String)()
            For Each kv In _activeAlerts
                If IsStateBasedKind(kv.Value.Kind) AndAlso Not presentStateKeys.Contains(kv.Key) Then
                    staleKeys.Add(kv.Key)
                End If
            Next
            For Each staleKey In staleKeys
                _activeAlerts.Remove(staleKey)
                result.ClearedKeys.Add(staleKey)
            Next

            For Each cand In candidates
                Dim existing As NotificationRecord = Nothing
                If _activeAlerts.TryGetValue(cand.AlertKey, existing) Then
                    existing.TriggerCount += 1
                    existing.LastSeenUtc = nowUtc
                    existing.Message = cand.Message
                    result.DeduplicatedKeys.Add(cand.AlertKey)
                    Continue For
                End If

                Dim reason = ""
                Dim suppressed = ShouldSuppressDelivery(cand.Severity, activeSettings, localHour, reason)
                cand.WasDeliveredToOs = Not suppressed
                cand.SuppressedReason = reason
                _activeAlerts(cand.AlertKey) = cand
                result.NewAlerts.Add(cand.Clone())
                If suppressed Then
                    result.SuppressedCount += 1
                Else
                    toDeliver.Add(cand.Clone())
                End If
            Next
        End SyncLock

        If toDeliver.Count > 0 Then
            Dim chosen = toDeliver _
                .OrderByDescending(Function(r) CInt(r.Severity)) _
                .ThenBy(Function(r) CInt(r.Kind)) _
                .First()
            DispatchBalloon(chosen)
            result.DeliveredAlerts.AddRange(toDeliver)
        End If

        Return result
    End Function

    Public Function NotifySessionWaiting(session As SessionRecord, Optional nowLocal As DateTimeOffset? = Nothing) As Boolean
        If _disposed OrElse session Is Nothing OrElse String.IsNullOrWhiteSpace(session.SessionId) Then Return False
        If session.State <> SessionState.WaitingForInput Then Return False

        Dim nowVal = If(nowLocal.HasValue, nowLocal.Value, DateTimeOffset.Now)
        Dim nowUtc = nowVal.ToUniversalTime()
        Dim localHour = nowVal.Hour
        Dim candidate = BuildWaitingSessionRecord(session, nowUtc)
        Dim shouldSend = False

        SyncLock _syncRoot
            Dim existing As NotificationRecord = Nothing
            If _activeAlerts.TryGetValue(candidate.AlertKey, existing) Then
                existing.TriggerCount += 1
                existing.LastSeenUtc = nowUtc
                existing.Message = candidate.Message
                Return False
            End If

            Dim reason = ""
            Dim suppressed = ShouldSuppressDelivery(candidate.Severity, _settings, localHour, reason)
            candidate.WasDeliveredToOs = Not suppressed
            candidate.SuppressedReason = reason
            _activeAlerts(candidate.AlertKey) = candidate
            shouldSend = Not suppressed
        End SyncLock

        If shouldSend Then
            DispatchBalloon(candidate.Clone())
            Return True
        End If
        Return False
    End Function

    Public Sub ClearSessionWaiting(sessionId As String)
        If _disposed OrElse String.IsNullOrWhiteSpace(sessionId) Then Return
        Dim key = BuildWaitingSessionKey(sessionId)
        SyncLock _syncRoot
            _activeAlerts.Remove(key)
        End SyncLock
    End Sub

    Public Sub HandleBalloonClicked()
        If _disposed Then Return
        Dim target As NotificationRecord = Nothing
        SyncLock _syncRoot
            If _lastDisplayedNotification IsNot Nothing Then
                target = _lastDisplayedNotification.Clone()
            End If
        End SyncLock
        If target IsNot Nothing Then
            RaiseEvent NotificationClicked(Me, target)
        End If
    End Sub

    Public Function CreateTrayMenuItems(onOpenSettings As Action) As IEnumerable(Of ToolStripItem)
        Dim snapshot = Settings
        Dim items As New List(Of ToolStripItem)()

        Dim miMute As New ToolStripMenuItem("Mute non-critical alerts") With {
            .Name = "miMuteNonCriticalAlerts",
            .Checked = snapshot.MuteNonCritical,
            .CheckOnClick = False,
            .ToolTipText = "Silences provider limit, build delivery, and waiting-session alerts while keeping critical alerts active"
        }
        AddHandler miMute.Click, Sub() ToggleMuteNonCritical()
        items.Add(miMute)

        Dim miNotifications As New ToolStripMenuItem("Notifications & Quiet Hours") With {
            .Name = "miNotificationsMenu"
        }

        Dim miEnabled As New ToolStripMenuItem("Enable desktop notifications") With {
            .Name = "miNotificationsEnabled",
            .Checked = snapshot.NotificationsEnabled,
            .CheckOnClick = False
        }
        AddHandler miEnabled.Click, Sub() ToggleNotificationsEnabled()
        miNotifications.DropDownItems.Add(miEnabled)

        Dim windowText = FormatQuietHoursWindow(snapshot.QuietStartHour, snapshot.QuietEndHour)
        Dim miQuiet As New ToolStripMenuItem($"Quiet hours ({windowText})") With {
            .Name = "miQuietHoursToggle",
            .Checked = snapshot.QuietHoursEnabled,
            .CheckOnClick = False
        }
        AddHandler miQuiet.Click, Sub() ToggleQuietHoursEnabled()
        miNotifications.DropDownItems.Add(miQuiet)

        miNotifications.DropDownItems.Add(New ToolStripSeparator())

        Dim miConfigure As New ToolStripMenuItem("Configure quiet hours..") With {
            .Name = "miConfigureQuietHours"
        }
        If onOpenSettings IsNot Nothing Then
            AddHandler miConfigure.Click, Sub() onOpenSettings.Invoke()
        Else
            miConfigure.Enabled = False
        End If
        miNotifications.DropDownItems.Add(miConfigure)

        items.Add(miNotifications)
        Return items
    End Function

    Public Shared Function ShowSettingsDialog(owner As IWin32Window, current As NotificationSettings) As NotificationSettings
        Dim baseSettings = If(current IsNot Nothing, current.Clone(), New NotificationSettings())

        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = "Notifications & Quiet Hours"
            dlg.Font = New Font("Segoe UI", 9.0F)
            dlg.ClientSize = New Size(430, 260)
            dlg.MinimumSize = New Size(350, 235)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.ShowInTaskbar = False
            dlg.StartPosition = If(owner IsNot Nothing, FormStartPosition.CenterParent, FormStartPosition.CenterScreen)

            Dim tbl As New TableLayoutPanel With {
                .Dock = DockStyle.Fill,
                .Padding = New Padding(12),
                .ColumnCount = 1,
                .RowCount = 6
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim chkEnabled As New CheckBox With {
                .Name = "chkNotificationsEnabled",
                .Text = "Enable desktop notifications for high-signal events",
                .AutoSize = True,
                .Checked = baseSettings.NotificationsEnabled,
                .Margin = New Padding(0, 0, 0, 6)
            }
            Dim chkMuteNonCritical As New CheckBox With {
                .Name = "chkMuteNonCritical",
                .Text = "Mute non-critical alerts (keeps worker stalls and red nightlies)",
                .AutoSize = True,
                .Checked = baseSettings.MuteNonCritical,
                .Margin = New Padding(0, 0, 0, 6)
            }
            Dim chkQuietHours As New CheckBox With {
                .Name = "chkQuietHoursEnabled",
                .Text = "Silence all desktop popups during quiet hours",
                .AutoSize = True,
                .Checked = baseSettings.QuietHoursEnabled,
                .Margin = New Padding(0, 4, 0, 6)
            }

            Dim pnlHours As New FlowLayoutPanel With {
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.LeftToRight,
                .AutoSize = True,
                .WrapContents = True,
                .Margin = New Padding(20, 0, 0, 8)
            }
            Dim lblStart As New Label With {.Text = "Start hour (0-23):", .AutoSize = True, .Margin = New Padding(0, 5, 4, 0)}
            Dim numStart As New NumericUpDown With {
                .Name = "numQuietStartHour",
                .Minimum = 0,
                .Maximum = 23,
                .Value = NormalizeHour(baseSettings.QuietStartHour),
                .Width = 60,
                .Margin = New Padding(0, 0, 12, 0),
                .AccessibleName = "Quiet hours start hour"
            }
            Dim lblEnd As New Label With {.Text = "End hour (0-23):", .AutoSize = True, .Margin = New Padding(0, 5, 4, 0)}
            Dim numEnd As New NumericUpDown With {
                .Name = "numQuietEndHour",
                .Minimum = 0,
                .Maximum = 23,
                .Value = NormalizeHour(baseSettings.QuietEndHour),
                .Width = 60,
                .AccessibleName = "Quiet hours end hour"
            }
            pnlHours.Controls.AddRange({lblStart, numStart, lblEnd, numEnd})

            Dim syncHoursEnabled = Sub()
                                       pnlHours.Enabled = chkQuietHours.Checked
                                   End Sub
            syncHoursEnabled()
            AddHandler chkQuietHours.CheckedChanged, Sub() syncHoursEnabled()

            Dim lblHint As New Label With {
                .Text = "Routine pass completions remain silent by default. Overnight windows such as 22:00-08:00 are supported.",
                .AutoSize = True,
                .Dock = DockStyle.Fill,
                .Margin = New Padding(0, 4, 0, 8)
            }

            Dim pnlButtons As New FlowLayoutPanel With {
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .Margin = Padding.Empty
            }
            Dim btnCancel As New Button With {
                .Text = "Cancel",
                .DialogResult = DialogResult.Cancel,
                .AutoSize = True,
                .MinimumSize = New Size(82, 30)
            }
            Dim btnSave As New Button With {
                .Text = "Save",
                .DialogResult = DialogResult.OK,
                .AutoSize = True,
                .MinimumSize = New Size(82, 30)
            }
            pnlButtons.Controls.Add(btnCancel)
            pnlButtons.Controls.Add(btnSave)

            tbl.Controls.Add(chkEnabled, 0, 0)
            tbl.Controls.Add(chkMuteNonCritical, 0, 1)
            tbl.Controls.Add(chkQuietHours, 0, 2)
            tbl.Controls.Add(pnlHours, 0, 3)
            tbl.Controls.Add(lblHint, 0, 4)
            tbl.Controls.Add(pnlButtons, 0, 5)

            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnSave
            dlg.CancelButton = btnCancel
            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            Dim result = If(owner IsNot Nothing, dlg.ShowDialog(owner), dlg.ShowDialog())
            If result <> DialogResult.OK Then Return Nothing

            Return New NotificationSettings With {
                .NotificationsEnabled = chkEnabled.Checked,
                .MuteNonCritical = chkMuteNonCritical.Checked,
                .QuietHoursEnabled = chkQuietHours.Checked,
                .QuietStartHour = CInt(numStart.Value),
                .QuietEndHour = CInt(numEnd.Value),
                .RoutinePassNotifications = baseSettings.RoutinePassNotifications,
                .WorkerStallMinutes = baseSettings.WorkerStallMinutes
            }
        End Using
    End Function

    Private Shared Function BuildWaitingSessionRecord(session As SessionRecord, nowUtc As DateTimeOffset) As NotificationRecord
        Dim target = If(session.Scope = SessionScopeKind.Ticket AndAlso Not String.IsNullOrWhiteSpace(session.TicketId),
                        If(String.IsNullOrWhiteSpace(session.RepoKey), session.TicketId.Trim(), $"{session.RepoKey.Trim()}:{session.TicketId.Trim()}"),
                        If(String.IsNullOrWhiteSpace(session.RepoKey), session.SessionId.Trim(), session.RepoKey.Trim()))
        Return New NotificationRecord With {
            .AlertKey = BuildWaitingSessionKey(session.SessionId),
            .Kind = NotificationKind.SessionWaiting,
            .Severity = GetSeverity(NotificationKind.SessionWaiting),
            .Title = $"Session waiting: {target}",
            .Message = $"Interactive {session.Runtime} session needs input. Click to open Sessions.",
            .TargetRepo = If(session.RepoKey, "").Trim(),
            .TargetTicket = If(session.TicketId, "").Trim(),
            .TargetSessionId = session.SessionId.Trim(),
            .FirstSeenUtc = nowUtc,
            .LastSeenUtc = nowUtc
        }
    End Function

    Private Shared Function IsStateBasedKind(kind As NotificationKind) As Boolean
        Select Case kind
            Case NotificationKind.WorkerStall,
                 NotificationKind.ProviderLimit,
                 NotificationKind.RedNightly,
                 NotificationKind.SessionWaiting
                Return True
            Case Else
                Return False
        End Select
    End Function

    Private Function RememberDeliveredBuildLocked(deliveryKey As String) As Boolean
        If _deliveredBuildKeys.Contains(deliveryKey) Then Return False
        _deliveredBuildKeys.Add(deliveryKey)
        _deliveredBuildOrder.Enqueue(deliveryKey)
        While _deliveredBuildOrder.Count > MaxDeliveredBuildMemory
            Dim oldest = _deliveredBuildOrder.Dequeue()
            _deliveredBuildKeys.Remove(oldest)
        End While
        Return True
    End Function

    Private Sub DispatchBalloon(record As NotificationRecord)
        If _disposed OrElse record Is Nothing Then Return
        SyncLock _syncRoot
            _lastDisplayedNotification = record.Clone()
        End SyncLock
        Dim icon = GetBalloonIcon(record.Kind)
        If _balloonSender IsNot Nothing Then
            _balloonSender.Invoke(DefaultBalloonTimeoutMs, record.Title, record.Message, icon)
        ElseIf _trayService IsNot Nothing Then
            _trayService.ShowBalloonTip(DefaultBalloonTimeoutMs, record.Title, record.Message, icon)
        End If
    End Sub

    Private Sub OnTrayBalloonTipClicked(sender As Object, e As EventArgs)
        HandleBalloonClicked()
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True
        If _trayService IsNot Nothing Then
            RemoveHandler _trayService.BalloonTipClicked, AddressOf OnTrayBalloonTipClicked
        End If
    End Sub
End Class
