Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>
''' Result of probing one required CLI executable or project wrapper script off the UI thread.
''' </summary>
Public Class LauncherToolProbeResult
    Public Property ToolName As String = ""
    Public Property Available As Boolean = False
    Public Property ResolvedPath As String = ""
    Public Property TimedOut As Boolean = False
    Public Property Diagnostic As String = ""
    Public Property ProbedAtUtc As DateTimeOffset = DateTimeOffset.UtcNow

    Public Function Clone() As LauncherToolProbeResult
        Return New LauncherToolProbeResult With {
            .ToolName = If(ToolName, ""),
            .Available = Available,
            .ResolvedPath = If(ResolvedPath, ""),
            .TimedOut = TimedOut,
            .Diagnostic = If(Diagnostic, ""),
            .ProbedAtUtc = ProbedAtUtc
        }
    End Function
End Class

''' <summary>
''' Configurable paths, timeouts, cache TTL, and injectable probes for LauncherPrerequisiteService.
''' </summary>
Public Class LauncherPrerequisiteOptions
    Public Property PortfolioRoot As String = ""
    Public Property StageConfigPath As String = ""
    Public Property DeliveryRootOverride As String = ""
    Public Property ProbeTimeoutMs As Integer = 2500
    Public Property CacheTtlSeconds As Integer = 45
    Public Property ToolProbeOverride As Func(Of String, String, LauncherToolProbeResult) = Nothing
    Public Property AdbDevicesOverride As Func(Of List(Of String)) = Nothing
    Public Property NowUtcProvider As Func(Of DateTimeOffset) = Nothing

    Public Function Clone() As LauncherPrerequisiteOptions
        Return New LauncherPrerequisiteOptions With {
            .PortfolioRoot = If(PortfolioRoot, ""),
            .StageConfigPath = If(StageConfigPath, ""),
            .DeliveryRootOverride = If(DeliveryRootOverride, ""),
            .ProbeTimeoutMs = ProbeTimeoutMs,
            .CacheTtlSeconds = CacheTtlSeconds,
            .ToolProbeOverride = ToolProbeOverride,
            .AdbDevicesOverride = AdbDevicesOverride,
            .NowUtcProvider = NowUtcProvider
        }
    End Function
End Class

''' <summary>
''' Off-UI-thread preflight probe with bounded timeouts and TTL caching.
''' Checks required scripts, CLI/SDK tools (pwsh, dotnet, adb, gradlew.bat, node/npm, python),
''' connected Android devices/emulators, configured Windows stages in stage.json, and delivery folder
''' availability. Returns plain-language explanations naming what is missing and how to resolve it.
''' </summary>
Public NotInheritable Class LauncherPrerequisiteService
    Private Shared ReadOnly CacheLock As New Object()
    Private Shared ReadOnly ToolCache As New Dictionary(Of String, LauncherToolProbeResult)(StringComparer.OrdinalIgnoreCase)
    Private Shared _cachedDevices As List(Of String) = Nothing
    Private Shared _devicesCachedAtUtc As DateTimeOffset = DateTimeOffset.MinValue

    Private Shared ReadOnly FileArgRegex As New Regex(
        "(?i)(?:^|\s)-File\s+(?:""([^""]+)""|'([^']+)'|(\S+))",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly DeviceListActionRegex As New Regex(
        "(?i)(?:-Verb\s+devices\b|\badb\s+devices\b)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Sub New()
    End Sub

    Public Shared Sub ClearCache()
        SyncLock CacheLock
            ToolCache.Clear()
            _cachedDevices = Nothing
            _devicesCachedAtUtc = DateTimeOffset.MinValue
        End SyncLock
    End Sub

    Public Shared Function ResolveDeliveryRoot(Optional options As LauncherPrerequisiteOptions = Nothing) As String
        If options IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(options.DeliveryRootOverride) Then
            Return options.DeliveryRootOverride.Trim()
        End If
        Dim envRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT")
        If Not String.IsNullOrWhiteSpace(envRoot) Then
            Return envRoot.Trim()
        End If
        Return Path.Combine("C:\", "GD", "tc", "SZA", "_APP")
    End Function

    Public Shared Async Function EvaluateAsync(
        action As LauncherAction,
        Optional options As LauncherPrerequisiteOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of LauncherPrerequisiteStatus)

        If action Is Nothing Then
            Return LauncherPrerequisiteStatus.Missing("", New String() {"action"}, "No launcher action was selected.", "Choose a command or preset and try again.")
        End If
        Dim actionCopy = action.Clone()
        Dim opts = If(options IsNot Nothing, options.Clone(), New LauncherPrerequisiteOptions())
        Return Await Task.Run(Function() EvaluateCore(actionCopy, opts, forceRefresh, cancellationToken), cancellationToken).ConfigureAwait(False)
    End Function

    Public Shared Async Function EvaluateAllAsync(
        actions As IEnumerable(Of LauncherAction),
        Optional options As LauncherPrerequisiteOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of Dictionary(Of String, LauncherPrerequisiteStatus))

        Dim results As New Dictionary(Of String, LauncherPrerequisiteStatus)(StringComparer.OrdinalIgnoreCase)
        If actions Is Nothing Then Return results
        Dim list = actions.Where(Function(a) a IsNot Nothing).Select(Function(a) a.Clone()).ToList()
        If list.Count = 0 Then Return results

        Dim opts = If(options IsNot Nothing, options.Clone(), New LauncherPrerequisiteOptions())
        Dim tasks = list.Select(Function(act) Task.Run(Function() EvaluateCore(act, opts, forceRefresh, cancellationToken), cancellationToken)).ToList()
        Dim statuses = Await Task.WhenAll(tasks).ConfigureAwait(False)
        For Each st In statuses
            If st IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(st.ActionId) Then
                results(st.ActionId) = st
            End If
        Next
        Return results
    End Function

    Public Shared Async Function ProbeToolAsync(
        toolName As String,
        Optional workingDirectory As String = "",
        Optional options As LauncherPrerequisiteOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of LauncherToolProbeResult)

        Dim opts = If(options IsNot Nothing, options.Clone(), New LauncherPrerequisiteOptions())
        Return Await Task.Run(Function() ProbeToolCore(toolName, workingDirectory, opts, forceRefresh, cancellationToken), cancellationToken).ConfigureAwait(False)
    End Function

    Public Shared Async Function ProbeConnectedAndroidDevicesAsync(
        Optional options As LauncherPrerequisiteOptions = Nothing,
        Optional forceRefresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of List(Of String))

        Dim opts = If(options IsNot Nothing, options.Clone(), New LauncherPrerequisiteOptions())
        Return Await Task.Run(Function() ProbeConnectedAndroidDevicesCore(opts, forceRefresh, cancellationToken), cancellationToken).ConfigureAwait(False)
    End Function

    Public Shared Function IsDeviceListingOnlyAction(action As LauncherAction) As Boolean
        If action Is Nothing Then Return False
        If String.Equals(action.Id, "harness:android-devices", StringComparison.OrdinalIgnoreCase) Then Return True
        Return DeviceListActionRegex.IsMatch(If(action.CommandLine, ""))
    End Function

    Public Shared Function CollectRequiredTools(action As LauncherAction) As List(Of String)
        Dim tools As New List(Of String)()
        If action Is Nothing Then Return tools
        If action.RequiredTools IsNot Nothing Then
            For Each t In action.RequiredTools
                If Not String.IsNullOrWhiteSpace(t) AndAlso Not tools.Contains(t.Trim(), StringComparer.OrdinalIgnoreCase) Then
                    tools.Add(t.Trim())
                End If
            Next
        End If

        Dim cmd = If(action.CommandLine, "").Trim().ToLowerInvariant()
        If cmd.Contains("pwsh") OrElse cmd.Contains(".ps1") Then AddUniqueTool(tools, "pwsh")
        If cmd.Contains("dotnet") Then AddUniqueTool(tools, "dotnet")
        If cmd.Contains("adb ") OrElse cmd.StartsWith("adb", StringComparison.Ordinal) OrElse cmd.Contains("android-device") Then AddUniqueTool(tools, "adb")
        If cmd.Contains("gradlew.bat") Then
            AddUniqueTool(tools, "gradlew.bat")
        ElseIf cmd.Contains("gradlew") Then
            AddUniqueTool(tools, "gradlew")
        End If
        If cmd.Contains("npm ") OrElse cmd.StartsWith("npm", StringComparison.Ordinal) OrElse cmd.Contains("npx ") Then
            AddUniqueTool(tools, "node")
            AddUniqueTool(tools, "npm")
        ElseIf cmd.Contains("node ") OrElse cmd.StartsWith("node", StringComparison.Ordinal) Then
            AddUniqueTool(tools, "node")
        End If
        If cmd.StartsWith("python ", StringComparison.Ordinal) OrElse cmd.Contains(" python ") OrElse cmd.EndsWith(".py", StringComparison.Ordinal) Then
            AddUniqueTool(tools, "python")
        End If
        Return tools
    End Function

    Public Shared Function GetPlainLanguageResolutionHint(missingKey As String) As String
        Dim key = If(missingKey, "").Trim().ToLowerInvariant()
        Select Case key
            Case "pwsh"
                Return "Install PowerShell 7 (pwsh.exe) or add it to PATH."
            Case "dotnet"
                Return "Install the .NET SDK (dotnet) or add it to PATH."
            Case "adb"
                Return "Install Android SDK Platform-Tools and add platform-tools (adb) to PATH, or set ANDROID_HOME."
            Case "gradlew.bat", "gradlew"
                Return "Restore the Gradle wrapper (gradlew.bat / gradlew) in the project root folder."
            Case "node", "npm"
                Return "Install Node.js LTS (includes node and npm) or add it to PATH."
            Case "python"
                Return "Install Python 3 or add python.exe to PATH."
            Case "android-device"
                Return "Connect a phone or watch with USB debugging enabled, or start an Android emulator first."
            Case "windows-stage"
                Return "Configure a Windows stage machine in stage.json under the portfolio folder."
            Case "delivery-folder"
                Return "Create the delivery folder or set SZA_DELIVERY_ROOT to an existing reachable folder."
            Case Else
                If key.StartsWith("script:", StringComparison.Ordinal) Then
                    Return "Check that the script exists in the repository and has not been moved or renamed."
                End If
                If key.StartsWith("workdir:", StringComparison.Ordinal) Then
                    Return "Check the project folder path or custom preset working directory."
                End If
                If key.StartsWith("stage:", StringComparison.Ordinal) Then
                    Return "Check the stage name in stage.json or pick another configured stage."
                End If
                Return $"Install or restore '{missingKey}' and try again."
        End Select
    End Function

    Private Shared Function EvaluateCore(
        action As LauncherAction,
        options As LauncherPrerequisiteOptions,
        forceRefresh As Boolean,
        cancellationToken As CancellationToken) As LauncherPrerequisiteStatus

        Dim missing As New List(Of String)()
        Dim hints As New List(Of String)()
        Dim addMissing As Action(Of String, String) = Sub(item As String, hint As String)
                                                           If Not missing.Contains(item, StringComparer.OrdinalIgnoreCase) Then
                                                               missing.Add(item)
                                                           End If
                                                           If Not String.IsNullOrWhiteSpace(hint) AndAlso Not hints.Contains(hint, StringComparer.OrdinalIgnoreCase) Then
                                                               hints.Add(hint.Trim())
                                                           End If
                                                       End Sub

        Dim workDir = If(action.WorkingDirectory, "").Trim()

        ' 1. Working directory and required script file presence.
        If workDir.Length > 0 AndAlso Not Directory.Exists(workDir) Then
            addMissing($"Working folder missing: {workDir}", GetPlainLanguageResolutionHint("workdir:" & workDir))
        End If

        If Not String.IsNullOrWhiteSpace(action.ScriptFilePath) Then
            Dim scriptPath = ResolveCandidatePath(action.ScriptFilePath.Trim(), workDir)
            If Not File.Exists(scriptPath) Then
                addMissing($"Script not found: {Path.GetFileName(scriptPath)}", GetPlainLanguageResolutionHint("script:" & scriptPath))
            End If
        End If

        Dim fileArgMatch = FileArgRegex.Match(If(action.CommandLine, ""))
        If fileArgMatch.Success Then
            Dim rawArgPath = If(fileArgMatch.Groups(1).Success,
                                fileArgMatch.Groups(1).Value,
                                If(fileArgMatch.Groups(2).Success, fileArgMatch.Groups(2).Value, fileArgMatch.Groups(3).Value))
            Dim resolvedArgPath = ResolveCandidatePath(rawArgPath, workDir)
            If Not String.IsNullOrWhiteSpace(resolvedArgPath) AndAlso Not File.Exists(resolvedArgPath) Then
                addMissing($"Script not found: {rawArgPath}", GetPlainLanguageResolutionHint("script:" & rawArgPath))
            End If
        End If

        ' 2. Required CLI/SDK availability (pwsh, dotnet, adb, gradlew.bat, node/npm, python).
        Dim requiredTools = CollectRequiredTools(action)
        Dim adbAvailable = False
        For Each tool In requiredTools
            cancellationToken.ThrowIfCancellationRequested()
            Dim probe = ProbeToolCore(tool, workDir, options, forceRefresh, cancellationToken)
            If String.Equals(tool, "adb", StringComparison.OrdinalIgnoreCase) Then
                adbAvailable = probe.Available
            End If
            If Not probe.Available Then
                Dim label = If(probe.TimedOut, $"{tool} check timed out", $"{tool} is not available")
                addMissing(label, GetPlainLanguageResolutionHint(tool))
            End If
        Next

        ' 3. Connected Android device/emulator presence (skip pure device-listing actions).
        Dim needsAndroidTarget = (action.Category = LauncherCategory.AndroidInstallLaunch OrElse action.ResourceNeed = LauncherResourceNeed.Emulator) AndAlso
                                 Not IsDeviceListingOnlyAction(action)
        If needsAndroidTarget Then
            If Not requiredTools.Contains("adb", StringComparer.OrdinalIgnoreCase) Then
                adbAvailable = ProbeToolCore("adb", workDir, options, forceRefresh, cancellationToken).Available
            End If
            If adbAvailable Then
                Dim devices = ProbeConnectedAndroidDevicesCore(options, forceRefresh, cancellationToken)
                If devices.Count = 0 Then
                    addMissing("No Android device or emulator connected", GetPlainLanguageResolutionHint("android-device"))
                End If
            End If
        End If

        ' 4. Configured Windows stages in stage.json.
        Dim needsStage = (action.Category = LauncherCategory.WindowsStage OrElse action.ResourceNeed = LauncherResourceNeed.Stage)
        If needsStage Then
            Dim stages = LauncherResourceCoordinator.ReadConfiguredStages(options.PortfolioRoot, options.StageConfigPath)
            If stages.Count = 0 Then
                addMissing("No Windows stages configured in stage.json", GetPlainLanguageResolutionHint("windows-stage"))
            ElseIf Not String.IsNullOrWhiteSpace(action.TargetDevice) Then
                Dim target = action.TargetDevice.Trim()
                Dim matched = stages.Any(Function(s) String.Equals(s.Name, target, StringComparison.OrdinalIgnoreCase) OrElse
                                                     String.Equals(s.Ssh, target, StringComparison.OrdinalIgnoreCase) OrElse
                                                     String.Equals(s.LeaseKey, target, StringComparison.OrdinalIgnoreCase))
                If Not matched Then
                    addMissing($"Stage '{target}' is not configured in stage.json", GetPlainLanguageResolutionHint("stage:" & target))
                End If
            End If
        End If

        ' 5. Delivery folder availability for Deliver to Phone / build-deliver actions.
        Dim needsDelivery = (action.Category = LauncherCategory.DeliverToPhone OrElse
                             String.Equals(action.SourceKind, "harness-deliver", StringComparison.OrdinalIgnoreCase) OrElse
                             If(action.CommandLine, "").IndexOf("build-deliver", StringComparison.OrdinalIgnoreCase) >= 0)
        If needsDelivery Then
            Dim deliveryRoot = ResolveDeliveryRoot(options)
            If String.IsNullOrWhiteSpace(deliveryRoot) OrElse Not Directory.Exists(deliveryRoot) Then
                addMissing($"Delivery folder missing: {deliveryRoot}", GetPlainLanguageResolutionHint("delivery-folder"))
            End If
        End If

        If missing.Count = 0 Then
            Return LauncherPrerequisiteStatus.Ready(action.Id, "All required scripts, tools, and targets are ready.")
        End If

        Dim summary = $"Missing: {String.Join("; ", missing)}."
        Dim combinedHint = String.Join(" ", hints)
        Dim status = LauncherPrerequisiteStatus.Missing(action.Id, missing, summary, combinedHint)
        status.CheckedAtUtc = GetNowUtc(options).UtcDateTime.ToString("O", CultureInfo.InvariantCulture)
        Return status
    End Function

    Private Shared Function ProbeToolCore(
        toolName As String,
        workingDirectory As String,
        options As LauncherPrerequisiteOptions,
        forceRefresh As Boolean,
        cancellationToken As CancellationToken) As LauncherToolProbeResult

        Dim cleanTool = If(toolName, "").Trim()
        Dim nowUtc = GetNowUtc(options)
        If cleanTool.Length = 0 Then
            Return New LauncherToolProbeResult With {.ToolName = "", .Available = False, .Diagnostic = "Tool name is empty.", .ProbedAtUtc = nowUtc}
        End If

        If options IsNot Nothing AndAlso options.ToolProbeOverride IsNot Nothing Then
            Try
                Dim custom = options.ToolProbeOverride(cleanTool, If(workingDirectory, ""))
                If custom IsNot Nothing Then Return custom.Clone()
            Catch ex As Exception
                Return New LauncherToolProbeResult With {
                    .ToolName = cleanTool,
                    .Available = False,
                    .Diagnostic = $"Could not check '{cleanTool}': {ex.Message}",
                    .ProbedAtUtc = nowUtc
                }
            End Try
        End If

        Dim isProjectLocal = String.Equals(cleanTool, "gradlew.bat", StringComparison.OrdinalIgnoreCase) OrElse
                             String.Equals(cleanTool, "gradlew", StringComparison.OrdinalIgnoreCase)
        If isProjectLocal Then
            Dim localPath = If(Not String.IsNullOrWhiteSpace(workingDirectory), Path.Combine(workingDirectory.Trim(), cleanTool), cleanTool)
            Dim exists = File.Exists(localPath)
            Return New LauncherToolProbeResult With {
                .ToolName = cleanTool,
                .Available = exists,
                .ResolvedPath = If(exists, Path.GetFullPath(localPath), ""),
                .Diagnostic = If(exists, $"Found at {localPath}", GetPlainLanguageResolutionHint(cleanTool)),
                .ProbedAtUtc = nowUtc
            }
        End If

        Dim ttlSeconds = If(options IsNot Nothing, Math.Max(0, options.CacheTtlSeconds), 45)
        If Not forceRefresh AndAlso ttlSeconds > 0 Then
            SyncLock CacheLock
                Dim cached As LauncherToolProbeResult = Nothing
                If ToolCache.TryGetValue(cleanTool, cached) AndAlso cached IsNot Nothing Then
                    If (nowUtc - cached.ProbedAtUtc).TotalSeconds < ttlSeconds Then
                        Return cached.Clone()
                    End If
                End If
            End SyncLock
        End If

        Dim result As New LauncherToolProbeResult With {
            .ToolName = cleanTool,
            .Available = False,
            .ProbedAtUtc = nowUtc
        }

        Try
            If String.Equals(cleanTool, "pwsh", StringComparison.OrdinalIgnoreCase) Then
                Dim resolvedPwsh = PqCli.PwshExePath
                If Not String.IsNullOrWhiteSpace(resolvedPwsh) AndAlso File.Exists(resolvedPwsh) Then
                    result.Available = True
                    result.ResolvedPath = resolvedPwsh
                    result.Diagnostic = $"Found at {resolvedPwsh}"
                    StoreToolCache(cleanTool, result)
                    Return result.Clone()
                End If
            End If

            Dim hit = FindToolOnPathOrKnownDirs(cleanTool)
            If Not String.IsNullOrEmpty(hit) Then
                result.Available = True
                result.ResolvedPath = hit
                result.Diagnostic = $"Found at {hit}"
                StoreToolCache(cleanTool, result)
                Return result.Clone()
            End If

            Dim timeoutMs = If(options IsNot Nothing, Math.Max(500, options.ProbeTimeoutMs), 2500)
            Dim timedOut = False
            Dim whereHit = RunWhereFallback(cleanTool, timeoutMs, cancellationToken, timedOut)
            result.TimedOut = timedOut
            If Not String.IsNullOrEmpty(whereHit) Then
                result.Available = True
                result.ResolvedPath = whereHit
                result.Diagnostic = $"Found at {whereHit}"
            ElseIf timedOut Then
                result.Diagnostic = $"Checking for '{cleanTool}' timed out after {timeoutMs} ms."
            Else
                result.Diagnostic = GetPlainLanguageResolutionHint(cleanTool)
            End If
        Catch ex As OperationCanceledException
            result.TimedOut = True
            result.Diagnostic = $"Checking for '{cleanTool}' was cancelled."
        Catch ex As Exception
            result.Diagnostic = $"Could not check '{cleanTool}': {ex.Message}"
        End Try

        StoreToolCache(cleanTool, result)
        Return result.Clone()
    End Function

    Private Shared Function ProbeConnectedAndroidDevicesCore(
        options As LauncherPrerequisiteOptions,
        forceRefresh As Boolean,
        cancellationToken As CancellationToken) As List(Of String)

        Dim nowUtc = GetNowUtc(options)
        If options IsNot Nothing AndAlso options.AdbDevicesOverride IsNot Nothing Then
            Try
                Dim custom = options.AdbDevicesOverride.Invoke()
                Return If(custom IsNot Nothing, New List(Of String)(custom), New List(Of String)())
            Catch
                Return New List(Of String)()
            End Try
        End If

        Dim ttlSeconds = If(options IsNot Nothing, Math.Max(0, options.CacheTtlSeconds), 45)
        If Not forceRefresh AndAlso ttlSeconds > 0 Then
            SyncLock CacheLock
                If _cachedDevices IsNot Nothing AndAlso (nowUtc - _devicesCachedAtUtc).TotalSeconds < ttlSeconds Then
                    Return New List(Of String)(_cachedDevices)
                End If
            End SyncLock
        End If

        Dim timeoutMs = If(options IsNot Nothing, Math.Max(500, options.ProbeTimeoutMs), 2500)
        Dim found As New List(Of String)()
        Try
            cancellationToken.ThrowIfCancellationRequested()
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
                If proc IsNot Nothing Then
                    Dim outTask = proc.StandardOutput.ReadToEndAsync()
                    If proc.WaitForExit(timeoutMs) Then
                        If proc.ExitCode = 0 Then
                            found = LauncherResourceCoordinator.ParseAdbDevicesOutput(outTask.GetAwaiter().GetResult())
                        End If
                    Else
                        Try
                            proc.Kill(entireProcessTree:=True)
                        Catch
                        End Try
                    End If
                End If
            End Using
        Catch
            ' Leave empty list so plain-language hint is returned.
        End Try

        SyncLock CacheLock
            _cachedDevices = New List(Of String)(found)
            _devicesCachedAtUtc = nowUtc
        End SyncLock

        Return found
    End Function

    Private Shared Function FindToolOnPathOrKnownDirs(toolName As String) As String
        Dim dirs As New List(Of String)()
        Dim pathEnv = Environment.GetEnvironmentVariable("PATH")
        If Not String.IsNullOrWhiteSpace(pathEnv) Then
            For Each entry In pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
                Dim clean = entry.Trim().Trim(""""c)
                If clean.Length > 0 Then dirs.Add(clean)
            Next
        End If

        Dim programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
        Dim localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
        If Not String.IsNullOrWhiteSpace(programFiles) Then
            dirs.Add(Path.Combine(programFiles, "PowerShell", "7"))
            dirs.Add(Path.Combine(programFiles, "dotnet"))
            dirs.Add(Path.Combine(programFiles, "nodejs"))
        End If

        Dim androidHome = Environment.GetEnvironmentVariable("ANDROID_HOME")
        If Not String.IsNullOrWhiteSpace(androidHome) Then
            dirs.Add(Path.Combine(androidHome.Trim(), "platform-tools"))
        End If
        Dim androidSdkRoot = Environment.GetEnvironmentVariable("ANDROID_SDK_ROOT")
        If Not String.IsNullOrWhiteSpace(androidSdkRoot) Then
            dirs.Add(Path.Combine(androidSdkRoot.Trim(), "platform-tools"))
        End If
        If Not String.IsNullOrWhiteSpace(localAppData) Then
            dirs.Add(Path.Combine(localAppData, "Android", "Sdk", "platform-tools"))
            dirs.Add(Path.Combine(localAppData, "Programs", "Python"))
        End If

        Dim exts = GetSearchExtensions(toolName)
        For Each dirPath In dirs.Distinct(StringComparer.OrdinalIgnoreCase)
            Try
                If Not Directory.Exists(dirPath) Then Continue For
                For Each ext In exts
                    Dim candidate = Path.Combine(dirPath, toolName & ext)
                    If File.Exists(candidate) Then Return candidate
                Next
            Catch
            End Try
        Next
        Return ""
    End Function

    Private Shared Function GetSearchExtensions(toolName As String) As String()
        If Path.HasExtension(toolName) Then Return New String() {""}
        Dim list As New List(Of String) From {""}
        Dim pathExt = Environment.GetEnvironmentVariable("PATHEXT")
        If Not String.IsNullOrWhiteSpace(pathExt) Then
            For Each raw In pathExt.Split(";"c, StringSplitOptions.RemoveEmptyEntries)
                Dim ext = raw.Trim()
                If ext.Length > 0 AndAlso Not list.Contains(ext, StringComparer.OrdinalIgnoreCase) Then
                    list.Add(ext)
                End If
            Next
        Else
            list.AddRange({".exe", ".cmd", ".bat"})
        End If
        Return list.ToArray()
    End Function

    Private Shared Function RunWhereFallback(
        toolName As String,
        timeoutMs As Integer,
        cancellationToken As CancellationToken,
        ByRef timedOut As Boolean) As String

        timedOut = False
        Try
            cancellationToken.ThrowIfCancellationRequested()
            Dim psi As New ProcessStartInfo With {
                .FileName = "where.exe",
                .UseShellExecute = False,
                .CreateNoWindow = True,
                .RedirectStandardOutput = True,
                .RedirectStandardError = True,
                .StandardOutputEncoding = Encoding.UTF8,
                .StandardErrorEncoding = Encoding.UTF8
            }
            psi.ArgumentList.Add(toolName)
            Using proc = Process.Start(psi)
                If proc Is Nothing Then Return ""
                Dim outTask = proc.StandardOutput.ReadToEndAsync()
                If Not proc.WaitForExit(timeoutMs) Then
                    timedOut = True
                    Try
                        proc.Kill(entireProcessTree:=True)
                    Catch
                    End Try
                    Return ""
                End If
                If proc.ExitCode <> 0 Then Return ""
                Dim lines = outTask.GetAwaiter().GetResult().Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                For Each line In lines
                    Dim trimmed = line.Trim()
                    If trimmed.Length > 0 AndAlso File.Exists(trimmed) Then Return trimmed
                Next
            End Using
        Catch ex As OperationCanceledException
            timedOut = True
        Catch
        End Try
        Return ""
    End Function

    Private Shared Sub StoreToolCache(toolName As String, result As LauncherToolProbeResult)
        SyncLock CacheLock
            ToolCache(toolName) = result.Clone()
        End SyncLock
    End Sub

    Private Shared Function ResolveCandidatePath(rawPath As String, workingDirectory As String) As String
        If String.IsNullOrWhiteSpace(rawPath) Then Return ""
        Dim trimmed = rawPath.Trim()
        If Path.IsPathRooted(trimmed) OrElse String.IsNullOrWhiteSpace(workingDirectory) Then
            Return trimmed
        End If
        Try
            Return Path.GetFullPath(Path.Combine(workingDirectory.Trim(), trimmed))
        Catch
            Return trimmed
        End Try
    End Function

    Private Shared Sub AddUniqueTool(tools As List(Of String), toolName As String)
        If Not tools.Contains(toolName, StringComparer.OrdinalIgnoreCase) Then
            tools.Add(toolName)
        End If
    End Sub

    Private Shared Function GetNowUtc(options As LauncherPrerequisiteOptions) As DateTimeOffset
        If options IsNot Nothing AndAlso options.NowUtcProvider IsNot Nothing Then
            Return options.NowUtcProvider.Invoke().ToUniversalTime()
        End If
        Return DateTimeOffset.UtcNow
    End Function
End Class
