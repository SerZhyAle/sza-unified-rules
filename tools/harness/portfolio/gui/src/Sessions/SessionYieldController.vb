Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Text.RegularExpressions

''' <summary>
''' Persistent PID-tracked marker written under &lt;portfolioRoot&gt;/run/ for per-session robot-yield holds
''' (session-hold-&lt;repo&gt;-&lt;sessionId&gt;.json) and explicit opt-outs (session-noyield-&lt;sessionId&gt;.json).
''' </summary>
Public Class SessionYieldMarker
    Public Property SchemaVersion As Integer = SessionYieldController.CurrentSchemaVersion
    Public Property Kind As String = SessionYieldController.HoldKind
    Public Property Repo As String = ""
    Public Property RepoPath As String = ""
    Public Property SessionId As String = ""
    Public Property RuntimeSessionId As String = ""
    Public Property Runtime As String = ""
    Public Property TicketId As String = ""
    Public Property Pid As Integer = 0
    Public Property ProcStart As Long = 0L
    Public Property OwnerPid As Integer = 0
    Public Property OwnerProcStart As Long = 0L
    Public Property CreatedAtUtc As String = ""
End Class

''' <summary>
''' Manages per-session robot-yield markers honoring global yieldToOwner from repos.json (default True).
''' Writes crash-safe PID-tracked hold markers (session-hold-&lt;repo&gt;-&lt;sessionId&gt;.json) when holding robots,
''' optional opt-out markers (session-noyield-&lt;sessionId&gt;.json) when explicitly unchecked, and cleans
''' markers on session exit or PQShell shutdown.
''' </summary>
Public Class SessionYieldController
    Implements IDisposable

    Public Const CurrentSchemaVersion As Integer = 1
    Public Const HoldKind As String = "session-hold"
    Public Const NoYieldKind As String = "session-noyield"
    Public Const HoldFilePrefix As String = "session-hold-"
    Public Const NoYieldFilePrefix As String = "session-noyield-"

    Private Const ProcessStartToleranceTicks As Long = 20000000L ' 2 seconds (matches occupancy.ps1 Test-PqLockProcessAlive)

    Private Shared ReadOnly DefaultInstanceLock As New Object()
    Private Shared _defaultInstance As SessionYieldController

    Private Shared ReadOnly JsonOptions As New JsonSerializerOptions With {
        .PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        .PropertyNameCaseInsensitive = True,
        .WriteIndented = False
    }

    Private Shared ReadOnly InvalidTokenRegex As New Regex("[^A-Za-z0-9._-]+", RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private NotInheritable Class TrackedMarkerEntry
        Public Property SessionId As String = ""
        Public Property RepoKey As String = ""
        Public Property FilePath As String = ""
        Public Property Marker As SessionYieldMarker
    End Class

    Private ReadOnly _markerLock As New Object()
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _trackedMarkers As New Dictionary(Of String, TrackedMarkerEntry)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _shutdownHookRegistered As Boolean
    Private _disposed As Boolean = False

    Public Sub New(Optional portfolioRoot As String = Nothing, Optional registerShutdownHook As Boolean = True)
        _portfolioRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), "", portfolioRoot.Trim())
        If registerShutdownHook Then
            AddHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
            AddHandler Application.ApplicationExit, AddressOf OnApplicationExit
            _shutdownHookRegistered = True
        End If
    End Sub

    Public Shared ReadOnly Property DefaultInstance As SessionYieldController
        Get
            SyncLock DefaultInstanceLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New SessionYieldController()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    Public Shared Function GetReposJsonPath(Optional portfolioRoot As String = Nothing) As String
        If String.IsNullOrWhiteSpace(portfolioRoot) Then
            Return PortfolioState.GetReposJsonPath()
        End If
        Return Path.Combine(portfolioRoot.Trim(), "repos.json")
    End Function

    Public Shared Function GetRunDirectory(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        Return Path.Combine(root, "run")
    End Function

    Public Shared Function SanitizeFileToken(value As String) As String
        If String.IsNullOrWhiteSpace(value) Then Return ""
        Dim cleaned = value.Trim().Replace("..", "-")
        cleaned = InvalidTokenRegex.Replace(cleaned, "-")
        Return cleaned.Trim("."c, "-"c)
    End Function

    Public Shared Function GetHoldMarkerPath(repoKey As String, sessionId As String, Optional portfolioRoot As String = Nothing) As String
        Dim safeRepo = SanitizeFileToken(repoKey)
        Dim safeSession = SanitizeFileToken(sessionId)
        If safeRepo.Length = 0 Then Throw New ArgumentException("Repository key cannot be empty.", NameOf(repoKey))
        If safeSession.Length = 0 Then Throw New ArgumentException("Session id cannot be empty.", NameOf(sessionId))
        Return Path.Combine(GetRunDirectory(portfolioRoot), $"{HoldFilePrefix}{safeRepo}-{safeSession}.json")
    End Function

    Public Shared Function GetNoYieldMarkerPath(sessionId As String, Optional portfolioRoot As String = Nothing) As String
        Dim safeSession = SanitizeFileToken(sessionId)
        If safeSession.Length = 0 Then Throw New ArgumentException("Session id cannot be empty.", NameOf(sessionId))
        Return Path.Combine(GetRunDirectory(portfolioRoot), $"{NoYieldFilePrefix}{safeSession}.json")
    End Function

    Public Shared Function GetDefaultYieldToOwner(Optional portfolioRoot As String = Nothing) As Boolean
        Dim reposPath = GetReposJsonPath(portfolioRoot)
        If String.IsNullOrWhiteSpace(reposPath) OrElse Not File.Exists(reposPath) Then
            Return True
        End If

        Try
            Dim text = ReadAllTextSharedSafe(reposPath)
            If String.IsNullOrWhiteSpace(text) Then Return True
            Using doc = JsonDocument.Parse(text)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Return True
                Dim prop As JsonElement
                If doc.RootElement.TryGetProperty("yieldToOwner", prop) AndAlso prop.ValueKind = JsonValueKind.False Then
                    Return False
                End If
            End Using
        Catch
            ' Missing, unreadable, or malformed repos.json preserves the canon default True.
        End Try

        Return True
    End Function

    Public Function GetDefaultHoldRobots() As Boolean
        Return GetDefaultYieldToOwner(EffectivePortfolioRoot())
    End Function

    Public Shared Function ResolveEffectiveHoldRobots(requestedHold As Boolean?, Optional portfolioRoot As String = Nothing) As Boolean
        If requestedHold.HasValue Then Return requestedHold.Value
        Return GetDefaultYieldToOwner(portfolioRoot)
    End Function

    Public Shared Function TryGetProcessStartTicks(processId As Integer) As Long
        If processId <= 0 Then Return 0L
        Try
            Using proc = Process.GetProcessById(processId)
                If proc.HasExited Then Return 0L
                Return proc.StartTime.Ticks
            End Using
        Catch
            Return 0L
        End Try
    End Function

    Public Shared Function IsMarkerProcessAlive(pid As Integer, procStartTicks As Long) As Boolean
        If pid <= 0 Then Return False
        Try
            Using proc = Process.GetProcessById(pid)
                If proc.HasExited Then Return False
                If procStartTicks > 0L Then
                    Dim actualTicks As Long
                    Try
                        actualTicks = proc.StartTime.Ticks
                    Catch
                        ' Protected or elevated process where StartTime is denied cannot prove it matches our marker.
                        Return False
                    End Try
                    Return Math.Abs(actualTicks - procStartTicks) < ProcessStartToleranceTicks
                End If
                Return True
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Function ApplySessionYield(
        record As SessionRecord,
        holdRobots As Boolean,
        Optional explicitChoice As Boolean = True
    ) As String
        If record Is Nothing Then Throw New ArgumentNullException(NameOf(record))
        Return ApplySessionYield(
            record.SessionId,
            record.RepoKey,
            record.RepoPath,
            record.Runtime,
            record.ProcessId,
            holdRobots,
            explicitChoice,
            record.RuntimeSessionId,
            record.TicketId
        )
    End Function

    Public Function ApplySessionYield(
        sessionId As String,
        repoKey As String,
        repoPath As String,
        runtime As SessionRuntimeKind,
        processId As Integer,
        holdRobots As Boolean,
        Optional explicitChoice As Boolean = True,
        Optional runtimeSessionId As String = "",
        Optional ticketId As String = ""
    ) As String
        If String.IsNullOrWhiteSpace(sessionId) Then Return ""
        Dim trimmedSession = sessionId.Trim()
        Dim trimmedRepo = If(repoKey, "").Trim()

        If runtime = SessionRuntimeKind.RobotPass Then
            ReleaseSession(trimmedSession, trimmedRepo)
            Return ""
        End If

        Dim root = EffectivePortfolioRoot()
        Dim runDir = GetRunDirectory(root)
        Dim noYieldPath = GetNoYieldMarkerPath(trimmedSession, root)
        Dim holdPath = If(trimmedRepo.Length > 0, GetHoldMarkerPath(trimmedRepo, trimmedSession, root), "")

        Dim ownerPid = Environment.ProcessId
        Dim ownerProcStart = TryGetProcessStartTicks(ownerPid)
        Dim trackedPid = If(processId > 0, processId, ownerPid)
        Dim trackedProcStart = If(processId > 0, TryGetProcessStartTicks(processId), ownerProcStart)
        If processId > 0 AndAlso trackedProcStart = 0L AndAlso Not IsMarkerProcessAlive(processId, 0L) Then
            trackedPid = ownerPid
            trackedProcStart = ownerProcStart
        End If

        If holdRobots Then
            If holdPath.Length = 0 Then Return ""
            FileDoCli.DeletePath(noYieldPath, permanent:=True, noUndo:=True, ignoreErrors:=True)

            Dim marker As New SessionYieldMarker With {
                .SchemaVersion = CurrentSchemaVersion,
                .Kind = HoldKind,
                .Repo = trimmedRepo,
                .RepoPath = If(repoPath, "").Trim(),
                .SessionId = trimmedSession,
                .RuntimeSessionId = If(runtimeSessionId, "").Trim(),
                .Runtime = runtime.ToString(),
                .TicketId = If(ticketId, "").Trim(),
                .Pid = trackedPid,
                .ProcStart = trackedProcStart,
                .OwnerPid = ownerPid,
                .OwnerProcStart = ownerProcStart,
                .CreatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            }

            WriteMarkerAtomic(runDir, holdPath, marker)
            SyncLock _markerLock
                _trackedMarkers(trimmedSession) = New TrackedMarkerEntry With {
                    .SessionId = trimmedSession,
                    .RepoKey = trimmedRepo,
                    .FilePath = holdPath,
                    .Marker = marker
                }
            End SyncLock
            Return holdPath
        End If

        RemoveTrackedHoldForSession(trimmedSession, holdPath)

        If explicitChoice Then
            Dim optOut As New SessionYieldMarker With {
                .SchemaVersion = CurrentSchemaVersion,
                .Kind = NoYieldKind,
                .Repo = trimmedRepo,
                .RepoPath = If(repoPath, "").Trim(),
                .SessionId = trimmedSession,
                .RuntimeSessionId = If(runtimeSessionId, "").Trim(),
                .Runtime = runtime.ToString(),
                .TicketId = If(ticketId, "").Trim(),
                .Pid = trackedPid,
                .ProcStart = trackedProcStart,
                .OwnerPid = ownerPid,
                .OwnerProcStart = ownerProcStart,
                .CreatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            }

            WriteMarkerAtomic(runDir, noYieldPath, optOut)
            SyncLock _markerLock
                _trackedMarkers(trimmedSession) = New TrackedMarkerEntry With {
                    .SessionId = trimmedSession,
                    .RepoKey = trimmedRepo,
                    .FilePath = noYieldPath,
                    .Marker = optOut
                }
            End SyncLock
            Return noYieldPath
        End If

        FileDoCli.DeletePath(noYieldPath, permanent:=True, noUndo:=True, ignoreErrors:=True)
        SyncLock _markerLock
            _trackedMarkers.Remove(trimmedSession)
        End SyncLock
        Return ""
    End Function

    Public Function WriteHoldMarker(record As SessionRecord) As String
        Return ApplySessionYield(record, holdRobots:=True, explicitChoice:=True)
    End Function

    Public Function WriteNoYieldMarker(record As SessionRecord) As String
        Return ApplySessionYield(record, holdRobots:=False, explicitChoice:=True)
    End Function

    Public Function UpdateRuntimeSessionId(sessionId As String, runtimeSessionId As String) As Boolean
        If String.IsNullOrWhiteSpace(sessionId) OrElse String.IsNullOrWhiteSpace(runtimeSessionId) Then Return False
        Dim trimmedSession = sessionId.Trim()
        Dim trimmedRtId = runtimeSessionId.Trim()

        Dim entry As TrackedMarkerEntry = Nothing
        Dim markerCopy As SessionYieldMarker = Nothing
        Dim targetPath = ""

        SyncLock _markerLock
            If Not _trackedMarkers.TryGetValue(trimmedSession, entry) OrElse entry Is Nothing OrElse entry.Marker Is Nothing Then
                Return False
            End If
            If String.Equals(entry.Marker.RuntimeSessionId, trimmedRtId, StringComparison.OrdinalIgnoreCase) Then
                Return False
            End If
            entry.Marker.RuntimeSessionId = trimmedRtId
            targetPath = entry.FilePath
            markerCopy = entry.Marker
        End SyncLock

        If String.IsNullOrWhiteSpace(targetPath) Then Return False
        Try
            Dim runDir = Path.GetDirectoryName(targetPath)
            WriteMarkerAtomic(runDir, targetPath, markerCopy)
            Return True
        Catch
            Return False
        End Try
    End Function

    Public Sub ReleaseSession(sessionId As String, Optional repoKey As String = Nothing)
        If String.IsNullOrWhiteSpace(sessionId) Then Return
        Dim trimmedSession = sessionId.Trim()
        Dim root = EffectivePortfolioRoot()
        Dim pathsToDelete As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        SyncLock _markerLock
            Dim existing As TrackedMarkerEntry = Nothing
            If _trackedMarkers.TryGetValue(trimmedSession, existing) AndAlso existing IsNot Nothing Then
                If Not String.IsNullOrWhiteSpace(existing.FilePath) Then
                    pathsToDelete.Add(existing.FilePath)
                End If
                If Not String.IsNullOrWhiteSpace(existing.RepoKey) Then
                    Try
                        pathsToDelete.Add(GetHoldMarkerPath(existing.RepoKey, trimmedSession, root))
                    Catch
                    End Try
                End If
                _trackedMarkers.Remove(trimmedSession)
            End If
        End SyncLock

        If Not String.IsNullOrWhiteSpace(repoKey) Then
            Try
                pathsToDelete.Add(GetHoldMarkerPath(repoKey, trimmedSession, root))
            Catch
            End Try
        End If
        Try
            pathsToDelete.Add(GetNoYieldMarkerPath(trimmedSession, root))
        Catch
        End Try

        For Each p In pathsToDelete
            FileDoCli.DeletePath(p, permanent:=True, noUndo:=True, ignoreErrors:=True)
        Next
    End Sub

    Public Sub OnSessionStateChanged(sender As Object, e As SessionStateChangedEventArgs)
        If e Is Nothing OrElse e.Session Is Nothing Then Return
        If Not e.Session.IsActive Then
            ReleaseSession(e.Session.SessionId, e.Session.RepoKey)
        ElseIf Not String.IsNullOrWhiteSpace(e.Session.RuntimeSessionId) Then
            UpdateRuntimeSessionId(e.Session.SessionId, e.Session.RuntimeSessionId)
        End If
    End Sub

    Public Sub AttachRegistry(registry As SessionRegistry)
        If registry Is Nothing Then Throw New ArgumentNullException(NameOf(registry))
        RemoveHandler registry.SessionStateChanged, AddressOf OnSessionStateChanged
        AddHandler registry.SessionStateChanged, AddressOf OnSessionStateChanged
    End Sub

    Public Sub DetachRegistry(registry As SessionRegistry)
        If registry Is Nothing Then Return
        RemoveHandler registry.SessionStateChanged, AddressOf OnSessionStateChanged
    End Sub

    Public Sub CleanupAllMarkers()
        Dim pathsToDelete As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        SyncLock _markerLock
            For Each entry In _trackedMarkers.Values
                If entry IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(entry.FilePath) Then
                    pathsToDelete.Add(entry.FilePath)
                End If
            Next
            _trackedMarkers.Clear()
        End SyncLock

        Dim root = EffectivePortfolioRoot()
        Dim runDir = GetRunDirectory(root)
        Dim myPid = Environment.ProcessId
        Dim myStart = TryGetProcessStartTicks(myPid)

        If Directory.Exists(runDir) Then
            For Each pattern In {HoldFilePrefix & "*.json", NoYieldFilePrefix & "*.json"}
                For Each filePath In ListRunMarkerFiles(runDir, pattern)
                    Dim marker = ReadMarkerSafe(filePath)
                    If marker Is Nothing Then Continue For
                    If marker.OwnerPid = myPid AndAlso (marker.OwnerProcStart = 0L OrElse myStart = 0L OrElse Math.Abs(marker.OwnerProcStart - myStart) < ProcessStartToleranceTicks) Then
                        pathsToDelete.Add(filePath)
                    End If
                Next
            Next
        End If

        For Each p In pathsToDelete
            FileDoCli.DeletePath(p, permanent:=True, noUndo:=True, ignoreErrors:=True)
        Next
    End Sub

    Public Function CleanupStaleMarkers() As Integer
        Dim runDir = GetRunDirectory(EffectivePortfolioRoot())
        If Not Directory.Exists(runDir) Then Return 0

        Dim removed = 0
        Dim stalePaths As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each pattern In {HoldFilePrefix & "*.json", NoYieldFilePrefix & "*.json"}
            For Each filePath In ListRunMarkerFiles(runDir, pattern)
                Dim marker = ReadMarkerSafe(filePath)
                If marker Is Nothing Then Continue For
                If Not IsMarkerProcessAlive(marker.Pid, marker.ProcStart) Then
                    stalePaths.Add(filePath)
                End If
            Next
        Next

        For Each p In stalePaths
            FileDoCli.DeletePath(p, permanent:=True, noUndo:=True, ignoreErrors:=True)
            removed += 1
        Next

        If stalePaths.Count > 0 Then
            SyncLock _markerLock
                Dim deadKeys As New List(Of String)()
                For Each kv In _trackedMarkers
                    If kv.Value IsNot Nothing AndAlso stalePaths.Contains(kv.Value.FilePath) Then
                        deadKeys.Add(kv.Key)
                    End If
                Next
                For Each k In deadKeys
                    _trackedMarkers.Remove(k)
                Next
            End SyncLock
        End If

        Return removed
    End Function

    Public Function GetTrackedMarkerPaths() As List(Of String)
        SyncLock _markerLock
            Dim list As New List(Of String)(_trackedMarkers.Count)
            For Each entry In _trackedMarkers.Values
                If entry IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(entry.FilePath) Then
                    list.Add(entry.FilePath)
                End If
            Next
            Return list
        End SyncLock
    End Function

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True
        If _shutdownHookRegistered Then
            RemoveHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
            RemoveHandler Application.ApplicationExit, AddressOf OnApplicationExit
        End If
        CleanupAllMarkers()
    End Sub

    Private Sub OnProcessExit(sender As Object, e As EventArgs)
        CleanupAllMarkers()
    End Sub

    Private Sub OnApplicationExit(sender As Object, e As EventArgs)
        CleanupAllMarkers()
    End Sub

    Private Function EffectivePortfolioRoot() As String
        Return If(_portfolioRoot.Length > 0, _portfolioRoot, PortfolioState.PortfolioRoot)
    End Function

    Private Sub RemoveTrackedHoldForSession(sessionId As String, computedHoldPath As String)
        Dim pathsToDelete As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If Not String.IsNullOrWhiteSpace(computedHoldPath) Then
            pathsToDelete.Add(computedHoldPath)
        End If
        SyncLock _markerLock
            Dim existing As TrackedMarkerEntry = Nothing
            If _trackedMarkers.TryGetValue(sessionId, existing) AndAlso existing IsNot Nothing Then
                If existing.Marker IsNot Nothing AndAlso String.Equals(existing.Marker.Kind, HoldKind, StringComparison.OrdinalIgnoreCase) Then
                    If Not String.IsNullOrWhiteSpace(existing.FilePath) Then
                        pathsToDelete.Add(existing.FilePath)
                    End If
                End If
                If Not String.IsNullOrWhiteSpace(existing.RepoKey) Then
                    Try
                        pathsToDelete.Add(GetHoldMarkerPath(existing.RepoKey, sessionId, EffectivePortfolioRoot()))
                    Catch
                    End Try
                End If
            End If
        End SyncLock

        For Each p In pathsToDelete
            FileDoCli.DeletePath(p, permanent:=True, noUndo:=True, ignoreErrors:=True)
        Next
    End Sub

    Private Shared Sub WriteMarkerAtomic(runDir As String, filePath As String, marker As SessionYieldMarker)
        If Not String.IsNullOrEmpty(runDir) AndAlso Not Directory.Exists(runDir) Then
            FileDoCli.CreateDirectory(runDir, permanent:=True)
        End If
        Dim json = JsonSerializer.Serialize(marker, JsonOptions)
        FileDoCli.WriteAllText(filePath, json, replace:=True)
    End Sub

    Private Shared Function ListRunMarkerFiles(runDir As String, pattern As String) As String()
        Try
            Return FileDoCli.ListChildFiles(runDir, pattern)
        Catch
            Return Array.Empty(Of String)()
        End Try
    End Function

    Private Shared Function ReadMarkerSafe(filePath As String) As SessionYieldMarker
        Dim text = ReadAllTextSharedSafe(filePath)
        If String.IsNullOrWhiteSpace(text) Then Return Nothing
        Try
            Return JsonSerializer.Deserialize(Of SessionYieldMarker)(text, JsonOptions)
        Catch
            Return Nothing
        End Try
    End Function

    Private Shared Function ReadAllTextSharedSafe(filePath As String) As String
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return ""
        Try
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Using sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=True)
                    Return sr.ReadToEnd()
                End Using
            End Using
        Catch
            Return ""
        End Try
    End Function
End Class
