Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.IO.Pipes
Imports System.Threading

''' <summary>
''' Outcome classification for DaemonLauncher.EnsureDaemonRunningAsync.
''' </summary>
Public Enum DaemonLaunchStatus
    AlreadyRunning = 0
    Started = 1
    JoinedExisting = 2
    Failed = 3
    Cancelled = 4
End Enum

''' <summary>
''' Lightweight disposable wrapper around a spawned daemon process, allowing deterministic
''' lifecycle testing without launching real OS processes.
''' </summary>
Public NotInheritable Class DaemonSpawnedProcess
    Implements IDisposable

    Private ReadOnly _process As Process
    Private ReadOnly _processId As Integer
    Private ReadOnly _hasExitedProvider As Func(Of Boolean)
    Private ReadOnly _exitCodeProvider As Func(Of Integer)
    Private _disposed As Integer = 0

    Private Sub New(proc As Process)
        _process = proc
        Try
            _processId = proc.Id
        Catch
            _processId = 0
        End Try
    End Sub

    Public Sub New(
        processId As Integer,
        hasExitedProvider As Func(Of Boolean),
        exitCodeProvider As Func(Of Integer))

        _process = Nothing
        _processId = processId
        _hasExitedProvider = hasExitedProvider
        _exitCodeProvider = exitCodeProvider
    End Sub

    Public Shared Function FromProcess(proc As Process) As DaemonSpawnedProcess
        If proc Is Nothing Then Return Nothing
        Return New DaemonSpawnedProcess(proc)
    End Function

    Public ReadOnly Property ProcessId As Integer
        Get
            Return _processId
        End Get
    End Property

    Public ReadOnly Property HasExited As Boolean
        Get
            If _hasExitedProvider IsNot Nothing Then
                Return _hasExitedProvider()
            End If
            If _process Is Nothing Then Return True
            Try
                Return _process.HasExited
            Catch
                Return True
            End Try
        End Get
    End Property

    Public ReadOnly Property ExitCode As Integer
        Get
            If _exitCodeProvider IsNot Nothing Then
                Return _exitCodeProvider()
            End If
            If _process Is Nothing Then Return -1
            Try
                Return _process.ExitCode
            Catch
                Return -1
            End Try
        End Get
    End Property

    Public Sub Dispose() Implements IDisposable.Dispose
        If Interlocked.Exchange(_disposed, 1) <> 0 Then Return
        If _process IsNot Nothing Then
            Try
                _process.Dispose()
            Catch
            End Try
        End If
    End Sub
End Class

''' <summary>
''' Options controlling DaemonLauncher auto-start, timeouts, and test-injection delegates.
''' </summary>
Public NotInheritable Class DaemonLaunchOptions
    Public Property PortfolioRoot As String = ""
    Public Property ExecutablePath As String = ""
    Public Property StayAlive As Boolean = False
    Public Property ProbeTimeoutMs As Integer = DaemonLauncher.DefaultProbeTimeoutMs
    Public Property LaunchTimeoutMs As Integer = DaemonLauncher.DefaultLaunchTimeoutMs
    Public Property PollIntervalMs As Integer = DaemonLauncher.DefaultPollIntervalMs
    Public Property ProbePipeFunc As Func(Of String, Integer, CancellationToken, Boolean) = Nothing
    Public Property SpawnProcessFunc As Func(Of ProcessStartInfo, DaemonSpawnedProcess) = Nothing
End Class

