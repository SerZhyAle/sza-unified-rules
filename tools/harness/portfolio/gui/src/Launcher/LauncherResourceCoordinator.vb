Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Security.Cryptography
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>
''' Shared portfolio concurrency caps read from repos.json and stage.json.
''' </summary>
Public Class LauncherResourceCaps
    Public Property BuildCap As Integer = LauncherResourceCoordinator.DefaultBuildCap
    Public Property EmulatorCap As Integer = LauncherResourceCoordinator.DefaultEmulatorCap
    Public Property StageCap As Integer = 0
    Public Property StageKeys As New List(Of String)()
    Public Property StageNames As New List(Of String)()

    Public Function Clone() As LauncherResourceCaps
        Dim copy As New LauncherResourceCaps With {
            .BuildCap = BuildCap,
            .EmulatorCap = EmulatorCap,
            .StageCap = StageCap,
            .StageKeys = New List(Of String)(),
            .StageNames = New List(Of String)()
        }
        If StageKeys IsNot Nothing Then copy.StageKeys.AddRange(StageKeys)
        If StageNames IsNot Nothing Then copy.StageNames.AddRange(StageNames)
        Return copy
    End Function
End Class

''' <summary>
''' Parsed resource token record from &lt;PortfolioRoot&gt;\resources\&lt;build|emulator|stage&gt;\*.json.
''' Matches the schema written by lib/resources.ps1 Request-PqResources.
''' </summary>
Public Class LauncherResourceTokenRecord
    Public Property Token As String = ""
    Public Property Repo As String = ""
    Public Property Id As String = ""
    Public Property Pid As Integer = 0
    Public Property ProcStart As String = ""
    Public Property Pass As String = ""
    Public Property At As String = ""
    Public Property FilePath As String = ""
    Public Property IsManual As Boolean = False
    Public Property IsAlive As Boolean = False

    Public Function Clone() As LauncherResourceTokenRecord
        Return New LauncherResourceTokenRecord With {
            .Token = If(Token, ""),
            .Repo = If(Repo, ""),
            .Id = If(Id, ""),
            .Pid = Pid,
            .ProcStart = If(ProcStart, ""),
            .Pass = If(Pass, ""),
            .At = If(At, ""),
            .FilePath = If(FilePath, ""),
            .IsManual = IsManual,
            .IsAlive = IsAlive
        }
    End Function
End Class

''' <summary>
''' Live device lease record read via device-lease.ps1 -Verb Status -Json.
''' </summary>
Public Class LauncherDeviceLeaseEntry
    Public Property Id As String = ""
    Public Property Project As String = ""
    Public Property SessionId As String = ""
    Public Property Holder As String = ""
    Public Property Reason As String = ""
    Public Property Liveness As String = ""
    Public Property AgeMinutes As Double = 0.0
    Public Property LastSeenMinutes As Double? = Nothing

    Public Function Clone() As LauncherDeviceLeaseEntry
        Return New LauncherDeviceLeaseEntry With {
            .Id = If(Id, ""),
            .Project = If(Project, ""),
            .SessionId = If(SessionId, ""),
            .Holder = If(Holder, ""),
            .Reason = If(Reason, ""),
            .Liveness = If(Liveness, ""),
            .AgeMinutes = AgeMinutes,
            .LastSeenMinutes = LastSeenMinutes
        }
    End Function
End Class

''' <summary>
''' Stage definition loaded from &lt;PortfolioRoot&gt;\stage.json (or SZA_STAGE_CONFIG).
''' </summary>
Public Class LauncherStageEntry
    Public Property Name As String = ""
    Public Property Ssh As String = ""
    Public Property LeaseKey As String = ""
    Public Property Vm As String = ""
    Public Property Root As String = ""

    Public Function Clone() As LauncherStageEntry
        Return New LauncherStageEntry With {
            .Name = If(Name, ""),
            .Ssh = If(Ssh, ""),
            .LeaseKey = If(LeaseKey, ""),
            .Vm = If(Vm, ""),
            .Root = If(Root, "")
        }
    End Function
End Class

''' <summary>
''' Handle tracking PID-verified manual token files acquired by PQShell for one launcher run.
''' </summary>
Public Class LauncherManualTokenHandle
    Public Property RunId As String = ""
    Public Property RepoKey As String = ""
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property AcquiredTokens As New List(Of String)()
    Public Property TokenFilePaths As New List(Of String)()
    Public Property AcquiredAtUtc As String = ""
    Public Property IsReleased As Boolean = False

    Public Function Clone() As LauncherManualTokenHandle
        Dim copy As New LauncherManualTokenHandle With {
            .RunId = If(RunId, ""),
            .RepoKey = If(RepoKey, ""),
            .ResourceNeed = ResourceNeed,
            .AcquiredAtUtc = If(AcquiredAtUtc, ""),
            .IsReleased = IsReleased,
            .AcquiredTokens = New List(Of String)(),
            .TokenFilePaths = New List(Of String)()
        }
        If AcquiredTokens IsNot Nothing Then copy.AcquiredTokens.AddRange(AcquiredTokens)
        If TokenFilePaths IsNot Nothing Then copy.TokenFilePaths.AddRange(TokenFilePaths)
        Return copy
    End Function
End Class

''' <summary>
''' Outcome of attempting to acquire shared manual resource tokens for a launcher run.
''' </summary>
Public Class LauncherResourceAcquireResult
    Public Property Acquired As Boolean = False
    Public Property Handle As LauncherManualTokenHandle = Nothing
    Public Property Conflict As LauncherConflictInfo = Nothing
    Public Property Message As String = ""
End Class

''' <summary>
''' Outcome of applying a user conflict resolution choice (WaitAutomatically, PickAlternativeTarget, Cancel).
''' </summary>
Public Class LauncherConflictResolutionResult
    Public Property Resolution As LauncherConflictResolution = LauncherConflictResolution.None
    Public Property ShouldProceed As Boolean = False
    Public Property ShouldWait As Boolean = False
    Public Property Cancelled As Boolean = False
    Public Property SelectedAlternativeTarget As String = ""
    Public Property UpdatedAction As LauncherAction = Nothing
    Public Property Message As String = ""
End Class

''' <summary>
''' Configurable paths, timeouts, and injectable probes for LauncherResourceCoordinator.
''' </summary>
Public Class LauncherResourceOptions
    Public Property PortfolioRoot As String = ""
    Public Property HarnessRoot As String = ""
    Public Property StageConfigPath As String = ""
    Public Property DeviceLeaseTimeoutMs As Integer = 8000
    Public Property AdbProbeTimeoutMs As Integer = 3000
    Public Property StateLockTimeoutMs As Integer = 5000
    Public Property ProcessAliveChecker As Func(Of Integer, String, Boolean) = Nothing
    Public Property DeviceLeaseReader As Func(Of List(Of LauncherDeviceLeaseEntry)) = Nothing
    Public Property AdbTargetsProvider As Func(Of List(Of String)) = Nothing

    Public Function Clone() As LauncherResourceOptions
        Return New LauncherResourceOptions With {
            .PortfolioRoot = If(PortfolioRoot, ""),
            .HarnessRoot = If(HarnessRoot, ""),
            .StageConfigPath = If(StageConfigPath, ""),
            .DeviceLeaseTimeoutMs = DeviceLeaseTimeoutMs,
            .AdbProbeTimeoutMs = AdbProbeTimeoutMs,
            .StateLockTimeoutMs = StateLockTimeoutMs,
            .ProcessAliveChecker = ProcessAliveChecker,
            .DeviceLeaseReader = DeviceLeaseReader,
            .AdbTargetsProvider = AdbTargetsProvider
        }
    End Function
