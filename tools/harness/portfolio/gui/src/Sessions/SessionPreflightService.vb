Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>
''' Severity level for a preflight finding shown before launching a selective session.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionPreflightSeverity
    Info = 0
    Warning = 1
    Blocking = 2
End Enum

''' <summary>
''' Category of preflight finding detected before starting a ticket or project session.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionPreflightIssueKind
    ProviderRateLimit = 0
    ProviderWeeklyReserve = 1
    ProviderStopped = 2
    CliUnavailable = 3
    TicketLeaseConflict = 4
    WorkerConflict = 5
    ActiveSessionConflict = 6
    LocalOccupancyConflict = 7
    OneWayConfirmationRequired = 8
    InvalidRequest = 9
End Enum

''' <summary>
''' Safe action offered to the owner by SessionPreflightReport.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionPreflightActionKind
    LaunchNow = 0
    SwitchProvider = 1
    ProceedInParallel = 2
    ConfirmOneWay = 3
    Cancel = 4
End Enum

''' <summary>
''' Result of probing one runtime CLI executable off the UI thread.
''' </summary>
Public Class SessionCliProbeResult
    Public Property Runtime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property Executable As String = ""
    Public Property Available As Boolean = False
    Public Property ResolvedPath As String = ""
    Public Property TimedOut As Boolean = False
    Public Property Diagnostic As String = ""
    Public Property ProbedAtUtc As DateTimeOffset = DateTimeOffset.UtcNow

    Public Function Clone() As SessionCliProbeResult
        Return New SessionCliProbeResult With {
            .Runtime = Runtime,
            .Executable = If(Executable, ""),
            .Available = Available,
            .ResolvedPath = If(ResolvedPath, ""),
            .TimedOut = TimedOut,
            .Diagnostic = If(Diagnostic, ""),
            .ProbedAtUtc = ProbedAtUtc
        }
    End Function
End Class

''' <summary>
''' One structured warning, informational note, or blocking issue produced by preflight evaluation.
''' </summary>
Public Class SessionPreflightFinding
    Public Property Kind As SessionPreflightIssueKind = SessionPreflightIssueKind.InvalidRequest
    Public Property Severity As SessionPreflightSeverity = SessionPreflightSeverity.Warning
    Public Property Title As String = ""
    Public Property Detail As String = ""
    Public Property Source As String = ""
    Public Property SuggestedRuntime As SessionRuntimeKind?
    Public Property SuggestedProviderAgent As String = ""

    Public Function Clone() As SessionPreflightFinding
        Return New SessionPreflightFinding With {
            .Kind = Kind,
            .Severity = Severity,
            .Title = If(Title, ""),
            .Detail = If(Detail, ""),
            .Source = If(Source, ""),
            .SuggestedRuntime = SuggestedRuntime,
            .SuggestedProviderAgent = If(SuggestedProviderAgent, "")
        }
    End Function
End Class

''' <summary>
''' One safe user choice presented by the launch dialog after preflight inspection.
''' </summary>
Public Class SessionPreflightChoice
    Public Property Action As SessionPreflightActionKind = SessionPreflightActionKind.Cancel
    Public Property Label As String = ""
    Public Property Description As String = ""
    Public Property IsPrimary As Boolean = False
    Public Property IsDestructive As Boolean = False
    Public Property TargetRuntime As SessionRuntimeKind?
    Public Property TargetProviderAgent As String = ""

    Public Function Clone() As SessionPreflightChoice
        Return New SessionPreflightChoice With {
            .Action = Action,
            .Label = If(Label, ""),
            .Description = If(Description, ""),
            .IsPrimary = IsPrimary,
            .IsDestructive = IsDestructive,
            .TargetRuntime = TargetRuntime,
            .TargetProviderAgent = If(TargetProviderAgent, "")
        }
    End Function
End Class

''' <summary>
''' Parsed ticket lease file read from a repository's leases directory without locking it.
''' </summary>
Public Class SessionLocalLeaseInfo
    Public Property TicketId As String = ""
    Public Property SessionId As String = ""
    Public Property Host As String = ""
    Public Property Reason As String = ""
    Public Property ClaimedAtUtc As DateTimeOffset?
    Public Property LastSeenAtUtc As DateTimeOffset?
    Public Property AgeMinutes As Double = 0
    Public Property IsPassLease As Boolean = False
    Public Property IsStale As Boolean = False

    Public Function Clone() As SessionLocalLeaseInfo
        Return New SessionLocalLeaseInfo With {
            .TicketId = If(TicketId, ""),
            .SessionId = If(SessionId, ""),
            .Host = If(Host, ""),
            .Reason = If(Reason, ""),
            .ClaimedAtUtc = ClaimedAtUtc,
            .LastSeenAtUtc = LastSeenAtUtc,
            .AgeMinutes = AgeMinutes,
            .IsPassLease = IsPassLease,
            .IsStale = IsStale
        }
    End Function
End Class

''' <summary>
''' Configurable thresholds and injectable data sources for SessionPreflightService.
''' </summary>
Public Class SessionPreflightOptions
    Public Property PortfolioRoot As String = ""
    Public Property CliProbeTimeoutMs As Integer = 2500
    Public Property CliCacheTtlSeconds As Integer = 60
    Public Property LeaseStaleMinutes As Integer = 480
    Public Property OccupancyWindowMinutes As Integer = 3
    Public Property AllowParallelTicketLaunch As Boolean = False
    Public Property AllowParallelProjectLaunch As Boolean = True
    Public Property DetectorPaths As SessionDetectorPaths

    Public Property ProviderLimitsProvider As Func(Of ProviderLimitsSnapshot)
    Public Property AgentOrderProvider As Func(Of List(Of String))
    Public Property WorkersProvider As Func(Of List(Of WorkerInfo))
    Public Property ActiveSessionsProvider As Func(Of List(Of SessionRecord))
    Public Property CliProbeOverride As Func(Of SessionRuntimeKind, SessionCliProbeResult)
    Public Property NowUtcProvider As Func(Of DateTimeOffset)

    Public Function Clone() As SessionPreflightOptions
        Return New SessionPreflightOptions With {
            .PortfolioRoot = If(PortfolioRoot, ""),
            .CliProbeTimeoutMs = CliProbeTimeoutMs,
            .CliCacheTtlSeconds = CliCacheTtlSeconds,
            .LeaseStaleMinutes = LeaseStaleMinutes,
            .OccupancyWindowMinutes = OccupancyWindowMinutes,
            .AllowParallelTicketLaunch = AllowParallelTicketLaunch,
            .AllowParallelProjectLaunch = AllowParallelProjectLaunch,
            .DetectorPaths = DetectorPaths,
            .ProviderLimitsProvider = ProviderLimitsProvider,
            .AgentOrderProvider = AgentOrderProvider,
            .WorkersProvider = WorkersProvider,
            .ActiveSessionsProvider = ActiveSessionsProvider,
            .CliProbeOverride = CliProbeOverride,
            .NowUtcProvider = NowUtcProvider
        }
    End Function
End Class