''' <summary>
''' Structured result returned by DaemonLauncher.EnsureDaemonRunningAsync.
''' </summary>
Public NotInheritable Class DaemonLaunchResult
    Public Property Success As Boolean = False
    Public Property Status As DaemonLaunchStatus = DaemonLaunchStatus.Failed
    Public Property Spawned As Boolean = False
    Public Property PipeName As String = ""
    Public Property ExecutablePath As String = ""
    Public Property DaemonPid As Integer = 0
    Public Property ErrorMessage As String = ""
    Public Property ElapsedMs As Long = 0
End Class

''' <summary>
''' Silent per-user launcher for PQShell.exe --daemon.
''' Probes the Named Pipe first, coordinates concurrent multi-window startup races behind a
''' per-user Local\ launch mutex (acquired and released strictly on a single OS thread), and
''' launches the daemon invisibly with CreateNoWindow and ProcessWindowStyle.Hidden.
''' </summary>
Public NotInheritable Class DaemonLauncher
    Public Const DefaultProbeTimeoutMs As Integer = 250
    Public Const DefaultLaunchTimeoutMs As Integer = 8000
    Public Const DefaultPollIntervalMs As Integer = 75
    Public Const MutexPollSliceMs As Integer = 100

    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)

    Private Sub New()
    End Sub

    Public Shared Function GetLaunchMutexName(portfolioRoot As String, Optional userSid As String = Nothing) As String
        Return "Local\" & DaemonProtocol.GetPipeName(portfolioRoot, userSid) & "-launch-mutex"
    End Function

    Public Shared Function ResolveExecutablePath(Optional explicitExecutablePath As String = "") As String
        Dim raw = If(String.IsNullOrWhiteSpace(explicitExecutablePath),
            If(String.IsNullOrWhiteSpace(Environment.ProcessPath), "", Environment.ProcessPath),
            explicitExecutablePath.Trim())
        Return DaemonHost.ResolveCanonicalExecutablePath(raw)
    End Function

    Public Shared Function BuildDaemonLaunchArguments(portfolioRoot As String, Optional stayAlive As Boolean = False) As String()
        If String.IsNullOrWhiteSpace(portfolioRoot) Then
            Throw New ArgumentException("Portfolio root cannot be empty.", NameOf(portfolioRoot))
        End If
        Dim args As New List(Of String) From {
            "--daemon",
            "--portfolio-root",
            System.IO.Path.GetFullPath(portfolioRoot.Trim())
        }
        If stayAlive Then
            args.Add("--stay-alive")
        End If
        Return args.ToArray()
    End Function

    Public Shared Function BuildProcessStartInfo(
        executablePath As String,
        portfolioRoot As String,
        Optional stayAlive As Boolean = False) As ProcessStartInfo

        Dim canonicalExe = DaemonHost.ResolveCanonicalExecutablePath(executablePath)
        If String.IsNullOrWhiteSpace(canonicalExe) Then
            Throw New ArgumentException("Daemon executable path cannot be empty.", NameOf(executablePath))
        End If

        Dim workDir = System.IO.Path.GetDirectoryName(canonicalExe)
        Dim psi As New ProcessStartInfo With {
            .FileName = canonicalExe,
            .WorkingDirectory = If(String.IsNullOrWhiteSpace(workDir), Environment.CurrentDirectory, workDir),
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .WindowStyle = ProcessWindowStyle.Hidden
        }
        For Each arg In BuildDaemonLaunchArguments(portfolioRoot, stayAlive)
            psi.ArgumentList.Add(arg)
        Next
        Return psi
    End Function

    Public Shared Function ProbePipeHealthy(
        pipeName As String,
        Optional timeoutMs As Integer = DefaultProbeTimeoutMs,
        Optional ByRef daemonPid As Integer = 0) As Boolean

        daemonPid = 0
        If Not DaemonProtocol.IsValidPipeName(pipeName) Then Return False
        Dim effectiveTimeout = Math.Max(50, timeoutMs)

        Try
            Using pipe = DaemonProtocol.CreateClientPipe(pipeName)
                pipe.Connect(effectiveTimeout)
                Dim pingEnv = DaemonProtocol.CreateRequest(
                    DaemonMessageTypes.Ping,
                    "probe-" & Guid.NewGuid().ToString("N"))
                Dim frameBytes = Utf8NoBom.GetBytes(DaemonProtocol.SerializeFrame(pingEnv))
                Using cts As New CancellationTokenSource(effectiveTimeout)
                    pipe.WriteAsync(frameBytes.AsMemory(0, frameBytes.Length), cts.Token).AsTask().GetAwaiter().GetResult()
                    pipe.FlushAsync(cts.Token).GetAwaiter().GetResult()
                    Using reader As New StreamReader(pipe, Utf8NoBom, detectEncodingFromByteOrderMarks:=False, bufferSize:=4096, leaveOpen:=True)
                        Dim line = reader.ReadLineAsync(cts.Token).AsTask().GetAwaiter().GetResult()
                        If String.IsNullOrWhiteSpace(line) Then Return False
                        Dim reply As DaemonEnvelope = Nothing
                        Dim err As String = ""
                        If Not DaemonProtocol.TryDeserializeFrame(line, reply, err) Then Return False
                        If Not reply.Ok Then Return False
                        If Not String.Equals(reply.MessageType, DaemonMessageTypes.Pong, StringComparison.Ordinal) AndAlso
                           Not String.Equals(reply.MessageType, DaemonMessageTypes.Welcome, StringComparison.Ordinal) Then
                            Return False
                        End If
                        daemonPid = TryExtractDaemonPid(reply)
                        Return True
                    End Using
                End Using
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Shared Async Function ProbePipeHealthyAsync(
        pipeName As String,
        Optional timeoutMs As Integer = DefaultProbeTimeoutMs,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of Boolean)

        If Not DaemonProtocol.IsValidPipeName(pipeName) Then Return False
        Dim effectiveTimeout = Math.Max(50, timeoutMs)

        Try
            Using pipe = DaemonProtocol.CreateClientPipe(pipeName)
                Using linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
                    linkedCts.CancelAfter(effectiveTimeout)
                    Await pipe.ConnectAsync(effectiveTimeout, linkedCts.Token).ConfigureAwait(False)
                    Dim pingEnv = DaemonProtocol.CreateRequest(
                        DaemonMessageTypes.Ping,
                        "probe-" & Guid.NewGuid().ToString("N"))
                    Dim frameBytes = Utf8NoBom.GetBytes(DaemonProtocol.SerializeFrame(pingEnv))
                    Await pipe.WriteAsync(frameBytes.AsMemory(0, frameBytes.Length), linkedCts.Token).ConfigureAwait(False)
                    Await pipe.FlushAsync(linkedCts.Token).ConfigureAwait(False)
                    Using reader As New StreamReader(pipe, Utf8NoBom, detectEncodingFromByteOrderMarks:=False, bufferSize:=4096, leaveOpen:=True)
                        Dim line = Await reader.ReadLineAsync(linkedCts.Token).ConfigureAwait(False)
                        If String.IsNullOrWhiteSpace(line) Then Return False
                        Dim reply As DaemonEnvelope = Nothing
                        Dim err As String = ""
                        If Not DaemonProtocol.TryDeserializeFrame(line, reply, err) Then Return False
                        If Not reply.Ok Then Return False
                        Return String.Equals(reply.MessageType, DaemonMessageTypes.Pong, StringComparison.Ordinal) OrElse
                               String.Equals(reply.MessageType, DaemonMessageTypes.Welcome, StringComparison.Ordinal)
                    End Using
                End Using
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Shared Async Function EnsureDaemonRunningAsync(
        Optional options As DaemonLaunchOptions = Nothing,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonLaunchResult)

        Dim sw = Stopwatch.StartNew()
        Dim opts = If(options, New DaemonLaunchOptions())

        Dim resolvedRoot As String
        Dim pipeName As String
        Dim launchMutexName As String
        Dim canonicalExe As String
        Try
            Dim rawRoot = If(String.IsNullOrWhiteSpace(opts.PortfolioRoot),
                PortfolioState.PortfolioRoot,
                opts.PortfolioRoot.Trim())
            resolvedRoot = System.IO.Path.GetFullPath(rawRoot)
            pipeName = DaemonProtocol.GetPipeName(resolvedRoot)
            launchMutexName = GetLaunchMutexName(resolvedRoot)
            canonicalExe = ResolveExecutablePath(opts.ExecutablePath)
        Catch ex As Exception
            sw.Stop()
            Return New DaemonLaunchResult With {
                .Success = False,
                .Status = DaemonLaunchStatus.Failed,
                .ErrorMessage = ex.Message,
                .ElapsedMs = sw.ElapsedMilliseconds
            }
        End Try

        If cancellationToken.IsCancellationRequested Then
            sw.Stop()
            Return New DaemonLaunchResult With {
                .Success = False,
                .Status = DaemonLaunchStatus.Cancelled,
                .PipeName = pipeName,
                .ExecutablePath = canonicalExe,
                .ErrorMessage = "Daemon launch cancelled.",
                .ElapsedMs = sw.ElapsedMilliseconds
            }
        End If

        ' Fast path: if a healthy daemon already answers, skip acquiring the launch mutex.
        Dim probeTimeout = Math.Max(50, opts.ProbeTimeoutMs)
        Dim fastHealthy = False
        If opts.ProbePipeFunc IsNot Nothing Then
            Try
                fastHealthy = opts.ProbePipeFunc(pipeName, probeTimeout, cancellationToken)
            Catch
                fastHealthy = False
            End Try
        Else
            fastHealthy = Await ProbePipeHealthyAsync(pipeName, probeTimeout, cancellationToken).ConfigureAwait(False)
        End If

        If fastHealthy Then
            sw.Stop()
            Return New DaemonLaunchResult With {
                .Success = True,
                .Status = DaemonLaunchStatus.AlreadyRunning,
                .Spawned = False,
                .PipeName = pipeName,
                .ExecutablePath = canonicalExe,
                .ElapsedMs = sw.ElapsedMilliseconds
            }
        End If

        ' Run mutex acquire -> double-check -> spawn -> readiness poll -> release on a single OS thread
        ' because Win32 Mutex ownership is thread-affine (never Await while holding a Mutex).
        Dim result = Await Task.Run(
            Function() CoordinateLaunchSync(
                resolvedRoot,
                pipeName,
                launchMutexName,
                canonicalExe,
                opts,
                sw,
                cancellationToken)).ConfigureAwait(False)
        Return result
    End Function

    Private Shared Function CoordinateLaunchSync(
        portfolioRoot As String,
        pipeName As String,
        launchMutexName As String,
        canonicalExe As String,
        opts As DaemonLaunchOptions,
        sw As Stopwatch,
        cancellationToken As CancellationToken) As DaemonLaunchResult

        Dim launchTimeoutMs = Math.Max(200, opts.LaunchTimeoutMs)
        Dim probeTimeoutMs = Math.Max(50, opts.ProbeTimeoutMs)
        Dim pollIntervalMs = Math.Max(15, opts.PollIntervalMs)
        Dim deadlineTicks = Stopwatch.GetTimestamp() + CLng((launchTimeoutMs / 1000.0) * Stopwatch.Frequency)

        Dim mutex As Mutex = Nothing
        Dim ownsMutex = False
        Dim spawnedProc As DaemonSpawnedProcess = Nothing
        Dim didSpawn = False

        Try
            Dim createdNew = False
            mutex = New Mutex(initiallyOwned:=False, name:=launchMutexName, createdNew:=createdNew)

            While Not ownsMutex
                If cancellationToken.IsCancellationRequested Then
                    sw.Stop()
                    Return New DaemonLaunchResult With {
                        .Success = False,
                        .Status = DaemonLaunchStatus.Cancelled,
                        .PipeName = pipeName,
                        .ExecutablePath = canonicalExe,
                        .ErrorMessage = "Daemon launch cancelled while waiting for startup mutex.",
                        .ElapsedMs = sw.ElapsedMilliseconds
                    }
                End If

                Dim remainingMs = GetRemainingMs(deadlineTicks)
                If remainingMs <= 0 Then
                    sw.Stop()
                    Return New DaemonLaunchResult With {
                        .Success = False,
                        .Status = DaemonLaunchStatus.Failed,
                        .PipeName = pipeName,
                        .ExecutablePath = canonicalExe,
                        .ErrorMessage = "Timed out waiting for daemon startup mutex.",
                        .ElapsedMs = sw.ElapsedMilliseconds
                    }
                End If

                Dim sliceMs = Math.Min(MutexPollSliceMs, remainingMs)
                Try
                    ownsMutex = mutex.WaitOne(sliceMs, exitContext:=False)
                Catch ex As AbandonedMutexException
                    ' Previous launcher exited abruptly while holding the mutex; recover ownership cleanly.
                    ownsMutex = True
                End Try
            End While

            ' Double-check probe after acquiring the mutex in case a sibling window just finished starting the daemon.
            Dim daemonPid = 0
            If ProbeSync(opts, pipeName, probeTimeoutMs, cancellationToken, daemonPid) Then
                sw.Stop()
                Return New DaemonLaunchResult With {
                    .Success = True,
                    .Status = DaemonLaunchStatus.JoinedExisting,
                    .Spawned = False,
                    .PipeName = pipeName,
                    .ExecutablePath = canonicalExe,
                    .DaemonPid = daemonPid,
                    .ElapsedMs = sw.ElapsedMilliseconds
                }
            End If

            If opts.SpawnProcessFunc Is Nothing AndAlso
               (String.IsNullOrWhiteSpace(canonicalExe) OrElse Not File.Exists(canonicalExe)) Then
                sw.Stop()
                Return New DaemonLaunchResult With {
                    .Success = False,
                    .Status = DaemonLaunchStatus.Failed,
                    .PipeName = pipeName,
                    .ExecutablePath = canonicalExe,
                    .ErrorMessage = "PQShell executable not found for daemon auto-start: " & canonicalExe,
                    .ElapsedMs = sw.ElapsedMilliseconds
                }
            End If

            Dim psi = BuildProcessStartInfo(canonicalExe, portfolioRoot, opts.StayAlive)
            If opts.SpawnProcessFunc IsNot Nothing Then
                spawnedProc = opts.SpawnProcessFunc(psi)
            Else
                Dim rawProc = Process.Start(psi)
                spawnedProc = DaemonSpawnedProcess.FromProcess(rawProc)
            End If

            If spawnedProc Is Nothing Then
                sw.Stop()
                Return New DaemonLaunchResult With {
                    .Success = False,
                    .Status = DaemonLaunchStatus.Failed,
                    .PipeName = pipeName,
                    .ExecutablePath = canonicalExe,
                    .ErrorMessage = "Failed to start PQShell daemon process.",
                    .ElapsedMs = sw.ElapsedMilliseconds
                }
            End If
            didSpawn = True
            Dim joinedRace = False

            While GetRemainingMs(deadlineTicks) > 0
                If cancellationToken.IsCancellationRequested Then
                    sw.Stop()
                    Return New DaemonLaunchResult With {
                        .Success = False,
                        .Status = DaemonLaunchStatus.Cancelled,
                        .Spawned = didSpawn,
                        .PipeName = pipeName,
                        .ExecutablePath = canonicalExe,
                        .ErrorMessage = "Daemon launch cancelled while waiting for pipe readiness.",
                        .ElapsedMs = sw.ElapsedMilliseconds
                    }
                End If

                daemonPid = 0
                If ProbeSync(opts, pipeName, probeTimeoutMs, cancellationToken, daemonPid) Then
                    sw.Stop()
                    Dim effectivePid = If(daemonPid > 0, daemonPid, If(joinedRace, 0, spawnedProc.ProcessId))
                    Return New DaemonLaunchResult With {
                        .Success = True,
                        .Status = If(joinedRace, DaemonLaunchStatus.JoinedExisting, DaemonLaunchStatus.Started),
                        .Spawned = didSpawn,
                        .PipeName = pipeName,
                        .ExecutablePath = canonicalExe,
                        .DaemonPid = effectivePid,
                        .ElapsedMs = sw.ElapsedMilliseconds
                    }
                End If

                If spawnedProc.HasExited Then
                    Dim exitCode = spawnedProc.ExitCode
                    If exitCode = DaemonHost.ExitCodeAlreadyRunning Then
                        ' Another daemon instance won the single-instance mutex race; keep probing until its pipe is ready.
                        joinedRace = True
                    Else
                        sw.Stop()
                        Return New DaemonLaunchResult With {
                            .Success = False,
                            .Status = DaemonLaunchStatus.Failed,
                            .Spawned = didSpawn,
                            .PipeName = pipeName,
                            .ExecutablePath = canonicalExe,
                            .ErrorMessage = "PQShell daemon exited prematurely with code " & exitCode.ToString(CultureInfo.InvariantCulture) & ".",
                            .ElapsedMs = sw.ElapsedMilliseconds
                        }
                    End If
                End If

                Dim sleepMs = Math.Min(pollIntervalMs, Math.Max(1, GetRemainingMs(deadlineTicks)))
                Thread.Sleep(sleepMs)
            End While

            sw.Stop()
            Return New DaemonLaunchResult With {
                .Success = False,
                .Status = DaemonLaunchStatus.Failed,
                .Spawned = didSpawn,
                .PipeName = pipeName,
                .ExecutablePath = canonicalExe,
                .ErrorMessage = "Timed out waiting for PQShell daemon pipe to become ready.",
                .ElapsedMs = sw.ElapsedMilliseconds
            }
        Catch ex As Exception
            sw.Stop()
            Return New DaemonLaunchResult With {
                .Success = False,
                .Status = DaemonLaunchStatus.Failed,
                .Spawned = didSpawn,
                .PipeName = pipeName,
                .ExecutablePath = canonicalExe,
                .ErrorMessage = ex.Message,
                .ElapsedMs = sw.ElapsedMilliseconds
            }
        Finally
            If spawnedProc IsNot Nothing Then
                spawnedProc.Dispose()
            End If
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
        End Try
    End Function

    Private Shared Function ProbeSync(
        opts As DaemonLaunchOptions,
        pipeName As String,
        timeoutMs As Integer,
        cancellationToken As CancellationToken,
        ByRef daemonPid As Integer) As Boolean

        daemonPid = 0
        If opts.ProbePipeFunc IsNot Nothing Then
            Try
                Return opts.ProbePipeFunc(pipeName, timeoutMs, cancellationToken)
            Catch
                Return False
            End Try
        End If
        Return ProbePipeHealthy(pipeName, timeoutMs, daemonPid)
    End Function

    Private Shared Function GetRemainingMs(deadlineTicks As Long) As Integer
        Dim remainingTicks = deadlineTicks - Stopwatch.GetTimestamp()
        If remainingTicks <= 0 Then Return 0
        Return CInt(Math.Ceiling((remainingTicks * 1000.0) / Stopwatch.Frequency))
    End Function

    Private Shared Function TryExtractDaemonPid(envelope As DaemonEnvelope) As Integer
        If envelope Is Nothing OrElse Not envelope.Payload.HasValue OrElse envelope.Payload.Value.ValueKind <> JsonValueKind.Object Then
            Return 0
        End If
        Dim el As JsonElement
        If envelope.Payload.Value.TryGetProperty("daemonPid", el) AndAlso el.ValueKind = JsonValueKind.Number Then
            Dim pid As Integer
            If el.TryGetInt32(pid) Then Return pid
        End If
        Return 0
    End Function
End Class
