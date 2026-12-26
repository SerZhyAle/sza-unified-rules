Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Security.Cryptography
Imports System.Threading

''' <summary>
''' Lifecycle states for the integrated phone-ticket inbox watcher hosted inside PQShell --daemon.
''' </summary>
Public Enum InboxWatcherState
    Stopped = 0
    Starting = 1
    Active = 2
    Standby = 3
    Disabled = 4
    Faulted = 5
End Enum

''' <summary>
''' Configuration options for InboxWatcherService, supporting deterministic headless testing.
''' </summary>
Public NotInheritable Class InboxWatcherOptions
    Public Property PortfolioRoot As String = ""
    Public Property InboxRoot As String = ""
    Public Property PortfolioScriptsDir As String = ""
    Public Property Enabled As Boolean = True
    Public Property PollSeconds As Integer = InboxWatcherService.DefaultPollSeconds
    Public Property IncompletePollSeconds As Integer = InboxWatcherService.DefaultIncompletePollSeconds
    Public Property FreshIncompleteSeconds As Integer = InboxWatcherService.DefaultFreshIncompleteSeconds
    Public Property IncompleteMaxAgeSeconds As Long = InboxWatcherService.DefaultIncompleteMaxAgeSeconds
    Public Property DebounceMs As Integer = InboxWatcherService.DefaultDebounceMs
    Public Property ChartsIntervalMinutes As Integer = InboxWatcherService.DefaultChartsIntervalMinutes
    Public Property AcquireRetrySeconds As Integer = InboxWatcherService.DefaultAcquireRetrySeconds
    Public Property RunWatchOnceFunc As Func(Of String, Boolean, Boolean, CancellationToken, Task(Of CliResult)) = Nothing
    Public Property NowUtcProvider As Func(Of DateTime) = Nothing
End Class

''' <summary>
''' Result of the fast in-process pre-flight scan over new/ and processing/ before spawning pwsh.
''' </summary>
Public NotInheritable Class InboxPreFlightScan
    Public Property NeedsIngestPass As Boolean = False
    Public Property HasFreshIncomplete As Boolean = False
    Public Property NewCount As Integer = 0
    Public Property ProcessingCount As Integer = 0
End Class

''' <summary>
''' Snapshot of the integrated inbox watcher state reported through DaemonHost metadata and pipe payloads.
''' </summary>
Public NotInheritable Class InboxWatcherStatusSnapshot
    Public Property State As InboxWatcherState = InboxWatcherState.Stopped
    Public Property InboxRoot As String = ""
    Public Property MutexName As String = ""
    Public Property PassesRun As Long = 0L
    Public Property LastPassUtc As String = ""
    Public Property LastError As String = ""
End Class

