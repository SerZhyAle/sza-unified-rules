Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization
Imports System.Threading

Public NotInheritable Class DaemonActionRequest
    <JsonPropertyName("reqId")>
    Public Property RequestId As String = ""

    <JsonPropertyName("verb")>
    Public Property Verb As String = ""

    <JsonPropertyName("args")>
    Public Property Arguments As New List(Of String)()

    <JsonPropertyName("targetRepo")>
    Public Property TargetRepoKey As String = ""

    <JsonPropertyName("coalesceKey")>
    Public Property CoalesceKey As String = ""

    <JsonPropertyName("clientId")>
    Public Property ClientId As String = ""

    <JsonPropertyName("specSlug")>
    Public Property SpecSlug As String = ""

    <JsonPropertyName("specText")>
    Public Property SpecText As String = ""

    <JsonPropertyName("specComplexity")>
    Public Property SpecComplexity As String = ""

    <JsonPropertyName("specPin")>
    Public Property SpecPin As Boolean = False

    <JsonPropertyName("specAttachments")>
    Public Property SpecAttachments As New List(Of String)()

    <JsonPropertyName("specAllowClosedDuplicate")>
    Public Property SpecAllowClosedDuplicate As Boolean = False
End Class

Public NotInheritable Class DaemonActionResult
    <JsonPropertyName("reqId")>
    Public Property RequestId As String = ""

    <JsonPropertyName("verb")>
    Public Property Verb As String = ""

    <JsonPropertyName("lane")>
    Public Property Lane As DaemonCommandLane = DaemonCommandLane.ReadProbe

    <JsonPropertyName("ok")>
    Public Property Ok As Boolean = False

    <JsonPropertyName("exitCode")>
    Public Property ExitCode As Integer = 0

    <JsonPropertyName("output")>
    Public Property Output As String = ""

    <JsonPropertyName("error")>
    Public Property ErrorOutput As String = ""

    <JsonPropertyName("message")>
    Public Property Message As String = ""

    <JsonPropertyName("coalesced")>
    Public Property Coalesced As Boolean = False

    <JsonPropertyName("rejected")>
    Public Property Rejected As Boolean = False

    <JsonPropertyName("invalidatedScope")>
    Public Property InvalidatedScope As DaemonRefreshScope = DaemonRefreshScope.None

    <JsonPropertyName("emittedSeqs")>
    Public Property EmittedSeqs As New List(Of Long)()

    <JsonPropertyName("invalidationError")>
    Public Property InvalidationError As String = ""

    <JsonPropertyName("startedUtc")>
    Public Property StartedUtc As String = ""

    <JsonPropertyName("finishedUtc")>
    Public Property FinishedUtc As String = ""

    <JsonPropertyName("elapsedMs")>
    Public Property ElapsedMs As Long = 0

    Public Function CloneForCoalescedCaller(callerRequestId As String) As DaemonActionResult
        Return New DaemonActionResult With {
            .RequestId = If(callerRequestId, ""),
            .Verb = Verb,
            .Lane = Lane,
            .Ok = Ok,
            .ExitCode = ExitCode,
            .Output = Output,
            .ErrorOutput = ErrorOutput,
            .Message = Message,
            .Coalesced = True,
            .Rejected = Rejected,
            .InvalidatedScope = InvalidatedScope,
            .EmittedSeqs = If(EmittedSeqs IsNot Nothing, New List(Of Long)(EmittedSeqs), New List(Of Long)()),
            .InvalidationError = InvalidationError,
            .StartedUtc = StartedUtc,
            .FinishedUtc = FinishedUtc,
            .ElapsedMs = ElapsedMs
        }
    End Function
End Class

Public NotInheritable Class CacheInvalidationPlan
    Public Property Scope As DaemonRefreshScope = DaemonRefreshScope.None
    Public Property RepoKeys As New List(Of String)()

    Public ReadOnly Property HasWork As Boolean
        Get
            Return Scope <> DaemonRefreshScope.None OrElse (RepoKeys IsNot Nothing AndAlso RepoKeys.Count > 0)
        End Get
    End Property
End Class

Public NotInheritable Class ActionDrainResult
    Public Property CompletedCleanly As Boolean = False
    Public Property TimedOut As Boolean = False
    Public Property DrainedMutations As Integer = 0
    Public Property RemainingMutations As Integer = 0
    Public Property RemainingReads As Integer = 0
    Public Property RemainingUrgent As Integer = 0
    Public Property ElapsedMs As Long = 0
End Class

Public Delegate Function ActionCommandExecutor(
    request As DaemonActionRequest,
    lane As DaemonCommandLane,
    cancellationToken As CancellationToken) As Task(Of CliResult)