''' <summary>
''' Structured preflight result returned before launching a selective ticket or private project session.
''' </summary>
Public Class SessionPreflightReport
    Public Property RequestRuntime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property RequestScope As SessionScopeKind = SessionScopeKind.Ticket
    Public Property RepoKey As String = ""
    Public Property TicketId As String = ""
    Public Property EvaluatedAtUtc As DateTimeOffset = DateTimeOffset.UtcNow
    Public Property CanLaunchDirectly As Boolean = False
    Public Property RequiresOneWayConfirmation As Boolean = False
    Public Property AllowsParallelProceed As Boolean = False
    Public Property HasProviderIssue As Boolean = False
    Public Property HasCliIssue As Boolean = False
    Public Property HasConflict As Boolean = False
    Public Property SuggestedRuntime As SessionRuntimeKind?
    Public Property SuggestedProviderAgent As String = ""
    Public Property SuggestedProviderLabel As String = ""
    Public Property CliProbe As SessionCliProbeResult
    Public Property Findings As New List(Of SessionPreflightFinding)()
    Public Property Choices As New List(Of SessionPreflightChoice)()
    Public Property SummaryText As String = ""

    <JsonIgnore>
    Public ReadOnly Property HighestSeverity As SessionPreflightSeverity
        Get
            Dim highest = SessionPreflightSeverity.Info
            If Findings Is Nothing Then Return highest
            For Each f In Findings
                If f IsNot Nothing AndAlso f.Severity > highest Then
                    highest = f.Severity
                End If
            Next
            Return highest
        End Get
    End Property

    <JsonIgnore>
    Public ReadOnly Property HasWarnings As Boolean
        Get
            If Findings Is Nothing Then Return False
            For Each f In Findings
                If f IsNot Nothing AndAlso f.Severity = SessionPreflightSeverity.Warning Then
                    Return True
                End If
            Next
            Return False
        End Get
    End Property

    <JsonIgnore>
    Public ReadOnly Property HasBlockingIssues As Boolean
        Get
            If Findings Is Nothing Then Return False
            For Each f In Findings
                If f IsNot Nothing AndAlso f.Severity = SessionPreflightSeverity.Blocking Then
                    Return True
                End If
            Next
            Return False
        End Get
    End Property

    Public Function Clone() As SessionPreflightReport
        Dim copy As New SessionPreflightReport With {
            .RequestRuntime = RequestRuntime,
            .RequestScope = RequestScope,
            .RepoKey = If(RepoKey, ""),
            .TicketId = If(TicketId, ""),
            .EvaluatedAtUtc = EvaluatedAtUtc,
            .CanLaunchDirectly = CanLaunchDirectly,
            .RequiresOneWayConfirmation = RequiresOneWayConfirmation,
            .AllowsParallelProceed = AllowsParallelProceed,
            .HasProviderIssue = HasProviderIssue,
            .HasCliIssue = HasCliIssue,
            .HasConflict = HasConflict,
            .SuggestedRuntime = SuggestedRuntime,
            .SuggestedProviderAgent = If(SuggestedProviderAgent, ""),
            .SuggestedProviderLabel = If(SuggestedProviderLabel, ""),
            .CliProbe = If(CliProbe IsNot Nothing, CliProbe.Clone(), Nothing),
            .SummaryText = If(SummaryText, "")
        }
        If Findings IsNot Nothing Then
            For Each f In Findings
                If f IsNot Nothing Then copy.Findings.Add(f.Clone())
            Next
        End If
        If Choices IsNot Nothing Then
            For Each c In Choices
                If c IsNot Nothing Then copy.Choices.Add(c.Clone())
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Performs read-only preflight checks before launching a selective ticket or private project session:
''' provider rate-limit and weekly-reserve holds with agentOrder fallback suggestion, off-UI CLI probing
''' (claude, codex, gemini, agy, pwsh), ticket lease/worker/session/occupancy conflict checks, and
''' batch-safe ConfirmRequired / one-way release or publish guardrails.
''' All local file reads use non-locking FileShare.ReadWrite Or FileShare.Delete streams.
''' </summary>
Public NotInheritable Class SessionPreflightService
    Private Const DefaultLeasesDirRel As String = "temp/SPEC-TICKET.LEASES"
    Private Const DefaultLocksDirRel As String = "temp"

    Private Shared ReadOnly PassLeaseReasonRegex As New Regex("^run-spec-queue pq\d+", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly ReleasePublishIntentRegex As New Regex(
        "(?i)(?:(?:^|\s)/(?:sza:)?(?:release|store-publish|publish)\b|\b(?:publish|upload|submit)\s+(?:(?:to|a|the|this|new)\s+)*(?:app|package|build|release|version|winget|msstore|google\s+play|play\s+store|microsoft\s+store|github\s+release|store|pr)\b|\bpush\s+(?:(?:a|the|new|release)\s+)*tag\b|\bgit\s+tag\s+v?\d|\b(?:run|execute|invoke|call)\s+(?:[^\r\n]{0,60}\s)?deploy\.ps1\b(?!\s+-dryrun\b)|\bcut\s+(?:a\s+|the\s+)?release\b|\brelease\s+v\d)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly InteractiveFallbackOrder As SessionRuntimeKind() = {
        SessionRuntimeKind.Claude,
        SessionRuntimeKind.Codex,
        SessionRuntimeKind.Antigravity,
        SessionRuntimeKind.Gemini
    }

    Private Shared ReadOnly AllProbeRuntimes As SessionRuntimeKind() = {
        SessionRuntimeKind.Claude,
        SessionRuntimeKind.Codex,
        SessionRuntimeKind.Gemini,
        SessionRuntimeKind.Antigravity,
        SessionRuntimeKind.RobotPass
    }

    Private Shared ReadOnly CliCacheLock As New Object()
    Private Shared ReadOnly CliCache As New Dictionary(Of String, SessionCliProbeResult)(StringComparer.OrdinalIgnoreCase)

    Private Sub New()
    End Sub

    Public Shared Sub ClearCliCache()
        SyncLock CliCacheLock
            CliCache.Clear()
        End SyncLock
    End Sub

    ''' <summary>
    ''' Evaluates provider limits, CLI availability, active conflicts, and one-way guardrails off the UI thread.
    ''' </summary>
    Public Shared Async Function EvaluateAsync(
        request As SessionLaunchRequest,
        Optional preset As SessionPreset = Nothing,
        Optional options As SessionPreflightOptions = Nothing,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of SessionPreflightReport)
        If request Is Nothing Then
            Throw New ArgumentNullException(NameOf(request))
        End If
        Dim reqCopy = request.Clone()
        Dim presetCopy = If(preset IsNot Nothing, preset.Clone(), Nothing)
        Dim opts = If(options IsNot Nothing, options.Clone(), New SessionPreflightOptions())

        Return Await Task.Run(Function() EvaluateCore(reqCopy, presetCopy, opts, cancellationToken), cancellationToken).ConfigureAwait(False)
    End Function

    ''' <summary>
    ''' Probes CLI availability for one runtime off the UI thread with bounded timeout and TTL caching.
    ''' </summary>
    Public Shared Async Function ProbeCliAvailabilityAsync(
        runtime As SessionRuntimeKind,
        Optional options As SessionPreflightOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of SessionCliProbeResult)
        Dim opts = If(options IsNot Nothing, options.Clone(), New SessionPreflightOptions())
        Return Await Task.Run(Function() ProbeCliAvailabilityCore(runtime, opts, forceRefresh, cancellationToken), cancellationToken).ConfigureAwait(False)
    End Function

    ''' <summary>
    ''' Probes all five supported CLI executables (claude, codex, gemini, agy, pwsh) off the UI thread.
    ''' </summary>
    Public Shared Async Function ProbeAllClisAsync(
        Optional options As SessionPreflightOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of Dictionary(Of SessionRuntimeKind, SessionCliProbeResult))
        Dim opts = If(options IsNot Nothing, options.Clone(), New SessionPreflightOptions())
        Dim tasks As New List(Of Task(Of SessionCliProbeResult))(AllProbeRuntimes.Length)
        For Each rt In AllProbeRuntimes
            tasks.Add(ProbeCliAvailabilityAsync(rt, opts, forceRefresh, cancellationToken))
        Next
        Dim results = Await Task.WhenAll(tasks).ConfigureAwait(False)
        Dim map As New Dictionary(Of SessionRuntimeKind, SessionCliProbeResult)()
        For Each res In results
            map(res.Runtime) = res
        Next
        Return map
    End Function

    Private Shared Function EvaluateCore(
        request As SessionLaunchRequest,
        preset As SessionPreset,
        options As SessionPreflightOptions,
        cancellationToken As CancellationToken
    ) As SessionPreflightReport
        Dim nowUtc = GetNowUtc(options)
        Dim report As New SessionPreflightReport With {
            .RequestRuntime = request.Runtime,
            .RequestScope = request.Scope,
            .RepoKey = If(request.RepoKey, "").Trim(),
            .TicketId = If(request.TicketId, "").Trim(),
            .EvaluatedAtUtc = nowUtc
        }

        ' 1. Basic request validation.
        If String.IsNullOrWhiteSpace(request.RepoKey) Then
            report.Findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.InvalidRequest,
                .Severity = SessionPreflightSeverity.Blocking,
                .Title = "Repository is missing",
                .Detail = "Select a project repository before starting a session.",
                .Source = "request"
            })
        End If
        If request.Scope = SessionScopeKind.Ticket AndAlso String.IsNullOrWhiteSpace(request.TicketId) Then
            report.Findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.InvalidRequest,
                .Severity = SessionPreflightSeverity.Blocking,
                .Title = "Ticket id is missing",
                .Detail = "Select a ticket before starting a ticket-scoped session.",
                .Source = "request"
            })
        End If

        ' 2. Provider limits, weekly reserve, and stop status.
        Dim snapshot = GetProviderLimitsSnapshot(options)
        Dim agentOrder = ReadAgentOrder(snapshot, options)
        Dim providerFindings = InspectProviderStatus(request.Runtime, snapshot, agentOrder, nowUtc)
        For Each f In providerFindings
            report.Findings.Add(f)
            If f.Kind = SessionPreflightIssueKind.ProviderRateLimit OrElse
               f.Kind = SessionPreflightIssueKind.ProviderWeeklyReserve OrElse
               f.Kind = SessionPreflightIssueKind.ProviderStopped Then
                If f.Severity <> SessionPreflightSeverity.Info Then
                    report.HasProviderIssue = True
                End If
            End If
        Next

        ' 3. Off-UI CLI availability probe for the requested runtime.
        Dim cliProbe = ProbeCliAvailabilityCore(request.Runtime, options, forceRefresh:=False, cancellationToken:=cancellationToken)
        report.CliProbe = cliProbe
        If Not cliProbe.Available Then
            report.HasCliIssue = True
            report.Findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.CliUnavailable,
                .Severity = SessionPreflightSeverity.Blocking,
                .Title = $"{SessionRuntimeMetadata.GetDisplayName(request.Runtime)} CLI unavailable",
                .Detail = If(String.IsNullOrWhiteSpace(cliProbe.Diagnostic),
                             $"Executable '{cliProbe.Executable}' was not found on PATH.",
                             cliProbe.Diagnostic),
                .Source = "cli"
            })
        End If

        ' 4. Suggest next available non-held provider when rate-limited, reserved, stopped, or CLI is missing.
        If (report.HasProviderIssue OrElse report.HasCliIssue) AndAlso request.Runtime <> SessionRuntimeKind.RobotPass Then
            Dim suggestion = SuggestFallbackProvider(request.Runtime, snapshot, agentOrder, options, cancellationToken)
            If suggestion.Runtime.HasValue Then
                report.SuggestedRuntime = suggestion.Runtime
                report.SuggestedProviderAgent = suggestion.Agent
                report.SuggestedProviderLabel = SessionRuntimeMetadata.GetDisplayName(suggestion.Runtime.Value)
                For Each f In report.Findings
                    If f.Kind = SessionPreflightIssueKind.ProviderRateLimit OrElse
                       f.Kind = SessionPreflightIssueKind.ProviderWeeklyReserve OrElse
                       f.Kind = SessionPreflightIssueKind.ProviderStopped OrElse
                       f.Kind = SessionPreflightIssueKind.CliUnavailable Then
                        f.SuggestedRuntime = suggestion.Runtime
                        f.SuggestedProviderAgent = suggestion.Agent
                    End If
                Next
            End If
        End If

        ' 5. Active conflicts: local ticket leases, live WorkerInfo slots, active tracked sessions, local occupancy.
        Dim sameTicketConflict = False
        Dim sameRepoWorkerConflict = False
        Dim effectivePortfolioRoot = ResolvePortfolioRoot(options)
        Dim detectorPaths = If(options.DetectorPaths, SessionDetectorPaths.CreateDefault(effectivePortfolioRoot))
        Dim passSessions = SessionStateDetector.LoadPassSessionIds(effectivePortfolioRoot)

        Dim leaseFindings = DetectTicketLeases(request, options, passSessions, nowUtc, sameTicketConflict)
        For Each f In leaseFindings
            report.Findings.Add(f)
            report.HasConflict = True
        Next

        Dim workers = GetWorkersSnapshot(options)
        Dim workerSameTicket = False
        Dim workerFindings = DetectWorkerConflicts(request, workers, workerSameTicket, sameRepoWorkerConflict)
        If workerSameTicket Then sameTicketConflict = True
        For Each f In workerFindings
            report.Findings.Add(f)
            report.HasConflict = True
        Next

        Dim activeSessions = GetActiveSessionsSnapshot(options)
        Dim sessionSameTicket = False
        Dim sessionFindings = DetectActiveSessionConflicts(request, activeSessions, sessionSameTicket)
        If sessionSameTicket Then sameTicketConflict = True
        For Each f In sessionFindings
            report.Findings.Add(f)
            report.HasConflict = True
        Next

        Dim occupancyFindings = DetectLocalOccupancy(request, options, effectivePortfolioRoot, detectorPaths, passSessions, nowUtc)
        For Each f In occupancyFindings
            report.Findings.Add(f)
            report.HasConflict = True
        Next

        ' Determine whether proceeding in parallel is allowed.
        If report.HasConflict Then
            If sameTicketConflict Then
                report.AllowsParallelProceed = (request.Runtime <> SessionRuntimeKind.RobotPass AndAlso options.AllowParallelTicketLaunch)
            ElseIf String.Equals(If(preset IsNot Nothing, preset.Id, request.PresetId), SessionPresetStore.ProjectWorkerId, StringComparison.OrdinalIgnoreCase) AndAlso sameRepoWorkerConflict Then
                report.AllowsParallelProceed = False
            Else
                report.AllowsParallelProceed = options.AllowParallelProjectLaunch
            End If
        End If

        ' 6. Batch-safe guardrails: ConfirmRequired presets and one-way release/publish intent.
        Dim renderedPrompt = SessionCommandBuilder.RenderPrompt(request, preset)
        Dim requiresOneWay = RequiresOneWayConfirmation(request, preset, renderedPrompt)
        If requiresOneWay Then
            report.RequiresOneWayConfirmation = True
            Dim intentDetail = BuildOneWayDetail(request, preset, renderedPrompt)
            report.Findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.OneWayConfirmationRequired,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = "Confirmation required",
                .Detail = intentDetail,
                .Source = "safety"
            })
        End If

        ' 7. Compute choices, direct-launch flag, and concise summary.
        report.Choices = BuildChoices(report, request)
        report.CanLaunchDirectly = (Not report.HasBlockingIssues AndAlso
                                    Not report.RequiresOneWayConfirmation AndAlso
                                    Not report.HasConflict AndAlso
                                    Not report.HasProviderIssue)
        report.SummaryText = BuildSummaryText(report)
        Return report
    End Function

    Public Shared Function TryMapAgentKeyToRuntime(agentName As String, ByRef runtime As SessionRuntimeKind) As Boolean
        runtime = SessionRuntimeKind.Claude
        If String.IsNullOrWhiteSpace(agentName) Then Return False
        Select Case agentName.Trim().ToLowerInvariant()
            Case "claude", "claude-api"
                runtime = SessionRuntimeKind.Claude
                Return True
            Case "codex"
                runtime = SessionRuntimeKind.Codex
                Return True
            Case "gemini-plan"
                runtime = SessionRuntimeKind.Gemini
                Return True
            Case "gemini", "gemini-claude", "agy", "antigravity"
                runtime = SessionRuntimeKind.Antigravity
                Return True
            Case Else
                ' Non-session agent records (e.g. zai, mistral, muse) are skipped.
                Return False
        End Select
    End Function

    Public Shared Function IsPoolUnavailable(pool As ProviderPoolStatus) As Boolean
        If pool Is Nothing Then Return False
        Return pool.Held OrElse pool.ReserveBlocked OrElse pool.Stopped
    End Function

    Public Shared Function FindPoolForRuntime(runtime As SessionRuntimeKind, snapshot As ProviderLimitsSnapshot) As ProviderPoolStatus
        If snapshot Is Nothing OrElse snapshot.Pools Is Nothing Then Return Nothing
        Dim key = SessionRuntimeMetadata.GetProviderKey(runtime)
        If String.IsNullOrWhiteSpace(key) Then Return Nothing

        For Each p In snapshot.Pools
            If p IsNot Nothing AndAlso String.Equals(p.Agent, key, StringComparison.OrdinalIgnoreCase) Then
                Return p
            End If
        Next

        ' Gemini CLI falls back to the "gemini" pool record when "gemini-plan" has no record.
        If runtime = SessionRuntimeKind.Gemini Then
            For Each p In snapshot.Pools
                If p IsNot Nothing AndAlso String.Equals(p.Agent, "gemini", StringComparison.OrdinalIgnoreCase) Then
                    Return p
                End If
            Next
        End If
        Return Nothing
    End Function

    Public Shared Function InspectProviderStatus(
        runtime As SessionRuntimeKind,
        snapshot As ProviderLimitsSnapshot,
        agentOrder As IEnumerable(Of String),
        Optional nowUtc As DateTimeOffset? = Nothing
    ) As List(Of SessionPreflightFinding)
        Dim findings As New List(Of SessionPreflightFinding)()
        If snapshot Is Nothing OrElse snapshot.Pools Is Nothing Then Return findings
        Dim refNow = If(nowUtc.HasValue, nowUtc.Value, DateTimeOffset.UtcNow)

        If runtime = SessionRuntimeKind.RobotPass Then
            Dim orderList = If(agentOrder IsNot Nothing, agentOrder.Where(Function(a) Not String.IsNullOrWhiteSpace(a)).ToList(), New List(Of String)())
            If orderList.Count = 0 Then
                For Each p In snapshot.Pools
                    If p IsNot Nothing AndAlso p.OrderPosition > 0 Then orderList.Add(p.Agent)
                Next
            End If

            Dim poolsInOrder As New List(Of ProviderPoolStatus)()
            For Each name In orderList
                For Each p In snapshot.Pools
                    If p IsNot Nothing AndAlso String.Equals(p.Agent, name, StringComparison.OrdinalIgnoreCase) Then
                        poolsInOrder.Add(p)
                        Exit For
                    End If
                Next
            Next

            If poolsInOrder.Count > 0 Then
                Dim freeCount = Enumerable.Count(poolsInOrder, Function(p) Not IsPoolUnavailable(p))
                If freeCount = 0 Then
                    findings.Add(New SessionPreflightFinding With {
                        .Kind = SessionPreflightIssueKind.ProviderRateLimit,
                        .Severity = SessionPreflightSeverity.Warning,
                        .Title = "All configured providers are unavailable",
                        .Detail = $"Every pool in agentOrder ({String.Join(", ", orderList)}) is currently held, reserve-blocked, or stopped.",
                        .Source = "provider-limits"
                    })
                ElseIf IsPoolUnavailable(poolsInOrder(0)) Then
                    findings.Add(New SessionPreflightFinding With {
                        .Kind = SessionPreflightIssueKind.ProviderRateLimit,
                        .Severity = SessionPreflightSeverity.Info,
                        .Title = $"Primary provider '{poolsInOrder(0).Agent}' is unavailable",
                        .Detail = $"Robot pass will automatically fall back to another available pool in agentOrder.",
                        .Source = "provider-limits"
                    })
                End If
            End If
            Return findings
        End If

        Dim pool = FindPoolForRuntime(runtime, snapshot)
        If pool Is Nothing Then Return findings

        Dim label = SessionRuntimeMetadata.GetDisplayName(runtime)
        If pool.Stopped Then
            Dim stopLevel = If(String.IsNullOrWhiteSpace(pool.StopLevel), "pass", pool.StopLevel)
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.ProviderStopped,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = $"{label} is stopped",
                .Detail = $"Provider '{pool.Agent}' has an active stop signal (level: {stopLevel}).",
                .Source = "provider-limits"
            })
        End If

        If pool.Held Then
            Dim detail As String
            If pool.HoldUntil.HasValue Then
                Dim countdown = PortfolioState.FormatCountdown(pool.HoldUntil.Value, refNow)
                Dim localTime = pool.HoldUntil.Value.LocalDateTime.ToString("HH:mm", CultureInfo.InvariantCulture)
                Dim kindWord = If(String.Equals(pool.HoldKind, "probe", StringComparison.OrdinalIgnoreCase), "next probe", "resets")
                detail = $"Provider '{pool.Agent}' is rate-limited ({kindWord} {countdown}, {localTime})."
            Else
                detail = $"Provider '{pool.Agent}' is currently on a rate-limit hold."
            End If
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.ProviderRateLimit,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = $"{label} is rate-limited",
                .Detail = detail,
                .Source = "provider-limits"
            })
        End If

        If pool.ReserveBlocked Then
            Dim usedText = If(pool.WeeklyUsed.HasValue, $"{pool.WeeklyUsed.Value:0.#}%", "unknown")
            Dim resetText = If(pool.WeeklyUntil.HasValue, $" (resets {PortfolioState.FormatCountdown(pool.WeeklyUntil.Value, refNow)})", "")
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.ProviderWeeklyReserve,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = $"{label} reached weekly reserve",
                .Detail = $"Provider '{pool.Agent}' weekly usage is {usedText}, at or above the {pool.ReserveMark}% reserve mark{resetText}.",
                .Source = "provider-limits"
            })
        End If

        Return findings
    End Function

    Public Shared Function SuggestFallbackProvider(
        selectedRuntime As SessionRuntimeKind,
        snapshot As ProviderLimitsSnapshot,
        agentOrder As IEnumerable(Of String),
        Optional options As SessionPreflightOptions = Nothing,
        Optional cancellationToken As CancellationToken = Nothing
    ) As (Runtime As SessionRuntimeKind?, Agent As String)
        If snapshot Is Nothing Then Return (CType(Nothing, SessionRuntimeKind?), "")

        Dim candidates As New List(Of (Runtime As SessionRuntimeKind, Agent As String))()
        Dim seenRuntimes As New HashSet(Of SessionRuntimeKind)()

        ' 1. Walk configured agentOrder first.
        If agentOrder IsNot Nothing Then
            For Each rawAgent In agentOrder
                If String.IsNullOrWhiteSpace(rawAgent) Then Continue For
                Dim mapped As SessionRuntimeKind
                If Not TryMapAgentKeyToRuntime(rawAgent, mapped) Then Continue For
                If mapped = selectedRuntime OrElse seenRuntimes.Contains(mapped) Then Continue For
                Dim pool = FindPoolByAgent(rawAgent, snapshot)
                If pool IsNot Nothing AndAlso IsPoolUnavailable(pool) Then Continue For
                If pool IsNot Nothing AndAlso pool.CliFound.HasValue AndAlso Not pool.CliFound.Value Then Continue For
                seenRuntimes.Add(mapped)
                candidates.Add((mapped, rawAgent.Trim()))
            Next
        End If

        ' 2. Fall back to remaining interactive runtimes not already held/stopped/reserve-blocked.
        For Each rt In InteractiveFallbackOrder
            If rt = selectedRuntime OrElse seenRuntimes.Contains(rt) Then Continue For
            Dim pool = FindPoolForRuntime(rt, snapshot)
            If pool IsNot Nothing AndAlso IsPoolUnavailable(pool) Then Continue For
            If pool IsNot Nothing AndAlso pool.CliFound.HasValue AndAlso Not pool.CliFound.Value Then Continue For
            seenRuntimes.Add(rt)
            candidates.Add((rt, If(pool IsNot Nothing, pool.Agent, SessionRuntimeMetadata.GetProviderKey(rt))))
        Next

        ' 3. Verify CLI availability off-UI when options allow probing, so the suggested provider works immediately.
        For Each cand In candidates
            If cancellationToken.IsCancellationRequested Then Exit For
            If options IsNot Nothing Then
                Dim probe = ProbeCliAvailabilityCore(cand.Runtime, options, forceRefresh:=False, cancellationToken:=cancellationToken)
                If Not probe.Available Then Continue For
            End If
            Return (CType(cand.Runtime, SessionRuntimeKind?), cand.Agent)
        Next

        Return (CType(Nothing, SessionRuntimeKind?), "")
    End Function

    Private Shared Function FindPoolByAgent(agentName As String, snapshot As ProviderLimitsSnapshot) As ProviderPoolStatus
        If snapshot Is Nothing OrElse snapshot.Pools Is Nothing OrElse String.IsNullOrWhiteSpace(agentName) Then Return Nothing
        Dim trimmed = agentName.Trim()
        For Each p In snapshot.Pools
            If p IsNot Nothing AndAlso String.Equals(p.Agent, trimmed, StringComparison.OrdinalIgnoreCase) Then
                Return p
            End If
        Next
        Return Nothing
    End Function

    Private Shared Function ReadAgentOrder(snapshot As ProviderLimitsSnapshot, options As SessionPreflightOptions) As List(Of String)
        If options IsNot Nothing AndAlso options.AgentOrderProvider IsNot Nothing Then
            Try
                Dim supplied = options.AgentOrderProvider.Invoke()
                If supplied IsNot Nothing AndAlso supplied.Count > 0 Then
                    Return supplied.Where(Function(x) Not String.IsNullOrWhiteSpace(x)).Select(Function(x) x.Trim()).ToList()
                End If
            Catch
            End Try
        End If

        If snapshot IsNot Nothing AndAlso snapshot.Pools IsNot Nothing Then
            Dim ordered = snapshot.Pools.
                Where(Function(p) p IsNot Nothing AndAlso p.OrderPosition > 0 AndAlso Not String.IsNullOrWhiteSpace(p.Agent)).
                OrderBy(Function(p) p.OrderPosition).
                Select(Function(p) p.Agent).
                ToList()
            If ordered.Count > 0 Then Return ordered
        End If

        Dim root = ResolvePortfolioRoot(options)
        Dim reposFile = If(String.IsNullOrWhiteSpace(root), PortfolioState.GetReposJsonPath(), Path.Combine(root, "repos.json"))
        Dim result As New List(Of String)()
        If File.Exists(reposFile) Then
            Try
                Dim json = PortfolioState.ReadAllTextShared(reposFile)
                Using doc = JsonDocument.Parse(json)
                    Dim orderEl As JsonElement
                    If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                       doc.RootElement.TryGetProperty("agentOrder", orderEl) AndAlso
                       orderEl.ValueKind = JsonValueKind.Array Then
                        For Each item In orderEl.EnumerateArray()
                            If item.ValueKind = JsonValueKind.String Then
                                Dim name = If(item.GetString(), "").Trim()
                                If name.Length > 0 Then result.Add(name)
                            End If
                        Next
                    End If
                End Using
            Catch
            End Try
        End If
        If result.Count = 0 Then result.Add("claude")
        Return result
    End Function

    Private Shared Function ProbeCliAvailabilityCore(
        runtime As SessionRuntimeKind,
        options As SessionPreflightOptions,
        forceRefresh As Boolean,
        cancellationToken As CancellationToken
    ) As SessionCliProbeResult
        If options IsNot Nothing AndAlso options.CliProbeOverride IsNot Nothing Then
            Try
                Dim overridden = options.CliProbeOverride.Invoke(runtime)
                If overridden IsNot Nothing Then Return overridden.Clone()
            Catch ex As Exception
                Return New SessionCliProbeResult With {
                    .Runtime = runtime,
                    .Executable = SessionRuntimeMetadata.GetDefaultExecutable(runtime),
                    .Available = False,
                    .Diagnostic = $"CLI probe failed: {ex.Message}",
                    .ProbedAtUtc = GetNowUtc(options)
                }
            End Try
        End If

        Dim exe = If(runtime = SessionRuntimeKind.RobotPass, PqCli.ResolvePwshExe(), SessionRuntimeMetadata.GetDefaultExecutable(runtime))
        Dim nowUtc = GetNowUtc(options)
        Dim ttlSeconds = If(options IsNot Nothing AndAlso options.CliCacheTtlSeconds >= 0, options.CliCacheTtlSeconds, 60)
        Dim timeoutMs = If(options IsNot Nothing AndAlso options.CliProbeTimeoutMs > 0, options.CliProbeTimeoutMs, 2500)
        Dim cacheKey = $"{runtime}|{exe}"

        If Not forceRefresh AndAlso ttlSeconds > 0 Then
            SyncLock CliCacheLock
                Dim cached As SessionCliProbeResult = Nothing
                If CliCache.TryGetValue(cacheKey, cached) AndAlso (nowUtc - cached.ProbedAtUtc).TotalSeconds < ttlSeconds Then
                    Return cached.Clone()
                End If
            End SyncLock
        End If

        Dim res = New SessionCliProbeResult With {
            .Runtime = runtime,
            .Executable = exe,
            .Available = False,
            .ProbedAtUtc = nowUtc
        }

        Try
            ' Fast check: direct absolute path if resolved (e.g. pwsh).
            If Path.IsPathFullyQualified(exe) Then
                If File.Exists(exe) Then
                    res.Available = True
                    res.ResolvedPath = exe
                    res.Diagnostic = $"Found at {exe}"
                    StoreCliCache(cacheKey, res)
                    Return res.Clone()
                End If
                exe = Path.GetFileName(exe)
                res.Executable = exe
            End If

            ' Scan PATH + PATHEXT and well-known Windows CLI install directories without spawning a process.
            Dim fastHit = FindExecutableOnPathOrKnownDirs(exe)
            If Not String.IsNullOrEmpty(fastHit) Then
                res.Available = True
                res.ResolvedPath = fastHit
                res.Diagnostic = $"Found at {fastHit}"
                StoreCliCache(cacheKey, res)
                Return res.Clone()
            End If

            ' Bounded where.exe fallback in case shell resolution finds an entry outside PATH/known dirs.
            Dim timedOut = False
            Dim whereHit = RunWhereFallback(exe, timeoutMs, cancellationToken, timedOut)
            res.TimedOut = timedOut
            If Not String.IsNullOrEmpty(whereHit) Then
                res.Available = True
                res.ResolvedPath = whereHit
                res.Diagnostic = $"Found via where.exe at {whereHit}"
            ElseIf timedOut Then
                res.Diagnostic = $"Timed out after {timeoutMs} ms checking for '{exe}'."
            Else
                res.Diagnostic = $"CLI '{exe}' was not found on PATH or standard install folders. Install it or choose another runtime."
            End If
        Catch ex As OperationCanceledException
            res.TimedOut = True
            res.Diagnostic = $"CLI check cancelled for '{exe}'."
        Catch ex As Exception
            res.Diagnostic = $"Failed to check '{exe}': {ex.Message}"
        End Try

        StoreCliCache(cacheKey, res)
        Return res.Clone()
    End Function

    Private Shared Sub StoreCliCache(cacheKey As String, result As SessionCliProbeResult)
        SyncLock CliCacheLock
            CliCache(cacheKey) = result.Clone()
        End SyncLock
    End Sub

    Private Shared Function FindExecutableOnPathOrKnownDirs(executable As String) As String
        If String.IsNullOrWhiteSpace(executable) Then Return ""
        Dim exeName = executable.Trim()
        Dim exts = GetSearchExtensions(exeName)

        Dim dirs As New List(Of String)()
        Dim pathEnv = Environment.GetEnvironmentVariable("PATH")
        If Not String.IsNullOrWhiteSpace(pathEnv) Then
            For Each entry In pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
                Dim clean = entry.Trim().Trim(""""c)
                If clean.Length > 0 Then dirs.Add(clean)
            Next
        End If

        Dim userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
        Dim localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
        Dim appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData)
        If Not String.IsNullOrWhiteSpace(localAppData) Then
            dirs.Add(Path.Combine(localAppData, "Programs"))
            dirs.Add(Path.Combine(localAppData, "Programs", "claude"))
            dirs.Add(Path.Combine(localAppData, "Programs", "Antigravity"))
            dirs.Add(Path.Combine(localAppData, "agy", "bin"))
        End If
        If Not String.IsNullOrWhiteSpace(userProfile) Then
            dirs.Add(Path.Combine(userProfile, ".local", "bin"))
            dirs.Add(Path.Combine(userProfile, ".claude", "local"))
        End If
        If Not String.IsNullOrWhiteSpace(appData) Then
            dirs.Add(Path.Combine(appData, "npm"))
        End If

        Dim seenDirs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each dirPath In dirs
            If Not seenDirs.Add(dirPath) Then Continue For
            Try
                If Not Directory.Exists(dirPath) Then Continue For
                For Each ext In exts
                    Dim candidate = Path.Combine(dirPath, exeName & ext)
                    If File.Exists(candidate) Then Return candidate
                Next
            Catch
            End Try
        Next
        Return ""
    End Function

    Private Shared Function GetSearchExtensions(exeName As String) As List(Of String)
        Dim result As New List(Of String)()
        If Path.HasExtension(exeName) Then
            result.Add("")
            Return result
        End If

        Dim pathext = Environment.GetEnvironmentVariable("PATHEXT")
        If Not String.IsNullOrWhiteSpace(pathext) Then
            For Each ext In pathext.Split(";"c, StringSplitOptions.RemoveEmptyEntries)
                Dim clean = ext.Trim()
                If clean.Length > 0 AndAlso Not result.Contains(clean, StringComparer.OrdinalIgnoreCase) Then
                    result.Add(clean)
                End If
            Next
        End If
        For Each fallback In {".exe", ".cmd", ".bat", ".ps1", ""}
            If Not result.Contains(fallback, StringComparer.OrdinalIgnoreCase) Then
                result.Add(fallback)
            End If
        Next
        Return result
    End Function

    Private Shared Function RunWhereFallback(
        exeName As String,
        timeoutMs As Integer,
        callerToken As CancellationToken,
        ByRef timedOut As Boolean
    ) As String
        timedOut = False
        If String.IsNullOrWhiteSpace(exeName) Then Return ""

        Dim psi As New ProcessStartInfo With {
            .FileName = "where.exe",
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True
        }
        psi.ArgumentList.Add(exeName.Trim())

        Dim proc As Process = Nothing
        Try
            proc = Process.Start(psi)
            If proc Is Nothing Then Return ""

            Dim stdoutTask = proc.StandardOutput.ReadToEndAsync()
            Dim stderrTask = proc.StandardError.ReadToEndAsync()

            Using cts = CancellationTokenSource.CreateLinkedTokenSource(callerToken)
                cts.CancelAfter(Math.Max(100, timeoutMs))
                Try
                    proc.WaitForExitAsync(cts.Token).GetAwaiter().GetResult()
                Catch ex As OperationCanceledException
                    timedOut = True
                    TryKillProcess(proc)
                    Return ""
                End Try
            End Using

            If proc.ExitCode <> 0 Then Return ""
            Dim output = stdoutTask.GetAwaiter().GetResult()
            If String.IsNullOrWhiteSpace(output) Then Return ""
            For Each line In output.Split(New Char() {ControlChars.Cr, ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries)
                Dim candidate = line.Trim()
                If candidate.Length > 0 AndAlso File.Exists(candidate) Then Return candidate
            Next
        Catch
            TryKillProcess(proc)
        Finally
            If proc IsNot Nothing Then
                Try
                    proc.Dispose()
                Catch
                End Try
            End If
        End Try
        Return ""
    End Function

    Private Shared Sub TryKillProcess(proc As Process)
        If proc Is Nothing Then Return
        Try
            If Not proc.HasExited Then
                proc.Kill(entireProcessTree:=True)
            End If
        Catch
        End Try
    End Sub

    Public Shared Function DetectTicketLeases(
        request As SessionLaunchRequest,
        options As SessionPreflightOptions,
        passSessions As HashSet(Of String),
        nowUtc As DateTimeOffset,
        ByRef sameTicketConflict As Boolean
    ) As List(Of SessionPreflightFinding)
        Dim findings As New List(Of SessionPreflightFinding)()
        If request Is Nothing OrElse String.IsNullOrWhiteSpace(request.RepoPath) Then Return findings

        Dim leaseDir = ResolveRepoSubdir(request.RepoPath, "leasesDir", DefaultLeasesDirRel)
        If String.IsNullOrWhiteSpace(leaseDir) OrElse Not Directory.Exists(leaseDir) Then Return findings

        Dim staleMinutes = If(options IsNot Nothing AndAlso options.LeaseStaleMinutes > 0, options.LeaseStaleMinutes, 480)
        Dim files As String()
        Try
            If request.Scope = SessionScopeKind.Ticket AndAlso Not String.IsNullOrWhiteSpace(request.TicketId) Then
                Dim direct = Path.Combine(leaseDir, request.TicketId.Trim() & ".json")
                files = If(File.Exists(direct), New String() {direct}, Array.Empty(Of String)())
            Else
                files = Directory.GetFiles(leaseDir, "*.json", SearchOption.TopDirectoryOnly)
            End If
        Catch
            Return findings
        End Try

        For Each f In files
            Dim info = ReadLocalLeaseFile(f, staleMinutes, passSessions, nowUtc)
            If info Is Nothing OrElse info.IsStale Then Continue For

            Dim isSameTicket = (request.Scope = SessionScopeKind.Ticket AndAlso
                                Not String.IsNullOrWhiteSpace(request.TicketId) AndAlso
                                String.Equals(info.TicketId, request.TicketId.Trim(), StringComparison.OrdinalIgnoreCase))
            If isSameTicket Then sameTicketConflict = True

            Dim holderKind = If(info.IsPassLease, "robot pass", "session")
            Dim hostText = If(String.IsNullOrWhiteSpace(info.Host), "", $" on {info.Host}")
            Dim reasonText = If(String.IsNullOrWhiteSpace(info.Reason), "", $" ({info.Reason})")
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.TicketLeaseConflict,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = If(isSameTicket, $"Ticket {info.TicketId} is leased", $"Active lease on {info.TicketId}"),
                .Detail = $"Held by {holderKind} '{info.SessionId}'{hostText}{reasonText}, last seen {info.AgeMinutes:0.#} min ago.",
                .Source = "ticket-lease"
            })
        Next

        Return findings
    End Function

    Public Shared Function ReadLocalLeaseFile(
        filePath As String,
        staleMinutes As Integer,
        passSessions As HashSet(Of String),
        nowUtc As DateTimeOffset
    ) As SessionLocalLeaseInfo
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return Nothing
        Dim text = ReadAllTextSharedSafe(filePath)
        If String.IsNullOrWhiteSpace(text) Then Return Nothing

        Try
            Using doc = JsonDocument.Parse(text)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Return Nothing
                Dim r = doc.RootElement
                Dim ticketId = GetStr(r, "id")
                If ticketId.Length = 0 Then ticketId = Path.GetFileNameWithoutExtension(filePath)
                Dim sessionId = GetStr(r, "sessionId")
                Dim reason = GetStr(r, "reason")
                Dim claimed = ParseUnixMsUtc(r, "claimedAt")
                Dim lastSeen = ParseUnixMsUtc(r, "lastSeenAt")
                Dim reference = If(lastSeen.HasValue, lastSeen.Value, If(claimed.HasValue, claimed.Value, DateTimeOffset.MinValue))
                Dim ageMinutes = If(reference = DateTimeOffset.MinValue, 0.0, Math.Max(0.0, (nowUtc - reference).TotalMinutes))
                Dim isStale = (staleMinutes > 0 AndAlso reference <> DateTimeOffset.MinValue AndAlso ageMinutes > staleMinutes)
                Dim isPass = PassLeaseReasonRegex.IsMatch(reason) OrElse
                             (sessionId.Length > 0 AndAlso passSessions IsNot Nothing AndAlso passSessions.Contains(sessionId))

                Return New SessionLocalLeaseInfo With {
                    .TicketId = ticketId,
                    .SessionId = sessionId,
                    .Host = GetStr(r, "host"),
                    .Reason = reason,
                    .ClaimedAtUtc = claimed,
                    .LastSeenAtUtc = lastSeen,
                    .AgeMinutes = ageMinutes,
                    .IsPassLease = isPass,
                    .IsStale = isStale
                }
            End Using
        Catch
            Return Nothing
        End Try
    End Function

    Public Shared Function DetectWorkerConflicts(
        request As SessionLaunchRequest,
        workers As IEnumerable(Of WorkerInfo),
        ByRef sameTicketConflict As Boolean,
        ByRef sameRepoConflict As Boolean
    ) As List(Of SessionPreflightFinding)
        Dim findings As New List(Of SessionPreflightFinding)()
        sameTicketConflict = False
        sameRepoConflict = False
        If request Is Nothing OrElse workers Is Nothing OrElse String.IsNullOrWhiteSpace(request.RepoKey) Then Return findings

        Dim repoKey = request.RepoKey.Trim()
        Dim ticketId = If(request.TicketId, "").Trim()

        For Each w In workers
            If w Is Nothing OrElse Not w.Alive Then Continue For
            If Not String.Equals(If(w.Repository, "").Trim(), repoKey, StringComparison.OrdinalIgnoreCase) Then Continue For

            sameRepoConflict = True
            Dim matchesTicket = (request.Scope = SessionScopeKind.Ticket AndAlso
                                 ticketId.Length > 0 AndAlso
                                 String.Equals(If(w.Ticket, "").Trim(), ticketId, StringComparison.OrdinalIgnoreCase))
            If matchesTicket Then sameTicketConflict = True

            Dim target = If(Not String.IsNullOrWhiteSpace(w.Ticket), $"{w.Repository}:{w.Ticket}", w.Repository)
            Dim agentText = If(String.IsNullOrWhiteSpace(w.Agent), "robot", w.Agent)
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.WorkerConflict,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = If(matchesTicket, $"Robot worker running on {ticketId}", $"Robot worker active in {repoKey}"),
                .Detail = $"Slot {w.Slot} ({agentText}, pid {w.Pid}) is running {target}.",
                .Source = "worker"
            })
        Next
        Return findings
    End Function

    Public Shared Function DetectActiveSessionConflicts(
        request As SessionLaunchRequest,
        activeSessions As IEnumerable(Of SessionRecord),
        ByRef sameTicketConflict As Boolean
    ) As List(Of SessionPreflightFinding)
        Dim findings As New List(Of SessionPreflightFinding)()
        sameTicketConflict = False
        If request Is Nothing OrElse activeSessions Is Nothing OrElse String.IsNullOrWhiteSpace(request.RepoKey) Then Return findings

        Dim repoKey = request.RepoKey.Trim()
        Dim ticketId = If(request.TicketId, "").Trim()
        Dim ownId = If(request.SessionId, "").Trim()

        For Each s In activeSessions
            If s Is Nothing OrElse Not s.IsActive Then Continue For
            If ownId.Length > 0 AndAlso String.Equals(s.SessionId, ownId, StringComparison.OrdinalIgnoreCase) Then Continue For
            If Not String.Equals(If(s.RepoKey, "").Trim(), repoKey, StringComparison.OrdinalIgnoreCase) Then Continue For

            Dim matchesTicket = (request.Scope = SessionScopeKind.Ticket AndAlso
                                 ticketId.Length > 0 AndAlso
                                 String.Equals(If(s.TicketId, "").Trim(), ticketId, StringComparison.OrdinalIgnoreCase))
            If matchesTicket Then sameTicketConflict = True

            Dim rtName = SessionRuntimeMetadata.GetDisplayName(s.Runtime)
            Dim target = If(Not String.IsNullOrWhiteSpace(s.TicketId), s.TicketId, "project session")
            findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.ActiveSessionConflict,
                .Severity = SessionPreflightSeverity.Warning,
                .Title = If(matchesTicket, $"Active session already open on {ticketId}", $"Active session running in {repoKey}"),
                .Detail = $"{rtName} session '{s.SessionId}' ({s.State}) is active on {target}.",
                .Source = "session-registry"
            })
        Next
        Return findings
    End Function

    Public Shared Function DetectLocalOccupancy(
        request As SessionLaunchRequest,
        options As SessionPreflightOptions,
        portfolioRoot As String,
        detectorPaths As SessionDetectorPaths,
        passSessions As HashSet(Of String),
        nowUtc As DateTimeOffset
    ) As List(Of SessionPreflightFinding)
        Dim findings As New List(Of SessionPreflightFinding)()
        If request Is Nothing Then Return findings

        Dim windowMinutes = If(options IsNot Nothing AndAlso options.OccupancyWindowMinutes > 0, options.OccupancyWindowMinutes, 3)
        Dim cutoffUtc = nowUtc.UtcDateTime.AddMinutes(-windowMinutes)
        Dim repoKey = If(request.RepoKey, "").Trim()

        ' 1. Repository *.LOCK files (ignoring *.QUEUE directories).
        If Not String.IsNullOrWhiteSpace(request.RepoPath) Then
            Dim locksDir = ResolveRepoSubdir(request.RepoPath, "locksDir", DefaultLocksDirRel)
            If Directory.Exists(locksDir) Then
                Try
                    For Each lockFile In Directory.GetFiles(locksDir, "*.LOCK", SearchOption.TopDirectoryOnly)
                        Dim text = ReadAllTextSharedSafe(lockFile)
                        If String.IsNullOrWhiteSpace(text) Then Continue For
                        Try
                            Using doc = JsonDocument.Parse(text)
                                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim r = doc.RootElement
                                Dim acq = ParseUnixMsUtc(r, "acquiredAt")
                                If Not acq.HasValue Then Continue For
                                Dim lockAgeMinutes = Math.Max(0.0, (nowUtc - acq.Value).TotalMinutes)
                                Dim lockPid = GetInt(r, "pid")
                                Dim alive = (lockPid > 0 AndAlso IsProcessAliveSafe(lockPid))
                                If Not alive AndAlso lockAgeMinutes >= windowMinutes Then Continue For
                                Dim reason = GetStr(r, "reason")
                                findings.Add(New SessionPreflightFinding With {
                                    .Kind = SessionPreflightIssueKind.LocalOccupancyConflict,
                                    .Severity = SessionPreflightSeverity.Warning,
                                    .Title = $"Repository lock held ({Path.GetFileName(lockFile)})",
                                    .Detail = If(reason.Length > 0, $"Lock reason: {reason}.", $"Active lock acquired {lockAgeMinutes:0.#} min ago."),
                                    .Source = "repo-lock"
                                })
                            End Using
                        Catch
                        End Try
                    Next
                Catch
                End Try
            End If
        End If

        ' 2. Explicit session-hold markers under <portfolioRoot>/run/session-hold-<repo>-*.json.
        If Not String.IsNullOrWhiteSpace(portfolioRoot) AndAlso repoKey.Length > 0 Then
            Dim runDir = Path.Combine(portfolioRoot, "run")
            If Directory.Exists(runDir) Then
                Try
                    Dim pattern = $"session-hold-{repoKey}-*.json"
                    For Each holdFile In Directory.GetFiles(runDir, pattern, SearchOption.TopDirectoryOnly)
                        Dim text = ReadAllTextSharedSafe(holdFile)
                        If String.IsNullOrWhiteSpace(text) Then Continue For
                        Try
                            Using doc = JsonDocument.Parse(text)
                                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim r = doc.RootElement
                                Dim holdPid = GetInt(r, "pid")
                                If holdPid > 0 AndAlso Not IsProcessAliveSafe(holdPid) Then Continue For
                                Dim sid = GetStr(r, "sessionId")
                                findings.Add(New SessionPreflightFinding With {
                                    .Kind = SessionPreflightIssueKind.LocalOccupancyConflict,
                                    .Severity = SessionPreflightSeverity.Warning,
                                    .Title = $"Session hold active for {repoKey}",
                                    .Detail = $"Manual session '{sid}' is holding robots on {repoKey}.",
                                    .Source = "session-hold"
                                })
                            End Using
                        Catch
                        End Try
                    Next
                Catch
                End Try
            End If
        End If

        ' 3. Recent non-robot Claude JSONL transcripts and AGY occupancy markers.
        If Not String.IsNullOrWhiteSpace(request.RepoPath) AndAlso detectorPaths IsNot Nothing Then
            Dim claudeDir = SessionStateDetector.GetClaudeTranscriptDir(request.RepoPath, detectorPaths)
            If claudeDir.Length > 0 Then
                Try
                    For Each tx In Directory.GetFiles(claudeDir, "*.jsonl", SearchOption.TopDirectoryOnly)
                        Dim fi As New FileInfo(tx)
                        If fi.LastWriteTimeUtc < cutoffUtc Then Continue For
                        Dim sid = Path.GetFileNameWithoutExtension(tx)
                        If passSessions IsNot Nothing AndAlso passSessions.Contains(sid) Then Continue For
                        If SessionStateDetector.IsRobotTranscriptFile(tx) Then Continue For
                        findings.Add(New SessionPreflightFinding With {
                            .Kind = SessionPreflightIssueKind.LocalOccupancyConflict,
                            .Severity = SessionPreflightSeverity.Warning,
                            .Title = "Recent manual Claude session detected",
                            .Detail = $"Transcript '{sid}' was active within the last {windowMinutes} min in {repoKey}.",
                            .Source = "claude-occupancy"
                        })
                        Exit For
                    Next
                Catch
                End Try
            End If

            Dim agyDir = SessionStateDetector.GetAgyOccupancyDir(request.RepoPath, detectorPaths)
            If agyDir.Length > 0 Then
                Try
                    For Each occFile In Directory.GetFiles(agyDir, "*.json", SearchOption.TopDirectoryOnly)
                        Dim sid = Path.GetFileNameWithoutExtension(occFile)
                        If passSessions IsNot Nothing AndAlso passSessions.Contains(sid) Then Continue For
                        Dim text = ReadAllTextSharedSafe(occFile)
                        Dim txPath = ""
                        If Not String.IsNullOrWhiteSpace(text) Then
                            Try
                                Using doc = JsonDocument.Parse(text)
                                    If doc.RootElement.ValueKind = JsonValueKind.Object Then
                                        txPath = GetStr(doc.RootElement, "transcript")
                                    End If
                                End Using
                            Catch
                            End Try
                        End If
                        Dim targetFile = If(txPath.Length > 0 AndAlso File.Exists(txPath), txPath, occFile)
                        Dim fi As New FileInfo(targetFile)
                        If fi.LastWriteTimeUtc < cutoffUtc Then Continue For
                        If txPath.Length > 0 AndAlso File.Exists(txPath) AndAlso SessionStateDetector.IsRobotTranscriptFile(txPath) Then Continue For
                        findings.Add(New SessionPreflightFinding With {
                            .Kind = SessionPreflightIssueKind.LocalOccupancyConflict,
                            .Severity = SessionPreflightSeverity.Warning,
                            .Title = "Recent manual Antigravity session detected",
                            .Detail = $"Occupancy marker '{sid}' was active within the last {windowMinutes} min in {repoKey}.",
                            .Source = "agy-occupancy"
                        })
                        Exit For
                    Next
                Catch
                End Try
            End If
        End If

        Return findings
    End Function

    Public Shared Function DetectReleaseOrPublishIntent(promptText As String, Optional preset As SessionPreset = Nothing) As Boolean
        If preset IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(preset.SlashCommand) Then
            If ReleasePublishIntentRegex.IsMatch(preset.SlashCommand) Then Return True
        End If
        If Not String.IsNullOrWhiteSpace(promptText) Then
            If ReleasePublishIntentRegex.IsMatch(promptText) Then Return True
        End If
        Return False
    End Function

    Public Shared Function RequiresOneWayConfirmation(
        request As SessionLaunchRequest,
        preset As SessionPreset,
        Optional renderedPrompt As String = Nothing
    ) As Boolean
        If request Is Nothing Then Return False
        If request.ConfirmedOneWay Then Return False
        If preset IsNot Nothing AndAlso preset.Safety = SessionSafetyKind.ConfirmRequired Then Return True
        If request.Safety = SessionSafetyKind.ConfirmRequired Then Return True
        Dim effectivePrompt = If(renderedPrompt, SessionCommandBuilder.RenderPrompt(request, preset))
        Return DetectReleaseOrPublishIntent(effectivePrompt, preset)
    End Function

    Private Shared Function BuildOneWayDetail(request As SessionLaunchRequest, preset As SessionPreset, renderedPrompt As String) As String
        If preset IsNot Nothing AndAlso preset.Safety = SessionSafetyKind.ConfirmRequired Then
            Return $"Preset '{preset.Name}' is marked ConfirmRequired and may trigger a one-way or continuous action."
        End If
        If request.Safety = SessionSafetyKind.ConfirmRequired Then
            Return "This launch request is marked ConfirmRequired and requires explicit owner confirmation."
        End If
        Dim sourceText = If(Not String.IsNullOrWhiteSpace(renderedPrompt), "The prompt", "The selected preset")
        Return $"{sourceText} appears to request a one-way release, publish, upload, tag push, or deploy action."
    End Function

    Private Shared Function BuildChoices(report As SessionPreflightReport, request As SessionLaunchRequest) As List(Of SessionPreflightChoice)
        Dim choices As New List(Of SessionPreflightChoice)()
        Dim canAttemptLaunch = Not report.HasBlockingIssues

        If report.SuggestedRuntime.HasValue Then
            Dim sugLabel = SessionRuntimeMetadata.GetDisplayName(report.SuggestedRuntime.Value)
            choices.Add(New SessionPreflightChoice With {
                .Action = SessionPreflightActionKind.SwitchProvider,
                .Label = $"Switch to {sugLabel}",
                .Description = $"Use available provider '{report.SuggestedProviderAgent}' instead of {SessionRuntimeMetadata.GetDisplayName(request.Runtime)}.",
                .IsPrimary = (report.HasCliIssue OrElse report.HasProviderIssue),
                .IsDestructive = False,
                .TargetRuntime = report.SuggestedRuntime,
                .TargetProviderAgent = report.SuggestedProviderAgent
            })
        End If

        If canAttemptLaunch Then
            If report.RequiresOneWayConfirmation Then
                If Not report.HasConflict OrElse report.AllowsParallelProceed Then
                    choices.Add(New SessionPreflightChoice With {
                        .Action = SessionPreflightActionKind.ConfirmOneWay,
                        .Label = "Confirm & Launch",
                        .Description = "Explicitly confirm this one-way or continuous action and start the session.",
                        .IsPrimary = Not report.SuggestedRuntime.HasValue,
                        .IsDestructive = True
                    })
                End If
            ElseIf report.HasConflict Then
                If report.AllowsParallelProceed Then
                    choices.Add(New SessionPreflightChoice With {
                        .Action = SessionPreflightActionKind.ProceedInParallel,
                        .Label = "Proceed in parallel",
                        .Description = "Start this session alongside the existing work detected for this project.",
                        .IsPrimary = False,
                        .IsDestructive = False
                    })
                End If
            Else
                choices.Add(New SessionPreflightChoice With {
                    .Action = SessionPreflightActionKind.LaunchNow,
                    .Label = "Launch",
                    .Description = "Start the session immediately.",
                    .IsPrimary = Not report.HasProviderIssue,
                    .IsDestructive = False
                })
            End If
        End If

        choices.Add(New SessionPreflightChoice With {
            .Action = SessionPreflightActionKind.Cancel,
            .Label = "Cancel",
            .Description = "Close without starting a session.",
            .IsPrimary = (Not canAttemptLaunch AndAlso Not report.SuggestedRuntime.HasValue) OrElse
                         (report.HasConflict AndAlso Not report.AllowsParallelProceed AndAlso Not report.SuggestedRuntime.HasValue),
            .IsDestructive = False
        })
        Return choices
    End Function

    Private Shared Function BuildSummaryText(report As SessionPreflightReport) As String
        If report.CanLaunchDirectly Then
            Return "Ready to launch."
        End If
        Dim parts As New List(Of String)()
        If report.HasCliIssue Then parts.Add("CLI unavailable")
        If report.HasProviderIssue Then parts.Add("provider limit/hold active")
        If report.HasConflict Then
            parts.Add(If(report.AllowsParallelProceed, "active work detected (parallel allowed)", "conflict blocks parallel launch"))
        End If
        If report.RequiresOneWayConfirmation Then parts.Add("one-way confirmation required")
        If parts.Count = 0 AndAlso report.HasBlockingIssues Then parts.Add("request invalid")
        Dim baseText = String.Join("; ", parts)
        If report.SuggestedRuntime.HasValue Then
            Return $"{baseText}. Suggested fallback: {report.SuggestedProviderLabel}."
        End If
        Return baseText & "."
    End Function

    Private Shared Function GetProviderLimitsSnapshot(options As SessionPreflightOptions) As ProviderLimitsSnapshot
        If options IsNot Nothing AndAlso options.ProviderLimitsProvider IsNot Nothing Then
            Try
                Return options.ProviderLimitsProvider.Invoke()
            Catch
                Return Nothing
            End Try
        End If
        Try
            Return PortfolioState.GetProviderLimitsLocalSnapshot()
        Catch
            Return Nothing
        End Try
    End Function

    Private Shared Function GetWorkersSnapshot(options As SessionPreflightOptions) As List(Of WorkerInfo)
        If options IsNot Nothing AndAlso options.WorkersProvider IsNot Nothing Then
            Try
                Dim supplied = options.WorkersProvider.Invoke()
                Return If(supplied, New List(Of WorkerInfo)())
            Catch
                Return New List(Of WorkerInfo)()
            End Try
        End If
        Try
            Return PortfolioState.GetActiveWorkers()
        Catch
            Return New List(Of WorkerInfo)()
        End Try
    End Function

    Private Shared Function GetActiveSessionsSnapshot(options As SessionPreflightOptions) As List(Of SessionRecord)
        If options IsNot Nothing AndAlso options.ActiveSessionsProvider IsNot Nothing Then
            Try
                Dim supplied = options.ActiveSessionsProvider.Invoke()
                Return If(supplied, New List(Of SessionRecord)())
            Catch
                Return New List(Of SessionRecord)()
            End Try
        End If
        Try
            Return SessionRegistry.DefaultInstance.GetActiveSessions()
        Catch
            Return New List(Of SessionRecord)()
        End Try
    End Function

    Private Shared Function ResolvePortfolioRoot(options As SessionPreflightOptions) As String
        If options IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(options.PortfolioRoot) Then
            Return options.PortfolioRoot.Trim()
        End If
        Return PortfolioState.PortfolioRoot
    End Function

    Private Shared Function GetNowUtc(options As SessionPreflightOptions) As DateTimeOffset
        If options IsNot Nothing AndAlso options.NowUtcProvider IsNot Nothing Then
            Return options.NowUtcProvider.Invoke().ToUniversalTime()
        End If
        Return DateTimeOffset.UtcNow
    End Function

    Private Shared Function ResolveRepoSubdir(repoPath As String, profileKey As String, defaultRel As String) As String
        Dim rel = defaultRel
        Dim profileFile = Path.Combine(repoPath, ".sza-profile.json")
        If File.Exists(profileFile) Then
            Dim text = ReadAllTextSharedSafe(profileFile)
            If Not String.IsNullOrWhiteSpace(text) Then
                Try
                    Using doc = JsonDocument.Parse(text)
                        Dim pathsEl As JsonElement
                        If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                           doc.RootElement.TryGetProperty("paths", pathsEl) AndAlso
                           pathsEl.ValueKind = JsonValueKind.Object Then
                            Dim configured = GetStr(pathsEl, profileKey)
                            If configured.Length > 0 Then rel = configured
                        End If
                    End Using
                Catch
                End Try
            End If
        End If
        If Path.IsPathFullyQualified(rel) Then Return rel
        Return Path.Combine(repoPath, rel.Replace("/"c, Path.DirectorySeparatorChar))
    End Function

    Private Shared Function ReadAllTextSharedSafe(filePath As String) As String
        Try
            If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return ""
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete),
                  sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=True)
                Return sr.ReadToEnd()
            End Using
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function ParseUnixMsUtc(obj As JsonElement, propertyName As String) As DateTimeOffset?
        Dim el As JsonElement
        If obj.ValueKind <> JsonValueKind.Object OrElse Not obj.TryGetProperty(propertyName, el) Then Return Nothing
        Dim ms As Long
        If el.ValueKind = JsonValueKind.Number AndAlso el.TryGetInt64(ms) AndAlso ms > 0 Then
            Try
                Return DateTimeOffset.FromUnixTimeMilliseconds(ms)
            Catch
                Return Nothing
            End Try
        End If
        Return Nothing
    End Function

    Private Shared Function GetStr(obj As JsonElement, propertyName As String) As String
        Dim el As JsonElement
        If obj.ValueKind <> JsonValueKind.Object OrElse Not obj.TryGetProperty(propertyName, el) Then Return ""
        Select Case el.ValueKind
            Case JsonValueKind.String
                Return If(el.GetString(), "").Trim()
            Case JsonValueKind.Null, JsonValueKind.Undefined
                Return ""
            Case Else
                Return el.GetRawText().Trim()
        End Select
    End Function

    Private Shared Function GetInt(obj As JsonElement, propertyName As String) As Integer
        Dim el As JsonElement
        If obj.ValueKind <> JsonValueKind.Object OrElse Not obj.TryGetProperty(propertyName, el) Then Return 0
        Dim v As Integer
        If el.ValueKind = JsonValueKind.Number AndAlso el.TryGetInt32(v) Then Return v
        Return 0
    End Function

    Private Shared Function IsProcessAliveSafe(pid As Integer) As Boolean
        If pid <= 0 Then Return False
        Try
            Using p = Process.GetProcessById(pid)
                Return Not p.HasExited
            End Using
        Catch
            Return False
        End Try
    End Function
End Class
