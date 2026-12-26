Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>One cleaned output line of a launcher run with its display severity.</summary>
Public Class LauncherLogLine
    Public Property RunId As String = ""
    Public Property Text As String = ""
    Public Property Severity As LauncherLogSeverity = LauncherLogSeverity.Plain
    Public Property IsStdErr As Boolean = False
    Public Property TimestampUtc As String = ""
End Class

''' <summary>Elapsed time plus a parsed percentage; Percent is Nothing while progress is indeterminate.</summary>
Public Class LauncherRunProgress
    Public Property RunId As String = ""
    Public Property Percent As Integer? = Nothing
    Public Property ElapsedSeconds As Double = 0.0
    Public ReadOnly Property IsIndeterminate As Boolean
        Get
            Return Not Percent.HasValue
        End Get
    End Property
End Class

''' <summary>Everything the execution service needs to start one run.</summary>
Public Class LauncherRunRequest
    Public Property Action As LauncherAction = Nothing
    Public Property RunId As String = ""
    Public Property RepoPath As String = ""
    Public Property PortfolioRoot As String = ""
    Public Property Resolution As LauncherConflictResolution = LauncherConflictResolution.None
    Public Property PreferDeckHost As Boolean = False
    Public Property SaveHistory As Boolean = True
    Public Property ResourcePollIntervalMs As Integer = 1000
    Public Property ResourceWaitTimeoutSeconds As Integer = 900
End Class