''' <summary>
''' Hosts the phone-ticket inbox watcher inside PQShell.exe --daemon on a single dedicated background OS thread.
''' Acquires the shared single-instance mutex (Global\SZA-inbox-watcher-<hex16>) with strict thread affinity,
''' enters Standby while a standalone watch-inbox.ps1 process owns it, skips idle child spawns via an in-process
''' pre-flight scan, watches new/ with FileSystemWatcher, and delegates active passes to watch-inbox.ps1 -Once
''' -HostOwnedLock (preserving 2 s incomplete-upload polling and the 10 min usage-charts flush cadence).
''' </summary>
Public NotInheritable Class InboxWatcherService
    Implements IDisposable

    Public Const DefaultInboxRoot As String = "C:\GD\SZA\ticket-inbox"
    Public Const DefaultPollSeconds As Integer = 60
    Public Const DefaultIncompletePollSeconds As Integer = 2
    Public Const DefaultFreshIncompleteSeconds As Integer = 60
    Public Const DefaultIncompleteMaxAgeSeconds As Long = 604800L
    Public Const DefaultDebounceMs As Integer = 150
    Public Const DefaultChartsIntervalMinutes As Integer = 10
    Public Const DefaultAcquireRetrySeconds As Integer = 30
    Public Const WatcherInternalBufferBytes As Integer = 65536
    Public Const MutexNamePrefix As String = "Global\SZA-inbox-watcher-"

    Private Const ManifestFileName As String = "manifest.json"
    Private Const AttemptsFileSuffix As String = ".attempts.json"
    Private Const UsageChartsReportMarginSeconds As Double = 30.0
    Private Shared ReadOnly SpoolStages As String() = {"new", "processing", "done", "failed"}

    Private ReadOnly _options As InboxWatcherOptions
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _inboxRoot As String
    Private ReadOnly _portfolioScriptsDir As String
    Private ReadOnly _mutexName As String
    Private ReadOnly _nowUtc As Func(Of DateTime)
    Private ReadOnly _pollSeconds As Integer
    Private ReadOnly _incompletePollSeconds As Integer
    Private ReadOnly _freshIncompleteSeconds As Integer
    Private ReadOnly _incompleteMaxAgeSeconds As Long
    Private ReadOnly _debounceMs As Integer
    Private ReadOnly _chartsIntervalMinutes As Integer
    Private ReadOnly _acquireRetrySeconds As Integer

    Private ReadOnly _stateLock As New Object()
    Private ReadOnly _stopEvent As New ManualResetEventSlim(initialState:=False)
    Private ReadOnly _wakeEvent As New AutoResetEvent(initialState:=False)
    Private ReadOnly _passCtsLock As New Object()

    Private _workerThread As Thread = Nothing
    Private _passCts As CancellationTokenSource = Nothing
    Private _fsEventPending As Integer = 0
    Private _started As Boolean = False
    Private _disposed As Boolean = False

    Private _state As InboxWatcherState = InboxWatcherState.Stopped
    Private _passesRun As Long = 0L
    Private _lastPassUtc As String = ""
    Private _lastError As String = ""

    Public Event StatusChanged(sender As Object, snapshot As InboxWatcherStatusSnapshot)

    Public Sub New(Optional options As InboxWatcherOptions = Nothing)
        _options = If(options, New InboxWatcherOptions())

        Dim resolvedPortfolio = If(String.IsNullOrWhiteSpace(_options.PortfolioRoot),
            PortfolioState.PortfolioRoot,
            _options.PortfolioRoot.Trim())
        _portfolioRoot = System.IO.Path.GetFullPath(resolvedPortfolio)

        _inboxRoot = ResolveInboxRoot(_options.InboxRoot)
        _mutexName = GetWatcherMutexName(_inboxRoot)

        Dim scriptsDir = If(String.IsNullOrWhiteSpace(_options.PortfolioScriptsDir),
            PqCli.PortfolioDir,
            _options.PortfolioScriptsDir.Trim())
        _portfolioScriptsDir = If(String.IsNullOrWhiteSpace(scriptsDir), "", System.IO.Path.GetFullPath(scriptsDir))

        _nowUtc = If(_options.NowUtcProvider, Function() DateTime.UtcNow)
        _pollSeconds = Math.Max(5, _options.PollSeconds)
        _incompletePollSeconds = Math.Max(1, _options.IncompletePollSeconds)
        _freshIncompleteSeconds = Math.Max(5, _options.FreshIncompleteSeconds)
        _incompleteMaxAgeSeconds = Math.Max(60L, _options.IncompleteMaxAgeSeconds)
        _debounceMs = Math.Max(0, _options.DebounceMs)
        _chartsIntervalMinutes = Math.Max(1, _options.ChartsIntervalMinutes)
        _acquireRetrySeconds = Math.Max(1, _options.AcquireRetrySeconds)

        If Not _options.Enabled Then
            _state = InboxWatcherState.Disabled
        End If
    End Sub

    Public ReadOnly Property PortfolioRoot As String
        Get
            Return _portfolioRoot
        End Get
    End Property

    Public ReadOnly Property InboxRoot As String
        Get
            Return _inboxRoot
        End Get
    End Property

    Public ReadOnly Property MutexName As String
        Get
            Return _mutexName
        End Get
    End Property

    Public ReadOnly Property WatchScriptPath As String
        Get
            If String.IsNullOrWhiteSpace(_portfolioScriptsDir) Then Return ""
            Return System.IO.Path.Combine(_portfolioScriptsDir, "watch-inbox.ps1")
        End Get
    End Property

    Public ReadOnly Property CurrentState As InboxWatcherState
        Get
            SyncLock _stateLock
                Return _state
            End SyncLock
        End Get
    End Property

    Public Function GetStatusSnapshot() As InboxWatcherStatusSnapshot
        SyncLock _stateLock
            Return New InboxWatcherStatusSnapshot With {
                .State = _state,
                .InboxRoot = _inboxRoot,
                .MutexName = _mutexName,
                .PassesRun = _passesRun,
                .LastPassUtc = _lastPassUtc,
                .LastError = _lastError
            }
        End SyncLock
    End Function

    ' ---- pure helpers matching watch-inbox.ps1 / lib/inbox-spool.ps1 ----

    Public Shared Function ResolveInboxRoot(Optional explicitRoot As String = "") As String
        Dim raw = explicitRoot
        If String.IsNullOrWhiteSpace(raw) Then
            raw = Environment.GetEnvironmentVariable("SZA_INBOX_ROOT")
        End If
        If String.IsNullOrWhiteSpace(raw) Then
            raw = DefaultInboxRoot
        End If

        Dim trimmed = raw.Trim()
        If Not System.IO.Path.IsPathFullyQualified(trimmed) Then
            Throw New ArgumentException("InboxRootInvalid: " & trimmed, NameOf(explicitRoot))
        End If

        Return System.IO.Path.GetFullPath(trimmed).TrimEnd(
            System.IO.Path.DirectorySeparatorChar,
            System.IO.Path.AltDirectorySeparatorChar)
    End Function

    Public Shared Function GetWatcherMutexName(inboxRoot As String) As String
        Dim normalized = If(inboxRoot, "").Trim().TrimEnd(
            System.IO.Path.DirectorySeparatorChar,
            System.IO.Path.AltDirectorySeparatorChar).ToUpperInvariant()
        Dim hashBytes = SHA256.HashData(Encoding.UTF8.GetBytes(normalized))
        Dim hex16 = Convert.ToHexString(hashBytes).Substring(0, 16)
        Return MutexNamePrefix & hex16
    End Function

    Public Shared Function BuildWatchOnceArguments(
        inboxRoot As String,
        refreshProjects As Boolean,
        flushUsageCharts As Boolean) As String()

        Dim args As New List(Of String) From {
            "-Once",
            "-HostOwnedLock",
            "-InboxRoot",
            inboxRoot
        }
        If refreshProjects Then args.Add("-RefreshProjects")
        If flushUsageCharts Then args.Add("-FlushUsageCharts")
        Return args.ToArray()
    End Function

    Public Shared Function ComputeNextWaitSeconds(
        hasPendingFsEvent As Boolean,
        hasFreshIncomplete As Boolean,
        pollSeconds As Integer,
        Optional incompletePollSeconds As Integer = DefaultIncompletePollSeconds) As Integer

        If hasPendingFsEvent Then Return 0
        Dim safePoll = Math.Max(5, pollSeconds)
        Dim safeIncomplete = Math.Max(1, incompletePollSeconds)
        If hasFreshIncomplete Then Return Math.Min(safeIncomplete, safePoll)
        Return safePoll
    End Function

    Public Shared Function ScanInboxNeedsPass(
        inboxRoot As String,
        nowUtc As DateTime,
        Optional freshIncompleteSeconds As Integer = DefaultFreshIncompleteSeconds,
        Optional incompleteMaxAgeSeconds As Long = DefaultIncompleteMaxAgeSeconds) As InboxPreFlightScan

        Dim result As New InboxPreFlightScan()
        If String.IsNullOrWhiteSpace(inboxRoot) OrElse Not Directory.Exists(inboxRoot) Then
            Return result
        End If

        Dim processingDir = System.IO.Path.Combine(inboxRoot, "processing")
        If Directory.Exists(processingDir) Then
            Dim processingEntries = SafeGetSubdirectories(processingDir)
            result.ProcessingCount = processingEntries.Length
            If processingEntries.Length > 0 Then
                result.NeedsIngestPass = True
            End If
        End If

        Dim newDir = System.IO.Path.Combine(inboxRoot, "new")
        If Not Directory.Exists(newDir) Then
            Return result
        End If

        Dim newEntries = SafeGetSubdirectories(newDir)
        result.NewCount = newEntries.Length
        Dim nowEpochMs = New DateTimeOffset(DateTime.SpecifyKind(nowUtc, DateTimeKind.Utc)).ToUnixTimeMilliseconds()

        For Each packetDir In newEntries
            Dim packetId = System.IO.Path.GetFileName(packetDir)
            Dim manifestPath = System.IO.Path.Combine(packetDir, ManifestFileName)
            If File.Exists(manifestPath) OrElse Directory.Exists(manifestPath) Then
                Dim attemptsPath = System.IO.Path.Combine(newDir, packetId & AttemptsFileSuffix)
                If IsPacketDeferredByRetryBackoff(attemptsPath, nowEpochMs) Then
                    Continue For
                End If
                result.NeedsIngestPass = True
            Else
                Dim newestUtc = GetPacketNewestWriteUtcOrNow(packetDir, nowUtc)
                Dim ageSeconds = (nowUtc - newestUtc).TotalSeconds
                If ageSeconds > CDbl(incompleteMaxAgeSeconds) Then
                    result.NeedsIngestPass = True
                ElseIf ageSeconds < CDbl(freshIncompleteSeconds) Then
                    result.HasFreshIncomplete = True
                End If
            End If
        Next

        Return result
    End Function

    Public Shared Function ShouldFlushUsageCharts(
        portfolioRoot As String,
        lastCheckUtc As DateTime,
        nowUtc As DateTime,
        Optional intervalMinutes As Integer = DefaultChartsIntervalMinutes) As Boolean

        If String.IsNullOrWhiteSpace(portfolioRoot) Then Return False
        Dim safeInterval = Math.Max(1, intervalMinutes)
        If lastCheckUtc <> DateTime.MinValue AndAlso (nowUtc - lastCheckUtc).TotalMinutes < CDbl(safeInterval) Then
            Return False
        End If

        Dim runsPath = System.IO.Path.Combine(portfolioRoot, "runs.jsonl")
        If Not File.Exists(runsPath) Then Return False

        Dim reportPath = System.IO.Path.Combine(portfolioRoot, "reports", "pq-usage-charts.html")
        If Not File.Exists(reportPath) Then Return True

        Try
            Dim sinceUtc = File.GetLastWriteTimeUtc(reportPath).AddSeconds(-UsageChartsReportMarginSeconds)
            If File.GetLastWriteTimeUtc(runsPath) > sinceUtc Then Return True
            Dim queuePath = System.IO.Path.Combine(portfolioRoot, "PORTFOLIO_QUEUE.md")
            If File.Exists(queuePath) AndAlso File.GetLastWriteTimeUtc(queuePath) > sinceUtc Then Return True
            Return False
        Catch
            Return False
        End Try
    End Function

    ' ---- lifecycle ----

    Public Sub Start()
        SyncLock _stateLock
            If _disposed Then Throw New ObjectDisposedException(NameOf(InboxWatcherService))
            If _started Then Return
            If Not _options.Enabled Then
                _started = True
                _state = InboxWatcherState.Disabled
                Return
            End If
            _started = True
            _stopEvent.Reset()
            _state = InboxWatcherState.Starting
        End SyncLock

        RaiseStatusChanged()

        Dim thread As New Thread(AddressOf RunWorkerThread) With {
            .IsBackground = True,
            .Name = "PQShell.InboxWatcher"
        }
        SyncLock _stateLock
            _workerThread = thread
        End SyncLock
        thread.Start()
    End Sub

    Public Async Function StopAsync(Optional drainTimeout As TimeSpan = Nothing) As Task
        Dim effectiveTimeout = If(drainTimeout <= TimeSpan.Zero, TimeSpan.FromSeconds(15), drainTimeout)
        Dim threadToJoin As Thread = Nothing

        SyncLock _stateLock
            threadToJoin = _workerThread
        End SyncLock

        _stopEvent.Set()
        _wakeEvent.Set()

        If threadToJoin Is Nothing OrElse Not threadToJoin.IsAlive Then
            SetState(If(_options.Enabled, InboxWatcherState.Stopped, InboxWatcherState.Disabled))
            Return
        End If

        Await Task.Run(Sub()
                           Dim halfMs = Math.Max(250, CInt(Math.Min(Integer.MaxValue, effectiveTimeout.TotalMilliseconds / 2.0)))
                           If Not threadToJoin.Join(halfMs) Then
                               CancelActivePass()
                               threadToJoin.Join(Math.Max(250, CInt(Math.Min(Integer.MaxValue, effectiveTimeout.TotalMilliseconds - halfMs))))
                           End If
                       End Sub).ConfigureAwait(False)

        If Not threadToJoin.IsAlive Then
            SyncLock _stateLock
                If Object.ReferenceEquals(_workerThread, threadToJoin) Then
                    _workerThread = Nothing
                End If
            End SyncLock
        End If
    End Function

    Public Sub Dispose() Implements IDisposable.Dispose
        SyncLock _stateLock
            If _disposed Then Return
            _disposed = True
        End SyncLock

        _stopEvent.Set()
        _wakeEvent.Set()
        CancelActivePass()

        Dim threadToJoin As Thread = Nothing
        SyncLock _stateLock
            threadToJoin = _workerThread
        End SyncLock
        If threadToJoin IsNot Nothing AndAlso threadToJoin.IsAlive AndAlso
           Not Object.ReferenceEquals(threadToJoin, Thread.CurrentThread) Then
            Try
                threadToJoin.Join(TimeSpan.FromSeconds(5))
            Catch
            End Try
        End If

        DisposePassCts()
        Try
            _wakeEvent.Dispose()
        Catch
        End Try
        Try
            _stopEvent.Dispose()
        Catch
        End Try
    End Sub

    ' ---- dedicated OS thread (strict Win32 Mutex thread affinity) ----

    Private Sub RunWorkerThread()
        Dim mutex As Mutex = Nothing
        Dim ownsMutex = False
        Dim fsWatcher As FileSystemWatcher = Nothing
        Dim waitHandles As WaitHandle() = {_stopEvent.WaitHandle, _wakeEvent}

        Try
            mutex = New Mutex(initiallyOwned:=False, name:=_mutexName)

            While Not _stopEvent.IsSet
                Try
                    ownsMutex = mutex.WaitOne(0, exitContext:=False)
                Catch ex As AbandonedMutexException
                    ownsMutex = True
                Catch ex As Exception
                    SetState(InboxWatcherState.Faulted, ex.Message)
                    Return
                End Try

                If ownsMutex Then Exit While

                SetState(InboxWatcherState.Standby)
                If _stopEvent.Wait(TimeSpan.FromSeconds(_acquireRetrySeconds)) Then
                    Return
                End If
            End While

            If _stopEvent.IsSet OrElse Not ownsMutex Then Return

            InitializeSpoolDirectories(_inboxRoot)
            fsWatcher = CreateNewFolderWatcher(_inboxRoot)
            SetState(InboxWatcherState.Active)

            ' Startup pass mirrors resident watch-inbox.ps1: recover processing/, refresh projects.json, drain new/.
            ExecutePassSafe(refreshProjects:=True, flushUsageCharts:=False)
            Dim lastChartsCheckUtc As DateTime = DateTime.MinValue

            While Not _stopEvent.IsSet
                Dim nowUtc = _nowUtc()
                Dim flushCharts = ShouldFlushUsageCharts(_portfolioRoot, lastChartsCheckUtc, nowUtc, _chartsIntervalMinutes)
                If flushCharts Then
                    lastChartsCheckUtc = nowUtc
                End If

                ' Clear the wake flag BEFORE scanning so arrivals during or after the scan wake the next wait.
                Interlocked.Exchange(_fsEventPending, 0)
                Dim scan = ScanInboxNeedsPass(_inboxRoot, nowUtc, _freshIncompleteSeconds, _incompleteMaxAgeSeconds)

                If scan.NeedsIngestPass OrElse flushCharts Then
                    ExecutePassSafe(refreshProjects:=False, flushUsageCharts:=flushCharts)
                    If _stopEvent.IsSet Then Exit While
                    ' Re-scan after the pass so remaining fresh incomplete folders keep the 2 s cadence.
                    scan = ScanInboxNeedsPass(_inboxRoot, _nowUtc(), _freshIncompleteSeconds, _incompleteMaxAgeSeconds)
                End If

                Dim hasPendingEvent = (Volatile.Read(_fsEventPending) <> 0)
                Dim waitSeconds = ComputeNextWaitSeconds(hasPendingEvent, scan.HasFreshIncomplete, _pollSeconds, _incompletePollSeconds)
                If waitSeconds <= 0 Then Continue While

                Dim signaledIndex = WaitHandle.WaitAny(waitHandles, TimeSpan.FromSeconds(waitSeconds))
                If signaledIndex = 0 OrElse _stopEvent.IsSet Then Exit While
                If signaledIndex = 1 AndAlso _debounceMs > 0 Then
                    If _stopEvent.Wait(_debounceMs) Then Exit While
                End If
            End While
        Catch ex As Exception
            SetState(InboxWatcherState.Faulted, ex.Message)
        Finally
            DisposeFileSystemWatcher(fsWatcher)
            If mutex IsNot Nothing Then
                Try
                    If ownsMutex Then mutex.ReleaseMutex()
                Catch
                End Try
                Try
                    mutex.Dispose()
                Catch
                End Try
            End If
            If CurrentState <> InboxWatcherState.Faulted Then
                SetState(If(_options.Enabled, InboxWatcherState.Stopped, InboxWatcherState.Disabled))
            End If
        End Try
    End Sub

    Private Sub ExecutePassSafe(refreshProjects As Boolean, flushUsageCharts As Boolean)
        If _stopEvent.IsSet Then Return

        Dim cts As New CancellationTokenSource()
        SyncLock _passCtsLock
            _passCts = cts
        End SyncLock

        Try
            Dim res As CliResult
            If _options.RunWatchOnceFunc IsNot Nothing Then
                res = _options.RunWatchOnceFunc(_inboxRoot, refreshProjects, flushUsageCharts, cts.Token).GetAwaiter().GetResult()
            Else
                res = RunWatchOnceViaScriptAsync(refreshProjects, flushUsageCharts).GetAwaiter().GetResult()
            End If

            Dim nowIso = _nowUtc().ToString("O", CultureInfo.InvariantCulture)
            If res IsNot Nothing AndAlso res.ExitCode = 0 Then
                RecordPassOutcome(nowIso, "")
            Else
                Dim msg = If(res IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(res.Message),
                    res.Message,
                    If(res Is Nothing, "watch-inbox pass returned no result.", "watch-inbox exited " & res.ExitCode.ToString(CultureInfo.InvariantCulture)))
                RecordPassOutcome(nowIso, msg)
            End If
        Catch ex As OperationCanceledException
            ' Shutdown requested while a pass was active.
        Catch ex As Exception
            RecordPassOutcome(_nowUtc().ToString("O", CultureInfo.InvariantCulture), ex.Message)
        Finally
            SyncLock _passCtsLock
                If Object.ReferenceEquals(_passCts, cts) Then
                    _passCts = Nothing
                End If
            End SyncLock
            cts.Dispose()
        End Try
    End Sub

    Private Function RunWatchOnceViaScriptAsync(refreshProjects As Boolean, flushUsageCharts As Boolean) As Task(Of CliResult)
        Dim script = WatchScriptPath
        If String.IsNullOrWhiteSpace(script) OrElse Not File.Exists(script) Then
            Return Task.FromResult(New CliResult With {
                .ExitCode = -1,
                .ErrorOutput = "watch-inbox.ps1 not found: " & script
            })
        End If

        Dim args = BuildWatchOnceArguments(_inboxRoot, refreshProjects, flushUsageCharts)
        Dim env As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase) From {
            {"SZA_PORTFOLIO_ROOT", _portfolioRoot}
        }
        Return PqCli.RunScriptSilentWithEnvAsync(script, env, args)
    End Function

    ' ---- FileSystemWatcher helpers ----

    Private Function CreateNewFolderWatcher(inboxRoot As String) As FileSystemWatcher
        Dim newDir = System.IO.Path.Combine(inboxRoot, "new")
        If Not Directory.Exists(newDir) Then Return Nothing

        Dim fsw As New FileSystemWatcher(newDir) With {
            .Filter = "*",
            .IncludeSubdirectories = True,
            .InternalBufferSize = WatcherInternalBufferBytes,
            .NotifyFilter = NotifyFilters.DirectoryName Or NotifyFilters.FileName Or NotifyFilters.LastWrite
        }
        AddHandler fsw.Created, AddressOf OnNewFolderEvent
        AddHandler fsw.Changed, AddressOf OnNewFolderEvent
        AddHandler fsw.Renamed, AddressOf OnNewFolderRenamed
        AddHandler fsw.Error, AddressOf OnNewFolderError
        fsw.EnableRaisingEvents = True
        Return fsw
    End Function

    Private Sub DisposeFileSystemWatcher(fsw As FileSystemWatcher)
        If fsw Is Nothing Then Return
        Try
            fsw.EnableRaisingEvents = False
            RemoveHandler fsw.Created, AddressOf OnNewFolderEvent
            RemoveHandler fsw.Changed, AddressOf OnNewFolderEvent
            RemoveHandler fsw.Renamed, AddressOf OnNewFolderRenamed
            RemoveHandler fsw.Error, AddressOf OnNewFolderError
            fsw.Dispose()
        Catch
        End Try
    End Sub

    Private Sub OnNewFolderEvent(sender As Object, e As FileSystemEventArgs)
        SignalFsActivity()
    End Sub

    Private Sub OnNewFolderRenamed(sender As Object, e As RenamedEventArgs)
        SignalFsActivity()
    End Sub

    Private Sub OnNewFolderError(sender As Object, e As ErrorEventArgs)
        SignalFsActivity()
    End Sub

    Private Sub SignalFsActivity()
        If _stopEvent.IsSet Then Return
        Interlocked.Exchange(_fsEventPending, 1)
        Try
            _wakeEvent.Set()
        Catch
        End Try
    End Sub

    ' ---- internal state & filesystem helpers ----

    Private Sub SetState(newState As InboxWatcherState, Optional lastError As String = Nothing)
        Dim changed = False
        SyncLock _stateLock
            If _state <> newState Then
                _state = newState
                changed = True
            End If
            If lastError IsNot Nothing AndAlso Not String.Equals(_lastError, lastError, StringComparison.Ordinal) Then
                _lastError = lastError
                changed = True
            End If
        End SyncLock
        If changed Then
            RaiseStatusChanged()
        End If
    End Sub

    Private Sub RecordPassOutcome(passUtc As String, errorMessage As String)
        SyncLock _stateLock
            _passesRun += 1L
            _lastPassUtc = passUtc
            _lastError = If(errorMessage, "")
        End SyncLock
        RaiseStatusChanged()
    End Sub

    Private Sub RaiseStatusChanged()
        Try
            RaiseEvent StatusChanged(Me, GetStatusSnapshot())
        Catch
        End Try
    End Sub

    Private Sub CancelActivePass()
        Dim cts As CancellationTokenSource = Nothing
        SyncLock _passCtsLock
            cts = _passCts
        End SyncLock
        If cts IsNot Nothing Then
            Try
                cts.Cancel()
            Catch
            End Try
        End If
    End Sub

    Private Sub DisposePassCts()
        Dim cts As CancellationTokenSource = Nothing
        SyncLock _passCtsLock
            cts = _passCts
            _passCts = Nothing
        End SyncLock
        If cts IsNot Nothing Then
            Try
                cts.Dispose()
            Catch
            End Try
        End If
    End Sub

    Private Shared Sub InitializeSpoolDirectories(inboxRoot As String)
        For Each stage In SpoolStages
            Dim stageDir = System.IO.Path.Combine(inboxRoot, stage)
            If Not Directory.Exists(stageDir) Then
                Directory.CreateDirectory(stageDir)
            End If
        Next
    End Sub

    Private Shared Function SafeGetSubdirectories(dirPath As String) As String()
        Try
            Return FileDoCli.ListChildDirectories(dirPath)
        Catch
            Return Array.Empty(Of String)()
        End Try
    End Function

    Private Shared Function IsPacketDeferredByRetryBackoff(attemptsPath As String, nowEpochMs As Long) As Boolean
        If String.IsNullOrWhiteSpace(attemptsPath) OrElse Not File.Exists(attemptsPath) Then
            Return False
        End If
        Try
            Dim text = DaemonStateCache.ReadAllTextShared(attemptsPath)
            Using doc = JsonDocument.Parse(text)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Return False
                Dim prop As JsonElement
                If doc.RootElement.TryGetProperty("nextRetryAtEpochMs", prop) AndAlso prop.ValueKind = JsonValueKind.Number Then
                    Dim nextRetryMs As Long
                    If prop.TryGetInt64(nextRetryMs) AndAlso nowEpochMs < nextRetryMs Then
                        Return True
                    End If
                End If
            End Using
        Catch
            Return False
        End Try
        Return False
    End Function

    Private Shared Function GetPacketNewestWriteUtcOrNow(packetDir As String, fallbackNowUtc As DateTime) As DateTime
        Try
            Dim info As New DirectoryInfo(packetDir)
            Dim newest = DateTime.MinValue
            If info.LastWriteTimeUtc > newest Then newest = info.LastWriteTimeUtc
            If info.CreationTimeUtc > newest Then newest = info.CreationTimeUtc
            For Each entry In info.EnumerateFileSystemInfos("*", SearchOption.AllDirectories)
                If entry.LastWriteTimeUtc > newest Then newest = entry.LastWriteTimeUtc
                If entry.CreationTimeUtc > newest Then newest = entry.CreationTimeUtc
            Next
            Return If(newest = DateTime.MinValue, fallbackNowUtc, newest)
        Catch
            Return fallbackNowUtc
        End Try
    End Function
End Class
