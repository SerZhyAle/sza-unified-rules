Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Runtime.InteropServices
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>
''' Lightweight FileDO CLI wrapper for PQShell with capability probing, telemetry logging,
''' friction diagnostics, and native .NET fallbacks for machines without FileDO.
''' Mirrors the contract of tools/harness/lib/filedo-cli.ps1.
''' </summary>
Public NotInheritable Class FileDoCli
    Private NotInheritable Class ProbeCache
        Public Property Exe As String = ""
        Public Property Ops As HashSet(Of String) = New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Public Property NoHistOps As HashSet(Of String) = New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Public Property Options As Dictionary(Of String, HashSet(Of String)) = New Dictionary(Of String, HashSet(Of String))(StringComparer.OrdinalIgnoreCase)
    End Class

    Private NotInheritable Class JsonCallResult
        Public Property Available As Boolean
        Public Property Ok As Boolean
        Public Property ExitCode As Integer = -1
        Public Property Json As JsonDocument
        Public Property Raw As String = ""
        Public Property Friction As String = ""
    End Class

    Private Shared ReadOnly ProbeLock As New Object()
    Private Shared ReadOnly StatLock As New Object()
    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)

    Private Shared _probed As Boolean
    Private Shared _cache As ProbeCache
    Private Shared _fallbackReason As String = ""

    Private Const ScManagerConnect As UInteger = &H1UI
    Private Const ServiceQueryStatus As UInteger = &H4UI
    Private Const ServiceRunning As UInteger = &H4UI

    <StructLayout(LayoutKind.Sequential)>
    Private Structure ServiceStatus
        Public dwServiceType As UInteger
        Public dwCurrentState As UInteger
        Public dwControlsAccepted As UInteger
        Public dwWin32ExitCode As UInteger
        Public dwServiceSpecificExitCode As UInteger
        Public dwCheckPoint As UInteger
        Public dwWaitHint As UInteger
    End Structure

    <DllImport("advapi32.dll", CharSet:=CharSet.Unicode, SetLastError:=True)>
    Private Shared Function OpenSCManagerW(machineName As String, databaseName As String, desiredAccess As UInteger) As IntPtr
    End Function

    <DllImport("advapi32.dll", CharSet:=CharSet.Unicode, SetLastError:=True)>
    Private Shared Function OpenServiceW(scManager As IntPtr, serviceName As String, desiredAccess As UInteger) As IntPtr
    End Function

    <DllImport("advapi32.dll", SetLastError:=True)>
    Private Shared Function QueryServiceStatus(service As IntPtr, ByRef status As ServiceStatus) As Boolean
    End Function

    <DllImport("advapi32.dll", SetLastError:=True)>
    Private Shared Function CloseServiceHandle(scObject As IntPtr) As Boolean
    End Function

    Public Shared Sub ResetCache()
        SyncLock ProbeLock
            _probed = False
            _cache = Nothing
            _fallbackReason = ""
        End SyncLock
    End Sub

    Private Shared Function IsDisabled() As Boolean
        Return String.Equals(Environment.GetEnvironmentVariable("FILEDO_CLI_DISABLE"), "1", StringComparison.Ordinal)
    End Function

    Public Shared Function IsServiceRunning() As Boolean
        If String.Equals(Environment.GetEnvironmentVariable("FILEDO_CLI_NO_SERVICE"), "1", StringComparison.Ordinal) Then
            Return False
        End If
        Dim scm As IntPtr = IntPtr.Zero
        Dim svc As IntPtr = IntPtr.Zero
        Try
            scm = OpenSCManagerW(Nothing, Nothing, ScManagerConnect)
            If scm = IntPtr.Zero Then Return False
            svc = OpenServiceW(scm, "filedoserv", ServiceQueryStatus)
            If svc = IntPtr.Zero Then Return False
            Dim status As ServiceStatus
            If Not QueryServiceStatus(svc, status) Then Return False
            Return status.dwCurrentState = ServiceRunning
        Catch
            Return False
        Finally
            If svc <> IntPtr.Zero Then CloseServiceHandle(svc)
            If scm <> IntPtr.Zero Then CloseServiceHandle(scm)
        End Try
    End Function

    Private Shared Function GetFallbackReason(defaultReason As String) As String
        If IsDisabled() Then Return "disabled"
        SyncLock ProbeLock
            If Not String.IsNullOrEmpty(_fallbackReason) Then Return _fallbackReason
        End SyncLock
        Return defaultReason
    End Function

    Private Shared Function ResolveStatsLogPath() As String
        Dim overridePath = Environment.GetEnvironmentVariable("FILEDO_CLI_STATS_LOG")
        If Not String.IsNullOrWhiteSpace(overridePath) Then
            Dim trimmed = overridePath.Trim()
            If trimmed.Equals("0", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.Equals("off", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.Equals("none", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.Equals("false", StringComparison.OrdinalIgnoreCase) Then
                Return ""
            End If
            Return trimmed
        End If
        Dim pqRoot = PortfolioState.PortfolioRoot
        If String.IsNullOrWhiteSpace(pqRoot) OrElse Not Directory.Exists(pqRoot) Then Return ""
        Return Path.Combine(pqRoot, "filedo-stats.jsonl")
    End Function

    Private Shared Function ResolveStatsRepoName() As String
        Dim projectRoot = Environment.GetEnvironmentVariable("SZA_PROJECT_ROOT")
        If Not String.IsNullOrWhiteSpace(projectRoot) Then
            Try
                Return Path.GetFileName(projectRoot.TrimEnd("\"c, "/"c))
            Catch
            End Try
        End If
        Return "pqshell"
    End Function

    Private Shared Sub WriteStatRecord(stepName As String, operation As String, way As String, ms As Double, exitCode As Integer, reason As String)
        Try
            Dim logPath = ResolveStatsLogPath()
            If String.IsNullOrWhiteSpace(logPath) Then Return
            If Not String.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("FILEDO_CLI_STATS_LOG")) Then
                Dim dir = Path.GetDirectoryName(logPath)
                If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                    Directory.CreateDirectory(dir)
                End If
            End If

            Dim line As String
            Using msBuf As New MemoryStream()
                Using w As New Utf8JsonWriter(msBuf)
                    w.WriteStartObject()
                    w.WriteString("timestampUtc", DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture))
                    w.WriteString("step", stepName)
                    w.WriteString("operation", operation)
                    w.WriteString("way", way)
                    w.WriteNumber("ms", Math.Round(Math.Max(0.0, ms), 2))
                    w.WriteNumber("exitCode", exitCode)
                    w.WriteString("reason", If(reason, ""))
                    w.WriteString("repo", ResolveStatsRepoName())
                    w.WriteNumber("pid", Environment.ProcessId)
                    w.WriteEndObject()
                End Using
                line = Utf8NoBom.GetString(msBuf.ToArray()) & Environment.NewLine
            End Using

            SyncLock StatLock
                For attempt = 0 To 1
                    Try
                        File.AppendAllText(logPath, line, Utf8NoBom)
                        Exit For
                    Catch ex As IOException
                        If attempt = 0 Then Thread.Sleep(15)
                    End Try
                Next
            End SyncLock
        Catch
            ' Never turn telemetry failures into caller errors.
        End Try
    End Sub

    Private Shared Sub WriteFrictionRecord(operation As String, arguments As IEnumerable(Of String), exitCode As Integer, friction As String, rawTail As String)
        Debug.WriteLine($"[filedo-cli] {friction}")
        Dim logPath = Environment.GetEnvironmentVariable("FILEDO_CLI_FRICTION_LOG")
        If String.IsNullOrWhiteSpace(logPath) Then Return
        Try
            Dim dir = Path.GetDirectoryName(logPath)
            If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                Directory.CreateDirectory(dir)
            End If
            Dim tail = If(rawTail Is Nothing, "", If(rawTail.Length > 600, rawTail.Substring(rawTail.Length - 600), rawTail))
            Dim line As String
            Using msBuf As New MemoryStream()
                Using w As New Utf8JsonWriter(msBuf)
                    w.WriteStartObject()
                    w.WriteString("timestampUtc", DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture))
                    w.WriteString("operation", operation)
                    w.WriteStartArray("arguments")
                    For Each a In arguments
                        w.WriteStringValue(a)
                    Next
                    w.WriteEndArray()
                    w.WriteNumber("exitCode", exitCode)
                    w.WriteString("friction", friction)
                    w.WriteString("fixHint", $"Inspect 'filedo {operation}' failure (exit {exitCode}) and file a FileDO ticket if unexpected.")
                    w.WriteString("outputTail", tail)
                    w.WriteEndObject()
                End Using
                line = Utf8NoBom.GetString(msBuf.ToArray()) & Environment.NewLine
            End Using
            SyncLock StatLock
                File.AppendAllText(logPath, line, Utf8NoBom)
            End SyncLock
        Catch
        End Try
    End Sub

    Private Shared Function FindFileDoOnPath() As String
        Dim names = {"filedo.exe", "filedo.com", "filedo.cmd", "filedo.bat"}
        Dim pathEnv = Environment.GetEnvironmentVariable("PATH")
        If String.IsNullOrEmpty(pathEnv) Then Return Nothing
        For Each rawDir In pathEnv.Split(Path.PathSeparator)
            Dim dir = rawDir.Trim().Trim(""""c)
            If String.IsNullOrEmpty(dir) Then Continue For
            Dim trimmed = dir.TrimEnd("\"c, "/"c)
            For Each name In names
                Try
                    Dim candidate = trimmed & Path.DirectorySeparatorChar & name
                    If File.Exists(candidate) Then Return candidate
                Catch
                End Try
            Next
        Next
        Return Nothing
    End Function

    Private Shared Function RunRaw(exe As String, arguments As IList(Of String), stdinBytes As Byte()) As (ExitCode As Integer, StdOut As String, StdErr As String)
        Dim psi As New ProcessStartInfo With {
            .FileName = exe,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .RedirectStandardInput = (stdinBytes IsNot Nothing),
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .StandardOutputEncoding = Utf8NoBom,
            .StandardErrorEncoding = Utf8NoBom
        }
        For Each a In arguments
            psi.ArgumentList.Add(a)
        Next
        Using proc = Process.Start(psi)
            If proc Is Nothing Then
                Throw New IOException($"Failed to start '{exe}'.")
            End If
            If stdinBytes IsNot Nothing Then
                If stdinBytes.Length > 0 Then
                    proc.StandardInput.BaseStream.Write(stdinBytes, 0, stdinBytes.Length)
                    proc.StandardInput.BaseStream.Flush()
                End If
                proc.StandardInput.Close()
            End If
            Dim outTask = proc.StandardOutput.ReadToEndAsync()
            Dim errTask = proc.StandardError.ReadToEndAsync()
            proc.WaitForExit()
            Return (proc.ExitCode, outTask.GetAwaiter().GetResult(), errTask.GetAwaiter().GetResult())
        End Using
    End Function

    Private Shared Function ResolveCli() As ProbeCache
        If IsDisabled() Then Return Nothing
        SyncLock ProbeLock
            If _probed Then Return _cache
            _probed = True
            _cache = Nothing
            _fallbackReason = ""

            Dim sw = Stopwatch.StartNew()
            Dim candidates As New List(Of String)()
            Dim envExe = Environment.GetEnvironmentVariable("FILEDO_CLI_EXE")
            If Not String.IsNullOrWhiteSpace(envExe) Then candidates.Add(envExe)
            Dim onPath = FindFileDoOnPath()
            If Not String.IsNullOrEmpty(onPath) Then candidates.Add(onPath)
            Dim deliveryRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT")
            If Not String.IsNullOrWhiteSpace(deliveryRoot) Then candidates.Add(Path.Combine(deliveryRoot, "filedo.exe"))

            Dim exe As String = Nothing
            For Each c In candidates
                Try
                    If Not String.IsNullOrEmpty(c) AndAlso File.Exists(c) Then
                        exe = c
                        Exit For
                    End If
                Catch
                End Try
            Next

            If String.IsNullOrEmpty(exe) Then
                sw.Stop()
                _fallbackReason = "exe-missing"
                WriteStatRecord("probe", "commands", "fallback", sw.Elapsed.TotalMilliseconds, -1, "exe-missing")
                Return Nothing
            End If

            Try
                ' Prefer the compact command manifest; older FileDO builds refuse --compact with exit 10.
                Dim probeArgs = New String() {"commands", "--compact", "--json"}
                Dim run = RunRaw(exe, probeArgs, Nothing)
                If run.ExitCode = 10 Then
                    probeArgs = New String() {"commands", "--json"}
                    run = RunRaw(exe, probeArgs, Nothing)
                End If
                Dim text = If(run.StdOut, "").Trim()
                If run.ExitCode <> 0 OrElse text.Length = 0 Then
                    sw.Stop()
                    _fallbackReason = "probe-failed"
                    WriteFrictionRecord("commands", probeArgs, run.ExitCode, $"friction on 'commands --json': exit={run.ExitCode}", text & run.StdErr)
                    WriteStatRecord("probe", "commands", "fallback", sw.Elapsed.TotalMilliseconds, run.ExitCode, "probe-failed")
                    Return Nothing
                End If

                Dim cache As New ProbeCache With {.Exe = exe}
                Using doc = JsonDocument.Parse(text)
                    Dim root = doc.RootElement
                    Dim families As JsonElement
                    If root.ValueKind = JsonValueKind.Object AndAlso root.TryGetProperty("families", families) AndAlso families.ValueKind = JsonValueKind.Array Then
                        For Each fam In families.EnumerateArray()
                            Dim opsEl As JsonElement
                            If fam.ValueKind <> JsonValueKind.Object OrElse Not fam.TryGetProperty("operations", opsEl) OrElse opsEl.ValueKind <> JsonValueKind.Array Then Continue For
                            For Each op In opsEl.EnumerateArray()
                                Dim nameEl As JsonElement
                                If op.ValueKind <> JsonValueKind.Object OrElse Not op.TryGetProperty("name", nameEl) OrElse nameEl.ValueKind <> JsonValueKind.String Then Continue For
                                Dim opName = nameEl.GetString()
                                If String.IsNullOrEmpty(opName) Then Continue For
                                cache.Ops.Add(opName)
                                Dim optsEl As JsonElement
                                If op.TryGetProperty("options", optsEl) AndAlso optsEl.ValueKind = JsonValueKind.Array Then
                                    Dim optSet As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
                                    For Each optVal In optsEl.EnumerateArray()
                                        If optVal.ValueKind = JsonValueKind.String Then
                                            Dim s = optVal.GetString()
                                            If Not String.IsNullOrEmpty(s) Then optSet.Add(s)
                                        End If
                                    Next
                                    cache.Options(opName) = optSet
                                    If optSet.Contains("nohist") Then cache.NoHistOps.Add(opName)
                                End If
                            Next
                        Next
                    End If
                    Dim cmdsEl As JsonElement
                    If root.ValueKind = JsonValueKind.Object AndAlso root.TryGetProperty("commands", cmdsEl) AndAlso cmdsEl.ValueKind = JsonValueKind.Array Then
                        For Each cmd In cmdsEl.EnumerateArray()
                            Dim nameEl As JsonElement
                            If cmd.ValueKind = JsonValueKind.Object AndAlso cmd.TryGetProperty("name", nameEl) AndAlso nameEl.ValueKind = JsonValueKind.String Then
                                Dim cmdName = nameEl.GetString()
                                If Not String.IsNullOrEmpty(cmdName) Then cache.Ops.Add(cmdName)
                            End If
                        Next
                    End If
                End Using

                sw.Stop()
                _cache = cache
                WriteStatRecord("probe", "commands", "filedo", sw.Elapsed.TotalMilliseconds, 0, "")
                Return _cache
            Catch ex As Exception
                sw.Stop()
                _fallbackReason = "probe-error"
                WriteFrictionRecord("commands", New String() {"commands", "--json"}, -1, $"friction probing '{exe} commands --json': {ex.Message}", ex.Message)
                WriteStatRecord("probe", "commands", "fallback", sw.Elapsed.TotalMilliseconds, -1, "probe-error")
                Return Nothing
            End Try
        End SyncLock
    End Function

    Private Shared Function HasOption(cache As ProbeCache, operation As String, optName As String) As Boolean
        Dim optSet As HashSet(Of String) = Nothing
        If cache Is Nothing OrElse Not cache.Options.TryGetValue(operation, optSet) Then Return False
        Return optSet.Contains(optName)
    End Function

    Private Shared Function LastJsonLine(stdout As String, stderr As String) As String
        For Each chunk In {stdout, stderr}
            If String.IsNullOrEmpty(chunk) Then Continue For
            Dim lines = chunk.Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
            For i = lines.Length - 1 To 0 Step -1
                Dim t = lines(i).Trim()
                If t.StartsWith("{"c) Then Return t
            Next
        Next
        Dim combined = (If(stdout, "") & vbLf & If(stderr, "")).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
        For i = combined.Length - 1 To 0 Step -1
            Dim t = combined(i).Trim()
            If t.Length > 0 Then Return t
        Next
        Return ""
    End Function

    Private Shared Function InvokeJson(cache As ProbeCache, operation As String, arguments As IList(Of String), allowExitCodes As Integer(), Optional stdinBytes As Byte() = Nothing) As JsonCallResult
        Dim result As New JsonCallResult()
        If cache Is Nothing OrElse Not cache.Ops.Contains(operation) Then
            result.Available = False
            Return result
        End If

        Dim argv As New List(Of String)(arguments)
        If cache.NoHistOps.Contains(operation) AndAlso Not argv.Contains("nohist", StringComparer.OrdinalIgnoreCase) Then
            argv.Add("nohist")
        End If
        If Not argv.Contains("--json", StringComparer.OrdinalIgnoreCase) Then
            argv.Add("--json")
        End If

        result.Available = True
        Dim run = RunRaw(cache.Exe, argv, stdinBytes)
        result.ExitCode = run.ExitCode
        result.Raw = (If(run.StdOut, "") & If(run.StdErr, "")).Trim()
        Dim lastLine = LastJsonLine(run.StdOut, run.StdErr)

        Dim parsed As JsonDocument = Nothing
        Dim parseErr = ""
        If lastLine.StartsWith("{"c) Then
            Try
                parsed = JsonDocument.Parse(lastLine)
            Catch ex As Exception
                parseErr = ex.Message
            End Try
        ElseIf lastLine.Length > 0 Then
            parseErr = $"non-JSON output: {lastLine}"
        Else
            parseErr = "empty output"
        End If

        Dim friction = ""
        If parseErr.Length > 0 Then
            friction = $"JSON parse friction on '{operation}' (exit {run.ExitCode}): {parseErr}"
        Else
            Dim jsonExitEl As JsonElement
            Dim jsonExit As Integer
            If parsed.RootElement.ValueKind = JsonValueKind.Object AndAlso
               parsed.RootElement.TryGetProperty("exitCode", jsonExitEl) AndAlso
               jsonExitEl.TryGetInt32(jsonExit) AndAlso
               jsonExit <> run.ExitCode Then
                friction = $"ExitCode mismatch on '{operation}': process={run.ExitCode} json={jsonExit}"
            ElseIf Array.IndexOf(allowExitCodes, run.ExitCode) < 0 Then
                Dim msg = lastLine
                Dim msgEl As JsonElement
                If parsed.RootElement.ValueKind = JsonValueKind.Object AndAlso
                   parsed.RootElement.TryGetProperty("message", msgEl) AndAlso
                   msgEl.ValueKind = JsonValueKind.String Then
                    msg = msgEl.GetString()
                End If
                friction = $"Command '{operation}' exited {run.ExitCode}: {msg}"
            End If
        End If

        If friction.Length > 0 Then
            result.Friction = friction
            WriteFrictionRecord(operation, argv, run.ExitCode, friction, result.Raw)
        End If

        result.Json = parsed
        result.Ok = (Array.IndexOf(allowExitCodes, run.ExitCode) >= 0) AndAlso (parsed IsNot Nothing)
        Return result
    End Function

    Private Shared Function GetStrProp(el As JsonElement, propName As String, Optional defaultValue As String = "") As String
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return defaultValue
        If v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), defaultValue)
        Return defaultValue
    End Function

    Private Shared Function GetBoolProp(el As JsonElement, propName As String) As Boolean
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return False
        Return v.ValueKind = JsonValueKind.True
    End Function

    Private Shared Function GetIntProp(el As JsonElement, propName As String) As Integer
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return 0
        Dim n As Integer
        If v.TryGetInt32(n) Then Return n
        Return 0
    End Function

    ' Mirrors ConvertFrom-FileDoReadTextData: reconstruct exact CRLF/LF text or signal native fallback.
    Private Shared Function TryRebuildExactText(data As JsonElement, ByRef rebuilt As String, ByRef fallbackReason As String) As Boolean
        rebuilt = ""
        fallbackReason = ""

        Dim encName = ""
        Dim encEl As JsonElement
        If data.TryGetProperty("encoding", encEl) AndAlso encEl.ValueKind = JsonValueKind.Object Then
            encName = GetStrProp(encEl, "name").ToLowerInvariant()
        End If
        If encName.Length > 0 AndAlso encName <> "utf-8" AndAlso encName <> "ascii" Then
            fallbackReason = "encoding-fallback"
            Return False
        End If
        If GetBoolProp(data, "hasBroken") Then
            fallbackReason = "utf8-broken"
            Return False
        End If
        If GetBoolProp(data, "mixed") Then
            fallbackReason = "eol-mixed"
            Return False
        End If

        Dim le = GetStrProp(data, "lineEndings", "none").ToLowerInvariant()
        Dim trail = GetStrProp(data, "trailingNewline", "none").ToLowerInvariant()
        If (le <> "lf" AndAlso le <> "crlf" AndAlso le <> "none") OrElse
           (trail <> "lf" AndAlso trail <> "crlf" AndAlso trail <> "none") Then
            fallbackReason = "eol-cr"
            Return False
        End If

        Dim text = GetStrProp(data, "text")
        If le = "crlf" Then text = text.Replace(vbLf, vbCrLf)
        If trail = "crlf" Then
            text &= vbCrLf
        ElseIf trail = "lf" Then
            text &= vbLf
        End If
        rebuilt = text
        Return True
    End Function

    Public Shared Function ReadAllText(filePath As String) As String
        Dim full = Path.GetFullPath(filePath)
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            If cache IsNot Nothing AndAlso cache.Ops.Contains("read-text") Then
                way = "filedo"
                Dim hasOnly = HasOption(cache, "read-text", "--only")
                Dim hasKeepEol = HasOption(cache, "read-text", "--keep-eol")
                Dim useKeepEol = hasKeepEol AndAlso hasOnly
                Dim args As New List(Of String) From {"read-text", full}
                If hasOnly Then
                    args.Add("--only")
                    args.Add("text")
                End If
                If useKeepEol Then args.Add("--keep-eol")
                Try
                    Dim len = New FileInfo(full).Length
                    If len > 1048576L AndAlso len < (CLng(Integer.MaxValue) - 4096L) Then
                        args.Add("--max-bytes")
                        args.Add((len + 4096L).ToString(CultureInfo.InvariantCulture))
                    End If
                Catch
                End Try

                Dim res = InvokeJson(cache, "read-text", args, New Integer() {0, 10, 11})
                exitCode = res.ExitCode
                Using doc = res.Json
                    If res.ExitCode = 11 Then
                        Throw New FileNotFoundException($"File not found: '{filePath}'", full)
                    End If
                    Dim jsonReason = If(doc IsNot Nothing AndAlso doc.RootElement.ValueKind = JsonValueKind.Object, GetStrProp(doc.RootElement, "reason"), "")
                    If res.ExitCode = 10 AndAlso String.Equals(jsonReason, "binary-file", StringComparison.Ordinal) Then
                        way = "fallback"
                        reason = "binary-file"
                        exitCode = 0
                    Else
                        Dim dataEl As JsonElement
                        If Not res.Ok OrElse res.ExitCode <> 0 OrElse doc Is Nothing OrElse
                           doc.RootElement.ValueKind <> JsonValueKind.Object OrElse
                           Not doc.RootElement.TryGetProperty("data", dataEl) OrElse
                           dataEl.ValueKind <> JsonValueKind.Object OrElse
                           Not dataEl.TryGetProperty("text", Nothing) Then
                            Throw New IOException($"filedo read-text failed for '{filePath}' (exit {res.ExitCode}): {res.Friction}")
                        End If
                        If useKeepEol Then
                            Dim encName = ""
                            Dim encEl As JsonElement
                            If dataEl.TryGetProperty("encoding", encEl) AndAlso encEl.ValueKind = JsonValueKind.Object Then
                                encName = GetStrProp(encEl, "name").ToLowerInvariant()
                            End If
                            Dim hasBroken = GetBoolProp(dataEl, "hasBroken")
                            If Not hasBroken AndAlso (encName.Length = 0 OrElse encName = "utf-8" OrElse encName = "ascii") Then
                                Return GetStrProp(dataEl, "text")
                            End If
                            way = "fallback"
                            reason = If(hasBroken, "utf8-broken", "encoding-fallback")
                            exitCode = 0
                        Else
                            Dim rebuilt = ""
                            Dim rebuildReason = ""
                            If TryRebuildExactText(dataEl, rebuilt, rebuildReason) Then
                                Return rebuilt
                            End If
                            way = "fallback"
                            reason = rebuildReason
                            exitCode = 0
                        End If
                    End If
                End Using
            Else
                reason = GetFallbackReason("op-missing")
            End If

            Dim text = File.ReadAllText(full, Encoding.UTF8)
            exitCode = 0
            Return text
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            Throw
        Finally
            sw.Stop()
            WriteStatRecord("read-text-exact", "read-text", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Function

    Public Shared Sub WriteAllText(filePath As String, content As String, Optional replace As Boolean = True)
        Dim full = Path.GetFullPath(filePath)
        Dim safeContent = If(content, "")
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            If cache IsNot Nothing AndAlso cache.Ops.Contains("write-text") Then
                way = "filedo"
                Dim args As New List(Of String) From {"write-text", full, "--stdin"}
                If replace Then args.Add("--replace")
                Dim payload = Utf8NoBom.GetBytes(safeContent)
                Dim res = InvokeJson(cache, "write-text", args, New Integer() {0}, payload)
                exitCode = res.ExitCode
                Using doc = res.Json
                    If Not res.Ok OrElse res.ExitCode <> 0 Then
                        Throw New IOException($"filedo write-text failed for '{filePath}' (exit {res.ExitCode}): {res.Friction}")
                    End If
                End Using
                Return
            End If

            reason = GetFallbackReason("op-missing")
            File.WriteAllText(full, safeContent, Utf8NoBom)
            exitCode = 0
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            Throw
        Finally
            sw.Stop()
            WriteStatRecord("write-text", "write-text", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Sub

    Public Shared Sub CreateDirectory(dirPath As String, Optional permanent As Boolean = True)
        Dim full = Path.GetFullPath(dirPath)
        If Directory.Exists(full) Then Return
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            If cache IsNot Nothing AndAlso cache.Ops.Contains("mkdir") Then
                way = "filedo"
                Dim args As New List(Of String) From {"mkdir", full}
                If permanent AndAlso HasOption(cache, "mkdir", "--permanent") Then args.Add("--permanent")
                Dim res = InvokeJson(cache, "mkdir", args, New Integer() {0})
                exitCode = res.ExitCode
                Using doc = res.Json
                    If Not res.Ok OrElse res.ExitCode <> 0 Then
                        Throw New IOException($"filedo mkdir failed for '{dirPath}' (exit {res.ExitCode}): {res.Friction}")
                    End If
                End Using
                Return
            End If

            reason = GetFallbackReason("op-missing")
            Directory.CreateDirectory(full)
            exitCode = 0
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            Throw
        Finally
            sw.Stop()
            WriteStatRecord("mkdir", "mkdir", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Sub

    Public Shared Sub DeletePath(targetPath As String, Optional permanent As Boolean = True, Optional noUndo As Boolean = True, Optional ignoreErrors As Boolean = False)
        Dim full = Path.GetFullPath(targetPath)
        Dim isFile = File.Exists(full)
        Dim isDir = Directory.Exists(full)
        If Not isFile AndAlso Not isDir Then Return
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            If cache IsNot Nothing AndAlso cache.Ops.Contains("delete") Then
                way = "filedo"
                Dim args As New List(Of String) From {"delete", full, "--yes"}
                If permanent AndAlso HasOption(cache, "delete", "--permanent") Then args.Add("--permanent")
                If noUndo AndAlso HasOption(cache, "delete", "--no-undo") Then args.Add("--no-undo")
                Dim res = InvokeJson(cache, "delete", args, New Integer() {0, 11})
                exitCode = res.ExitCode
                Using doc = res.Json
                    If res.ExitCode = 11 Then Return
                    If Not res.Ok OrElse res.ExitCode <> 0 Then
                        If ignoreErrors Then Return
                        Throw New IOException($"filedo delete failed for '{targetPath}' (exit {res.ExitCode}): {res.Friction}")
                    End If
                End Using
                Return
            End If

            reason = GetFallbackReason("op-missing")
            If isDir Then
                Directory.Delete(full, recursive:=True)
            Else
                File.Delete(full)
            End If
            exitCode = 0
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            If Not ignoreErrors Then Throw
        Finally
            sw.Stop()
            WriteStatRecord("delete", "delete", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Sub

    Private Shared Function NormalizeDirPath(dirPath As String) As String
        Dim full = Path.GetFullPath(dirPath)
        Dim root = Path.GetPathRoot(full)
        If Not String.IsNullOrEmpty(root) AndAlso String.Equals(full, root, StringComparison.OrdinalIgnoreCase) Then
            Return full
        End If
        Return full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
    End Function

    Public Shared Function BatchKey(dirPath As String, Optional filter As String = "*") As String
        Dim normDir = NormalizeDirPath(dirPath)
        Dim pat = If(String.IsNullOrEmpty(filter), "*", filter)
        Return normDir & "|" & pat
    End Function

    Private Shared Function CompileFilterRegex(pattern As String) As Regex
        If String.IsNullOrEmpty(pattern) OrElse pattern = "*" Then Return Nothing
        Dim rx = "^" & Regex.Escape(pattern).Replace("\*", ".*").Replace("\?", ".") & "$"
        Return New Regex(rx, RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
    End Function

    Private Shared Function NativeListChildFiles(normDir As String, pattern As String) As String()
        If Not Directory.Exists(normDir) Then Return Array.Empty(Of String)()
        Return Directory.GetFiles(normDir, pattern)
    End Function

    ' Lists direct child files for many (directory, glob) requests in one `filedo list --items-from` call.
    ' Falls back to ListChildFiles per request on builds without --items-from, and per root to native
    ' Directory.GetFiles when a root is neither "listed" nor "missing" in data.roots.
    Public Shared Function ListChildFilesBatch(requests As IEnumerable(Of KeyValuePair(Of String, String))) As Dictionary(Of String, String())
        Dim output As New Dictionary(Of String, String())(StringComparer.OrdinalIgnoreCase)
        Dim uniqueDirs As New List(Of String)()
        Dim seenDirs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim uniquePatterns As New List(Of String)()
        Dim seenPatterns As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim items As New List(Of KeyValuePair(Of String, String))()
        Dim seenItems As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        If requests IsNot Nothing Then
            For Each req In requests
                If String.IsNullOrWhiteSpace(req.Key) Then Continue For
                Dim normDir As String
                Try
                    normDir = NormalizeDirPath(req.Key)
                Catch
                    Continue For
                End Try
                Dim pat = If(String.IsNullOrEmpty(req.Value), "*", req.Value)
                Dim key = normDir & "|" & pat
                If seenItems.Add(key) Then
                    items.Add(New KeyValuePair(Of String, String)(normDir, pat))
                End If
                If seenDirs.Add(normDir) Then uniqueDirs.Add(normDir)
                If seenPatterns.Add(pat) Then uniquePatterns.Add(pat)
            Next
        End If

        If items.Count = 0 Then Return output
        If uniqueDirs.Count = 1 Then
            For Each item In items
                output(item.Key & "|" & item.Value) = ListChildFiles(item.Key, item.Value)
            Next
            Return output
        End If

        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            Dim canWalk = cache IsNot Nothing AndAlso HasOption(cache, "list", "--exclude-hidden") AndAlso HasOption(cache, "list", "--links")
            If cache Is Nothing OrElse Not cache.Ops.Contains("list") Then
                reason = GetFallbackReason("op-missing")
            ElseIf Not canWalk AndAlso Not IsServiceRunning() Then
                reason = "no-service"
            ElseIf Not HasOption(cache, "list", "--items-from") Then
                sw.Stop()
                For Each item In items
                    output(item.Key & "|" & item.Value) = ListChildFiles(item.Key, item.Value)
                Next
                Return output
            Else
                Dim listFile = ""
                Try
                    listFile = Path.GetTempFileName()
                    File.WriteAllLines(listFile, uniqueDirs, Utf8NoBom)
                    Dim args As New List(Of String) From {"list", "--items-from", listFile, "--depth", "1"}
                    If String.Equals(Environment.GetEnvironmentVariable("FILEDO_CLI_NO_SERVICE"), "1", StringComparison.Ordinal) AndAlso HasOption(cache, "list", "--full-walk") Then
                        args.Add("--full-walk")
                    End If
                    If Not seenPatterns.Contains("*") Then
                        For Each pat In uniquePatterns
                            args.Add("--name")
                            args.Add(pat)
                        Next
                    End If
                    args.Add("--type")
                    args.Add("file")
                    Dim res = InvokeJson(cache, "list", args, New Integer() {0, 11})
                        exitCode = res.ExitCode
                        Using doc = res.Json
                            Dim dataEl As JsonElement
                            Dim rootsEl As JsonElement
                            Dim okPayload = res.Ok AndAlso doc IsNot Nothing AndAlso
                                            doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                                            doc.RootElement.TryGetProperty("data", dataEl) AndAlso
                                            dataEl.ValueKind = JsonValueKind.Object AndAlso
                                            Not GetBoolProp(dataEl, "truncated") AndAlso
                                            dataEl.TryGetProperty("roots", rootsEl) AndAlso
                                            rootsEl.ValueKind = JsonValueKind.Array
                            If okPayload Then
                                Dim rootStatus As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
                                For Each r In rootsEl.EnumerateArray()
                                    Dim rp = GetStrProp(r, "path")
                                    If rp.Length = 0 Then Continue For
                                    Try
                                        rootStatus(NormalizeDirPath(rp)) = GetStrProp(r, "status")
                                    Catch
                                    End Try
                                Next

                                Dim filesByRoot As New Dictionary(Of String, List(Of String))(StringComparer.OrdinalIgnoreCase)
                                Dim filesEl As JsonElement
                                If dataEl.TryGetProperty("files", filesEl) AndAlso filesEl.ValueKind = JsonValueKind.Array Then
                                    For Each entry In filesEl.EnumerateArray()
                                        Dim eRoot = GetStrProp(entry, "root")
                                        Dim rel = GetStrProp(entry, "path")
                                        If eRoot.Length = 0 OrElse rel.Length = 0 Then Continue For
                                        Dim normRoot As String
                                        Try
                                            normRoot = NormalizeDirPath(eRoot)
                                        Catch
                                            Continue For
                                        End Try
                                        Dim bucket As List(Of String) = Nothing
                                        If Not filesByRoot.TryGetValue(normRoot, bucket) Then
                                            bucket = New List(Of String)()
                                            filesByRoot(normRoot) = bucket
                                        End If
                                        bucket.Add(Path.GetFullPath(Path.Combine(normRoot, rel)))
                                    Next
                                End If

                                Dim regexCache As New Dictionary(Of String, Regex)(StringComparer.OrdinalIgnoreCase)
                                For Each pat In uniquePatterns
                                    regexCache(pat) = CompileFilterRegex(pat)
                                Next

                                way = "filedo"
                                For Each item In items
                                    Dim key = item.Key & "|" & item.Value
                                    Dim st As String = Nothing
                                    If rootStatus.TryGetValue(item.Key, st) Then
                                        If String.Equals(st, "missing", StringComparison.OrdinalIgnoreCase) Then
                                            output(key) = Array.Empty(Of String)()
                                            Continue For
                                        End If
                                        If String.Equals(st, "listed", StringComparison.OrdinalIgnoreCase) Then
                                            Dim bucket As List(Of String) = Nothing
                                            If Not filesByRoot.TryGetValue(item.Key, bucket) Then
                                                output(key) = Array.Empty(Of String)()
                                                Continue For
                                            End If
                                            Dim rx = regexCache(item.Value)
                                            If rx Is Nothing Then
                                                output(key) = bucket.ToArray()
                                            Else
                                                Dim matched As New List(Of String)()
                                                For Each f In bucket
                                                    If rx.IsMatch(Path.GetFileName(f)) Then matched.Add(f)
                                                Next
                                                output(key) = matched.ToArray()
                                            End If
                                            Continue For
                                        End If
                                    End If
                                    output(key) = NativeListChildFiles(item.Key, item.Value)
                                    reason = "partial-root-fallback"
                                Next
                                Return output
                            End If
                            reason = If(res.Ok, "partial-result", "filedo-failed")
                        End Using
                    Catch ex As Exception
                        reason = "error"
                        Debug.WriteLine($"[filedo-cli] batch list fell back to native: {ex.Message}")
                    Finally
                        If listFile.Length > 0 AndAlso File.Exists(listFile) Then
                            Try
                                File.Delete(listFile)
                            Catch
                            End Try
                        End If
                    End Try
            End If

            way = "fallback"
            exitCode = 0
            For Each item In items
                Dim key = item.Key & "|" & item.Value
                If Not output.ContainsKey(key) Then
                    output(key) = NativeListChildFiles(item.Key, item.Value)
                End If
            Next
            Return output
        Finally
            If sw.IsRunning Then
                sw.Stop()
                WriteStatRecord("list-files-batch", "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
            End If
        End Try
    End Function

    ' Mirrors Directory.GetFiles(dirPath, filter) including hidden files.
    ' Newer builds advertising --exclude-hidden/--links walk directly without needing filedoserv.
    Public Shared Function ListChildFiles(dirPath As String, Optional filter As String = "*") As String()
        Dim full = Path.GetFullPath(dirPath)
        If Not Directory.Exists(full) Then Return Array.Empty(Of String)()
        Dim pattern = If(String.IsNullOrEmpty(filter), "*", filter)
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim cache = ResolveCli()
            Dim canWalk = cache IsNot Nothing AndAlso HasOption(cache, "list", "--exclude-hidden") AndAlso HasOption(cache, "list", "--links")
            If cache Is Nothing OrElse Not cache.Ops.Contains("list") Then
                reason = GetFallbackReason("op-missing")
            ElseIf Not canWalk AndAlso Not IsServiceRunning() Then
                reason = "no-service"
            Else
                Try
                    Dim args As New List(Of String) From {"list", full, "--depth", "1"}
                    If String.Equals(Environment.GetEnvironmentVariable("FILEDO_CLI_NO_SERVICE"), "1", StringComparison.Ordinal) AndAlso HasOption(cache, "list", "--full-walk") Then
                        args.Add("--full-walk")
                    End If
                    If pattern <> "*" Then
                        args.Add("--name")
                        args.Add(pattern)
                    End If
                    args.Add("--type")
                    args.Add("file")
                    Dim res = InvokeJson(cache, "list", args, New Integer() {0, 11})
                    exitCode = res.ExitCode
                    Using doc = res.Json
                        If res.ExitCode = 11 Then
                            way = "filedo"
                            Return Array.Empty(Of String)()
                        End If
                        Dim dataEl As JsonElement
                        Dim numbersEl As JsonElement
                        Dim okPayload = res.Ok AndAlso res.ExitCode = 0 AndAlso doc IsNot Nothing AndAlso
                                        doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                                        doc.RootElement.TryGetProperty("data", dataEl) AndAlso
                                        dataEl.ValueKind = JsonValueKind.Object AndAlso
                                        Not GetBoolProp(dataEl, "truncated") AndAlso
                                        Not GetBoolProp(dataEl, "incomplete")
                        Dim unreadable = 0
                        If okPayload AndAlso doc.RootElement.TryGetProperty("numbers", numbersEl) AndAlso numbersEl.ValueKind = JsonValueKind.Object Then
                            unreadable = GetIntProp(numbersEl, "unreadableEntries")
                        End If
                        If okPayload AndAlso unreadable = 0 Then
                            way = "filedo"
                            Dim found As New List(Of String)()
                            Dim filesEl As JsonElement
                            If dataEl.TryGetProperty("files", filesEl) AndAlso filesEl.ValueKind = JsonValueKind.Array Then
                                For Each entry In filesEl.EnumerateArray()
                                    Dim rel = GetStrProp(entry, "path")
                                    If rel.Length = 0 Then Continue For
                                    found.Add(Path.GetFullPath(Path.Combine(full, rel)))
                                Next
                            End If
                            Return found.ToArray()
                        End If
                        reason = If(res.Ok, "partial-result", "filedo-failed")
                    End Using
                Catch ex As Exception
                    reason = "error"
                    Debug.WriteLine($"[filedo-cli] list of '{dirPath}' fell back to native: {ex.Message}")
                End Try
            End If

            way = "fallback"
            exitCode = 0
            Return Directory.GetFiles(full, pattern)
        Finally
            sw.Stop()
            WriteStatRecord("list-files", "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Function
End Class