End Class

''' <summary>
''' Coordinates PQShell manual builds, emulator launches, and stage checks with autonomous robots:
''' - Reads shared caps from repos.json (resources.build default 3, resources.emulator default 1) and stage.json
''' - Reads live PID-verified token files under &lt;PortfolioRoot&gt;\resources\&lt;build|emulator|stage&gt;\*.json (ignoring stale dead PIDs)
''' - Reads live device leases via device-lease.ps1 -Verb Status -Json only when lease files exist
''' - Enforces owner-approved Section 7 choice 2: cross-project parallel builds up to cap while preventing duplicate same-project builds
''' - Acquires and releases PID-tracked manual token files cleanly via FileDoCli under the cross-process state mutex
''' </summary>
Public Class LauncherResourceCoordinator
    Implements IDisposable

    Public Const DefaultBuildCap As Integer = 3
    Public Const DefaultEmulatorCap As Integer = 1
    Public Const ManualIdPrefix As String = "manual-"
    Public Const ProcessStartToleranceSeconds As Double = 2.0

    Private Shared ReadOnly DefaultInstanceLock As New Object()
    Private Shared _defaultInstance As LauncherResourceCoordinator = Nothing

    Private Shared ReadOnly InvalidSegmentRegex As New Regex("[^A-Za-z0-9._-]+", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly StageArgRegex As New Regex("(?i)(?:^|\s)-Stage\s+(?:""[^""]*""|'[^']*'|\S+)", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly SerialArgRegex As New Regex("(?i)(?:^|\s)(?:-Serial|-s)\s+(?:""[^""]*""|'[^']*'|\S+)", RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly AllTokenNames As String() = {"build", "emulator", "stage"}
    Private Shared ReadOnly AgentEnvPrefixes As String() = {"CLAUDE_", "CODEX_", "GEMINI_", "AGY_"}
    Private Shared ReadOnly AgentEnvExact As String() = {"SZA_AGENT_ID", "SZA_PASS_LEASE", "SZA_DEVICE_HOLDER"}

    Private Shared ReadOnly CompactJsonOptions As New JsonSerializerOptions With {
        .WriteIndented = False
    }

    Private ReadOnly _localLock As New Object()
    Private ReadOnly _options As LauncherResourceOptions
    Private ReadOnly _activeManualHandles As New Dictionary(Of String, LauncherManualTokenHandle)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _shutdownHookRegistered As Boolean
    Private _disposed As Boolean = False

    Public Sub New(Optional options As LauncherResourceOptions = Nothing, Optional registerShutdownHook As Boolean = True)
        _options = If(options IsNot Nothing, options.Clone(), New LauncherResourceOptions())
        If registerShutdownHook Then
            AddHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
            AddHandler Application.ApplicationExit, AddressOf OnApplicationExit
            _shutdownHookRegistered = True
        End If
    End Sub

    Public Shared ReadOnly Property DefaultInstance As LauncherResourceCoordinator
        Get
            SyncLock DefaultInstanceLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New LauncherResourceCoordinator()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    Public Shared Function SanitizeTokenSegment(value As String) As String
        If String.IsNullOrWhiteSpace(value) Then Return ""
        Dim cleaned = value.Trim().Replace("..", "-")
        cleaned = InvalidSegmentRegex.Replace(cleaned, "-")
        Return cleaned.Trim("."c, "-"c)
    End Function

    Public Shared Function IsEmulatorLeaseKey(id As String) As Boolean
        If String.IsNullOrWhiteSpace(id) Then Return False
        Dim trimmed = id.Trim()
        Return trimmed.StartsWith("avd:", StringComparison.Ordinal) OrElse
               trimmed.StartsWith("emulator-", StringComparison.Ordinal)
    End Function

    Public Shared Function GetRequiredTokens(need As LauncherResourceNeed) As String()
        Select Case need
            Case LauncherResourceNeed.Build
                Return New String() {"build"}
            Case LauncherResourceNeed.Emulator
                Return New String() {"build", "emulator"}
            Case LauncherResourceNeed.Stage
                Return New String() {"stage"}
            Case Else
                Return Array.Empty(Of String)()
        End Select
    End Function

    Public Shared Function GetResourceTokenDirectory(tokenName As String, Optional portfolioRoot As String = Nothing) As String
        Dim root = ResolvePortfolioRootValue(portfolioRoot)
        Return Path.Combine(root, "resources", If(tokenName, "").Trim())
    End Function

    Public Shared Function GetDeviceLeaseDirectory(Optional portfolioRoot As String = Nothing) As String
        Dim root = ResolvePortfolioRootValue(portfolioRoot)
        Return Path.Combine(root, "devices")
    End Function

    Public Shared Function BuildManualTokenFilePath(tokenName As String, repoKey As String, runId As String, Optional portfolioRoot As String = Nothing) As String
        Dim safeToken = If(tokenName, "").Trim().ToLowerInvariant()
        If Array.IndexOf(AllTokenNames, safeToken) < 0 Then
            Throw New ArgumentException($"Unknown resource token '{tokenName}'.", NameOf(tokenName))
        End If
        Dim safeRepo = SanitizeTokenSegment(repoKey)
        If safeRepo.Length = 0 Then safeRepo = "unknown"
        Dim safeRunId = SanitizeTokenSegment(runId)
        If safeRunId.Length = 0 Then Throw New ArgumentException("Run id cannot be empty.", NameOf(runId))
        If safeRunId.StartsWith(ManualIdPrefix, StringComparison.OrdinalIgnoreCase) Then
            safeRunId = safeRunId.Substring(ManualIdPrefix.Length)
        End If
        If safeRunId.Length = 0 Then safeRunId = Guid.NewGuid().ToString("N").Substring(0, 12)
        Return Path.Combine(GetResourceTokenDirectory(safeToken, portfolioRoot), $"{safeRepo}__{ManualIdPrefix}{safeRunId}.json")
    End Function

    Public Shared Function ComputeStateMutexName(portfolioRoot As String) As String
        Dim normalized = Path.GetFullPath(ResolvePortfolioRootValue(portfolioRoot)).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).ToLowerInvariant()
        Dim bytes = Encoding.UTF8.GetBytes(normalized)
        Dim hash = SHA256.HashData(bytes)
        Return "sza-pq-" & Convert.ToHexString(hash)
    End Function

    Public Function GetResourceCaps() As LauncherResourceCaps
        Dim root = EffectivePortfolioRoot()
        Dim caps As New LauncherResourceCaps With {
            .BuildCap = DefaultBuildCap,
            .EmulatorCap = DefaultEmulatorCap,
            .StageCap = 0
        }

        Dim reposPath = Path.Combine(root, "repos.json")
        If File.Exists(reposPath) Then
            Try
                Dim raw = ReadAllTextSharedSafe(reposPath)
                If Not String.IsNullOrWhiteSpace(raw) Then
                    Using doc = JsonDocument.Parse(raw)
                        Dim resEl As JsonElement
                        If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                           doc.RootElement.TryGetProperty("resources", resEl) AndAlso
                           resEl.ValueKind = JsonValueKind.Object Then
                            Dim bVal = ReadPositiveIntProp(resEl, "build")
                            If bVal.HasValue Then caps.BuildCap = bVal.Value
                            Dim eVal = ReadPositiveIntProp(resEl, "emulator")
                            If eVal.HasValue Then caps.EmulatorCap = eVal.Value
                        End If
                    End Using
                End If
            Catch
                ' Keep canon defaults when repos.json is missing or unreadable.
            End Try
        End If

        Dim stages = ReadConfiguredStages(root, _options.StageConfigPath)
        caps.StageCap = stages.Count
        For Each st In stages
            If Not String.IsNullOrWhiteSpace(st.LeaseKey) Then caps.StageKeys.Add(st.LeaseKey)
            Dim label = If(Not String.IsNullOrWhiteSpace(st.Name), st.Name, st.Ssh)
            If Not String.IsNullOrWhiteSpace(label) Then caps.StageNames.Add(label)
        Next

        Return caps
    End Function

    Public Shared Function ReadConfiguredStages(Optional portfolioRoot As String = Nothing, Optional stageConfigPath As String = Nothing) As List(Of LauncherStageEntry)
        Dim stages As New List(Of LauncherStageEntry)()
        Dim cfgPath = If(Not String.IsNullOrWhiteSpace(stageConfigPath),
                         stageConfigPath.Trim(),
                         If(Not String.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("SZA_STAGE_CONFIG")),
                            Environment.GetEnvironmentVariable("SZA_STAGE_CONFIG").Trim(),
                            Path.Combine(ResolvePortfolioRootValue(portfolioRoot), "stage.json")))
        If String.IsNullOrWhiteSpace(cfgPath) OrElse Not File.Exists(cfgPath) Then
            Return stages
        End If

        Try
            Dim raw = ReadAllTextSharedSafe(cfgPath)
            If String.IsNullOrWhiteSpace(raw) Then Return stages
            Using doc = JsonDocument.Parse(raw)
                Dim root = doc.RootElement
                Dim defaultRoot = ""
                If root.ValueKind = JsonValueKind.Object Then
                    defaultRoot = ReadStringProp(root, "root")
                    Dim stagesEl As JsonElement
                    If root.TryGetProperty("stages", stagesEl) AndAlso stagesEl.ValueKind = JsonValueKind.Array Then
                        For Each item In stagesEl.EnumerateArray()
                            Dim entry = ParseStageElement(item, defaultRoot)
                            If entry IsNot Nothing Then stages.Add(entry)
                        Next
                    Else
                        Dim singleEntry = ParseStageElement(root, defaultRoot)
                        If singleEntry IsNot Nothing Then stages.Add(singleEntry)
                    End If
                ElseIf root.ValueKind = JsonValueKind.Array Then
                    For Each item In root.EnumerateArray()
                        Dim entry = ParseStageElement(item, defaultRoot)
                        If entry IsNot Nothing Then stages.Add(entry)
                    Next
                End If
            End Using
        Catch
            ' Return empty list if stage.json is unreadable or malformed.
        End Try

        Return stages
    End Function

    Public Function IsTokenProcessAlive(pid As Integer, procStart As String) As Boolean
        If pid <= 0 Then Return False
        If _options.ProcessAliveChecker IsNot Nothing Then
            Return _options.ProcessAliveChecker(pid, If(procStart, ""))
        End If
        Return DefaultIsTokenProcessAlive(pid, procStart)
    End Function

    Public Shared Function DefaultIsTokenProcessAlive(pid As Integer, procStart As String) As Boolean
        If pid <= 0 Then Return False
        Try
            Using proc = Process.GetProcessById(pid)
                If proc.HasExited Then Return False
                If String.IsNullOrWhiteSpace(procStart) Then Return True
                Dim actualUtc As DateTime
                Try
                    actualUtc = proc.StartTime.ToUniversalTime()
                Catch
                    ' Protected or elevated process where StartTime is inaccessible cannot verify start stamp.
                    Return False
                End Try
                Dim actualIso = actualUtc.ToString("o", CultureInfo.InvariantCulture)
                If String.Equals(actualIso, procStart.Trim(), StringComparison.Ordinal) Then Return True
                Dim expected As DateTimeOffset
                If DateTimeOffset.TryParse(procStart.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, expected) Then
                    Return Math.Abs((actualUtc - expected.UtcDateTime).TotalSeconds) < ProcessStartToleranceSeconds
                End If
                Return False
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Shared Function TryGetCurrentProcessStartIso() As String
        Try
            Using proc = Process.GetCurrentProcess()
                Return proc.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture)
            End Using
        Catch
            Return DateTimeOffset.UtcNow.ToString("o", CultureInfo.InvariantCulture)
        End Try
    End Function

    Public Function ReadLiveTokens(tokenName As String) As List(Of LauncherResourceTokenRecord)
        Dim live As New List(Of LauncherResourceTokenRecord)()
        Dim dir = GetResourceTokenDirectory(tokenName, EffectivePortfolioRoot())
        If String.IsNullOrWhiteSpace(dir) OrElse Not Directory.Exists(dir) Then Return live

        Dim files As String()
        Try
            files = FileDoCli.ListChildFiles(dir, "*.json")
        Catch
            Return live
        End Try

        For Each filePath In files
            If String.IsNullOrWhiteSpace(filePath) Then Continue For
            Dim rec = ReadTokenRecordSafe(filePath, tokenName)
            If rec Is Nothing Then Continue For
            rec.IsAlive = IsTokenProcessAlive(rec.Pid, rec.ProcStart)
            If rec.IsAlive Then
                live.Add(rec)
            End If
        Next

        Return live
    End Function

    Public Function ReadLiveDeviceLeases() As List(Of LauncherDeviceLeaseEntry)
        If _options.DeviceLeaseReader IsNot Nothing Then
            Try
                Dim custom = _options.DeviceLeaseReader.Invoke()
                Return If(custom IsNot Nothing, custom, New List(Of LauncherDeviceLeaseEntry)())
            Catch
                Return New List(Of LauncherDeviceLeaseEntry)()
            End Try
        End If

        Dim root = EffectivePortfolioRoot()
        Dim leaseDir = GetDeviceLeaseDirectory(root)
        If Not Directory.Exists(leaseDir) Then Return New List(Of LauncherDeviceLeaseEntry)()

        Dim leaseFiles As String()
        Try
            leaseFiles = FileDoCli.ListChildFiles(leaseDir, "*.json")
        Catch
            Return New List(Of LauncherDeviceLeaseEntry)()
        End Try

        ' Match lib/resources.ps1 Get-PqDeviceLeases: never spawn device-lease.ps1 when no lease files exist.
        If leaseFiles Is Nothing OrElse leaseFiles.Length = 0 Then
            Return New List(Of LauncherDeviceLeaseEntry)()
        End If

        Dim harnessRoot = EffectiveHarnessRoot()
        Dim leaseTool = Path.GetFullPath(Path.Combine(harnessRoot, "devices", "device-lease.ps1"))
        If Not File.Exists(leaseTool) Then
            Return New List(Of LauncherDeviceLeaseEntry)()
        End If

        Dim psi As New ProcessStartInfo With {
            .FileName = PqCli.PwshExePath,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .StandardOutputEncoding = Encoding.UTF8,
            .StandardErrorEncoding = Encoding.UTF8,
            .WorkingDirectory = harnessRoot
        }
        psi.ArgumentList.Add("-NoProfile")
        psi.ArgumentList.Add("-File")
        psi.ArgumentList.Add(leaseTool)
        psi.ArgumentList.Add("-Verb")
        psi.ArgumentList.Add("Status")
        psi.ArgumentList.Add("-Json")
        StripAgentSessionEnvironment(psi)
        psi.Environment("SZA_PORTFOLIO_ROOT") = root

        Try
            Using proc = Process.Start(psi)
                If proc Is Nothing Then Return New List(Of LauncherDeviceLeaseEntry)()
                Dim outTask = proc.StandardOutput.ReadToEndAsync()
                Dim errTask = proc.StandardError.ReadToEndAsync()
                Dim timeoutMs = Math.Max(500, _options.DeviceLeaseTimeoutMs)
                If Not proc.WaitForExit(timeoutMs) Then
                    Try
                        proc.Kill(entireProcessTree:=True)
                    Catch
                    End Try
                    Return New List(Of LauncherDeviceLeaseEntry)()
                End If
                If proc.ExitCode <> 0 Then Return New List(Of LauncherDeviceLeaseEntry)()
                Dim stdout = outTask.GetAwaiter().GetResult()
                Return ParseDeviceLeaseStatusJson(stdout)
            End Using
        Catch
            ' Device leases are advisory; fail soft if the tool cannot run.
            Return New List(Of LauncherDeviceLeaseEntry)()
        End Try
    End Function

    Public Shared Function ParseDeviceLeaseStatusJson(stdout As String) As List(Of LauncherDeviceLeaseEntry)
        Dim entries As New List(Of LauncherDeviceLeaseEntry)()
        If String.IsNullOrWhiteSpace(stdout) Then Return entries

        Dim lines = stdout.Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
        Dim jsonLine = ""
        For i = lines.Length - 1 To 0 Step -1
            Dim candidate = lines(i).Trim()
            If candidate.StartsWith("["c) OrElse candidate.StartsWith("{"c) Then
                jsonLine = candidate
                Exit For
            End If
        Next
        If jsonLine.Length = 0 Then Return entries

        Try
            Using doc = JsonDocument.Parse(jsonLine)
                If doc.RootElement.ValueKind = JsonValueKind.Array Then
                    For Each item In doc.RootElement.EnumerateArray()
                        Dim parsed = ParseOneLeaseElement(item)
                        If parsed IsNot Nothing AndAlso Not String.Equals(parsed.Liveness, "foreign-stale", StringComparison.Ordinal) Then
                            entries.Add(parsed)
                        End If
                    Next
                ElseIf doc.RootElement.ValueKind = JsonValueKind.Object Then
                    Dim parsed = ParseOneLeaseElement(doc.RootElement)
                    If parsed IsNot Nothing AndAlso Not String.Equals(parsed.Liveness, "foreign-stale", StringComparison.Ordinal) Then
                        entries.Add(parsed)
                    End If
                End If
            End Using
        Catch
            Return New List(Of LauncherDeviceLeaseEntry)()
        End Try

        Return entries
    End Function

    Public Function InspectConflict(action As LauncherAction) As LauncherConflictInfo
        If action Is Nothing Then Return New LauncherConflictInfo()
        Return InspectConflict(action.RepoKey, action.ResourceNeed, action.TargetDevice)
    End Function

    Public Function InspectConflict(
        repoKey As String,
        resourceNeed As LauncherResourceNeed,
        Optional targetDevice As String = "") As LauncherConflictInfo

        Dim info As New LauncherConflictInfo With {
            .ResourceNeed = resourceNeed,
            .RepoKey = If(repoKey, "").Trim()
        }
        If resourceNeed = LauncherResourceNeed.None Then Return info

        Dim caps = GetResourceCaps()
        Dim leases = If(resourceNeed = LauncherResourceNeed.Emulator OrElse resourceNeed = LauncherResourceNeed.Stage,
                        ReadLiveDeviceLeases(),
                        New List(Of LauncherDeviceLeaseEntry)())
        Return EvaluateConflictCore(info.RepoKey, resourceNeed, If(targetDevice, "").Trim(), caps, leases)
    End Function

    Public Function TryAcquireManualToken(action As LauncherAction, Optional runId As String = "") As LauncherResourceAcquireResult
        If action Is Nothing Then Throw New ArgumentNullException(NameOf(action))
        Dim effectiveRunId = If(String.IsNullOrWhiteSpace(runId), Guid.NewGuid().ToString("N").Substring(0, 12), runId.Trim())
        Return TryAcquireManualToken(action.RepoKey, action.ResourceNeed, effectiveRunId, action.TargetDevice)
    End Function

    Public Function TryAcquireManualToken(
        repoKey As String,
        resourceNeed As LauncherResourceNeed,
        runId As String,
        Optional targetDevice As String = "") As LauncherResourceAcquireResult

        Dim cleanRepo = If(repoKey, "").Trim()
        Dim cleanRunId = If(String.IsNullOrWhiteSpace(runId), Guid.NewGuid().ToString("N").Substring(0, 12), runId.Trim())
        Dim cleanTarget = If(targetDevice, "").Trim()
        Dim requiredTokens = GetRequiredTokens(resourceNeed)

        If requiredTokens.Length = 0 Then
            Return New LauncherResourceAcquireResult With {
                .Acquired = True,
                .Handle = New LauncherManualTokenHandle With {
                    .RunId = cleanRunId,
                    .RepoKey = cleanRepo,
                    .ResourceNeed = LauncherResourceNeed.None,
                    .AcquiredAtUtc = DateTimeOffset.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ", CultureInfo.InvariantCulture)
                },
                .Conflict = New LauncherConflictInfo With {.ResourceNeed = LauncherResourceNeed.None, .RepoKey = cleanRepo},
                .Message = "No shared resource token required."
            }
        End If

        ' Read device leases before acquiring the cross-process mutex so subprocess I/O never blocks workers.
        Dim leases = If(requiredTokens.Contains("emulator") OrElse requiredTokens.Contains("stage"),
                        ReadLiveDeviceLeases(),
                        New List(Of LauncherDeviceLeaseEntry)())
        Dim caps = GetResourceCaps()
        Dim root = EffectivePortfolioRoot()
        Dim myPid = Environment.ProcessId
        Dim myProcStart = TryGetCurrentProcessStartIso()

        Dim acquiredResult As LauncherResourceAcquireResult = Nothing
        SyncLock _localLock
            ExecuteWithStateMutex(root, _options.StateLockTimeoutMs, Sub()
                                                                         Dim conflict = EvaluateConflictCore(cleanRepo, resourceNeed, cleanTarget, caps, leases)
                                                                         If conflict.HasConflict Then
                                                                             acquiredResult = New LauncherResourceAcquireResult With {
                                                                                 .Acquired = False,
                                                                                 .Conflict = conflict,
                                                                                 .Message = conflict.Message
                                                                             }
                                                                             Return
                                                                         End If

                                                                         Dim nowStamp = DateTimeOffset.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ", CultureInfo.InvariantCulture)
                                                                         Dim handle As New LauncherManualTokenHandle With {
                                                                             .RunId = cleanRunId,
                                                                             .RepoKey = cleanRepo,
                                                                             .ResourceNeed = resourceNeed,
                                                                             .AcquiredAtUtc = nowStamp
                                                                         }

                                                                         Try
                                                                             For Each tok In requiredTokens
                                                                                 Dim dir = GetResourceTokenDirectory(tok, root)
                                                                                 If Not Directory.Exists(dir) Then
                                                                                     FileDoCli.CreateDirectory(dir, permanent:=True)
                                                                                 End If
                                                                                 Dim tokenFile = BuildManualTokenFilePath(tok, cleanRepo, cleanRunId, root)
                                                                                 Dim payload = New Dictionary(Of String, Object) From {
                                                                                     {"token", tok},
                                                                                     {"repo", cleanRepo},
                                                                                     {"id", ManualIdPrefix & SanitizeTokenSegment(cleanRunId)},
                                                                                     {"pid", myPid},
                                                                                     {"procStart", myProcStart},
                                                                                     {"pass", "pqshell-manual"},
                                                                                     {"at", nowStamp}
                                                                                 }
                                                                                 Dim json = JsonSerializer.Serialize(payload, CompactJsonOptions)
                                                                                 FileDoCli.WriteAllText(tokenFile, json, replace:=True)
                                                                                 handle.AcquiredTokens.Add(tok)
                                                                                 handle.TokenFilePaths.Add(tokenFile)
                                                                             Next

                                                                             _activeManualHandles(handle.RunId) = handle
                                                                             acquiredResult = New LauncherResourceAcquireResult With {
                                                                                 .Acquired = True,
                                                                                 .Handle = handle.Clone(),
                                                                                 .Conflict = conflict,
                                                                                 .Message = $"Acquired {String.Join("+", handle.AcquiredTokens)} token(s) for {cleanRepo}."
                                                                             }
                                                                         Catch ex As Exception
                                                                             For Each written In handle.TokenFilePaths
                                                                                 FileDoCli.DeletePath(written, permanent:=True, noUndo:=True, ignoreErrors:=True)
                                                                             Next
                                                                             acquiredResult = New LauncherResourceAcquireResult With {
                                                                                 .Acquired = False,
                                                                                 .Conflict = conflict,
                                                                                 .Message = $"Failed to acquire resource token: {ex.Message}"
                                                                             }
                                                                         End Try
                                                                     End Sub)
        End SyncLock

        If acquiredResult Is Nothing Then
            Return New LauncherResourceAcquireResult With {
                .Acquired = False,
                .Conflict = New LauncherConflictInfo With {.HasConflict = True, .ResourceNeed = resourceNeed, .RepoKey = cleanRepo, .Message = "Resource lock was busy - please retry."},
                .Message = "Resource lock was busy - please retry."
            }
        End If
        Return acquiredResult
    End Function

    Public Function ReleaseManualToken(runId As String) As Boolean
        If String.IsNullOrWhiteSpace(runId) Then Return False
        Dim handle As LauncherManualTokenHandle = Nothing
        SyncLock _localLock
            If Not _activeManualHandles.TryGetValue(runId.Trim(), handle) Then Return False
        End SyncLock
        Return ReleaseManualToken(handle)
    End Function

    Public Function ReleaseManualToken(handle As LauncherManualTokenHandle) As Boolean
        If handle Is Nothing Then Return False
        Dim myPid = Environment.ProcessId
        Dim myProcStart = TryGetCurrentProcessStartIso()
        Dim removedAny = False

        SyncLock _localLock
            Dim tracked As LauncherManualTokenHandle = Nothing
            If Not String.IsNullOrWhiteSpace(handle.RunId) AndAlso _activeManualHandles.TryGetValue(handle.RunId, tracked) Then
                _activeManualHandles.Remove(handle.RunId)
            End If

            Dim pathsToDelete As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
            If handle.TokenFilePaths IsNot Nothing Then
                For Each p In handle.TokenFilePaths
                    If Not String.IsNullOrWhiteSpace(p) Then pathsToDelete.Add(p)
                Next
            End If
            If tracked IsNot Nothing AndAlso tracked.TokenFilePaths IsNot Nothing Then
                For Each p In tracked.TokenFilePaths
                    If Not String.IsNullOrWhiteSpace(p) Then pathsToDelete.Add(p)
                Next
            End If

            For Each filePath In pathsToDelete
                If Not File.Exists(filePath) Then Continue For
                Dim rec = ReadTokenRecordSafe(filePath, "")
                If rec IsNot Nothing AndAlso rec.Pid > 0 AndAlso rec.Pid <> myPid Then
                    Continue For
                End If
                If rec IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(rec.ProcStart) AndAlso Not DefaultIsTokenProcessAlive(myPid, rec.ProcStart) Then
                    Continue For
                End If
                FileDoCli.DeletePath(filePath, permanent:=True, noUndo:=True, ignoreErrors:=True)
                removedAny = True
            Next

            handle.IsReleased = True
            If tracked IsNot Nothing Then tracked.IsReleased = True
        End SyncLock

        Return removedAny
    End Function

    Public Sub CleanupAllManualTokens()
        Dim activeHandles As List(Of LauncherManualTokenHandle)
        SyncLock _localLock
            activeHandles = _activeManualHandles.Values.ToList()
            _activeManualHandles.Clear()
        End SyncLock

        For Each h In activeHandles
            ReleaseManualToken(h)
        Next

        Dim root = EffectivePortfolioRoot()
        Dim myPid = Environment.ProcessId
        For Each tok In AllTokenNames
            Dim dir = GetResourceTokenDirectory(tok, root)
            If Not Directory.Exists(dir) Then Continue For
            Dim files As String()
            Try
                files = FileDoCli.ListChildFiles(dir, $"*__{ManualIdPrefix}*.json")
            Catch
                Continue For
            End Try
            For Each f In files
                Dim rec = ReadTokenRecordSafe(f, tok)
                If rec Is Nothing Then Continue For
                If rec.Pid = myPid AndAlso DefaultIsTokenProcessAlive(myPid, rec.ProcStart) Then
                    FileDoCli.DeletePath(f, permanent:=True, noUndo:=True, ignoreErrors:=True)
                End If
            Next
        Next
    End Sub

    Public Function GetFreeAlternativeTargets(
        resourceNeed As LauncherResourceNeed,
        Optional excludedTarget As String = "",
        Optional liveLeases As List(Of LauncherDeviceLeaseEntry) = Nothing) As List(Of String)

        Dim alternatives As New List(Of String)()
        Dim leases = If(liveLeases IsNot Nothing, liveLeases, ReadLiveDeviceLeases())
        Dim leasedIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each l In leases
            If l IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(l.Id) Then
                leasedIds.Add(l.Id.Trim())
            End If
        Next

        Dim excluded = If(excludedTarget, "").Trim()

        If resourceNeed = LauncherResourceNeed.Stage Then
            Dim stages = ReadConfiguredStages(EffectivePortfolioRoot(), _options.StageConfigPath)
            For Each st In stages
                Dim candidate = If(Not String.IsNullOrWhiteSpace(st.Name), st.Name, st.Ssh)
                If String.IsNullOrWhiteSpace(candidate) Then Continue For
                If excluded.Length > 0 AndAlso (String.Equals(candidate, excluded, StringComparison.OrdinalIgnoreCase) OrElse String.Equals(st.LeaseKey, excluded, StringComparison.OrdinalIgnoreCase)) Then
                    Continue For
                End If
                If Not String.IsNullOrWhiteSpace(st.LeaseKey) AndAlso leasedIds.Contains(st.LeaseKey) Then
                    Continue For
                End If
                If Not alternatives.Contains(candidate, StringComparer.OrdinalIgnoreCase) Then
                    alternatives.Add(candidate)
                End If
            Next
        ElseIf resourceNeed = LauncherResourceNeed.Emulator Then
            Dim devices = GetConnectedOnlineAdbTargets()
            For Each serial In devices
                If String.IsNullOrWhiteSpace(serial) Then Continue For
                If excluded.Length > 0 AndAlso String.Equals(serial, excluded, StringComparison.OrdinalIgnoreCase) Then
                    Continue For
                End If
                If leasedIds.Contains(serial) Then Continue For
                If Not alternatives.Contains(serial, StringComparer.OrdinalIgnoreCase) Then
                    alternatives.Add(serial)
                End If
            Next
        End If

        Return alternatives
    End Function

    Public Function ApplyConflictResolution(
        action As LauncherAction,
        conflict As LauncherConflictInfo,
        resolution As LauncherConflictResolution,
        Optional selectedAlternativeTarget As String = "") As LauncherConflictResolutionResult

        Dim result As New LauncherConflictResolutionResult With {
            .Resolution = resolution,
            .UpdatedAction = If(action IsNot Nothing, action.Clone(), Nothing)
        }

        Select Case resolution
            Case LauncherConflictResolution.None
                result.ShouldProceed = (conflict Is Nothing OrElse Not conflict.HasConflict)
                result.Cancelled = Not result.ShouldProceed
                result.Message = If(result.ShouldProceed, "Ready to proceed.", "Conflict remains unresolved.")
            Case LauncherConflictResolution.WaitAutomatically
                result.ShouldWait = True
                result.Message = "Waiting for shared resource slot to become free."
            Case LauncherConflictResolution.PickAlternativeTarget
                Dim target = If(selectedAlternativeTarget, "").Trim()
                If target.Length = 0 AndAlso conflict IsNot Nothing AndAlso conflict.AlternativeTargets IsNot Nothing AndAlso conflict.AlternativeTargets.Count > 0 Then
                    target = conflict.AlternativeTargets(0)
                End If
                If target.Length = 0 Then
                    result.Cancelled = True
                    result.Message = "No free alternative target is available."
                Else
                    result.SelectedAlternativeTarget = target
                    result.ShouldProceed = True
                    If result.UpdatedAction IsNot Nothing Then
                        ApplyAlternativeTargetToAction(result.UpdatedAction, target)
                    End If
                    result.Message = $"Switched target to '{target}'."
                End If
            Case Else
                result.Cancelled = True
                result.Message = "Launch cancelled."
        End Select

        Return result
    End Function

    Public Async Function WaitForAvailabilityAsync(
        action As LauncherAction,
        cancellationToken As CancellationToken,
        Optional pollIntervalMs As Integer = 1000,
        Optional timeoutSeconds As Integer = 900) As Task(Of LauncherConflictInfo)

        If action Is Nothing Then Return New LauncherConflictInfo()
        Dim delayMs = Math.Max(100, pollIntervalMs)
        Dim deadlineUtc = DateTimeOffset.UtcNow.AddSeconds(Math.Max(1, timeoutSeconds))

        While True
            cancellationToken.ThrowIfCancellationRequested()
            Dim conflict = Await Task.Run(Function() InspectConflict(action), cancellationToken).ConfigureAwait(False)
            If Not conflict.HasConflict Then Return conflict
            If DateTimeOffset.UtcNow >= deadlineUtc Then
                conflict.Message = $"Timed out after {timeoutSeconds} s waiting for resource slot: {conflict.Message}"
                Return conflict
            End If
            Await Task.Delay(delayMs, cancellationToken).ConfigureAwait(False)
        End While
    End Function

    Public Sub Dispose() Implements IDisposable.Dispose
        If _disposed Then Return
        _disposed = True
        If _shutdownHookRegistered Then
            RemoveHandler AppDomain.CurrentDomain.ProcessExit, AddressOf OnProcessExit
            RemoveHandler Application.ApplicationExit, AddressOf OnApplicationExit
        End If
        CleanupAllManualTokens()
    End Sub

    Private Function EvaluateConflictCore(
        repoKey As String,
        resourceNeed As LauncherResourceNeed,
        targetDevice As String,
        caps As LauncherResourceCaps,
        leases As List(Of LauncherDeviceLeaseEntry)) As LauncherConflictInfo

        Dim info As New LauncherConflictInfo With {
            .ResourceNeed = resourceNeed,
            .RepoKey = repoKey
        }
        If resourceNeed = LauncherResourceNeed.None Then Return info

        Dim holders As New List(Of String)()

        If resourceNeed = LauncherResourceNeed.Build OrElse resourceNeed = LauncherResourceNeed.Emulator Then
            Dim buildTokens = ReadLiveTokens("build")
            Dim sameProjectBuilds = buildTokens.Where(Function(t) repoKey.Length > 0 AndAlso String.Equals(t.Repo, repoKey, StringComparison.OrdinalIgnoreCase)).ToList()
            Dim activeManualSameProject = False
            SyncLock _localLock
                For Each h In _activeManualHandles.Values
                    If h IsNot Nothing AndAlso Not h.IsReleased AndAlso
                       (h.ResourceNeed = LauncherResourceNeed.Build OrElse h.ResourceNeed = LauncherResourceNeed.Emulator) AndAlso
                       repoKey.Length > 0 AndAlso String.Equals(h.RepoKey, repoKey, StringComparison.OrdinalIgnoreCase) Then
                        activeManualSameProject = True
                        Exit For
                    End If
                Next
            End SyncLock

            Dim buildCount = buildTokens.Count
            info.ActiveCount = buildCount
            info.CapacityLimit = caps.BuildCap

            For Each bt In buildTokens
                holders.Add(FormatTokenHolder(bt))
            Next

            If sameProjectBuilds.Count > 0 OrElse activeManualSameProject Then
                info.HasConflict = True
                info.IsSameProjectCollision = True
                info.SuggestedResolution = LauncherConflictResolution.WaitAutomatically
                info.HolderIds = holders
                info.HolderSummary = String.Join(", ", holders)
                info.Message = $"Another build is already running for '{repoKey}' ({buildCount}/{caps.BuildCap} build slots in use). Wait for it to finish or cancel."
                Return info
            End If

            If buildCount >= caps.BuildCap Then
                info.HasConflict = True
                info.IsCapacityReached = True
                info.SuggestedResolution = LauncherConflictResolution.WaitAutomatically
                info.HolderIds = holders
                info.HolderSummary = String.Join(", ", holders)
                info.Message = $"All {caps.BuildCap} shared build slots are currently busy ({buildCount}/{caps.BuildCap}). Wait for a slot to free up or cancel."
                Return info
            End If
        End If

        If resourceNeed = LauncherResourceNeed.Emulator Then
            Dim emuTokens = ReadLiveTokens("emulator")
            Dim emuLeases = leases.Where(Function(l) l IsNot Nothing AndAlso IsEmulatorLeaseKey(l.Id)).ToList()
            Dim activeCount = Math.Max(emuTokens.Count, emuLeases.Count)
            info.ActiveCount = activeCount
            info.CapacityLimit = caps.EmulatorCap

            Dim targetLease = If(targetDevice.Length > 0,
                                 leases.FirstOrDefault(Function(l) l IsNot Nothing AndAlso String.Equals(l.Id, targetDevice, StringComparison.OrdinalIgnoreCase)),
                                 Nothing)

            For Each et In emuTokens
                holders.Add(FormatTokenHolder(et))
            Next
            For Each el In emuLeases
                Dim label = $"{el.Id} ({el.Project})"
                If Not holders.Contains(label, StringComparer.OrdinalIgnoreCase) Then holders.Add(label)
            Next

            If targetLease IsNot Nothing OrElse activeCount >= caps.EmulatorCap Then
                info.HasConflict = True
                info.IsCapacityReached = (activeCount >= caps.EmulatorCap)
                info.AlternativeTargets = GetFreeAlternativeTargets(LauncherResourceNeed.Emulator, targetDevice, leases)
                info.SuggestedResolution = If(info.AlternativeTargets.Count > 0,
                                              LauncherConflictResolution.PickAlternativeTarget,
                                              LauncherConflictResolution.WaitAutomatically)
                info.HolderIds = holders
                info.HolderSummary = String.Join(", ", holders)
                If targetLease IsNot Nothing Then
                    info.Message = $"Target '{targetDevice}' is leased by {targetLease.Project} ({targetLease.Reason}). Pick a free target, wait, or cancel."
                Else
                    info.Message = $"Emulator capacity is busy ({activeCount}/{caps.EmulatorCap}). Pick a free target, wait, or cancel."
                End If
                Return info
            End If
        End If

        If resourceNeed = LauncherResourceNeed.Stage Then
            Dim stageTokens = ReadLiveTokens("stage")
            Dim stageLeases = leases.Where(Function(l) l IsNot Nothing AndAlso caps.StageKeys.Contains(l.Id, StringComparer.OrdinalIgnoreCase)).ToList()
            Dim activeCount = Math.Max(stageTokens.Count, stageLeases.Count)
            info.ActiveCount = activeCount
            info.CapacityLimit = caps.StageCap

            For Each st In stageTokens
                holders.Add(FormatTokenHolder(st))
            Next
            For Each sl In stageLeases
                Dim label = $"{sl.Id} ({sl.Project})"
                If Not holders.Contains(label, StringComparer.OrdinalIgnoreCase) Then holders.Add(label)
            Next

            If caps.StageCap <= 0 Then
                info.HasConflict = True
                info.IsCapacityReached = True
                info.SuggestedResolution = LauncherConflictResolution.Cancel
                info.Message = "No Windows stages are configured in stage.json."
                Return info
            End If

            Dim configuredStages = ReadConfiguredStages(EffectivePortfolioRoot(), _options.StageConfigPath)
            Dim targetStage = If(targetDevice.Length > 0,
                                 configuredStages.FirstOrDefault(Function(s) String.Equals(s.Name, targetDevice, StringComparison.OrdinalIgnoreCase) OrElse String.Equals(s.Ssh, targetDevice, StringComparison.OrdinalIgnoreCase) OrElse String.Equals(s.LeaseKey, targetDevice, StringComparison.OrdinalIgnoreCase)),
                                 Nothing)
            Dim targetLease = If(targetStage IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(targetStage.LeaseKey),
                                 stageLeases.FirstOrDefault(Function(l) String.Equals(l.Id, targetStage.LeaseKey, StringComparison.OrdinalIgnoreCase)),
                                 Nothing)

            If targetLease IsNot Nothing OrElse activeCount >= caps.StageCap Then
                info.HasConflict = True
                info.IsCapacityReached = (activeCount >= caps.StageCap)
                info.AlternativeTargets = GetFreeAlternativeTargets(LauncherResourceNeed.Stage, targetDevice, leases)
                info.SuggestedResolution = If(info.AlternativeTargets.Count > 0,
                                              LauncherConflictResolution.PickAlternativeTarget,
                                              LauncherConflictResolution.WaitAutomatically)
                info.HolderIds = holders
                info.HolderSummary = String.Join(", ", holders)
                If targetLease IsNot Nothing Then
                    info.Message = $"Stage '{targetDevice}' is currently leased by {targetLease.Project}. Pick a free stage, wait, or cancel."
                Else
                    info.Message = $"All {caps.StageCap} Windows stage(s) are busy ({activeCount}/{caps.StageCap}). Wait or cancel."
                End If
                Return info
            End If
        End If

        Return info
    End Function

    Private Function GetConnectedOnlineAdbTargets() As List(Of String)
        If _options.AdbTargetsProvider IsNot Nothing Then
            Try
                Dim custom = _options.AdbTargetsProvider.Invoke()
                Return If(custom IsNot Nothing, custom, New List(Of String)())
            Catch
                Return New List(Of String)()
            End Try
        End If

        Dim devices As New List(Of String)()
        Try
            Dim psi As New ProcessStartInfo With {
                .FileName = "adb",
                .UseShellExecute = False,
                .CreateNoWindow = True,
                .RedirectStandardOutput = True,
                .RedirectStandardError = True,
                .StandardOutputEncoding = Encoding.UTF8,
                .StandardErrorEncoding = Encoding.UTF8
            }
            psi.ArgumentList.Add("devices")
            psi.ArgumentList.Add("-l")
            Using proc = Process.Start(psi)
                If proc Is Nothing Then Return devices
                Dim outTask = proc.StandardOutput.ReadToEndAsync()
                Dim timeoutMs = Math.Max(500, _options.AdbProbeTimeoutMs)
                If Not proc.WaitForExit(timeoutMs) Then
                    Try
                        proc.Kill(entireProcessTree:=True)
                    Catch
                    End Try
                    Return devices
                End If
                If proc.ExitCode <> 0 Then Return devices
                Dim stdout = outTask.GetAwaiter().GetResult()
                Return ParseAdbDevicesOutput(stdout)
            End Using
        Catch
            Return devices
        End Try
    End Function

    Public Shared Function ParseAdbDevicesOutput(stdout As String) As List(Of String)
        Dim result As New List(Of String)()
        If String.IsNullOrWhiteSpace(stdout) Then Return result
        Dim lines = stdout.Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
        For Each rawLine In lines
            Dim line = rawLine.Trim()
            If line.Length = 0 OrElse line.StartsWith("List of devices", StringComparison.OrdinalIgnoreCase) Then Continue For
            If line.StartsWith("*", StringComparison.Ordinal) Then Continue For
            Dim parts = Regex.Split(line, "\s+")
            If parts.Length >= 2 AndAlso String.Equals(parts(1), "device", StringComparison.OrdinalIgnoreCase) Then
                result.Add(parts(0))
            End If
        Next
        Return result
    End Function

    Private Shared Sub ApplyAlternativeTargetToAction(action As LauncherAction, target As String)
        action.TargetDevice = target
        Dim quotedTarget = If(target.Contains(" "c), $"""{target}""", target)
        If action.ResourceNeed = LauncherResourceNeed.Stage Then
            If StageArgRegex.IsMatch(If(action.Arguments, "")) Then
                action.Arguments = StageArgRegex.Replace(action.Arguments, $" -Stage {quotedTarget}").Trim()
            Else
                action.Arguments = (If(action.Arguments, "").Trim() & $" -Stage {quotedTarget}").Trim()
            End If
            If StageArgRegex.IsMatch(If(action.CommandLine, "")) Then
                action.CommandLine = StageArgRegex.Replace(action.CommandLine, $" -Stage {quotedTarget}").Trim()
            Else
                action.CommandLine = (If(action.CommandLine, "").Trim() & $" -Stage {quotedTarget}").Trim()
            End If
        ElseIf action.ResourceNeed = LauncherResourceNeed.Emulator Then
            If SerialArgRegex.IsMatch(If(action.Arguments, "")) Then
                action.Arguments = SerialArgRegex.Replace(action.Arguments, $" -Serial {quotedTarget}").Trim()
            Else
                action.Arguments = (If(action.Arguments, "").Trim() & $" -Serial {quotedTarget}").Trim()
            End If
            If SerialArgRegex.IsMatch(If(action.CommandLine, "")) Then
                action.CommandLine = SerialArgRegex.Replace(action.CommandLine, $" -Serial {quotedTarget}").Trim()
            Else
                action.CommandLine = (If(action.CommandLine, "").Trim() & $" -Serial {quotedTarget}").Trim()
            End If
        End If
    End Sub

    Private Shared Sub ExecuteWithStateMutex(portfolioRoot As String, timeoutMs As Integer, body As Action)
        Dim mutexName = ComputeStateMutexName(portfolioRoot)
        Dim waitMs = Math.Max(500, timeoutMs)
        Using mutex As New Mutex(False, mutexName)
            Dim held = False
            Try
                Try
                    held = mutex.WaitOne(waitMs)
                Catch ex As AbandonedMutexException
                    held = True
                End Try
                If Not held Then Return
                body()
            Finally
                If held Then
                    Try
                        mutex.ReleaseMutex()
                    Catch
                    End Try
                End If
            End Try
        End Using
    End Sub

    Private Shared Sub StripAgentSessionEnvironment(psi As ProcessStartInfo)
        Dim keysToRemove = psi.Environment.Keys.Where(Function(k)
                                                          If String.IsNullOrWhiteSpace(k) Then Return False
                                                          For Each exact In AgentEnvExact
                                                              If String.Equals(k, exact, StringComparison.OrdinalIgnoreCase) Then Return True
                                                          Next
                                                          For Each prefix In AgentEnvPrefixes
                                                              If k.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) Then Return True
                                                          Next
                                                          Return False
                                                      End Function).ToList()
        For Each k In keysToRemove
            psi.Environment.Remove(k)
        Next
    End Sub

    Private Shared Function FormatTokenHolder(tok As LauncherResourceTokenRecord) As String
        Dim origin = If(tok.IsManual, "manual", If(Not String.IsNullOrWhiteSpace(tok.Pass), tok.Pass, "robot"))
        Dim idText = If(Not String.IsNullOrWhiteSpace(tok.Id), tok.Id, "run")
        Return $"{tok.Repo}/{idText} ({origin})"
    End Function

    Private Shared Function ReadTokenRecordSafe(filePath As String, fallbackToken As String) As LauncherResourceTokenRecord
        Dim raw = ReadAllTextSharedSafe(filePath)
        If String.IsNullOrWhiteSpace(raw) Then Return Nothing
        Try
            Using doc = JsonDocument.Parse(raw)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then Return Nothing
                Dim r = doc.RootElement
                Dim idVal = ReadStringProp(r, "id")
                Dim rec As New LauncherResourceTokenRecord With {
                    .Token = If(Not String.IsNullOrWhiteSpace(ReadStringProp(r, "token")), ReadStringProp(r, "token"), fallbackToken),
                    .Repo = ReadStringProp(r, "repo"),
                    .Id = idVal,
                    .Pid = ReadIntProp(r, "pid"),
                    .ProcStart = ReadStringProp(r, "procStart"),
                    .Pass = ReadStringProp(r, "pass"),
                    .At = ReadStringProp(r, "at"),
                    .FilePath = filePath,
                    .IsManual = idVal.StartsWith(ManualIdPrefix, StringComparison.OrdinalIgnoreCase) OrElse
                                String.Equals(ReadStringProp(r, "pass"), "pqshell-manual", StringComparison.OrdinalIgnoreCase)
                }
                Return rec
            End Using
        Catch
            Return Nothing
        End Try
    End Function

    Private Shared Function ParseStageElement(el As JsonElement, defaultRoot As String) As LauncherStageEntry
        If el.ValueKind <> JsonValueKind.Object Then Return Nothing
        Dim ssh = ReadStringProp(el, "ssh")
        Dim name = ReadStringProp(el, "name")
        Dim leaseKey = ReadStringProp(el, "leaseKey")
        If ssh.Length = 0 AndAlso name.Length = 0 AndAlso leaseKey.Length = 0 Then Return Nothing
        Dim root = ReadStringProp(el, "root")
        Return New LauncherStageEntry With {
            .Name = If(name.Length > 0, name, ssh),
            .Ssh = ssh,
            .LeaseKey = leaseKey,
            .Vm = ReadStringProp(el, "vm"),
            .Root = If(root.Length > 0, root, defaultRoot)
        }
    End Function

    Private Shared Function ParseOneLeaseElement(el As JsonElement) As LauncherDeviceLeaseEntry
        If el.ValueKind <> JsonValueKind.Object Then Return Nothing
        Dim idVal = ReadStringProp(el, "id")
        If idVal.Length = 0 Then Return Nothing
        Dim lastSeen As Double? = Nothing
        Dim lsEl As JsonElement
        If el.TryGetProperty("lastSeenMinutes", lsEl) AndAlso lsEl.ValueKind = JsonValueKind.Number Then
            Dim parsedNum As Double
            If lsEl.TryGetDouble(parsedNum) Then lastSeen = parsedNum
        End If
        Dim age = 0.0
        Dim ageEl As JsonElement
        If el.TryGetProperty("ageMinutes", ageEl) AndAlso ageEl.ValueKind = JsonValueKind.Number Then
            ageEl.TryGetDouble(age)
        End If
        Return New LauncherDeviceLeaseEntry With {
            .Id = idVal,
            .Project = ReadStringProp(el, "project"),
            .SessionId = ReadStringProp(el, "sessionId"),
            .Holder = ReadStringProp(el, "holder"),
            .Reason = ReadStringProp(el, "reason"),
            .Liveness = ReadStringProp(el, "liveness"),
            .AgeMinutes = age,
            .LastSeenMinutes = lastSeen
        }
    End Function

    Private Shared Function ReadStringProp(el As JsonElement, propName As String) As String
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return ""
        If v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), "").Trim()
        Return ""
    End Function

    Private Shared Function ReadIntProp(el As JsonElement, propName As String) As Integer
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return 0
        Dim n As Integer
        If v.ValueKind = JsonValueKind.Number AndAlso v.TryGetInt32(n) Then Return n
        Return 0
    End Function

    Private Shared Function ReadPositiveIntProp(el As JsonElement, propName As String) As Integer?
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return Nothing
        Dim n As Integer
        If v.ValueKind = JsonValueKind.Number AndAlso v.TryGetInt32(n) AndAlso n > 0 Then Return n
        Return Nothing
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

    Private Function EffectivePortfolioRoot() As String
        Return ResolvePortfolioRootValue(_options.PortfolioRoot)
    End Function

    Private Function EffectiveHarnessRoot() As String
        Return LauncherDiscoveryService.ResolveHarnessRoot(_options.HarnessRoot)
    End Function

    Private Shared Function ResolvePortfolioRootValue(overrideRoot As String) As String
        Return If(String.IsNullOrWhiteSpace(overrideRoot), PortfolioState.PortfolioRoot, overrideRoot.Trim())
    End Function

    Private Sub OnProcessExit(sender As Object, e As EventArgs)
        CleanupAllManualTokens()
    End Sub

    Private Sub OnApplicationExit(sender As Object, e As EventArgs)
        CleanupAllManualTokens()
    End Sub
End Class
