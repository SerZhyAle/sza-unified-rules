Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization
Imports System.Threading

''' <summary>
''' Persisted runtime metadata for the active PQShell control daemon (<portfolioRoot>/run/pqshell-daemon.json).
''' </summary>
Public NotInheritable Class DaemonMetadata
    <JsonPropertyName("schemaVersion")>
    Public Property SchemaVersion As Integer = 1

    <JsonPropertyName("protocolVersion")>
    Public Property ProtocolVersion As Integer = DaemonProtocol.ProtocolVersion

    <JsonPropertyName("pid")>
    Public Property Pid As Integer

    <JsonPropertyName("processStartUtc")>
    Public Property ProcessStartUtc As String = ""

    <JsonPropertyName("pipeName")>
    Public Property PipeName As String = ""

    <JsonPropertyName("mutexName")>
    Public Property MutexName As String = ""

    <JsonPropertyName("portfolioRoot")>
    Public Property PortfolioRoot As String = ""

    <JsonPropertyName("executablePath")>
    Public Property ExecutablePath As String = ""

    <JsonPropertyName("daemonVersion")>
    Public Property DaemonVersion As String = ""

    <JsonPropertyName("startedUtc")>
    Public Property StartedUtc As String = ""

    <JsonPropertyName("stayAlive")>
    Public Property StayAlive As Boolean = False

    <JsonPropertyName("state")>
    Public Property State As String = "Connected"

    <JsonPropertyName("inboxWatcherState")>
    Public Property InboxWatcherState As String = ""

    <JsonPropertyName("inboxRoot")>
    Public Property InboxRoot As String = ""
End Class

''' <summary>
''' Configuration options for DaemonHost, supporting deterministic headless execution and test injection.
''' </summary>
Public NotInheritable Class DaemonHostOptions
    Public Property PortfolioRoot As String = ""
    Public Property InboxRoot As String = ""
    Public Property EnableInboxWatch As Boolean = True
    Public Property InboxWatcherOptions As InboxWatcherOptions = Nothing
    Public Property StayAlive As Boolean? = Nothing
    Public Property IdleGraceMs As Integer = DaemonHost.DefaultIdleGraceMs
    Public Property DrainTimeout As TimeSpan = ActionQueue.DefaultDrainTimeout
    Public Property HandoffWait As Boolean = False
    Public Property SelfUpdateDebounceMs As Integer = DaemonHost.DefaultSelfUpdateDebounceMs
    Public Property ExecutablePath As String = ""
    Public Property PortfolioScriptsDir As String = ""
    Public Property EnableSelfUpdateWatch As Boolean = True
    Public Property SpawnUpdatedDaemon As Func(Of String, String, Boolean, Boolean) = Nothing
End Class