''' <summary>
''' Coordinated three-lane command dispatcher for the PQShell control daemon.
''' 1. Urgent lane (pause, resume, stop, kill, stop-*) executes immediately without waiting behind reads or mutations.
''' 2. Mutation lane executes strictly serialized FIFO writes, delegating to existing CLI scripts as sole writers.
''' 3. Read/Probe lane coalesces identical in-flight requests and runs bounded concurrency without blocking Urgent or Mutation.
''' Completed mutations trigger targeted DaemonStateCache invalidation, and BeginDrainAsync() drains cleanly for restart/shutdown.
''' </summary>
Public NotInheritable Class ActionQueue
    Implements IDisposable

    Public Const DefaultMaxConcurrentReads As Integer = 3
    Public Shared ReadOnly DefaultDrainTimeout As TimeSpan = TimeSpan.FromSeconds(30)

    Private Const KeySeparator As Char = ChrW(31)

    Private Shared ReadOnly UrgentVerbs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "pause", "resume", "stop", "kill"
    }

    Private Shared ReadOnly MutationVerbs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "pin", "hold", "release", "rank", "arrange", "start", "run-now",
        "spec-draft", "build-deliver", "providers-apply",
        "order", "sync", "register", "reserve", "cross-audit",
        "agents-order", "agents-release", "release-queue-move"
    }

    Private Shared ReadOnly ReadProbeVerbs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "inbox", "walk", "dry-run", "releases", "releases-probe",
        "doctor", "report", "problems", "provider-limits",
        "agents", "agents-settings", "brief", "status",
        "charts", "project-stats", "list", "tickets"
    }

    Private NotInheritable Class QueuedMutation
        Public Property Request As DaemonActionRequest
        Public Property CancellationToken As CancellationToken
        Public Property Completion As TaskCompletionSource(Of DaemonActionResult)
    End Class

    Private NotInheritable Class InFlightReadEntry
        Public Property CoalesceKey As String = ""
        Public Property Completion As TaskCompletionSource(Of DaemonActionResult)

        Public ReadOnly Property Task As Task(Of DaemonActionResult)
            Get
                Return Completion.Task
            End Get
        End Property
    End Class

    Private ReadOnly _cache As DaemonStateCache
    Private ReadOnly _executor As ActionCommandExecutor
    Private ReadOnly _syncRoot As New Object()
    Private ReadOnly _mutationQueue As New Queue(Of QueuedMutation)()
    Private ReadOnly _inFlightReads As New Dictionary(Of String, InFlightReadEntry)(StringComparer.Ordinal)
    Private ReadOnly _readSemaphore As SemaphoreSlim
    Private ReadOnly _readDrainCts As New CancellationTokenSource()

    Private _mutationPumpActive As Boolean = False
    Private _inFlightMutations As Integer = 0
    Private _inFlightUrgent As Integer = 0
    Private _inFlightReadsCount As Integer = 0
    Private _coalescedReadHits As Long = 0L
    Private _drainedMutations As Integer = 0
    Private _draining As Boolean = False
    Private _disposed As Boolean = False
    Private _drainCompletionSource As TaskCompletionSource(Of Boolean) = Nothing

    Public Event ActionCompleted(sender As Object, result As DaemonActionResult)

    Public Sub New(
        cache As DaemonStateCache,
        Optional executor As ActionCommandExecutor = Nothing,
        Optional maxConcurrentReads As Integer = DefaultMaxConcurrentReads)

        If cache Is Nothing Then
            Throw New ArgumentNullException(NameOf(cache))
        End If
        _cache = cache
        _executor = If(executor, AddressOf ExecuteViaCliAsync)
        Dim effectiveMaxReads = Math.Max(1, Math.Min(8, maxConcurrentReads))
        _readSemaphore = New SemaphoreSlim(effectiveMaxReads, effectiveMaxReads)
    End Sub

    Public ReadOnly Property IsDraining As Boolean
        Get
            SyncLock _syncRoot
                Return _draining
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property IsDisposed As Boolean
        Get
            SyncLock _syncRoot
                Return _disposed
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property PendingMutationCount As Integer
        Get
            SyncLock _syncRoot
                Return _mutationQueue.Count
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property InFlightMutationCount As Integer
        Get
            Return Volatile.Read(_inFlightMutations)
        End Get
    End Property

    Public ReadOnly Property InFlightUrgentCount As Integer
        Get
            Return Volatile.Read(_inFlightUrgent)
        End Get
    End Property

    Public ReadOnly Property InFlightReadCount As Integer
        Get
            Return Volatile.Read(_inFlightReadsCount)
        End Get
    End Property

    Public ReadOnly Property CoalescedReadHitCount As Long
        Get
            Return Interlocked.Read(_coalescedReadHits)
        End Get
    End Property

    ' ---- pure classification & planning helpers ----

    Public Shared Function NormalizeVerb(verb As String) As String
        Return If(verb, "").Trim().ToLowerInvariant()
    End Function

    Public Shared Function TryClassifyLane(verb As String, ByRef lane As DaemonCommandLane) As Boolean
        Dim normalized = NormalizeVerb(verb)
        If normalized = "" Then
            lane = DaemonCommandLane.ReadProbe
            Return False
        End If

        If UrgentVerbs.Contains(normalized) OrElse normalized.StartsWith("stop-", StringComparison.Ordinal) Then
            lane = DaemonCommandLane.Urgent
            Return True
        End If

        If MutationVerbs.Contains(normalized) Then
            lane = DaemonCommandLane.Mutation
            Return True
        End If

        If ReadProbeVerbs.Contains(normalized) OrElse normalized.StartsWith("probe-", StringComparison.Ordinal) Then
            lane = DaemonCommandLane.ReadProbe
            Return True
        End If

        lane = DaemonCommandLane.ReadProbe
        Return False
    End Function

    Public Shared Function ClassifyLane(verb As String) As DaemonCommandLane
        Dim lane As DaemonCommandLane
        If Not TryClassifyLane(verb, lane) Then
            Throw New ArgumentException($"Unknown daemon action verb '{verb}'.", NameOf(verb))
        End If
        Return lane
    End Function

    Public Shared Function ResolveScriptTarget(verb As String) As String
        Select Case NormalizeVerb(verb)
            Case "spec-draft"
                Return "spec-draft.ps1"
            Case "build-deliver"
                Return "build-deliver.ps1"
            Case "release-queue-move"
                Return "release-queue.ps1"
            Case Else
                Return "pq.ps1"
        End Select
    End Function

    Public Shared Function ResolveBuildDeliverScriptPath() As String
        Return System.IO.Path.Combine(PqCli.PortfolioDir, "build-deliver.ps1")
    End Function

    Public Shared Function BuildCliArguments(request As DaemonActionRequest) As String()
        If request Is Nothing Then Return Array.Empty(Of String)()

        Dim verb = NormalizeVerb(request.Verb)
        Dim extra As New List(Of String)()
        If request.Arguments IsNot Nothing Then
            For Each a In request.Arguments
                If a IsNot Nothing Then extra.Add(a)
            Next
        End If

        Dim args As New List(Of String)()
        Select Case verb
            Case "pause", "resume", "stop"
                args.Add(verb)
                args.AddRange(extra)

            Case "kill"
                args.Add("stop")
                args.Add("-Kill")
                args.AddRange(extra)

            Case "stop-worker"
                args.Add("stop")
                If Not HasSwitch(extra, "-Worker") Then args.Add("-Worker")
                args.AddRange(extra)

            Case "stop-repo"
                args.Add("stop")
                If Not HasSwitch(extra, "-Repo") Then args.Add("-Repo")
                args.AddRange(extra)

            Case "stop-agent"
                args.Add("stop")
                If Not HasSwitch(extra, "-Agent") Then args.Add("-Agent")
                args.AddRange(extra)

            Case "stop-ticket"
                args.Add("stop")
                If Not HasSwitch(extra, "-Ticket") Then args.Add("-Ticket")
                args.AddRange(extra)

            Case "stop-drain"
                args.Add("stop")
                If Not HasSwitch(extra, "-Level") Then
                    args.Add("-Level")
                    args.Add("drain")
                End If
                args.AddRange(extra)

            Case "stop-pass"
                args.Add("stop")
                If Not HasSwitch(extra, "-Level") Then
                    args.Add("-Level")
                    args.Add("pass")
                End If
                args.AddRange(extra)

            Case "stop-halt"
                args.Add("stop")
                If Not HasSwitch(extra, "-Level") Then
                    args.Add("-Level")
                    args.Add("halt")
                End If
                args.AddRange(extra)

            Case "stop-kill"
                args.Add("stop")
                If Not HasSwitch(extra, "-Level") Then
                    args.Add("-Level")
                    args.Add("kill")
                End If
                args.AddRange(extra)

            Case "run-now"
                args.Add("start")
                If Not HasSwitch(extra, "-Ticket") AndAlso extra.Count > 0 AndAlso Not extra(0).StartsWith("-"c) Then
                    args.Add("-Ticket")
                End If
                args.AddRange(extra)

            Case "providers-apply"
                args.Add("agents")
                If extra.Count > 0 AndAlso Not HasSwitch(extra, "-Apply") AndAlso Not extra(0).StartsWith("-"c) Then
                    args.Add("-Apply")
                End If
                args.AddRange(extra)

            Case "agents-order"
                args.Add("agents")
                If extra.Count > 0 AndAlso Not HasSwitch(extra, "-Order") AndAlso Not extra(0).StartsWith("-"c) Then
                    args.Add("-Order")
                End If
                args.AddRange(extra)

            Case "agents-release"
                args.Add("agents")
                If extra.Count > 0 AndAlso Not HasSwitch(extra, "-Release") AndAlso Not extra(0).StartsWith("-"c) Then
                    args.Add("-Release")
                End If
                args.AddRange(extra)

            Case "agents-settings"
                args.Add("agents")
                If extra.Count = 0 Then
                    args.Add("-Settings")
                    args.Add("-Json")
                Else
                    args.AddRange(extra)
                End If

            Case "build-deliver"
                If Not String.IsNullOrWhiteSpace(request.TargetRepoKey) AndAlso Not HasSwitch(extra, "-Project") Then
                    args.Add("-Project")
                    args.Add(request.TargetRepoKey.Trim())
                End If
                args.AddRange(extra)

            Case "spec-draft", "release-queue-move"
                args.AddRange(extra)

            Case "walk", "dry-run"
                args.Add("dry-run")
                If extra.Count = 0 Then
                    args.Add("-All")
                    args.Add("-Json")
                Else
                    args.AddRange(extra)
                End If

            Case "inbox"
                args.Add("inbox")
                If extra.Count = 0 Then
                    args.Add("-Json")
                Else
                    args.AddRange(extra)
                End If

            Case "releases"
                args.Add("releases")
                If extra.Count = 0 Then
                    args.Add("-Json")
                Else
                    args.AddRange(extra)
                End If

            Case "releases-probe"
                args.Add("releases")
                If extra.Count = 0 Then
                    args.Add("-Probe")
                    args.Add("-Json")
                Else
                    If Not HasSwitch(extra, "-Probe") Then args.Add("-Probe")
                    args.AddRange(extra)
                End If

            Case "doctor"
                args.Add("doctor")
                If extra.Count = 0 Then
                    args.Add("-All")
                Else
                    args.AddRange(extra)
                End If

            Case "provider-limits", "agents"
                args.Add("agents")
                If extra.Count = 0 Then
                    args.Add("-Json")
                Else
                    args.AddRange(extra)
                End If

            Case Else
                args.Add(verb)
                args.AddRange(extra)
        End Select

        Return args.ToArray()
    End Function

    Public Shared Function BuildCoalesceKey(request As DaemonActionRequest) As String
        If request Is Nothing Then Return ""
        If Not String.IsNullOrWhiteSpace(request.CoalesceKey) Then
            Return request.CoalesceKey.Trim().ToLowerInvariant()
        End If

        Dim verb = NormalizeVerb(request.Verb)
        Select Case verb
            Case "walk"
                verb = "dry-run"
            Case "provider-limits"
                verb = "agents"
        End Select

        Dim args = BuildCliArguments(request)
        Dim parts As New List(Of String)(args.Length + 1) From {verb}
        For Each a In args
            parts.Add(If(a, "").Trim().ToLowerInvariant())
        Next
        If Not String.IsNullOrWhiteSpace(request.TargetRepoKey) Then
            parts.Add("repo:" & request.TargetRepoKey.Trim().ToLowerInvariant())
        End If
        Return String.Join(KeySeparator, parts)
    End Function

    Public Shared Function GetInvalidationPlan(request As DaemonActionRequest) As CacheInvalidationPlan
        Dim plan As New CacheInvalidationPlan()
        If request Is Nothing Then Return plan

        Dim verb = NormalizeVerb(request.Verb)
        Dim lane As DaemonCommandLane
        If Not TryClassifyLane(verb, lane) Then Return plan
        If lane = DaemonCommandLane.ReadProbe Then Return plan

        Dim repoKeys = ExtractTargetRepoKeys(request)
        plan.RepoKeys.AddRange(repoKeys)

        If lane = DaemonCommandLane.Urgent Then
            plan.Scope = DaemonRefreshScope.StopState Or DaemonRefreshScope.Workers Or DaemonRefreshScope.ProviderLimits
            Return plan
        End If

        Select Case verb
            Case "pin", "arrange", "release-queue-move"
                plan.Scope = DaemonRefreshScope.Queue

            Case "hold", "release"
                plan.Scope = DaemonRefreshScope.Queue Or DaemonRefreshScope.Registry

            Case "rank", "order", "register"
                plan.Scope = DaemonRefreshScope.Registry Or DaemonRefreshScope.Queue

            Case "sync"
                plan.Scope = DaemonRefreshScope.Queue
                If plan.RepoKeys.Count = 0 Then
                    plan.Scope = plan.Scope Or DaemonRefreshScope.AllRepos
                End If

            Case "start", "run-now"
                plan.Scope = DaemonRefreshScope.Workers Or DaemonRefreshScope.Queue Or DaemonRefreshScope.Passes Or DaemonRefreshScope.ProviderLimits

            Case "spec-draft"
                plan.Scope = DaemonRefreshScope.Queue

            Case "build-deliver"
                plan.Scope = DaemonRefreshScope.Passes
                If plan.RepoKeys.Count = 0 Then
                    plan.Scope = plan.Scope Or DaemonRefreshScope.AllRepos
                End If

            Case "providers-apply", "agents-order", "agents-release", "reserve", "cross-audit"
                plan.Scope = DaemonRefreshScope.Registry Or DaemonRefreshScope.ProviderLimits
        End Select

        Return plan
    End Function

    ' ---- three-lane dispatch ----

    Public Function EnqueueAsync(
        request As DaemonActionRequest,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonActionResult)

        If request Is Nothing Then
            Return Task.FromResult(BuildRejectedResult(Nothing, DaemonCommandLane.ReadProbe, 2, "Action request cannot be null."))
        End If

        Dim lane As DaemonCommandLane
        If Not TryClassifyLane(request.Verb, lane) Then
            Return Task.FromResult(BuildRejectedResult(request, DaemonCommandLane.ReadProbe, 2, $"Unknown daemon action verb '{request.Verb}'."))
        End If

        SyncLock _syncRoot
            If _disposed Then
                Return Task.FromResult(BuildRejectedResult(request, lane, -2, "Daemon action queue has been disposed."))
            End If
            If _draining AndAlso lane <> DaemonCommandLane.Urgent Then
                Return Task.FromResult(BuildRejectedResult(request, lane, -2, "Daemon action queue is draining for restart or shutdown."))
            End If
        End SyncLock

        Select Case lane
            Case DaemonCommandLane.Urgent
                Return DispatchUrgentAsync(request, cancellationToken)
            Case DaemonCommandLane.Mutation
                Return EnqueueMutationAsync(request, cancellationToken)
            Case Else
                Return DispatchReadProbeAsync(request, cancellationToken)
        End Select
    End Function

    Private Async Function DispatchUrgentAsync(
        request As DaemonActionRequest,
        cancellationToken As CancellationToken) As Task(Of DaemonActionResult)

        Interlocked.Increment(_inFlightUrgent)
        Dim result As DaemonActionResult
        Try
            result = Await ExecuteSingleAsync(request, DaemonCommandLane.Urgent, cancellationToken).ConfigureAwait(False)
        Finally
            Interlocked.Decrement(_inFlightUrgent)
            NotifyDrainCheck()
        End Try
        RaiseActionCompleted(result)
        Return result
    End Function

    Private Function EnqueueMutationAsync(
        request As DaemonActionRequest,
        cancellationToken As CancellationToken) As Task(Of DaemonActionResult)

        Dim completion As New TaskCompletionSource(Of DaemonActionResult)(TaskCreationOptions.RunContinuationsAsynchronously)
        Dim item As New QueuedMutation With {
            .Request = request,
            .CancellationToken = cancellationToken,
            .Completion = completion
        }

        Dim startPump = False
        SyncLock _syncRoot
            If _disposed Then
                Return Task.FromResult(BuildRejectedResult(request, DaemonCommandLane.Mutation, -2, "Daemon action queue has been disposed."))
            End If
            If _draining Then
                Return Task.FromResult(BuildRejectedResult(request, DaemonCommandLane.Mutation, -2, "Daemon action queue is draining for restart or shutdown."))
            End If
            _mutationQueue.Enqueue(item)
            If Not _mutationPumpActive Then
                _mutationPumpActive = True
                startPump = True
            End If
        End SyncLock

        If startPump Then
            Task.Run(Function() RunMutationPumpAsync())
        End If

        Return completion.Task
    End Function

    Private Async Function RunMutationPumpAsync() As Task
        While True
            Dim nextItem As QueuedMutation = Nothing
            Dim completeDrain As TaskCompletionSource(Of Boolean) = Nothing

            SyncLock _syncRoot
                If _mutationQueue.Count = 0 Then
                    _mutationPumpActive = False
                    If _draining AndAlso _inFlightMutations = 0 Then
                        completeDrain = _drainCompletionSource
                    End If
                Else
                    nextItem = _mutationQueue.Dequeue()
                End If
            End SyncLock

            If nextItem Is Nothing Then
                If completeDrain IsNot Nothing Then
                    completeDrain.TrySetResult(True)
                End If
                Return
            End If

            Interlocked.Increment(_inFlightMutations)
            Dim result As DaemonActionResult = Nothing
            Try
                result = Await ExecuteSingleAsync(nextItem.Request, DaemonCommandLane.Mutation, nextItem.CancellationToken).ConfigureAwait(False)
            Catch ex As Exception
                result = BuildExceptionResult(nextItem.Request, DaemonCommandLane.Mutation, ex)
            Finally
                Interlocked.Decrement(_inFlightMutations)
                If IsDraining Then
                    Interlocked.Increment(_drainedMutations)
                End If
            End Try

            nextItem.Completion.TrySetResult(result)
            RaiseActionCompleted(result)
        End While
    End Function

    Private Function DispatchReadProbeAsync(
        request As DaemonActionRequest,
        cancellationToken As CancellationToken) As Task(Of DaemonActionResult)

        Dim coalesceKey = BuildCoalesceKey(request)
        Dim entryToRun As InFlightReadEntry = Nothing

        SyncLock _syncRoot
            If _disposed Then
                Return Task.FromResult(BuildRejectedResult(request, DaemonCommandLane.ReadProbe, -2, "Daemon action queue has been disposed."))
            End If
            If _draining Then
                Return Task.FromResult(BuildRejectedResult(request, DaemonCommandLane.ReadProbe, -2, "Daemon action queue is draining for restart or shutdown."))
            End If

            Dim existing As InFlightReadEntry = Nothing
            If _inFlightReads.TryGetValue(coalesceKey, existing) Then
                Interlocked.Increment(_coalescedReadHits)
                Return AwaitCoalescedReadAsync(existing.Task, request.RequestId)
            End If

            entryToRun = New InFlightReadEntry With {
                .CoalesceKey = coalesceKey,
                .Completion = New TaskCompletionSource(Of DaemonActionResult)(TaskCreationOptions.RunContinuationsAsynchronously)
            }
            _inFlightReads(coalesceKey) = entryToRun
        End SyncLock

        Dim ignored = ExecutePrimaryReadAsync(request, coalesceKey, entryToRun, cancellationToken)
        Return entryToRun.Task
    End Function

    Private Shared Async Function AwaitCoalescedReadAsync(
        primaryTask As Task(Of DaemonActionResult),
        callerRequestId As String) As Task(Of DaemonActionResult)

        Dim primary = Await primaryTask.ConfigureAwait(False)
        Return primary.CloneForCoalescedCaller(callerRequestId)
    End Function

    Private Async Function ExecutePrimaryReadAsync(
        request As DaemonActionRequest,
        coalesceKey As String,
        entry As InFlightReadEntry,
        cancellationToken As CancellationToken) As Task

        Dim result As DaemonActionResult = Nothing
        Dim acquired = False
        Dim countingFlight = False

        Try
            Using linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _readDrainCts.Token)
                Await _readSemaphore.WaitAsync(linkedCts.Token).ConfigureAwait(False)
                acquired = True
                Interlocked.Increment(_inFlightReadsCount)
                countingFlight = True

                result = Await ExecuteSingleAsync(request, DaemonCommandLane.ReadProbe, linkedCts.Token).ConfigureAwait(False)
            End Using
        Catch ex As OperationCanceledException
            Dim drainedByQueue = False
            Try
                drainedByQueue = _readDrainCts.IsCancellationRequested
            Catch disposedEx As ObjectDisposedException
                drainedByQueue = IsDraining
            End Try
            Dim cancelMsg = If(drainedByQueue,
                "Read/probe cancelled because the daemon action queue is draining.",
                "Read/probe was cancelled.")
            result = New DaemonActionResult With {
                .RequestId = If(request.RequestId, ""),
                .Verb = NormalizeVerb(request.Verb),
                .Lane = DaemonCommandLane.ReadProbe,
                .Ok = False,
                .ExitCode = -2,
                .ErrorOutput = cancelMsg,
                .Message = cancelMsg,
                .Rejected = drainedByQueue,
                .StartedUtc = UtcNowIso(),
                .FinishedUtc = UtcNowIso()
            }
        Catch ex As Exception
            result = BuildExceptionResult(request, DaemonCommandLane.ReadProbe, ex)
        Finally
            SyncLock _syncRoot
                Dim current As InFlightReadEntry = Nothing
                If _inFlightReads.TryGetValue(coalesceKey, current) AndAlso Object.ReferenceEquals(current, entry) Then
                    _inFlightReads.Remove(coalesceKey)
                End If
            End SyncLock

            If countingFlight Then
                Interlocked.Decrement(_inFlightReadsCount)
            End If
            If acquired Then
                Try
                    _readSemaphore.Release()
                Catch ex As ObjectDisposedException
                End Try
            End If
            NotifyDrainCheck()
        End Try

        entry.Completion.TrySetResult(result)
        RaiseActionCompleted(result)
    End Function

    ' ---- single execution & targeted cache invalidation ----

    Private Async Function ExecuteSingleAsync(
        request As DaemonActionRequest,
        lane As DaemonCommandLane,
        cancellationToken As CancellationToken) As Task(Of DaemonActionResult)

        Dim sw = Stopwatch.StartNew()
        Dim startedUtc = UtcNowIso()
        Dim verb = NormalizeVerb(request.Verb)
        Dim cliRes As CliResult

        Try
            cliRes = Await _executor(request, lane, cancellationToken).ConfigureAwait(False)
            If cliRes Is Nothing Then
                cliRes = New CliResult With {
                    .ExitCode = -1,
                    .ErrorOutput = "Command executor returned no result."
                }
            End If
        Catch ex As Exception
            cliRes = New CliResult With {
                .ExitCode = -1,
                .ErrorOutput = ex.Message
            }
        End Try

        Dim res As New DaemonActionResult With {
            .RequestId = If(request.RequestId, ""),
            .Verb = verb,
            .Lane = lane,
            .Ok = cliRes.Success,
            .ExitCode = cliRes.ExitCode,
            .Output = If(cliRes.Output, ""),
            .ErrorOutput = If(cliRes.ErrorOutput, ""),
            .Message = cliRes.Message,
            .StartedUtc = startedUtc
        }

        If lane = DaemonCommandLane.ReadProbe Then
            If cliRes.Success AndAlso Not String.IsNullOrWhiteSpace(cliRes.Output) Then
                TryApplyOnDemandProbeSnapshot(verb, cliRes.Output, res)
            End If
        Else
            Dim plan = GetInvalidationPlan(request)
            If plan.HasWork Then
                Try
                    Dim emitted = _cache.InvalidateScope(plan.Scope, plan.RepoKeys)
                    res.InvalidatedScope = plan.Scope
                    If emitted IsNot Nothing Then
                        For Each evt In emitted
                            If evt IsNot Nothing Then res.EmittedSeqs.Add(evt.Seq)
                        Next
                    End If
                Catch ex As Exception
                    res.InvalidationError = ex.Message
                End Try
            End If
        End If

        sw.Stop()
        res.FinishedUtc = UtcNowIso()
        res.ElapsedMs = sw.ElapsedMilliseconds
        Return res
    End Function

    Private Sub TryApplyOnDemandProbeSnapshot(verb As String, jsonOutput As String, result As DaemonActionResult)
        Try
            Select Case verb
                Case "inbox"
                    Dim snap = InboxSnapshot.Parse(jsonOutput)
                    If snap IsNot Nothing AndAlso snap.Ok Then
                        Dim evt = _cache.ApplyOnDemandInbox(snap)
                        If evt IsNot Nothing Then result.EmittedSeqs.Add(evt.Seq)
                    End If

                Case "walk", "dry-run"
                    Dim snap = WalkSnapshot.Parse(jsonOutput)
                    If snap IsNot Nothing AndAlso snap.Ok Then
                        Dim evt = _cache.ApplyOnDemandWalk(snap)
                        If evt IsNot Nothing Then result.EmittedSeqs.Add(evt.Seq)
                    End If

                Case "releases", "releases-probe"
                    Dim snap = ReleasesSnapshot.Parse(jsonOutput)
                    If snap IsNot Nothing AndAlso snap.Ok Then
                        Dim evt = _cache.ApplyOnDemandReleases(snap)
                        If evt IsNot Nothing Then result.EmittedSeqs.Add(evt.Seq)
                    End If

                Case "provider-limits", "agents"
                    Dim baseSnap = _cache.GetSnapshot().ProviderLimits
                    Dim merged = PortfolioState.MergeProviderAgentsJson(baseSnap, jsonOutput)
                    If merged IsNot Nothing Then
                        Dim evt = _cache.ApplyOnDemandProviderLimits(merged)
                        If evt IsNot Nothing Then result.EmittedSeqs.Add(evt.Seq)
                    End If
            End Select
        Catch ex As Exception
            result.InvalidationError = ex.Message
        End Try
    End Sub

    ' ---- sole-writer CLI delegation (no direct file writes or Process.Start) ----

    Private Async Function ExecuteViaCliAsync(
        request As DaemonActionRequest,
        lane As DaemonCommandLane,
        cancellationToken As CancellationToken) As Task(Of CliResult)

        Dim verb = NormalizeVerb(request.Verb)
        Dim args = BuildCliArguments(request)

        Select Case verb
            Case "spec-draft"
                If Not String.IsNullOrWhiteSpace(request.SpecSlug) AndAlso
                   (request.Arguments Is Nothing OrElse request.Arguments.Count = 0) Then
                    Return Await PqCli.DraftSpecAsync(
                        request.TargetRepoKey,
                        request.SpecSlug,
                        If(request.SpecText, ""),
                        request.SpecComplexity,
                        request.SpecPin,
                        request.SpecAttachments,
                        request.SpecAllowClosedDuplicate).ConfigureAwait(False)
                End If
                Return Await PqCli.RunScriptSilentAsync(PqCli.SpecDraftScriptPath, args).ConfigureAwait(False)

            Case "build-deliver"
                Return Await PqCli.RunScriptSilentAsync(ResolveBuildDeliverScriptPath(), args).ConfigureAwait(False)

            Case "release-queue-move"
                Dim targetKey = If(request.TargetRepoKey, "").Trim()
                If targetKey = "" Then
                    Dim keys = ExtractTargetRepoKeys(request)
                    If keys.Count > 0 Then targetKey = keys(0)
                End If
                Dim projectRoot = ResolveRepoPathFromCache(targetKey)
                If String.IsNullOrWhiteSpace(projectRoot) Then
                    Return New CliResult With {
                        .ExitCode = 2,
                        .ErrorOutput = $"Unknown repository '{targetKey}' for release-queue-move."
                    }
                End If
                Return Await PqCli.RunReleaseQueueAsync(projectRoot, args).ConfigureAwait(False)

            Case Else
                Return Await PqCli.RunSilentAsync(args).ConfigureAwait(False)
        End Select
    End Function

    Private Function ResolveRepoPathFromCache(repoKey As String) As String
        If String.IsNullOrWhiteSpace(repoKey) Then Return ""
        Dim snap = _cache.GetSnapshot()
        If snap Is Nothing OrElse snap.Repos Is Nothing Then Return ""
        Dim match = snap.Repos.FirstOrDefault(Function(r) String.Equals(r.Key, repoKey, StringComparison.Ordinal))
        Return If(match IsNot Nothing, If(match.Path, ""), "")
    End Function

    ' ---- graceful drain & lifecycle ----

    Public Async Function BeginDrainAsync(
        Optional timeout As TimeSpan? = Nothing,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of ActionDrainResult)

        Dim sw = Stopwatch.StartNew()
        Dim effectiveTimeout = If(timeout.HasValue, timeout.Value, DefaultDrainTimeout)
        If effectiveTimeout < TimeSpan.Zero Then effectiveTimeout = TimeSpan.Zero

        Dim waitTask As Task(Of Boolean)
        SyncLock _syncRoot
            _draining = True
            If _drainCompletionSource Is Nothing Then
                _drainCompletionSource = New TaskCompletionSource(Of Boolean)(TaskCreationOptions.RunContinuationsAsynchronously)
            End If
            If _mutationQueue.Count = 0 AndAlso Not _mutationPumpActive AndAlso _inFlightMutations = 0 Then
                _drainCompletionSource.TrySetResult(True)
            End If
            waitTask = _drainCompletionSource.Task
        End SyncLock

        Try
            If Not _readDrainCts.IsCancellationRequested Then
                _readDrainCts.Cancel()
            End If
        Catch ex As ObjectDisposedException
        End Try

        Dim completedCleanly = False
        Dim timedOut = False

        If waitTask.IsCompleted Then
            completedCleanly = True
        Else
            Try
                Dim delayTask = Task.Delay(effectiveTimeout, cancellationToken)
                Dim finished = Await Task.WhenAny(waitTask, delayTask).ConfigureAwait(False)
                If Object.ReferenceEquals(finished, waitTask) Then
                    completedCleanly = True
                Else
                    timedOut = Not cancellationToken.IsCancellationRequested
                End If
            Catch ex As OperationCanceledException
                timedOut = False
            End Try
        End If

        sw.Stop()
        Return New ActionDrainResult With {
            .CompletedCleanly = completedCleanly,
            .TimedOut = timedOut,
            .DrainedMutations = Volatile.Read(_drainedMutations),
            .RemainingMutations = PendingMutationCount + InFlightMutationCount,
            .RemainingReads = InFlightReadCount,
            .RemainingUrgent = InFlightUrgentCount,
            .ElapsedMs = sw.ElapsedMilliseconds
        }
    End Function

    Private Sub NotifyDrainCheck()
        Dim toComplete As TaskCompletionSource(Of Boolean) = Nothing
        SyncLock _syncRoot
            If _draining AndAlso _drainCompletionSource IsNot Nothing AndAlso
               _mutationQueue.Count = 0 AndAlso Not _mutationPumpActive AndAlso _inFlightMutations = 0 Then
                toComplete = _drainCompletionSource
            End If
        End SyncLock
        If toComplete IsNot Nothing Then
            toComplete.TrySetResult(True)
        End If
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        Dim abandoned As New List(Of QueuedMutation)()
        Dim drainTcs As TaskCompletionSource(Of Boolean) = Nothing

        SyncLock _syncRoot
            If _disposed Then Return
            _disposed = True
            _draining = True
            While _mutationQueue.Count > 0
                abandoned.Add(_mutationQueue.Dequeue())
            End While
            If _drainCompletionSource IsNot Nothing AndAlso _inFlightMutations = 0 Then
                drainTcs = _drainCompletionSource
            End If
        End SyncLock

        For Each item In abandoned
            item.Completion.TrySetResult(BuildRejectedResult(item.Request, DaemonCommandLane.Mutation, -2, "Daemon action queue has been disposed."))
        Next
        If drainTcs IsNot Nothing Then
            drainTcs.TrySetResult(True)
        End If

        Try
            If Not _readDrainCts.IsCancellationRequested Then
                _readDrainCts.Cancel()
            End If
        Catch
        End Try
        _readDrainCts.Dispose()
        _readSemaphore.Dispose()
    End Sub

    ' ---- small internal helpers ----

    Private Sub RaiseActionCompleted(result As DaemonActionResult)
        If result Is Nothing Then Return
        Try
            RaiseEvent ActionCompleted(Me, result)
        Catch
        End Try
    End Sub

    Private Shared Function HasSwitch(args As IList(Of String), switchName As String) As Boolean
        For Each a In args
            If String.Equals(a, switchName, StringComparison.OrdinalIgnoreCase) Then Return True
        Next
        Return False
    End Function

    Private Shared Function ExtractTargetRepoKeys(request As DaemonActionRequest) As List(Of String)
        Dim result As New List(Of String)()
        Dim seen As New HashSet(Of String)(StringComparer.Ordinal)

        Dim addKey As Action(Of String) = Sub(raw As String)
                                             If String.IsNullOrWhiteSpace(raw) Then Return
                                             Dim key = raw.Trim()
                                             If key.StartsWith("-"c) Then Return
                                             Dim colonIdx = key.IndexOf(":"c)
                                             If colonIdx > 0 Then key = key.Substring(0, colonIdx)
                                             If key <> "" AndAlso seen.Add(key) Then result.Add(key)
                                         End Sub

        If Not String.IsNullOrWhiteSpace(request.TargetRepoKey) Then
            addKey(request.TargetRepoKey)
        End If

        If request.Arguments IsNot Nothing Then
            Dim i = 0
            While i < request.Arguments.Count
                Dim token = If(request.Arguments(i), "").Trim()
                If (String.Equals(token, "-Project", StringComparison.OrdinalIgnoreCase) OrElse
                    String.Equals(token, "-Repo", StringComparison.OrdinalIgnoreCase) OrElse
                    String.Equals(token, "-Ticket", StringComparison.OrdinalIgnoreCase)) AndAlso
                   i + 1 < request.Arguments.Count Then
                    addKey(request.Arguments(i + 1))
                    i += 2
                    Continue While
                End If
                If token.Contains(":"c) AndAlso Not token.StartsWith("-"c) AndAlso Not token.Contains("\"c) AndAlso Not token.Contains("/"c) Then
                    addKey(token)
                End If
                i += 1
            End While

            Dim verb = NormalizeVerb(request.Verb)
            If (verb = "hold" OrElse verb = "release" OrElse verb = "rank" OrElse verb = "register") AndAlso
               result.Count = 0 AndAlso request.Arguments.Count > 0 Then
                Dim first = If(request.Arguments(0), "").Trim()
                If first <> "" AndAlso Not first.StartsWith("-"c) AndAlso Not first.Contains("\"c) AndAlso Not first.Contains("/"c) Then
                    addKey(first)
                End If
            End If
        End If

        Return result
    End Function

    Private Shared Function BuildRejectedResult(
        request As DaemonActionRequest,
        lane As DaemonCommandLane,
        exitCode As Integer,
        reason As String) As DaemonActionResult

        Dim nowIso = UtcNowIso()
        Return New DaemonActionResult With {
            .RequestId = If(request IsNot Nothing, If(request.RequestId, ""), ""),
            .Verb = If(request IsNot Nothing, NormalizeVerb(request.Verb), ""),
            .Lane = lane,
            .Ok = False,
            .ExitCode = exitCode,
            .ErrorOutput = If(reason, ""),
            .Message = If(reason, ""),
            .Rejected = True,
            .StartedUtc = nowIso,
            .FinishedUtc = nowIso,
            .ElapsedMs = 0
        }
    End Function

    Private Shared Function BuildExceptionResult(
        request As DaemonActionRequest,
        lane As DaemonCommandLane,
        ex As Exception) As DaemonActionResult

        Dim nowIso = UtcNowIso()
        Dim msg = If(ex IsNot Nothing, ex.Message, "Unexpected error.")
        Return New DaemonActionResult With {
            .RequestId = If(request IsNot Nothing, If(request.RequestId, ""), ""),
            .Verb = If(request IsNot Nothing, NormalizeVerb(request.Verb), ""),
            .Lane = lane,
            .Ok = False,
            .ExitCode = -1,
            .ErrorOutput = msg,
            .Message = msg,
            .StartedUtc = nowIso,
            .FinishedUtc = nowIso,
            .ElapsedMs = 0
        }
    End Function

    Private Shared Function UtcNowIso() As String
        Return DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
    End Function
End Class