''' <summary>Final outcome of a run: the record that history stores plus the full cleaned log.</summary>
Public Class LauncherRunResult
    Public Property Record As LauncherRunRecord = New LauncherRunRecord()
    Public Property Verdict As LauncherRunVerdict = LauncherRunVerdict.Idle
    Public Property ExitCode As Integer? = Nothing
    Public Property Message As String = ""
    Public Property LogText As String = ""
    Public Property DelegatedToDeck As Boolean = False
End Class

''' <summary>
''' Runs launcher actions and custom presets asynchronously, streams cleaned output with a severity per line,
''' tracks elapsed time and progress, honours cancellation and timeout with a full process-tree kill, and
''' brackets the run with LauncherResourceCoordinator tokens that are always released in Finally.
''' Events fire on background threads; subscribers marshal to the UI themselves.
''' </summary>
Public NotInheritable Class LauncherExecutionService
    Public Const ScriptTemplate As String = "$ErrorActionPreference = 'Continue'<<NL>>$global:LASTEXITCODE = 0<<NL>><<COMMAND>><<NL>>$pqOk = $?<<NL>>$pqCode = $global:LASTEXITCODE<<NL>>if ($pqCode -ne 0) { exit $pqCode }<<NL>>if (-not $pqOk) { exit 1 }<<NL>>exit 0"
    Public Const PowerShellArguments As String = "-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand"
    Public Const MaxLogLines As Integer = 100000

    Private Shared ReadOnly AnsiRegex As New Regex("\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly ZeroCountRegex As New Regex("(?i)\b0\s+(?:error|warning|fail(?:ed|ure)?)(?:s|\(s\))?(?![A-Za-z])|\b(?:errors?|warnings?|failures?|failed)\s*[:=]\s*0(?!\d)", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly CommandLineRegex As New Regex("^\s*(?:PS\s[^>]*>\s?|\$\s|>{1,2}\s)", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly ErrorRegex As New Regex("(?i)\b(?:error|errors|exception|fatal|failed|failure|failures|unhandled|traceback|denied|cannot|panic)\b|^\s*(?:FAIL|ERR)\b|\berror\s+[A-Z]{1,6}\d{2,6}\b|[\u2717\u2718\u274C]", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly WarningRegex As New Regex("(?i)\b(?:warn|warning|warnings|deprecated|obsolete|caution)\b|\u26A0", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly SuccessRegex As New Regex("(?i)^\s*(?:PASS|PASSED|OK|DONE|SUCCESS)\b|\bpassed\b|\bsucceeded\b|\bsuccess(?:ful(?:ly)?)?\b|[\u2713\u2714\u2705]", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly PercentRegex As New Regex("(?<![\d.])(\d{1,3})(?:\.\d+)?\s?%(?!\w)", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly FractionRegex As New Regex("\[(\d{1,6})/(\d{1,6})\]", RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Public Event LineReceived(runId As String, line As LauncherLogLine)
    Public Event ProgressChanged(progress As LauncherRunProgress)
    Public Event RunCompleted(result As LauncherRunResult)

    Private ReadOnly _coordinator As LauncherResourceCoordinator
    Private ReadOnly _gate As New Object()
    Private ReadOnly _active As New Dictionary(Of String, CancellationTokenSource)(StringComparer.OrdinalIgnoreCase)

    Public Sub New(Optional coordinator As LauncherResourceCoordinator = Nothing)
        _coordinator = If(coordinator, LauncherResourceCoordinator.DefaultInstance)
    End Sub

    ' ---- pure helpers (covered by the fast suite) ----

    Public Shared Function StripAnsi(text As String) As String
        If String.IsNullOrEmpty(text) Then Return ""
        Return AnsiRegex.Replace(text, "")
    End Function

    Public Shared Function ClassifyLine(text As String) As LauncherLogSeverity
        Dim clean = StripAnsi(text)
        If clean.Trim().Length = 0 Then Return LauncherLogSeverity.Plain
        If CommandLineRegex.IsMatch(clean) Then Return LauncherLogSeverity.Command
        Dim scrubbed = ZeroCountRegex.Replace(clean, " ")
        If ErrorRegex.IsMatch(scrubbed) Then Return LauncherLogSeverity.[Error]
        If WarningRegex.IsMatch(scrubbed) Then Return LauncherLogSeverity.Warning
        If SuccessRegex.IsMatch(scrubbed) Then Return LauncherLogSeverity.Success
        Return LauncherLogSeverity.Plain
    End Function

    Public Shared Function TryParsePercent(text As String, ByRef percent As Integer) As Boolean
        percent = 0
        If String.IsNullOrEmpty(text) Then Return False
        Dim found = False
        For Each m As Match In PercentRegex.Matches(text)
            Dim value As Integer
            If Integer.TryParse(m.Groups(1).Value, NumberStyles.None, CultureInfo.InvariantCulture, value) AndAlso value <= 100 Then
                percent = value
                found = True
            End If
        Next
        If found Then Return True
        Dim f = FractionRegex.Match(text)
        If f.Success Then
            Dim done As Integer
            Dim total As Integer
            If Integer.TryParse(f.Groups(1).Value, NumberStyles.None, CultureInfo.InvariantCulture, done) AndAlso
               Integer.TryParse(f.Groups(2).Value, NumberStyles.None, CultureInfo.InvariantCulture, total) AndAlso
               total > 0 AndAlso done <= total Then
                percent = CInt(Math.Floor(done * 100.0 / total))
                Return True
            End If
        End If
        Return False
    End Function

    Public Shared Function BuildScript(commandLine As String) As String
        Return ScriptTemplate.Replace("<<NL>>", vbLf).Replace("<<COMMAND>>", If(commandLine, "").Trim())
    End Function

    Public Shared Function BuildEncodedCommand(commandLine As String) As String
        Return Convert.ToBase64String(Encoding.Unicode.GetBytes(BuildScript(commandLine)))
    End Function

    Public Shared Function BuildEncodedArguments(commandLine As String) As String
        Return PowerShellArguments & " " & BuildEncodedCommand(commandLine)
    End Function

    Public Shared Function ResolveCommandLine(action As LauncherAction) As String
        If action Is Nothing Then Return ""
        If Not String.IsNullOrWhiteSpace(action.CommandLine) Then Return action.CommandLine.Trim()
        Return (If(action.Executable, "") & " " & If(action.Arguments, "")).Trim()
    End Function

    ''' <summary>Passed on exit 0, Failed on any other exit code; cancellation and timeout win over the exit code.</summary>
    Public Shared Function DetermineVerdict(exitCode As Integer?, cancelled As Boolean, timedOut As Boolean) As LauncherRunVerdict
        If timedOut Then Return LauncherRunVerdict.TimedOut
        If cancelled Then Return LauncherRunVerdict.Cancelled
        If exitCode.HasValue AndAlso exitCode.Value = 0 Then Return LauncherRunVerdict.Passed
        Return LauncherRunVerdict.Failed
    End Function

    ''' <summary>
    ''' Direct executable when the action names one, otherwise pwsh with an encoded command. Output is redirected
    ''' for streaming; only an action explicitly marked RequiresElevation runs through the runas verb, unredirected.
    ''' </summary>
    Public Shared Function BuildStartInfo(action As LauncherAction) As ProcessStartInfo
        If action Is Nothing Then Throw New ArgumentNullException(NameOf(action))
        Dim psi As New ProcessStartInfo()
        If Not String.IsNullOrWhiteSpace(action.Executable) Then
            psi.FileName = action.Executable.Trim()
            psi.Arguments = If(action.Arguments, "").Trim()
        Else
            psi.FileName = "pwsh"
            psi.Arguments = BuildEncodedArguments(ResolveCommandLine(action))
        End If
        If Not String.IsNullOrWhiteSpace(action.WorkingDirectory) AndAlso Directory.Exists(action.WorkingDirectory) Then
            psi.WorkingDirectory = action.WorkingDirectory
        End If
        If action.RequiresElevation Then
            psi.UseShellExecute = True
            psi.Verb = "runas"
            psi.WindowStyle = ProcessWindowStyle.Minimized
        Else
            psi.UseShellExecute = False
            psi.CreateNoWindow = True
            psi.RedirectStandardOutput = True
            psi.RedirectStandardError = True
            psi.StandardOutputEncoding = Encoding.UTF8
            psi.StandardErrorEncoding = Encoding.UTF8
        End If
        Return psi
    End Function

    ' ---- run control ----

    Public Function Cancel(runId As String) As Boolean
        If String.IsNullOrWhiteSpace(runId) Then Return False
        Dim cts As CancellationTokenSource = Nothing
        SyncLock _gate
            If Not _active.TryGetValue(runId.Trim(), cts) Then Return False
        End SyncLock
        Try
            cts.Cancel()
            Return True
        Catch ex As ObjectDisposedException
            Return False
        End Try
    End Function

    Public Sub CancelAll()
        Dim ids As List(Of String)
        SyncLock _gate
            ids = _active.Keys.ToList()
        End SyncLock
        For Each id In ids
            Cancel(id)
        Next
    End Sub

    Public Function GetActiveRunIds() As List(Of String)
        SyncLock _gate
            Return _active.Keys.ToList()
        End SyncLock
    End Function

    Private NotInheritable Class RunState
        Public RunId As String = ""
        Public Action As LauncherAction = Nothing
        Public Clock As Stopwatch = Stopwatch.StartNew()
        Public ReadOnly Lines As New List(Of String)()
        Public ReadOnly ErrorLines As New List(Of String)()
        Public Percent As Integer? = Nothing
        Public ExitCode As Integer? = Nothing
        Public ProcessId As Integer = 0
        Public Cancelled As Boolean = False
        Public TimedOut As Boolean = False
        Public EarlyVerdict As LauncherRunVerdict? = Nothing
        Public Delegated As Boolean = False
        Public DeckTabId As String = ""
        Public Message As String = ""
        Public Dropped As Integer = 0
    End Class

    Public Async Function RunAsync(request As LauncherRunRequest, Optional cancellationToken As CancellationToken = Nothing) As Task(Of LauncherRunResult)
        If request Is Nothing OrElse request.Action Is Nothing Then Throw New ArgumentNullException(NameOf(request))

        Dim state As New RunState With {
            .RunId = If(String.IsNullOrWhiteSpace(request.RunId), Guid.NewGuid().ToString("N").Substring(0, 12), request.RunId.Trim()),
            .Action = request.Action.Clone()
        }
        Dim startedUtc = DateTimeOffset.UtcNow
        Dim commandLine = ResolveCommandLine(state.Action)
        AddLine(state, "> " & commandLine, False)

        Using runCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
            SyncLock _gate
                _active(state.RunId) = runCts
            End SyncLock
            Try
                If Await AcquireResourcesAsync(state, request, runCts.Token).ConfigureAwait(False) Then
                    If Not TryDelegateToDeck(state, request, commandLine) Then
                        Await RunProcessAsync(state, runCts, state.Action.TimeoutSeconds).ConfigureAwait(False)
                    End If
                End If
            Catch ex As OperationCanceledException
                state.Cancelled = True
            Catch ex As Exception
                state.EarlyVerdict = LauncherRunVerdict.Failed
                state.Message = ex.Message
                AddLine(state, "Launcher error: " & ex.Message, False)
            Finally
                ' The shared token never outlives the run, on every path including cancellation and errors.
                _coordinator.ReleaseManualToken(state.RunId)
                SyncLock _gate
                    _active.Remove(state.RunId)
                End SyncLock
            End Try
        End Using

        Dim result = BuildResult(state, request, startedUtc)
        If request.SaveHistory AndAlso Not state.Delegated Then
            Try
                result.Record = LauncherHistoryStore.AddRun(result.Record, result.LogText, request.PortfolioRoot)
            Catch ex As Exception
                result.Message = (result.Message & " History not saved: " & ex.Message).Trim()
            End Try
        End If
        Try
            RaiseEvent RunCompleted(result)
        Catch
            ' A faulty subscriber never changes a verdict.
        End Try
        Return result
    End Function

    Private Async Function AcquireResourcesAsync(state As RunState, request As LauncherRunRequest, token As CancellationToken) As Task(Of Boolean)
        If state.Action.ResourceNeed = LauncherResourceNeed.None Then Return True

        Dim conflict = Await Task.Run(Function() _coordinator.InspectConflict(state.Action), token).ConfigureAwait(False)
        If conflict.HasConflict Then
            Dim applied = _coordinator.ApplyConflictResolution(state.Action, conflict, request.Resolution)
            If applied.Cancelled OrElse (Not applied.ShouldProceed AndAlso Not applied.ShouldWait) Then
                state.Cancelled = True
                state.Message = If(String.IsNullOrWhiteSpace(applied.Message), conflict.Message, applied.Message)
                AddLine(state, state.Message, False)
                Return False
            End If
            If applied.UpdatedAction IsNot Nothing Then state.Action = applied.UpdatedAction
            AddLine(state, applied.Message, False)
        End If

        Dim waitAutomatically = (request.Resolution = LauncherConflictResolution.WaitAutomatically)
        Dim deadlineUtc = DateTimeOffset.UtcNow.AddSeconds(Math.Max(1, request.ResourceWaitTimeoutSeconds))
        While True
            token.ThrowIfCancellationRequested()
            Dim acquired = Await Task.Run(Function() _coordinator.TryAcquireManualToken(state.Action, state.RunId), token).ConfigureAwait(False)
            If acquired.Acquired Then
                AddLine(state, acquired.Message, False)
                Return True
            End If
            If Not waitAutomatically Then
                state.EarlyVerdict = LauncherRunVerdict.Failed
                state.Message = acquired.Message
                AddLine(state, acquired.Message, False)
                Return False
            End If
            Dim remaining = CInt(Math.Ceiling((deadlineUtc - DateTimeOffset.UtcNow).TotalSeconds))
            If remaining <= 0 Then
                state.EarlyVerdict = LauncherRunVerdict.TimedOut
                state.Message = "Timed out waiting for a free resource slot."
                AddLine(state, state.Message, False)
                Return False
            End If
            AddLine(state, "Waiting for a free resource slot: " & acquired.Message, False)
            Await _coordinator.WaitForAvailabilityAsync(state.Action, token, request.ResourcePollIntervalMs, remaining).ConfigureAwait(False)
        End While
        Return False
    End Function

    Private Function TryDelegateToDeck(state As RunState, request As LauncherRunRequest, commandLine As String) As Boolean
        If Not request.PreferDeckHost OrElse Not LauncherDeckHostRegistry.IsRegistered Then Return False
        Dim host = LauncherDeckHostRegistry.GetHost()
        If host Is Nothing Then Return False
        Try
            Dim opened = host.TryOpenRunTab(New LauncherDeckLaunchRequest With {
                .RunId = state.RunId,
                .RepoKey = state.Action.RepoKey,
                .Title = state.Action.Name,
                .CommandLine = commandLine,
                .WorkingDirectory = state.Action.WorkingDirectory,
                .EncodedCommand = BuildEncodedCommand(commandLine),
                .Action = state.Action.Clone()
            })
            If opened IsNot Nothing AndAlso opened.Accepted Then
                state.Delegated = True
                state.DeckTabId = If(opened.DeckTabId, "")
                state.Message = "Opened in the Session Deck tab " & state.DeckTabId & "."
                AddLine(state, state.Message, False)
                Return True
            End If
            AddLine(state, "Session Deck declined the run; running here instead.", False)
        Catch ex As Exception
            AddLine(state, "Session Deck failed (" & ex.Message & "); running here instead.", False)
        End Try
        Return False
    End Function

    Private Async Function RunProcessAsync(state As RunState, runCts As CancellationTokenSource, timeoutSeconds As Integer) As Task
        Dim psi = BuildStartInfo(state.Action)
        Dim streaming = psi.RedirectStandardOutput
        If Not streaming Then AddLine(state, "Elevated run: output is shown in the elevated window, not here.", False)

        Using proc As New Process With {.StartInfo = psi, .EnableRaisingEvents = True}
            If streaming Then
                AddHandler proc.OutputDataReceived, Sub(sender As Object, e As DataReceivedEventArgs)
                                                        If e.Data IsNot Nothing Then AddLine(state, e.Data, False)
                                                    End Sub
                AddHandler proc.ErrorDataReceived, Sub(sender As Object, e As DataReceivedEventArgs)
                                                       If e.Data IsNot Nothing Then AddLine(state, e.Data, True)
                                                   End Sub
            End If

            Try
                proc.Start()
            Catch ex As Exception
                state.EarlyVerdict = LauncherRunVerdict.Failed
                state.Message = "Could not start: " & ex.Message
                AddLine(state, state.Message, False)
                Return
            End Try
            state.ProcessId = proc.Id
            If streaming Then
                proc.BeginOutputReadLine()
                proc.BeginErrorReadLine()
            End If

            Using tickCts As New CancellationTokenSource()
                Dim ticker = Task.Run(Async Function()
                                          Try
                                              While Not tickCts.IsCancellationRequested
                                                  Await Task.Delay(1000, tickCts.Token).ConfigureAwait(False)
                                                  RaiseProgress(state)
                                              End While
                                          Catch ex As OperationCanceledException
                                              ' Normal stop of the elapsed-time ticker.
                                          End Try
                                      End Function)
                Dim capturedEx As Exception = Nothing
                Try
                    Using timeoutCts As New CancellationTokenSource()
                        If timeoutSeconds > 0 Then timeoutCts.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds))
                        Using linked = CancellationTokenSource.CreateLinkedTokenSource(runCts.Token, timeoutCts.Token)
                            Try
                                Await proc.WaitForExitAsync(linked.Token).ConfigureAwait(False)
                            Catch ex As OperationCanceledException
                                state.TimedOut = timeoutCts.IsCancellationRequested AndAlso Not runCts.IsCancellationRequested
                                state.Cancelled = Not state.TimedOut
                                KillTree(proc)
                            End Try
                        End Using
                    End Using
                Catch ex As Exception
                    capturedEx = ex
                Finally
                    tickCts.Cancel()
                End Try
                Try
                    Await ticker.ConfigureAwait(False)
                Catch
                    ' The ticker only ends by cancellation.
                End Try
                If capturedEx IsNot Nothing Then
                    System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(capturedEx).Throw()
                End If
            End Using

            Try
                If proc.HasExited Then
                    proc.WaitForExit()
                    state.ExitCode = proc.ExitCode
                End If
            Catch
                ' No exit code for a process that vanished: the verdict then follows cancel/timeout or Failed.
            End Try
        End Using
    End Function

    Private Shared Sub KillTree(proc As Process)
        Try
            If Not proc.HasExited Then proc.Kill(entireProcessTree:=True)
            proc.WaitForExit(5000)
        Catch
            ' The process ended between the check and the kill.
        End Try
    End Sub

    Private Sub AddLine(state As RunState, raw As String, isStdErr As Boolean)
        For Each segment In If(raw, "").Split(ControlChars.Cr)
            Dim text = StripAnsi(segment).TrimEnd(ControlChars.Lf)
            If text.Trim().Length = 0 Then Continue For
            Dim severity = ClassifyLine(text)
            Dim percent As Integer
            Dim progressChanged = False
            SyncLock state.Lines
                If state.Lines.Count >= MaxLogLines Then
                    state.Dropped += 1
                    Continue For
                End If
                state.Lines.Add(text)
                If severity = LauncherLogSeverity.[Error] Then
                    state.ErrorLines.Add(text)
                    If state.ErrorLines.Count > 3 Then state.ErrorLines.RemoveAt(0)
                End If
                If TryParsePercent(text, percent) AndAlso (Not state.Percent.HasValue OrElse state.Percent.Value <> percent) Then
                    state.Percent = percent
                    progressChanged = True
                End If
            End SyncLock
            Try
                RaiseEvent LineReceived(state.RunId, New LauncherLogLine With {
                    .RunId = state.RunId,
                    .Text = text,
                    .Severity = severity,
                    .IsStdErr = isStdErr,
                    .TimestampUtc = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture)
                })
            Catch
                ' A faulty subscriber never stops the stream.
            End Try
            If progressChanged Then RaiseProgress(state)
        Next
    End Sub

    Private Sub RaiseProgress(state As RunState)
        Try
            RaiseEvent ProgressChanged(New LauncherRunProgress With {
                .RunId = state.RunId,
                .Percent = state.Percent,
                .ElapsedSeconds = state.Clock.Elapsed.TotalSeconds
            })
        Catch
            ' A faulty subscriber never stops the run.
        End Try
    End Sub

    Private Shared Function BuildResult(state As RunState, request As LauncherRunRequest, startedUtc As DateTimeOffset) As LauncherRunResult
        state.Clock.Stop()
        Dim verdict As LauncherRunVerdict
        If state.Delegated Then
            verdict = LauncherRunVerdict.Running
        ElseIf state.EarlyVerdict.HasValue Then
            verdict = state.EarlyVerdict.Value
        Else
            verdict = DetermineVerdict(state.ExitCode, state.Cancelled, state.TimedOut)
        End If

        Dim logText As String
        SyncLock state.Lines
            If state.Dropped > 0 Then state.Lines.Add($"[{state.Dropped} more line(s) were not kept]")
            logText = String.Join(vbLf, state.Lines)
        End SyncLock

        Dim a = state.Action
        Dim record As New LauncherRunRecord With {
            .RunId = state.RunId,
            .RepoKey = a.RepoKey,
            .RepoPath = If(request.RepoPath, ""),
            .ActionId = a.Id,
            .PresetId = a.PresetId,
            .ActionName = If(String.IsNullOrWhiteSpace(a.Name), ResolveCommandLine(a), a.Name),
            .Category = a.Category,
            .CommandLine = ResolveCommandLine(a),
            .WorkingDirectory = a.WorkingDirectory,
            .ResourceNeed = a.ResourceNeed,
            .TargetDevice = a.TargetDevice,
            .Flavor = a.Flavor,
            .Verdict = verdict,
            .ExitCode = state.ExitCode,
            .StartedAtUtc = startedUtc.ToString("O", CultureInfo.InvariantCulture),
            .EndedAtUtc = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            .DurationSeconds = Math.Round(state.Clock.Elapsed.TotalSeconds, 2),
            .OutputDirHint = a.OutputDirHint,
            .ProcessId = state.ProcessId,
            .DeckTabId = state.DeckTabId,
            .ErrorExcerpt = String.Join(" | ", state.ErrorLines)
        }
        Return New LauncherRunResult With {
            .Record = record,
            .Verdict = verdict,
            .ExitCode = state.ExitCode,
            .Message = state.Message,
            .LogText = logText,
            .DelegatedToDeck = state.Delegated
        }
    End Function
End Class