''' <summary>
''' Headless single-instance host for the PQShell control daemon.
''' Enforces one instance per user and portfolio root via a Local\ mutex plus pqshell-daemon.json metadata
''' with stale-PID recovery, client reference counting with ~5 s idle shutdown grace unless stayAlive is enabled,
''' and graceful self-update restart watching PQShell.exe (including .old publish swaps) and pq.ps1 / lib/*.ps1.
''' </summary>
Public NotInheritable Class DaemonHost
    Implements IDisposable

    Public Const ExitCodeSuccess As Integer = 0
    Public Const ExitCodeError As Integer = 1
    Public Const ExitCodeInvalidArgs As Integer = 2
    Public Const ExitCodeAlreadyRunning As Integer = 3

    Public Const DefaultIdleGraceMs As Integer = 5000
    Public Const DefaultSelfUpdateDebounceMs As Integer = 400
    Public Const DefaultHandoffMutexWaitMs As Integer = 2000
    Public Const MetadataFileName As String = "pqshell-daemon.json"
    Public Const MetadataSchemaVersion As Integer = 1

    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)
    Private Shared ReadOnly MetadataJsonOptions As New JsonSerializerOptions With {
        .WriteIndented = True,
        .PropertyNameCaseInsensitive = True
    }

    Private ReadOnly _options As DaemonHostOptions
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _pipeName As String
    Private ReadOnly _mutexName As String
    Private ReadOnly _metadataPath As String
    Private ReadOnly _canonicalExePath As String
    Private ReadOnly _portfolioScriptsDir As String
    Private ReadOnly _inboxRoot As String
    Private ReadOnly _currentPid As Integer
    Private ReadOnly _processStartUtc As String
    Private ReadOnly _daemonVersion As String

    Private ReadOnly _stateLock As New Object()
    Private ReadOnly _metadataWriteLock As New Object()
    Private ReadOnly _selfUpdateWatchers As New List(Of FileSystemWatcher)()
    Private ReadOnly _pendingUpdatePaths As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

    Private _mutex As Mutex = Nothing
    Private _ownsMutex As Boolean = False
    Private _ringBuffer As EventRingBuffer = Nothing
    Private _cache As DaemonStateCache = Nothing
    Private _watcher As PortfolioWatcher = Nothing
    Private _actionQueue As ActionQueue = Nothing
    Private _pipeServer As DaemonPipeServer = Nothing
    Private _inboxWatcher As InboxWatcherService = Nothing

    Private _idleTimer As System.Threading.Timer = Nothing
    Private _selfUpdateTimer As System.Threading.Timer = Nothing
    Private _shutdownTcs As TaskCompletionSource(Of Integer) = Nothing
    Private _shutdownRequested As Integer = 0
    Private _restartRequested As Boolean = False
    Private _shutdownReason As String = ""
    Private _changedUpdatePaths As String() = Array.Empty(Of String)()

    Private _stayAlive As Boolean = False
    Private _connectedClients As Integer = 0
    Private _health As DaemonHealthState = DaemonHealthState.Syncing
    Private _initialExeStamp As String = ""
    Private _initialOldExeStamp As String = ""
    Private _startedUtc As String = ""
    Private _disposed As Boolean = False
    Private _signalsAttached As Boolean = False

    Public Sub New(Optional options As DaemonHostOptions = Nothing)
        _options = If(options, New DaemonHostOptions())

        Dim resolvedRoot = If(String.IsNullOrWhiteSpace(_options.PortfolioRoot),
            PortfolioState.PortfolioRoot,
            _options.PortfolioRoot.Trim())
        _portfolioRoot = System.IO.Path.GetFullPath(resolvedRoot)
        _pipeName = DaemonProtocol.GetPipeName(_portfolioRoot)
        _mutexName = DaemonProtocol.GetMutexName(_portfolioRoot)
        _metadataPath = GetMetadataPath(_portfolioRoot)

        Dim rawExe = If(String.IsNullOrWhiteSpace(_options.ExecutablePath),
            If(String.IsNullOrWhiteSpace(Environment.ProcessPath), "", Environment.ProcessPath),
            _options.ExecutablePath)
        _canonicalExePath = ResolveCanonicalExecutablePath(rawExe)

        Dim scriptsDir = If(String.IsNullOrWhiteSpace(_options.PortfolioScriptsDir),
            PqCli.PortfolioDir,
            _options.PortfolioScriptsDir.Trim())
        _portfolioScriptsDir = If(String.IsNullOrWhiteSpace(scriptsDir), "", System.IO.Path.GetFullPath(scriptsDir))
        _inboxRoot = If(String.IsNullOrWhiteSpace(_options.InboxRoot), "", _options.InboxRoot.Trim())

        _currentPid = Environment.ProcessId
        _processStartUtc = CaptureCurrentProcessStartUtc()
        _daemonVersion = GetDaemonAssemblyVersion()

        If _options.StayAlive.HasValue Then
            _stayAlive = _options.StayAlive.Value
        Else
            _stayAlive = ReadPersistedStayAlive(_portfolioRoot)
        End If
    End Sub

    Public ReadOnly Property PortfolioRoot As String
        Get
            Return _portfolioRoot
        End Get
    End Property

    Public ReadOnly Property PipeName As String
        Get
            Return _pipeName
        End Get
    End Property

    Public ReadOnly Property MutexName As String
        Get
            Return _mutexName
        End Get
    End Property

    Public ReadOnly Property MetadataPath As String
        Get
            Return _metadataPath
        End Get
    End Property

    Public ReadOnly Property StayAlive As Boolean
        Get
            SyncLock _stateLock
                Return _stayAlive
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property CurrentHealth As DaemonHealthState
        Get
            SyncLock _stateLock
                Return _health
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property CurrentInboxWatcherState As InboxWatcherState
        Get
            Dim watcher = _inboxWatcher
            If watcher IsNot Nothing Then Return watcher.CurrentState
            Return If(_options.EnableInboxWatch, InboxWatcherState.Stopped, InboxWatcherState.Disabled)
        End Get
    End Property

    ' ---- static entry point & helpers ----

    Public Shared Function RunHeadless(
        portfolioRoot As String,
        Optional stayAlive As Boolean = False,
        Optional handoffWait As Boolean = False) As Integer

        Return RunHeadless(portfolioRoot, stayAlive, handoffWait, "", False)
    End Function

    Public Shared Function RunHeadless(
        portfolioRoot As String,
        stayAlive As Boolean,
        handoffWait As Boolean,
        inboxRoot As String,
        disableInboxWatch As Boolean) As Integer

        Dim resolvedRoot = If(String.IsNullOrWhiteSpace(portfolioRoot),
            PortfolioState.PortfolioRoot,
            System.IO.Path.GetFullPath(portfolioRoot.Trim()))
        If Not String.IsNullOrWhiteSpace(portfolioRoot) Then
            Environment.SetEnvironmentVariable("SZA_PORTFOLIO_ROOT", resolvedRoot)
        End If

        Dim opts As New DaemonHostOptions With {
            .PortfolioRoot = resolvedRoot,
            .InboxRoot = If(inboxRoot, "").Trim(),
            .EnableInboxWatch = Not disableInboxWatch,
            .StayAlive = If(stayAlive, CType(True, Boolean?), Nothing),
            .HandoffWait = handoffWait
        }

        Using host As New DaemonHost(opts)
            Return host.RunAsync(CancellationToken.None).GetAwaiter().GetResult()
        End Using
    End Function

    Public Shared Function GetMetadataPath(portfolioRoot As String) As String
        Dim root = System.IO.Path.GetFullPath(portfolioRoot.Trim())
        Return System.IO.Path.Combine(root, "run", MetadataFileName)
    End Function

    Public Shared Function ReadMetadataShared(
        metadataPath As String,
        ByRef metadata As DaemonMetadata,
        ByRef errorReason As String) As Boolean

        metadata = Nothing
        errorReason = ""
        If String.IsNullOrWhiteSpace(metadataPath) OrElse Not File.Exists(metadataPath) Then
            errorReason = "Metadata file not found."
            Return False
        End If

        Try
            Dim text = DaemonStateCache.ReadAllTextShared(metadataPath)
            Dim parsed = JsonSerializer.Deserialize(Of DaemonMetadata)(text, MetadataJsonOptions)
            If parsed Is Nothing Then
                errorReason = "Metadata deserialized to null."
                Return False
            End If
            metadata = parsed
            Return True
        Catch ex As Exception
            errorReason = ex.Message
            Return False
        End Try
    End Function

    Public Shared Sub WriteMetadataAtomic(metadataPath As String, metadata As DaemonMetadata)
        If String.IsNullOrWhiteSpace(metadataPath) Then
            Throw New ArgumentException("Metadata path cannot be empty.", NameOf(metadataPath))
        End If
        If metadata Is Nothing Then
            Throw New ArgumentNullException(NameOf(metadata))
        End If

        Dim dir = System.IO.Path.GetDirectoryName(metadataPath)
        If Not String.IsNullOrWhiteSpace(dir) AndAlso Not Directory.Exists(dir) Then
            Directory.CreateDirectory(dir)
        End If

        Dim json = JsonSerializer.Serialize(metadata, MetadataJsonOptions)
        Dim tmpPath = metadataPath & "." & Environment.ProcessId.ToString(CultureInfo.InvariantCulture) & "." & Guid.NewGuid().ToString("N").Substring(0, 8) & ".tmp"
        File.WriteAllText(tmpPath, json, Utf8NoBom)

        Dim lastEx As Exception = Nothing
        For attempt = 1 To 5
            Try
                File.Move(tmpPath, metadataPath, overwrite:=True)
                Return
            Catch ex As IOException
                lastEx = ex
                Thread.Sleep(25 * attempt)
            Catch ex As UnauthorizedAccessException
                lastEx = ex
                Thread.Sleep(25 * attempt)
            End Try
        Next

        Try
            If File.Exists(tmpPath) Then File.Delete(tmpPath)
        Catch
        End Try
        If lastEx IsNot Nothing Then Throw lastEx
    End Sub

    Public Shared Function DeleteMetadataIfOwned(metadataPath As String, ownerPid As Integer) As Boolean
        If String.IsNullOrWhiteSpace(metadataPath) OrElse Not File.Exists(metadataPath) Then Return False
        Dim existing As DaemonMetadata = Nothing
        Dim err As String = ""
        If Not ReadMetadataShared(metadataPath, existing, err) Then Return False
        If existing.Pid <> ownerPid Then Return False
        Try
            File.Delete(metadataPath)
            Return True
        Catch
            Return False
        End Try
    End Function

    Public Shared Function IsMetadataPidAlive(metadata As DaemonMetadata) As Boolean
        If metadata Is Nothing OrElse metadata.Pid <= 0 Then Return False
        Try
            Using proc = Process.GetProcessById(metadata.Pid)
                If proc.HasExited Then Return False
                If Not String.IsNullOrWhiteSpace(metadata.ProcessStartUtc) Then
                    Dim expectedStart As DateTimeOffset
                    If DateTimeOffset.TryParse(
                        metadata.ProcessStartUtc,
                        CultureInfo.InvariantCulture,
                        DateTimeStyles.RoundtripKind,
                        expectedStart) Then
                        Dim actualStart = proc.StartTime.ToUniversalTime()
                        If Math.Abs((actualStart - expectedStart.UtcDateTime).TotalSeconds) > 2.0 Then
                            Return False
                        End If
                    End If
                End If
                Return True
            End Using
        Catch ex As ArgumentException
            Return False
        Catch ex As InvalidOperationException
            Return False
        Catch
            Return False
        End Try
    End Function

    Public Shared Function ResolveCanonicalExecutablePath(rawExePath As String) As String
        If String.IsNullOrWhiteSpace(rawExePath) Then Return ""
        Dim full = System.IO.Path.GetFullPath(rawExePath.Trim())
        If full.EndsWith(".old", StringComparison.OrdinalIgnoreCase) Then
            full = full.Substring(0, full.Length - 4)
        End If
        Return full
    End Function

    Public Shared Function IsSelfUpdateTriggerPath(
        fullPath As String,
        canonicalExePath As String,
        portfolioScriptsDir As String) As Boolean

        If String.IsNullOrWhiteSpace(fullPath) Then Return False
        Dim normalized As String
        Try
            normalized = System.IO.Path.GetFullPath(fullPath)
        Catch
            Return False
        End Try

        If Not String.IsNullOrWhiteSpace(canonicalExePath) Then
            Dim canonical = ResolveCanonicalExecutablePath(canonicalExePath)
            If String.Equals(normalized, canonical, StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(normalized, canonical & ".old", StringComparison.OrdinalIgnoreCase) Then
                Return True
            End If
        End If

        If Not String.IsNullOrWhiteSpace(portfolioScriptsDir) Then
            Dim scriptsRoot = System.IO.Path.GetFullPath(portfolioScriptsDir.Trim())
            Dim pqScript = System.IO.Path.Combine(scriptsRoot, "pq.ps1")
            If String.Equals(normalized, pqScript, StringComparison.OrdinalIgnoreCase) Then
                Return True
            End If

            Dim libDir = System.IO.Path.Combine(scriptsRoot, "lib")
            Dim parentDir = System.IO.Path.GetDirectoryName(normalized)
            If String.Equals(parentDir, libDir, StringComparison.OrdinalIgnoreCase) AndAlso
               normalized.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase) Then
                Return True
            End If
        End If

        Return False
    End Function

    Public Shared Function EvaluateExecutableSwap(
        initialExeStamp As String,
        currentExeExists As Boolean,
        currentExeStamp As String,
        oldExeExists As Boolean,
        oldExeStamp As String,
        initialOldStamp As String) As Boolean

        If Not currentExeExists Then Return False
        If Not String.Equals(If(currentExeStamp, ""), If(initialExeStamp, ""), StringComparison.Ordinal) Then
            Return True
        End If
        If oldExeExists AndAlso Not String.Equals(If(oldExeStamp, ""), If(initialOldStamp, ""), StringComparison.Ordinal) Then
            Return True
        End If
        Return False
    End Function

    Public Shared Function ReadPersistedStayAlive(portfolioRoot As String) As Boolean
        Try
            If String.IsNullOrWhiteSpace(portfolioRoot) Then Return False
            Dim uiStatePath = System.IO.Path.Combine(portfolioRoot.Trim(), "ui-state.json")
            If Not File.Exists(uiStatePath) Then Return False
            Dim text = DaemonStateCache.ReadAllTextShared(uiStatePath)
            Using doc = JsonDocument.Parse(text)
                Dim el As JsonElement
                If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                   doc.RootElement.TryGetProperty("KeepDaemonAlive", el) Then
                    Return el.ValueKind = JsonValueKind.True
                End If
            End Using
        Catch
        End Try
        Return False
    End Function

    Public Shared Function BuildRelaunchArguments(
        portfolioRoot As String,
        stayAlive As Boolean,
        Optional inboxRoot As String = "",
        Optional disableInboxWatch As Boolean = False) As String()

        Dim args As New List(Of String) From {
            "--daemon",
            "--portfolio-root",
            portfolioRoot,
            "--handoff-wait"
        }
        If stayAlive Then args.Add("--stay-alive")
        If Not String.IsNullOrWhiteSpace(inboxRoot) Then
            args.Add("--inbox-root")
            args.Add(inboxRoot.Trim())
        End If
        If disableInboxWatch Then
            args.Add("--no-inbox-watch")
        End If
        Return args.ToArray()
    End Function

    Public Shared Function SpawnUpdatedDaemonProcess(
        canonicalExePath As String,
        portfolioRoot As String,
        stayAlive As Boolean,
        Optional inboxRoot As String = "",
        Optional disableInboxWatch As Boolean = False) As Boolean

        If String.IsNullOrWhiteSpace(canonicalExePath) OrElse Not File.Exists(canonicalExePath) Then
            Return False
        End If

        Dim psi As New ProcessStartInfo With {
            .FileName = canonicalExePath,
            .WorkingDirectory = System.IO.Path.GetDirectoryName(canonicalExePath),
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .WindowStyle = ProcessWindowStyle.Hidden
        }
        For Each arg In BuildRelaunchArguments(portfolioRoot, stayAlive, inboxRoot, disableInboxWatch)
            psi.ArgumentList.Add(arg)
        Next

        For attempt = 1 To 2
            Try
                Using proc = Process.Start(psi)
                    If proc IsNot Nothing Then Return True
                End Using
            Catch
                If attempt = 1 Then Thread.Sleep(250)
            End Try
        Next
        Return False
    End Function

    ' ---- main lifecycle ----

    Public Async Function RunAsync(Optional cancellationToken As CancellationToken = Nothing) As Task(Of Integer)
        If Not TryAcquireSingleInstanceMutex() Then
            Return ExitCodeAlreadyRunning
        End If

        _startedUtc = UtcNowIso()
        _shutdownTcs = New TaskCompletionSource(Of Integer)(TaskCreationOptions.RunContinuationsAsynchronously)
        _initialExeStamp = GetStampOrEmpty(_canonicalExePath)
        _initialOldExeStamp = GetStampOrEmpty(If(String.IsNullOrWhiteSpace(_canonicalExePath), "", _canonicalExePath & ".old"))

        Dim cancelReg As CancellationTokenRegistration = Nothing
        Try
            RecoverStaleMetadataAndWriteCurrent()

            _ringBuffer = New EventRingBuffer(DaemonProtocol.DefaultEventBufferCapacity)
            _cache = New DaemonStateCache(_portfolioRoot, _ringBuffer)
            _watcher = New PortfolioWatcher(_cache)
            _actionQueue = New ActionQueue(_cache)
            _inboxWatcher = CreateInboxWatcherService()
            AddHandler _inboxWatcher.StatusChanged, AddressOf OnInboxWatcherStatusChanged

            _pipeServer = New DaemonPipeServer(
                _pipeName,
                _cache,
                _actionQueue,
                daemonVersion:=_daemonVersion,
                portfolioRoot:=_portfolioRoot,
                stayAliveProvider:=Function() StayAlive,
                stayAliveSetter:=AddressOf SetStayAlive,
                healthProvider:=Function() CurrentHealth,
                inboxWatcherStateProvider:=Function() CurrentInboxWatcherState.ToString())

            AddHandler _pipeServer.ClientCountChanged, AddressOf OnClientCountChanged
            AttachExitSignals()

            _idleTimer = New System.Threading.Timer(AddressOf OnIdleTimerElapsed, Nothing, Timeout.Infinite, Timeout.Infinite)
            _selfUpdateTimer = New System.Threading.Timer(AddressOf OnSelfUpdateTimerElapsed, Nothing, Timeout.Infinite, Timeout.Infinite)

            _watcher.Start(performInitialRefresh:=True)
            _pipeServer.Start()
            _inboxWatcher.Start()

            SetHealth(DaemonHealthState.Connected)
            PersistCurrentMetadata()

            If _options.EnableSelfUpdateWatch Then
                StartSelfUpdateWatchers()
            End If

            SyncIdleTimer()

            If cancellationToken.CanBeCanceled Then
                cancelReg = cancellationToken.Register(Sub() RequestShutdown("cancellation-token", restart:=False))
            End If

            Await _shutdownTcs.Task.ConfigureAwait(False)
            Return Await ExecuteShutdownOrRestartAsync().ConfigureAwait(False)
        Catch ex As Exception
            Try
                Console.Error.WriteLine($"PQShell daemon failed: {ex.Message}")
            Catch
            End Try
            Return ExitCodeError
        Finally
            cancelReg.Dispose()
            DetachExitSignals()
            CleanupRuntimeObjects()
            ReleaseSingleInstanceMutex()
        End Try
    End Function

    Public Sub SetStayAlive(value As Boolean)
        Dim changed = False
        SyncLock _stateLock
            If _stayAlive <> value Then
                _stayAlive = value
                changed = True
            End If
        End SyncLock

        If changed Then
            PersistCurrentMetadata()
        End If
        SyncIdleTimer()
    End Sub

    Public Sub RequestShutdown(reason As String, Optional restart As Boolean = False, Optional changedPaths As String() = Nothing)
        If Interlocked.Exchange(_shutdownRequested, 1) <> 0 Then Return
        SyncLock _stateLock
            _restartRequested = restart
            _shutdownReason = If(reason, "")
            _changedUpdatePaths = If(changedPaths, Array.Empty(Of String)())
        End SyncLock
        If _shutdownTcs IsNot Nothing Then
            _shutdownTcs.TrySetResult(ExitCodeSuccess)
        End If
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        SyncLock _stateLock
            If _disposed Then Return
            _disposed = True
        End SyncLock
        RequestShutdown("dispose", restart:=False)
        DetachExitSignals()
        CleanupRuntimeObjects()
        ReleaseSingleInstanceMutex()
    End Sub

    ' ---- single-instance mutex & metadata ----

    Private Function TryAcquireSingleInstanceMutex() As Boolean
        Dim createdNew = False
        _mutex = New Mutex(initiallyOwned:=False, name:=_mutexName, createdNew:=createdNew)
        Dim waitMs = If(_options.HandoffWait, DefaultHandoffMutexWaitMs, 0)
        Try
            _ownsMutex = _mutex.WaitOne(waitMs, exitContext:=False)
        Catch ex As AbandonedMutexException
            ' Previous daemon crashed or exited abruptly while holding the mutex; recover ownership.
            _ownsMutex = True
        Catch
            _ownsMutex = False
        End Try

        If Not _ownsMutex Then
            _mutex.Dispose()
            _mutex = Nothing
        End If
        Return _ownsMutex
    End Function

    Private Sub ReleaseSingleInstanceMutex()
        Dim mutexToRelease = _mutex
        Dim shouldRelease = _ownsMutex
        _mutex = Nothing
        _ownsMutex = False

        If mutexToRelease Is Nothing Then Return
        Try
            If shouldRelease Then mutexToRelease.ReleaseMutex()
        Catch
        End Try
        Try
            mutexToRelease.Dispose()
        Catch
        End Try
    End Sub

    Private Sub RecoverStaleMetadataAndWriteCurrent()
        Dim existing As DaemonMetadata = Nothing
        Dim err As String = ""
        If ReadMetadataShared(_metadataPath, existing, err) Then
            ' We already hold the Local\ mutex; any surviving stale file for a dead PID or corrupt JSON is replaced.
            If Not IsMetadataPidAlive(existing) Then
                DeleteMetadataIfOwned(_metadataPath, existing.Pid)
            End If
        End If
        PersistCurrentMetadata()
    End Sub

    Private Sub PersistCurrentMetadata()
        SyncLock _metadataWriteLock
            Dim meta As New DaemonMetadata With {
                .SchemaVersion = MetadataSchemaVersion,
                .ProtocolVersion = DaemonProtocol.ProtocolVersion,
                .Pid = _currentPid,
                .ProcessStartUtc = _processStartUtc,
                .PipeName = _pipeName,
                .MutexName = _mutexName,
                .PortfolioRoot = _portfolioRoot,
                .ExecutablePath = _canonicalExePath,
                .DaemonVersion = _daemonVersion,
                .StartedUtc = _startedUtc,
                .StayAlive = StayAlive,
                .State = CurrentHealth.ToString(),
                .InboxWatcherState = CurrentInboxWatcherState.ToString(),
                .InboxRoot = If(_inboxWatcher IsNot Nothing, _inboxWatcher.InboxRoot, "")
            }
            Try
                WriteMetadataAtomic(_metadataPath, meta)
            Catch
            End Try
        End SyncLock
    End Sub

    ' ---- client ref counting & idle shutdown grace ----

    Private Sub OnClientCountChanged(sender As Object, clientCount As Integer)
        SyncLock _stateLock
            _connectedClients = Math.Max(0, clientCount)
        End SyncLock
        SyncIdleTimer()
    End Sub

    Private Sub SyncIdleTimer()
        Dim timerRef As System.Threading.Timer
        Dim shouldArm As Boolean
        SyncLock _stateLock
            timerRef = _idleTimer
            shouldArm = (_connectedClients = 0) AndAlso (Not _stayAlive) AndAlso (Volatile.Read(_shutdownRequested) = 0)
        End SyncLock

        If timerRef Is Nothing Then Return
        Dim graceMs = Math.Max(50, _options.IdleGraceMs)
        Try
            If shouldArm Then
                timerRef.Change(graceMs, Timeout.Infinite)
            Else
                timerRef.Change(Timeout.Infinite, Timeout.Infinite)
            End If
        Catch
        End Try
    End Sub

    Private Sub OnIdleTimerElapsed(state As Object)
        Dim shouldStop As Boolean
        SyncLock _stateLock
            shouldStop = (_connectedClients = 0) AndAlso (Not _stayAlive) AndAlso (Volatile.Read(_shutdownRequested) = 0)
        End SyncLock
        If shouldStop Then
            RequestShutdown("idle-timeout", restart:=False)
        End If
    End Sub

    ' ---- self-update watcher ----

    Private Sub StartSelfUpdateWatchers()
        Dim dirs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If Not String.IsNullOrWhiteSpace(_canonicalExePath) Then
            Dim exeDir = System.IO.Path.GetDirectoryName(_canonicalExePath)
            If Not String.IsNullOrWhiteSpace(exeDir) Then dirs.Add(exeDir)
        End If
        If Not String.IsNullOrWhiteSpace(_portfolioScriptsDir) Then
            dirs.Add(_portfolioScriptsDir)
            dirs.Add(System.IO.Path.Combine(_portfolioScriptsDir, "lib"))
        End If

        For Each dirPath In dirs
            If Not Directory.Exists(dirPath) Then Continue For
            Dim fsw As FileSystemWatcher = Nothing
            Try
                fsw = New FileSystemWatcher(dirPath) With {
                    .Filter = "*",
                    .IncludeSubdirectories = False,
                    .InternalBufferSize = 16384,
                    .NotifyFilter = NotifyFilters.FileName Or NotifyFilters.LastWrite Or NotifyFilters.Size Or NotifyFilters.CreationTime
                }
                AddHandler fsw.Changed, AddressOf OnSelfUpdateFileChanged
                AddHandler fsw.Created, AddressOf OnSelfUpdateFileChanged
                AddHandler fsw.Deleted, AddressOf OnSelfUpdateFileChanged
                AddHandler fsw.Renamed, AddressOf OnSelfUpdateFileRenamed
                fsw.EnableRaisingEvents = True
                _selfUpdateWatchers.Add(fsw)
            Catch
                If fsw IsNot Nothing Then fsw.Dispose()
            End Try
        Next
    End Sub

    Private Sub StopSelfUpdateWatchers()
        For Each fsw In _selfUpdateWatchers
            Try
                fsw.EnableRaisingEvents = False
                RemoveHandler fsw.Changed, AddressOf OnSelfUpdateFileChanged
                RemoveHandler fsw.Created, AddressOf OnSelfUpdateFileChanged
                RemoveHandler fsw.Deleted, AddressOf OnSelfUpdateFileChanged
                RemoveHandler fsw.Renamed, AddressOf OnSelfUpdateFileRenamed
                fsw.Dispose()
            Catch
            End Try
        Next
        _selfUpdateWatchers.Clear()
    End Sub

    Private Sub OnSelfUpdateFileChanged(sender As Object, e As FileSystemEventArgs)
        If IsSelfUpdateTriggerPath(e.FullPath, _canonicalExePath, _portfolioScriptsDir) Then
            QueueSelfUpdatePath(e.FullPath)
        End If
    End Sub

    Private Sub OnSelfUpdateFileRenamed(sender As Object, e As RenamedEventArgs)
        Dim matched = False
        If IsSelfUpdateTriggerPath(e.FullPath, _canonicalExePath, _portfolioScriptsDir) Then
            QueueSelfUpdatePath(e.FullPath)
            matched = True
        End If
        If Not String.IsNullOrWhiteSpace(e.OldFullPath) AndAlso
           IsSelfUpdateTriggerPath(e.OldFullPath, _canonicalExePath, _portfolioScriptsDir) Then
            QueueSelfUpdatePath(e.OldFullPath)
            matched = True
        End If
        If Not matched Then Return
    End Sub

    Private Sub QueueSelfUpdatePath(fullPath As String)
        If Volatile.Read(_shutdownRequested) <> 0 Then Return
        Dim timerRef As System.Threading.Timer
        SyncLock _stateLock
            _pendingUpdatePaths.Add(fullPath)
            timerRef = _selfUpdateTimer
        End SyncLock
        If timerRef Is Nothing Then Return
        Dim delayMs = Math.Max(50, _options.SelfUpdateDebounceMs)
        Try
            timerRef.Change(delayMs, Timeout.Infinite)
        Catch
        End Try
    End Sub

    Private Sub OnSelfUpdateTimerElapsed(state As Object)
        If Volatile.Read(_shutdownRequested) <> 0 Then Return

        Dim changed As String()
        SyncLock _stateLock
            changed = _pendingUpdatePaths.ToArray()
            _pendingUpdatePaths.Clear()
        End SyncLock
        If changed.Length = 0 Then Return

        Dim exeTouched = changed.Any(Function(p)
                                         If String.IsNullOrWhiteSpace(_canonicalExePath) Then Return False
                                         Return String.Equals(p, _canonicalExePath, StringComparison.OrdinalIgnoreCase) OrElse
                                                String.Equals(p, _canonicalExePath & ".old", StringComparison.OrdinalIgnoreCase)
                                     End Function)
        Dim scriptTouched = changed.Any(Function(p)
                                            If String.IsNullOrWhiteSpace(_portfolioScriptsDir) Then Return False
                                            Return p.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase)
                                        End Function)

        If exeTouched Then
            Dim currentExeExists = File.Exists(_canonicalExePath)
            Dim currentExeStamp = GetStampOrEmpty(_canonicalExePath)
            Dim oldPath = _canonicalExePath & ".old"
            Dim oldExeExists = File.Exists(oldPath)
            Dim oldExeStamp = GetStampOrEmpty(oldPath)
            If Not EvaluateExecutableSwap(_initialExeStamp, currentExeExists, currentExeStamp, oldExeExists, oldExeStamp, _initialOldExeStamp) AndAlso Not scriptTouched Then
                ' Wait briefly if publish is mid-swap (.old renamed before new PQShell.exe finishes copying).
                Return
            End If
        End If

        RequestShutdown("self-update", restart:=True, changedPaths:=changed)
    End Sub

    ' ---- ordered drain, exit, and relaunch ----

    Private Async Function ExecuteShutdownOrRestartAsync() As Task(Of Integer)
        Dim doRestart As Boolean
        Dim reason As String
        Dim changedPaths As String()
        SyncLock _stateLock
            doRestart = _restartRequested
            reason = _shutdownReason
            changedPaths = _changedUpdatePaths
        End SyncLock

        ' 1. Stop self-update watchers and idle timer
        StopSelfUpdateWatchers()
        StopTimer(_idleTimer)
        StopTimer(_selfUpdateTimer)

        ' 2. Broadcast Updating or Shutdown notice to connected clients
        If _pipeServer IsNot Nothing Then
            If doRestart Then
                SetHealth(DaemonHealthState.Updating)
                PersistCurrentMetadata()
                Await _pipeServer.BroadcastUpdatingAsync(reason, changedPaths).ConfigureAwait(False)
            Else
                Await _pipeServer.BroadcastShutdownAsync(reason).ConfigureAwait(False)
            End If
        End If

        ' 3. Drain in-flight commands cleanly
        If _actionQueue IsNot Nothing Then
            Await _actionQueue.BeginDrainAsync(_options.DrainTimeout).ConfigureAwait(False)
        End If

        ' 4. Stop portfolio watcher
        If _watcher IsNot Nothing Then
            _watcher.StopWatching()
        End If

        ' 5. Stop Named Pipe server
        If _pipeServer IsNot Nothing Then
            RemoveHandler _pipeServer.ClientCountChanged, AddressOf OnClientCountChanged
            Await _pipeServer.StopAsync().ConfigureAwait(False)
        End If

        ' 5b. Stop integrated inbox watcher so it releases the shared inbox mutex before relaunch
        If _inboxWatcher IsNot Nothing Then
            RemoveHandler _inboxWatcher.StatusChanged, AddressOf OnInboxWatcherStatusChanged
            Await _inboxWatcher.StopAsync(_options.DrainTimeout).ConfigureAwait(False)
        End If

        ' 6. Delete owned metadata and release Local\ mutex BEFORE spawning the updated daemon
        DeleteMetadataIfOwned(_metadataPath, _currentPid)
        ReleaseSingleInstanceMutex()

        ' 7. Spawn updated daemon cleanly when restarting for self-update
        If doRestart Then
            Dim stayAliveNow = StayAlive
            If _options.SpawnUpdatedDaemon IsNot Nothing Then
                _options.SpawnUpdatedDaemon.Invoke(_canonicalExePath, _portfolioRoot, stayAliveNow)
            Else
                SpawnUpdatedDaemonProcess(_canonicalExePath, _portfolioRoot, stayAliveNow, _inboxRoot, Not _options.EnableInboxWatch)
            End If
        End If

        Return ExitCodeSuccess
    End Function

    ' ---- exit signals & cleanup ----

    Private Sub AttachExitSignals()
        If _signalsAttached Then Return
        _signalsAttached = True
        AddHandler Console.CancelKeyPress, AddressOf OnConsoleCancelKeyPress
        AddHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
    End Sub

    Private Sub DetachExitSignals()
        If Not _signalsAttached Then Return
        _signalsAttached = False
        RemoveHandler Console.CancelKeyPress, AddressOf OnConsoleCancelKeyPress
        RemoveHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
    End Sub

    Private Sub OnConsoleCancelKeyPress(sender As Object, e As ConsoleCancelEventArgs)
        e.Cancel = True
        RequestShutdown("cancel-key", restart:=False)
    End Sub

    Private Sub OnProcessExit(sender As Object, e As EventArgs)
        RequestShutdown("process-exit", restart:=False)
    End Sub

    Private Sub CleanupRuntimeObjects()
        StopSelfUpdateWatchers()
        StopAndDisposeTimer(_idleTimer)
        StopAndDisposeTimer(_selfUpdateTimer)

        If _inboxWatcher IsNot Nothing Then
            RemoveHandler _inboxWatcher.StatusChanged, AddressOf OnInboxWatcherStatusChanged
            _inboxWatcher.Dispose()
            _inboxWatcher = Nothing
        End If
        If _pipeServer IsNot Nothing Then
            RemoveHandler _pipeServer.ClientCountChanged, AddressOf OnClientCountChanged
            _pipeServer.Dispose()
            _pipeServer = Nothing
        End If
        If _watcher IsNot Nothing Then
            _watcher.Dispose()
            _watcher = Nothing
        End If
        If _actionQueue IsNot Nothing Then
            _actionQueue.Dispose()
            _actionQueue = Nothing
        End If
    End Sub

    Private Function CreateInboxWatcherService() As InboxWatcherService
        Dim opts = _options.InboxWatcherOptions
        If opts Is Nothing Then
            opts = New InboxWatcherOptions With {
                .PortfolioRoot = _portfolioRoot,
                .InboxRoot = _inboxRoot,
                .PortfolioScriptsDir = _portfolioScriptsDir,
                .Enabled = _options.EnableInboxWatch
            }
        Else
            If String.IsNullOrWhiteSpace(opts.PortfolioRoot) Then opts.PortfolioRoot = _portfolioRoot
            If String.IsNullOrWhiteSpace(opts.InboxRoot) AndAlso Not String.IsNullOrWhiteSpace(_inboxRoot) Then opts.InboxRoot = _inboxRoot
            If String.IsNullOrWhiteSpace(opts.PortfolioScriptsDir) Then opts.PortfolioScriptsDir = _portfolioScriptsDir
            If Not _options.EnableInboxWatch Then opts.Enabled = False
        End If
        Return New InboxWatcherService(opts)
    End Function

    Private Sub OnInboxWatcherStatusChanged(sender As Object, snapshot As InboxWatcherStatusSnapshot)
        If Volatile.Read(_shutdownRequested) <> 0 Then Return
        PersistCurrentMetadata()
    End Sub

    Private Sub SetHealth(state As DaemonHealthState)
        SyncLock _stateLock
            _health = state
        End SyncLock
    End Sub

    Private Shared Sub StopTimer(timerRef As System.Threading.Timer)
        If timerRef Is Nothing Then Return
        Try
            timerRef.Change(Timeout.Infinite, Timeout.Infinite)
        Catch
        End Try
    End Sub

    Private Shared Sub StopAndDisposeTimer(ByRef timerRef As System.Threading.Timer)
        Dim t = timerRef
        timerRef = Nothing
        If t Is Nothing Then Return
        Try
            t.Change(Timeout.Infinite, Timeout.Infinite)
        Catch
        End Try
        Try
            t.Dispose()
        Catch
        End Try
    End Sub

    Private Shared Function GetStampOrEmpty(filePath As String) As String
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return ""
        Return PortfolioState.GetFileStamp(filePath)
    End Function

    Private Shared Function CaptureCurrentProcessStartUtc() As String
        Try
            Using proc = Process.GetCurrentProcess()
                Return proc.StartTime.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture)
            End Using
        Catch
            Return UtcNowIso()
        End Try
    End Function

    Private Shared Function GetDaemonAssemblyVersion() As String
        Try
            Dim ver = GetType(DaemonHost).Assembly.GetName().Version
            Return If(ver IsNot Nothing, ver.ToString(), "")
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function UtcNowIso() As String
        Return DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
    End Function
End Class
