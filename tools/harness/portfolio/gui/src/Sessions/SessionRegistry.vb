Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization

''' <summary>
''' Event payload raised whenever a tracked session changes state or appears in the registry.
''' </summary>
Public Class SessionStateChangedEventArgs
    Inherits EventArgs

    Public ReadOnly Property Session As SessionRecord
    Public ReadOnly Property PreviousState As SessionState
    Public ReadOnly Property NewState As SessionState
    Public ReadOnly Property IsNewSession As Boolean

    Public Sub New(session As SessionRecord, previousState As SessionState, newState As SessionState, isNewSession As Boolean)
        Me.Session = session
        Me.PreviousState = previousState
        Me.NewState = newState
        Me.IsNewSession = isNewSession
    End Sub
End Class

''' <summary>
''' Persistent document format for bounded recent sessions (sessions-history.json).
''' </summary>
Public Class SessionHistoryDocument
    Public Property SchemaVersion As Integer = SessionRegistry.CurrentSchemaVersion
    Public Property UpdatedAtUtc As String = ""
    Public Property Sessions As New List(Of SessionRecord)()
End Class

''' <summary>
''' Maintains the live Active Sessions collection and bounded persisted Recent Sessions history
''' (up to 200 entries in sessions-history.json via FileDoCli), tracks live elapsed time,
''' raises state-change events outside locks, focuses/pops out active sessions, and supports
''' one-click resume via runtime-native resume flags or saved prompt context.
''' </summary>
Public Class SessionRegistry
    Public Const HistoryFileName As String = "sessions-history.json"
    Public Const CurrentSchemaVersion As Integer = 1
    Public Const MaxRecentEntries As Integer = 200

    Private Shared ReadOnly DefaultInstanceLock As New Object()
    Private Shared _defaultInstance As SessionRegistry

    Private Shared ReadOnly JsonOptions As JsonSerializerOptions = CreateJsonOptions()

    Private ReadOnly _stateLock As New Object()
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _detectorPaths As SessionDetectorPaths
    Private ReadOnly _activeSessions As New Dictionary(Of String, SessionRecord)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _recentSessions As New List(Of SessionRecord)()

    Public Event SessionStateChanged As EventHandler(Of SessionStateChangedEventArgs)
    Public Event SessionsChanged As EventHandler

    Public Sub New(Optional portfolioRoot As String = Nothing, Optional detectorPaths As SessionDetectorPaths = Nothing)
        _portfolioRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), "", portfolioRoot.Trim())
        _detectorPaths = detectorPaths
        LoadHistory()
    End Sub

    Public Shared ReadOnly Property DefaultInstance As SessionRegistry
        Get
            SyncLock DefaultInstanceLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New SessionRegistry()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    Private Shared Function CreateJsonOptions() As JsonSerializerOptions
        Dim opts As New JsonSerializerOptions With {
            .WriteIndented = True,
            .PropertyNameCaseInsensitive = True
        }
        opts.Converters.Add(New JsonStringEnumConverter())
        Return opts
    End Function

    Public Shared Function GetHistoryPath(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        Return Path.Combine(root, HistoryFileName)
    End Function

    Public Shared Function FormatElapsed(elapsed As TimeSpan) As String
        Dim safe = If(elapsed < TimeSpan.Zero, TimeSpan.Zero, elapsed)
        If safe.TotalHours >= 1.0 Then
            Return String.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}:{2:00}", CInt(Math.Floor(safe.TotalHours)), safe.Minutes, safe.Seconds)
        End If
        Return String.Format(CultureInfo.InvariantCulture, "{0:00}m {1:00}s", safe.Minutes, safe.Seconds)
    End Function

    Public Shared Function SummarizePrompt(prompt As String, Optional maxLength As Integer = 140) As String
        If String.IsNullOrWhiteSpace(prompt) Then Return ""
        Dim singleLine = String.Join(" ", prompt.Split(New Char() {ControlChars.Cr, ControlChars.Lf, ControlChars.Tab}, StringSplitOptions.RemoveEmptyEntries)).Trim()
        If maxLength <= 4 OrElse singleLine.Length <= maxLength Then Return singleLine
        Return singleLine.Substring(0, maxLength - 2).TrimEnd() & ".."
    End Function

    Public Shared Function TrimRecentHistory(entries As IEnumerable(Of SessionRecord), Optional maxEntries As Integer = MaxRecentEntries) As List(Of SessionRecord)
        Dim cap = If(maxEntries <= 0, MaxRecentEntries, maxEntries)
        If entries Is Nothing Then Return New List(Of SessionRecord)()

        Dim byId As New Dictionary(Of String, SessionRecord)(StringComparer.OrdinalIgnoreCase)
        Dim order As New List(Of (SortKey As DateTime, Record As SessionRecord))()

        For Each item In entries
            If item Is Nothing OrElse String.IsNullOrWhiteSpace(item.SessionId) Then Continue For
            Dim key = item.SessionId.Trim()
            Dim sortKey = GetRecordSortTimestamp(item)
            Dim existing As SessionRecord = Nothing
            If byId.TryGetValue(key, existing) Then
                If sortKey >= GetRecordSortTimestamp(existing) Then
                    byId(key) = item.Clone()
                End If
            Else
                byId(key) = item.Clone()
            End If
        Next

        For Each rec In byId.Values
            order.Add((GetRecordSortTimestamp(rec), rec))
        Next

        Return order.
            OrderByDescending(Function(x) x.SortKey).
            ThenBy(Function(x) x.Record.SessionId, StringComparer.OrdinalIgnoreCase).
            Take(cap).
            Select(Function(x) x.Record).
            ToList()
    End Function

    Public Function GetActiveSessions() As List(Of SessionRecord)
        SyncLock _stateLock
            Return _activeSessions.Values.
                OrderByDescending(Function(r) GetRecordSortTimestamp(r)).
                Select(Function(r) r.Clone()).
                ToList()
        End SyncLock
    End Function

    Public Function GetRecentSessions() As List(Of SessionRecord)
        SyncLock _stateLock
            Return _recentSessions.Select(Function(r) r.Clone()).ToList()
        End SyncLock
    End Function

    Public Function GetSessionById(sessionId As String) As SessionRecord
        If String.IsNullOrWhiteSpace(sessionId) Then Return Nothing
        Dim key = sessionId.Trim()
        SyncLock _stateLock
            Dim active As SessionRecord = Nothing
            If _activeSessions.TryGetValue(key, active) Then
                Return active.Clone()
            End If
            For Each recent In _recentSessions
                If recent IsNot Nothing AndAlso String.Equals(recent.SessionId, key, StringComparison.OrdinalIgnoreCase) Then
                    Return recent.Clone()
                End If
            Next
        End SyncLock
        Return Nothing
    End Function

    Public Function GetElapsed(sessionId As String, Optional nowUtc As DateTime? = Nothing) As TimeSpan
        Dim rec = GetSessionById(sessionId)
        If rec Is Nothing Then Return TimeSpan.Zero
        Return rec.GetElapsed(nowUtc)
    End Function

    Public Function LaunchSession(
        request As SessionLaunchRequest,
        Optional preset As SessionPreset = Nothing,
        Optional hostOverride As ISessionHostAdapter = Nothing
    ) As (Record As SessionRecord, LaunchResult As SessionHostLaunchResult, Command As SessionCommandSpec)
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))

        Dim req = request.Clone()
        If String.IsNullOrWhiteSpace(req.SessionId) Then
            req.SessionId = $"s-{DateTime.UtcNow.ToString("yyyyMMddHHmmss", CultureInfo.InvariantCulture)}-{Guid.NewGuid().ToString("N").Substring(0, 8)}"
        End If

        Dim command = SessionCommandBuilder.Build(req, preset)
        Dim host = If(hostOverride, SessionHostRegistry.GetDefaultHost(req.PreferExternalTerminal))
        Dim nowIso = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        Dim renderedPrompt = SessionCommandBuilder.RenderPrompt(req, preset)

        Dim record As New SessionRecord With {
            .SessionId = req.SessionId,
            .RuntimeSessionId = If(req.ResumeSessionId, "").Trim(),
            .Scope = req.Scope,
            .Runtime = req.Runtime,
            .State = SessionState.Launching,
            .Safety = req.Safety,
            .RepoKey = If(req.RepoKey, "").Trim(),
            .RepoPath = If(req.RepoPath, "").Trim(),
            .TicketId = If(req.TicketId, "").Trim(),
            .TicketTitle = If(req.TicketTitle, "").Trim(),
            .PresetId = If(req.PresetId, If(preset IsNot Nothing, preset.Id, "")).Trim(),
            .PresetName = If(req.PresetName, If(preset IsNot Nothing, preset.Name, "")).Trim(),
            .PromptSummary = SummarizePrompt(renderedPrompt),
            .LastPrompt = renderedPrompt,
            .Model = If(req.ModelOverride, If(preset IsNot Nothing, preset.DefaultModel, "")).Trim(),
            .Effort = If(req.EffortOverride, If(preset IsNot Nothing, preset.DefaultEffort, "")).Trim(),
            .HostId = If(host IsNot Nothing, host.HostId, ExternalTerminalSessionHost.DefaultHostId),
            .HoldRobots = req.HoldRobots.GetValueOrDefault(False),
            .IsExternalDiscovered = False,
            .StartedAtUtc = nowIso,
            .LastActivityAtUtc = nowIso,
            .StatusDetail = "Launching"
        }

        Dim launchResult = host.Launch(req, command)
        Dim historyChanged = False
        Dim stateEventArgs As SessionStateChangedEventArgs = Nothing

        If launchResult IsNot Nothing AndAlso launchResult.Success Then
            record.HostId = If(String.IsNullOrWhiteSpace(launchResult.HostId), record.HostId, launchResult.HostId)
            record.HostHandle = If(launchResult.HostHandle, "")
            record.ProcessId = launchResult.ProcessId
            record.WindowHandle = launchResult.WindowHandle
            record.State = SessionState.Running
            record.StatusDetail = "Running"
            record.LastActivityAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)

            SyncLock _stateLock
                _activeSessions(record.SessionId) = record.Clone()
            End SyncLock
            stateEventArgs = New SessionStateChangedEventArgs(record.Clone(), SessionState.Launching, SessionState.Running, isNewSession:=True)
        Else
            record.State = SessionState.Failed
            record.EndedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            record.LastActivityAtUtc = record.EndedAtUtc
            record.StatusDetail = If(launchResult IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(launchResult.ErrorMessage),
                                     launchResult.ErrorMessage,
                                     "Launch failed")

            SyncLock _stateLock
                MoveToRecentLocked(record)
            End SyncLock
            historyChanged = True
            stateEventArgs = New SessionStateChangedEventArgs(record.Clone(), SessionState.Launching, SessionState.Failed, isNewSession:=True)
        End If

        If historyChanged Then
            SaveHistory()
        End If

        RaiseStateEvents(New List(Of SessionStateChangedEventArgs) From {stateEventArgs}, raiseListChanged:=True)
        Return (record.Clone(), If(launchResult, New SessionHostLaunchResult With {.Success = False, .ErrorMessage = "No host launch result."}), command)
    End Function

    Public Sub RegisterActiveSession(record As SessionRecord)
        If record Is Nothing Then Throw New ArgumentNullException(NameOf(record))
        If String.IsNullOrWhiteSpace(record.SessionId) Then Throw New ArgumentException("SessionId cannot be empty.", NameOf(record))

        Dim copy = record.Clone()
        If String.IsNullOrWhiteSpace(copy.StartedAtUtc) Then
            copy.StartedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        End If
        If String.IsNullOrWhiteSpace(copy.LastActivityAtUtc) Then
            copy.LastActivityAtUtc = copy.StartedAtUtc
        End If

        Dim isNew = False
        Dim prevState = copy.State
        SyncLock _stateLock
            Dim existing As SessionRecord = Nothing
            If _activeSessions.TryGetValue(copy.SessionId, existing) Then
                prevState = existing.State
            Else
                isNew = True
            End If
            _activeSessions(copy.SessionId) = copy.Clone()
        End SyncLock

        Dim events As New List(Of SessionStateChangedEventArgs)()
        If isNew OrElse prevState <> copy.State Then
            events.Add(New SessionStateChangedEventArgs(copy.Clone(), prevState, copy.State, isNew))
        End If
        RaiseStateEvents(events, raiseListChanged:=True)
    End Sub

    Public Sub RefreshStates(
        Optional repos As IEnumerable(Of RepoInfo) = Nothing,
        Optional workers As IEnumerable(Of WorkerInfo) = Nothing,
        Optional recentPasses As IEnumerable(Of PassInfo) = Nothing,
        Optional includeExternalDiscovery As Boolean = True,
        Optional nowUtc As DateTime? = Nothing
    )
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)
        Dim effectivePaths = If(_detectorPaths, SessionDetectorPaths.CreateDefault(If(_portfolioRoot.Length > 0, _portfolioRoot, Nothing)))

        Dim snapshot As List(Of SessionRecord)
        SyncLock _stateLock
            snapshot = _activeSessions.Values.Select(Function(r) r.Clone()).ToList()
        End SyncLock

        Dim transitions As New List(Of SessionStateChangedEventArgs)()
        Dim listChanged = False
        Dim historyChanged = False

        For Each rec In snapshot
            Dim host = SessionHostRegistry.ResolveHost(rec.HostId)
            Dim probe = SessionStateDetector.DetectState(rec, host, effectivePaths, workers, recentPasses, refNow)

            Dim prevState = rec.State
            Dim updated = rec.Clone()
            updated.State = probe.State
            If Not String.IsNullOrWhiteSpace(probe.RuntimeSessionId) Then
                updated.RuntimeSessionId = probe.RuntimeSessionId
            End If
            If Not String.IsNullOrWhiteSpace(probe.Model) Then
                updated.Model = probe.Model
            End If
            If probe.LastActivityUtc.HasValue Then
                updated.LastActivityAtUtc = probe.LastActivityUtc.Value.ToString("O", CultureInfo.InvariantCulture)
            End If
            If probe.ExitCode.HasValue Then
                updated.ExitCode = probe.ExitCode
            End If
            If Not String.IsNullOrWhiteSpace(probe.Detail) Then
                updated.StatusDetail = probe.Detail
            End If

            SyncLock _stateLock
                If updated.IsActive Then
                    _activeSessions(updated.SessionId) = updated.Clone()
                Else
                    If String.IsNullOrWhiteSpace(updated.EndedAtUtc) Then
                        updated.EndedAtUtc = refNow.ToString("O", CultureInfo.InvariantCulture)
                    End If
                    _activeSessions.Remove(updated.SessionId)
                    MoveToRecentLocked(updated)
                    historyChanged = True
                    listChanged = True
                End If
            End SyncLock

            If prevState <> updated.State Then
                transitions.Add(New SessionStateChangedEventArgs(updated.Clone(), prevState, updated.State, isNewSession:=False))
                listChanged = True
            End If
        Next

        If includeExternalDiscovery AndAlso repos IsNot Nothing Then
            Dim allTracked As List(Of SessionRecord)
            SyncLock _stateLock
                allTracked = _activeSessions.Values.Concat(_recentSessions).Select(Function(r) r.Clone()).ToList()
            End SyncLock

            Dim discovered = SessionStateDetector.DiscoverExternalSessions(repos, allTracked, effectivePaths, refNow)
            For Each ext In discovered
                Dim added = False
                SyncLock _stateLock
                    If Not _activeSessions.ContainsKey(ext.SessionId) Then
                        _activeSessions(ext.SessionId) = ext.Clone()
                        added = True
                    End If
                End SyncLock
                If added Then
                    transitions.Add(New SessionStateChangedEventArgs(ext.Clone(), SessionState.Launching, ext.State, isNewSession:=True))
                    listChanged = True
                End If
            Next
        End If

        If historyChanged Then
            SaveHistory()
        End If

        If transitions.Count > 0 OrElse listChanged Then
            RaiseStateEvents(transitions, listChanged)
        End If
    End Sub

    Public Function FocusSession(sessionId As String) As Boolean
        Dim rec = GetSessionById(sessionId)
        If rec Is Nothing Then Return False
        Return FocusSession(rec)
    End Function

    Public Function FocusSession(record As SessionRecord) As Boolean
        If record Is Nothing Then Return False
        Dim host = SessionHostRegistry.ResolveHost(record.HostId)
        If host Is Nothing Then Return False
        Dim ok = host.Focus(record)
        If ok AndAlso record.WindowHandle <> 0 Then
            SyncLock _stateLock
                Dim tracked As SessionRecord = Nothing
                If _activeSessions.TryGetValue(record.SessionId, tracked) Then
                    tracked.WindowHandle = record.WindowHandle
                End If
            End SyncLock
        End If
        Return ok
    End Function

    Public Function PopOutSession(sessionId As String) As SessionHostLaunchResult
        Dim rec = GetSessionById(sessionId)
        If rec Is Nothing Then
            Return New SessionHostLaunchResult With {
                .Success = False,
                .ErrorMessage = $"Session '{sessionId}' not found."
            }
        End If

        Dim command = SessionCommandBuilder.BuildResume(rec)
        Dim externalHost = SessionHostRegistry.ExternalFallback
        Dim result = externalHost.PopOut(rec, command)
        If result IsNot Nothing AndAlso result.Success Then
            SyncLock _stateLock
                Dim tracked As SessionRecord = Nothing
                If _activeSessions.TryGetValue(rec.SessionId, tracked) Then
                    tracked.HostId = result.HostId
                    tracked.HostHandle = result.HostHandle
                    tracked.ProcessId = result.ProcessId
                    tracked.WindowHandle = result.WindowHandle
                End If
            End SyncLock
            RaiseEvent SessionsChanged(Me, EventArgs.Empty)
        End If
        Return result
    End Function

    Public Function TerminateSession(sessionId As String) As Boolean
        Dim rec = GetSessionById(sessionId)
        If rec Is Nothing Then Return False

        Dim host = SessionHostRegistry.ResolveHost(rec.HostId)
        Dim killed = If(host IsNot Nothing, host.Terminate(rec), False)
        If killed Then
            Dim prevState = rec.State
            rec.State = SessionState.Finished
            rec.EndedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            rec.LastActivityAtUtc = rec.EndedAtUtc
            rec.StatusDetail = "Terminated by owner"
            SyncLock _stateLock
                _activeSessions.Remove(rec.SessionId)
                MoveToRecentLocked(rec)
            End SyncLock
            SaveHistory()
            RaiseStateEvents(New List(Of SessionStateChangedEventArgs) From {
                New SessionStateChangedEventArgs(rec.Clone(), prevState, SessionState.Finished, isNewSession:=False)
            }, raiseListChanged:=True)
        End If
        Return killed
    End Function

    Public Shared Function BuildResumeRequest(
        record As SessionRecord,
        Optional followUpPrompt As String = Nothing,
        Optional preferExternal As Boolean = False
    ) As SessionLaunchRequest
        If record Is Nothing Then Throw New ArgumentNullException(NameOf(record))
        Dim hasNativeId = Not String.IsNullOrWhiteSpace(record.RuntimeSessionId)
        Dim prompt = If(followUpPrompt, "").Trim()
        If prompt.Length = 0 AndAlso Not hasNativeId AndAlso record.Runtime <> SessionRuntimeKind.RobotPass Then
            prompt = If(record.LastPrompt, "").Trim()
        End If

        Return New SessionLaunchRequest With {
            .SessionId = "",
            .Scope = record.Scope,
            .Runtime = record.Runtime,
            .RepoKey = If(record.RepoKey, ""),
            .RepoPath = If(record.RepoPath, ""),
            .TicketId = If(record.TicketId, ""),
            .TicketTitle = If(record.TicketTitle, ""),
            .PresetId = If(record.PresetId, ""),
            .PresetName = If(record.PresetName, ""),
            .Prompt = prompt,
            .ModelOverride = If(record.Model, ""),
            .EffortOverride = If(record.Effort, ""),
            .Safety = record.Safety,
            .HoldRobots = record.HoldRobots,
            .ResumeSessionId = If(record.RuntimeSessionId, "").Trim(),
            .IsResume = True,
            .PreferExternalTerminal = preferExternal
        }
    End Function

    Public Function ResumeSession(
        sessionId As String,
        Optional followUpPrompt As String = Nothing,
        Optional preferExternal As Boolean = False,
        Optional hostOverride As ISessionHostAdapter = Nothing
    ) As (Record As SessionRecord, LaunchResult As SessionHostLaunchResult, Command As SessionCommandSpec)
        If String.IsNullOrWhiteSpace(sessionId) Then
            Return (Nothing, New SessionHostLaunchResult With {.Success = False, .ErrorMessage = "Session id cannot be empty."}, Nothing)
        End If

        Dim existing = GetSessionById(sessionId)
        If existing Is Nothing Then
            Return (Nothing, New SessionHostLaunchResult With {.Success = False, .ErrorMessage = $"Session '{sessionId}' not found."}, Nothing)
        End If

        If existing.IsActive Then
            Dim focused = FocusSession(existing)
            Return (existing, New SessionHostLaunchResult With {
                .Success = focused,
                .HostId = existing.HostId,
                .HostHandle = existing.HostHandle,
                .ProcessId = existing.ProcessId,
                .WindowHandle = existing.WindowHandle,
                .ErrorMessage = If(focused, "", "Session is active but its window could not be focused.")
            }, Nothing)
        End If

        Dim resumeReq = BuildResumeRequest(existing, followUpPrompt, preferExternal)
        Return LaunchSession(resumeReq, Nothing, hostOverride)
    End Function

    Public Sub RecordFinishedSession(record As SessionRecord)
        If record Is Nothing OrElse String.IsNullOrWhiteSpace(record.SessionId) Then Return
        Dim copy = record.Clone()
        If copy.IsActive Then
            copy.State = SessionState.Finished
        End If
        If String.IsNullOrWhiteSpace(copy.EndedAtUtc) Then
            copy.EndedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        End If
        If String.IsNullOrWhiteSpace(copy.LastActivityAtUtc) Then
            copy.LastActivityAtUtc = copy.EndedAtUtc
        End If

        Dim prevState = copy.State
        Dim isNew = False
        SyncLock _stateLock
            Dim active As SessionRecord = Nothing
            If _activeSessions.TryGetValue(copy.SessionId, active) Then
                prevState = active.State
                _activeSessions.Remove(copy.SessionId)
            Else
                isNew = True
            End If
            MoveToRecentLocked(copy)
        End SyncLock

        SaveHistory()
        Dim evs As New List(Of SessionStateChangedEventArgs)()
        If isNew OrElse prevState <> copy.State Then
            evs.Add(New SessionStateChangedEventArgs(copy.Clone(), prevState, copy.State, isNewSession:=isNew))
        End If
        RaiseStateEvents(evs, raiseListChanged:=True)
    End Sub

    Public Sub ClearRecentHistory()
        SyncLock _stateLock
            _recentSessions.Clear()
        End SyncLock
        SaveHistory()
        RaiseEvent SessionsChanged(Me, EventArgs.Empty)
    End Sub

    Public Sub LoadHistory()
        Dim filePath = GetHistoryPath(If(_portfolioRoot.Length > 0, _portfolioRoot, Nothing))
        Dim loaded As New List(Of SessionRecord)()
        If File.Exists(filePath) Then
            Try
                Dim json = FileDoCli.ReadAllText(filePath)
                If Not String.IsNullOrWhiteSpace(json) Then
                    Dim doc = JsonSerializer.Deserialize(Of SessionHistoryDocument)(json, JsonOptions)
                    If doc IsNot Nothing AndAlso doc.Sessions IsNot Nothing Then
                        loaded = TrimRecentHistory(doc.Sessions, MaxRecentEntries)
                    End If
                End If
            Catch
                ' Corrupt or unreadable history falls back cleanly to an empty recent list.
            End Try
        End If

        SyncLock _stateLock
            _recentSessions.Clear()
            _recentSessions.AddRange(loaded)
        End SyncLock
    End Sub

    Public Sub SaveHistory()
        Dim filePath = GetHistoryPath(If(_portfolioRoot.Length > 0, _portfolioRoot, Nothing))
        Dim snapshot As List(Of SessionRecord)
        SyncLock _stateLock
            snapshot = TrimRecentHistory(_recentSessions, MaxRecentEntries)
            _recentSessions.Clear()
            _recentSessions.AddRange(snapshot)
        End SyncLock

        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If

        Dim doc As New SessionHistoryDocument With {
            .SchemaVersion = CurrentSchemaVersion,
            .UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            .Sessions = snapshot
        }
        Dim json = JsonSerializer.Serialize(doc, JsonOptions)
        FileDoCli.WriteAllText(filePath, json, replace:=True)
    End Sub

    Private Sub MoveToRecentLocked(record As SessionRecord)
        If record Is Nothing OrElse String.IsNullOrWhiteSpace(record.SessionId) Then Return
        _recentSessions.Add(record.Clone())
        Dim trimmed = TrimRecentHistory(_recentSessions, MaxRecentEntries)
        _recentSessions.Clear()
        _recentSessions.AddRange(trimmed)
    End Sub

    Private Sub RaiseStateEvents(transitions As List(Of SessionStateChangedEventArgs), raiseListChanged As Boolean)
        If transitions IsNot Nothing Then
            For Each ev In transitions
                RaiseEvent SessionStateChanged(Me, ev)
            Next
        End If
        If raiseListChanged Then
            RaiseEvent SessionsChanged(Me, EventArgs.Empty)
        End If
    End Sub

    Private Shared Function GetRecordSortTimestamp(record As SessionRecord) As DateTime
        If record Is Nothing Then Return DateTime.MinValue
        For Each candidate In {record.EndedAtUtc, record.LastActivityAtUtc, record.StartedAtUtc}
            If String.IsNullOrWhiteSpace(candidate) Then Continue For
            Dim parsed As DateTimeOffset
            If DateTimeOffset.TryParse(candidate, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
                Return parsed.UtcDateTime
            End If
        Next
        Return DateTime.MinValue
    End Function
End Class
