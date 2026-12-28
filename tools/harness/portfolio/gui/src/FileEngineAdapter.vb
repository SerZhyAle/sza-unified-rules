Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions
Imports System.Threading
Imports Sza.AtomicFile
Imports Sza.FileEngineKit

''' <summary>
''' Thin PQShell adapter over the shared Sza.FileEngineKit client library (WINDOWS-FILE-ENGINE v0.1).
''' Retires the legacy custom FileDoCli.vb wrapper (zero Win32 SCM probing, zero
''' commands[] mixing into engine operations, isolated per-user state, Job Object lifetime, and
''' plain-language localized failure/cancel messages without leaking raw FileDO English prose).
''' Keeps the FileDoCli type name for source compatibility across all 25 existing callers.
''' </summary>
Public NotInheritable Class FileDoCli
    Public Const DisableEnvVar As String = "PQSHELL_FILEDO_DISABLE"
    Public Const ExeEnvVar As String = "PQSHELL_FILEDO_EXE"
    Public Const LegacyDisableEnvVar As String = "FILEDO_CLI_DISABLE"
    Public Const LegacyExeEnvVar As String = "FILEDO_CLI_EXE"
    Private Const AppPrefix As String = "PQSHELL"
    Private Const ProductName As String = "PQShell"
    Private Const MinCliVersion As String = "1.0"
    Private Const ProbeTimeoutMs As Integer = 5000
    Private Const MaxInlineWriteTextChars As Integer = 8000

    Private NotInheritable Class PqShellDiscoveryEnvironment
        Implements IFileEngineDiscoveryEnvironment

        Private ReadOnly _inner As New DefaultFileEngineDiscoveryEnvironment()

        Public Function GetEnvironmentVariable(name As String) As String Implements IFileEngineDiscoveryEnvironment.GetEnvironmentVariable
            If String.Equals(name, DisableEnvVar, StringComparison.OrdinalIgnoreCase) Then
                Return ResolveEnvWithLegacyAlias(DisableEnvVar, LegacyDisableEnvVar)
            End If
            If String.Equals(name, ExeEnvVar, StringComparison.OrdinalIgnoreCase) Then
                Return ResolveEnvWithLegacyAlias(ExeEnvVar, LegacyExeEnvVar)
            End If
            Return _inner.GetEnvironmentVariable(name)
        End Function

        Public Function FileExists(path As String) As Boolean Implements IFileEngineDiscoveryEnvironment.FileExists
            Return _inner.FileExists(path)
        End Function

        Public Function GetLastWriteTimeUtc(path As String) As DateTime Implements IFileEngineDiscoveryEnvironment.GetLastWriteTimeUtc
            Return _inner.GetLastWriteTimeUtc(path)
        End Function

        Public Function ResolveFinalPath(path As String) As String Implements IFileEngineDiscoveryEnvironment.ResolveFinalPath
            Return _inner.ResolveFinalPath(path)
        End Function

        Public Function ReadInstallRecords() As IReadOnlyList(Of FileEngineInstallRecord) Implements IFileEngineDiscoveryEnvironment.ReadInstallRecords
            Return _inner.ReadInstallRecords()
        End Function

        Public Function ReadRegisteredApplicationCommand(exeName As String) As String Implements IFileEngineDiscoveryEnvironment.ReadRegisteredApplicationCommand
            Return _inner.ReadRegisteredApplicationCommand(exeName)
        End Function

        Public Function GetPathDirectories() As IReadOnlyList(Of String) Implements IFileEngineDiscoveryEnvironment.GetPathDirectories
            Return _inner.GetPathDirectories()
        End Function

        Public Function GetRealApplicationDirectory() As String Implements IFileEngineDiscoveryEnvironment.GetRealApplicationDirectory
            Return _inner.GetRealApplicationDirectory()
        End Function

        Public Function ProbeManifest(exePath As String, timeoutMs As Integer) As FileEngineProbeOutput Implements IFileEngineDiscoveryEnvironment.ProbeManifest
            Return _inner.ProbeManifest(exePath, timeoutMs)
        End Function
    End Class

    Private Shared ReadOnly ClientLock As New Object()
    Private Shared ReadOnly StatLock As New Object()
    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)

    Private Shared _client As FileEngineClient
    Private Shared _manifestCache As FileEngineManifestCache

    Shared Sub New()
        AddHandler AppDomain.CurrentDomain.ProcessExit, Sub() Shutdown()
    End Sub

    Public Shared Function ResolveEnvWithLegacyAlias(primaryName As String, legacyName As String) As String
        Dim primary = Environment.GetEnvironmentVariable(primaryName)
        If Not String.IsNullOrWhiteSpace(primary) Then Return primary.Trim()
        Dim legacy = Environment.GetEnvironmentVariable(legacyName)
        If Not String.IsNullOrWhiteSpace(legacy) Then Return legacy.Trim()
        Return ""
    End Function

    Public Shared Function IsDisabled() As Boolean
        Dim val = ResolveEnvWithLegacyAlias(DisableEnvVar, LegacyDisableEnvVar)
        Return String.Equals(val, "1", StringComparison.Ordinal) OrElse
               String.Equals(val, "true", StringComparison.OrdinalIgnoreCase)
    End Function

    Private Shared Function CreateClientLocked() As FileEngineClient
        Dim stateDir = FileEngineIsolation.ResolveDefaultStateDirectory(ProductName)
        Dim isolation As New FileEngineIsolationOptions With {
            .ProductName = ProductName,
            .StateDirectory = stateDir,
            .SuppressHistory = True
        }
        Dim discoveryOpts As New FileEngineDiscoveryOptions With {
            .AppEnvPrefix = AppPrefix,
            .MinCliVersion = MinCliVersion,
            .ProbeTimeoutMs = ProbeTimeoutMs
        }
        Dim clientOpts As New FileEngineClientOptions With {
            .DiscoveryOptions = discoveryOpts,
            .Isolation = isolation,
            .PreferTierB = True
        }
        _manifestCache = New FileEngineManifestCache()
        Dim discovery As New FileEngineDiscovery(New PqShellDiscoveryEnvironment(), _manifestCache)
        _client = New FileEngineClient(clientOpts, discovery)
        Return _client
    End Function

    Private Shared Function GetClient() As FileEngineClient
        SyncLock ClientLock
            If _client Is Nothing Then Return CreateClientLocked()
            Return _client
        End SyncLock
    End Function

    Public Shared Sub ResetCache()
        Shutdown()
    End Sub

    Public Shared Sub Shutdown()
        Dim existing As FileEngineClient = Nothing
        SyncLock ClientLock
            existing = _client
            _client = Nothing
            _manifestCache = Nothing
        End SyncLock
        If existing IsNot Nothing Then
            Try
                existing.Dispose()
            Catch
            End Try
        End If
    End Sub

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

            Dim safeReason = FileEngineFallbackPolicy.SanitizeDiagnosticToken(reason, "")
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
                    w.WriteString("reason", safeReason)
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

    Private Shared Sub LogSafeOutcome(result As FileEngineExecutionResult)
        If result Is Nothing Then Return
        Debug.WriteLine("[filedo-engine] " & result.FormatSafeDiagnosticLog())
    End Sub

    ''' <summary>
    ''' Maps structured FileEngineExecutionResult outcomes to plain-language localized text.
    ''' Never leaks raw FileDO English prose or raw paths (WINDOWS-FILE-ENGINE v0.1 rule 16).
    ''' </summary>
    Public Shared Function FormatOutcomeMessage(operation As String, result As FileEngineExecutionResult) As String
        Dim kind = If(result IsNot Nothing, result.OutcomeKind, FileEngineOutcomeKind.OperationalFailure)
        Select Case kind
            Case FileEngineOutcomeKind.TargetMissing
                Return "The requested file or folder could not be found. Check that the path still exists and try again."
            Case FileEngineOutcomeKind.FileInUse, FileEngineOutcomeKind.ContainerBusy
                Return "The file is currently open in another program. Close the program using it and try again."
            Case FileEngineOutcomeKind.AccessDenied
                Return "Access to the file or folder was denied. Check your permissions and try again."
            Case FileEngineOutcomeKind.VolumeFull
                Return "There is not enough free disk space to save the file. Free some space and try again."
            Case FileEngineOutcomeKind.AlreadyExists
                Return "A file with that name already exists and could not be overwritten."
            Case FileEngineOutcomeKind.Stopped
                Return "The file operation was cancelled before completion."
            Case FileEngineOutcomeKind.BadArgument
                Return "The file path or options were not valid. Check the path and try again."
            Case FileEngineOutcomeKind.IoOrNetworkError
                Return "A storage or network error interrupted the file operation. Check the drive or connection and try again."
            Case Else
                Return "The file operation could not be completed. Try again or check the target folder."
        End Select
    End Function

    Private Shared Function CreateOutcomeException(
        operation As String,
        targetPath As String,
        result As FileEngineExecutionResult,
        Optional missingIsDirectory As Boolean = False
    ) As Exception
        Dim msg = FormatOutcomeMessage(operation, result)
        Dim kind = If(result IsNot Nothing, result.OutcomeKind, FileEngineOutcomeKind.OperationalFailure)
        Select Case kind
            Case FileEngineOutcomeKind.TargetMissing
                If missingIsDirectory Then Return New DirectoryNotFoundException(msg)
                Return New FileNotFoundException(msg, targetPath)
            Case FileEngineOutcomeKind.AccessDenied
                Return New UnauthorizedAccessException(msg)
            Case FileEngineOutcomeKind.Stopped
                Return New OperationCanceledException(msg)
            Case Else
                Return New IOException(msg)
        End Select
    End Function

    Private Shared Function ResolveManifest(operation As String, Optional requiredOptions As IReadOnlyList(Of String) = Nothing) As FileEngineDiscoveryResult
        Dim client = GetClient()
        Dim opts As New FileEngineDiscoveryOptions With {
            .AppEnvPrefix = AppPrefix,
            .MinCliVersion = MinCliVersion,
            .ProbeTimeoutMs = ProbeTimeoutMs,
            .RequiredOperation = operation,
            .RequiredOptions = requiredOptions
        }
        Return client.Discovery.Resolve(opts)
    End Function

    Private Shared Function ExecuteEngine(
        operation As String,
        arguments As IReadOnlyList(Of String),
        Optional isMutating As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing
    ) As FileEngineExecutionResult
        Dim client = GetClient()
        Dim opts As New FileEngineRunOptions With {
            .OperationName = operation,
            .Arguments = arguments,
            .EnsureJsonFlag = True
        }
        Dim callRes = client.Execute(opts, cancellationToken:=cancellationToken, isMutatingOperation:=isMutating)
        If callRes Is Nothing OrElse callRes.Result Is Nothing Then
            Return FileEngineFallbackPolicy.CreateFallbackResult(
                FileEngineFallbackKind.StartFailed,
                "null-result",
                operation,
                cancellationToken.IsCancellationRequested)
        End If
        If Not callRes.Result.Succeeded Then
            LogSafeOutcome(callRes.Result)
        End If
        Return callRes.Result
    End Function

    ' ---- Untyped CLR data dictionary helpers (FileEngineJson shape) ----

    Private Shared Function TryGetDataMember(dict As IReadOnlyDictionary(Of String, Object), key As String, ByRef value As Object) As Boolean
        value = Nothing
        If dict Is Nothing OrElse String.IsNullOrEmpty(key) Then Return False
        If dict.TryGetValue(key, value) Then Return True
        For Each kv In dict
            If String.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase) Then
                value = kv.Value
                Return True
            End If
        Next
        Return False
    End Function

    Private Shared Function TryGetMapMember(dict As IDictionary(Of String, Object), key As String, ByRef value As Object) As Boolean
        value = Nothing
        If dict Is Nothing OrElse String.IsNullOrEmpty(key) Then Return False
        If dict.TryGetValue(key, value) Then Return True
        For Each kv In dict
            If String.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase) Then
                value = kv.Value
                Return True
            End If
        Next
        Return False
    End Function

    Private Shared Function GetDataString(dict As IDictionary(Of String, Object), key As String, Optional defaultValue As String = "") As String
        Dim raw As Object = Nothing
        If Not TryGetMapMember(dict, key, raw) OrElse raw Is Nothing Then Return defaultValue
        Dim s = TryCast(raw, String)
        If s IsNot Nothing Then Return s
        Return defaultValue
    End Function

    Private Shared Function GetDataBool(dict As IDictionary(Of String, Object), key As String) As Boolean
        Dim raw As Object = Nothing
        If Not TryGetMapMember(dict, key, raw) OrElse raw Is Nothing Then Return False
        If TypeOf raw Is Boolean Then Return DirectCast(raw, Boolean)
        Return False
    End Function

    Private Shared Function GetDataDict(dict As IReadOnlyDictionary(Of String, Object), key As String) As Dictionary(Of String, Object)
        Dim raw As Object = Nothing
        If Not TryGetDataMember(dict, key, raw) OrElse raw Is Nothing Then Return Nothing
        Return TryCast(raw, Dictionary(Of String, Object))
    End Function

    Private Shared Function GetDataDictFromMap(dict As IDictionary(Of String, Object), key As String) As Dictionary(Of String, Object)
        Dim raw As Object = Nothing
        If Not TryGetMapMember(dict, key, raw) OrElse raw Is Nothing Then Return Nothing
        Return TryCast(raw, Dictionary(Of String, Object))
    End Function

    Private Shared Function GetDataArray(dict As IReadOnlyDictionary(Of String, Object), key As String) As Object()
        Dim raw As Object = Nothing
        If Not TryGetDataMember(dict, key, raw) OrElse raw Is Nothing Then Return Array.Empty(Of Object)()
        Dim arr = TryCast(raw, Object())
        If arr IsNot Nothing Then Return arr
        Dim listObj = TryCast(raw, IList(Of Object))
        If listObj IsNot Nothing Then
            Dim copy(listObj.Count - 1) As Object
            listObj.CopyTo(copy, 0)
            Return copy
        End If
        Return Array.Empty(Of Object)()
    End Function

    Private Shared Function GetUnreadableCount(result As FileEngineExecutionResult) As Long
        If result Is Nothing OrElse result.Counts Is Nothing OrElse result.Counts.AllNumbers Is Nothing Then Return 0L
        Dim v As Long = 0L
        If result.Counts.AllNumbers.TryGetValue("unreadableEntries", v) Then Return v
        Return 0L
    End Function

    ' ---- Exact text reading ----

    Private Shared Function TryGetBrokenNumber(val As Object, ByRef num As Double) As Boolean
        num = 0.0
        If val Is Nothing OrElse TypeOf val Is Boolean OrElse TypeOf val Is Char OrElse TypeOf val Is String Then Return False
        If TypeOf val Is Double Then
            num = DirectCast(val, Double)
        ElseIf TypeOf val Is Single Then
            num = CDbl(DirectCast(val, Single))
        ElseIf TypeOf val Is Decimal Then
            num = CDbl(DirectCast(val, Decimal))
        ElseIf TypeOf val Is Long Then
            num = CDbl(DirectCast(val, Long))
        ElseIf TypeOf val Is Integer Then
            num = CDbl(DirectCast(val, Integer))
        ElseIf TypeOf val Is Short Then
            num = CDbl(DirectCast(val, Short))
        ElseIf TypeOf val Is SByte Then
            num = CDbl(DirectCast(val, SByte))
        ElseIf TypeOf val Is Byte Then
            num = CDbl(DirectCast(val, Byte))
        ElseIf TypeOf val Is UShort Then
            num = CDbl(DirectCast(val, UShort))
        ElseIf TypeOf val Is UInteger Then
            num = CDbl(DirectCast(val, UInteger))
        ElseIf TypeOf val Is ULong Then
            num = CDbl(DirectCast(val, ULong))
        Else
            Return False
        End If
        Return Not Double.IsNaN(num)
    End Function

    Private Shared Function IsControlCharsOnly(data As IReadOnlyDictionary(Of String, Object)) As Boolean
        If data Is Nothing Then Return False
        Dim encDict = GetDataDict(data, "encoding")
        If encDict Is Nothing Then Return False
        Dim encName = GetDataString(encDict, "name").ToLowerInvariant()
        If encName <> "utf-8" AndAlso encName <> "ascii" Then Return False
        Dim broken = GetDataDict(data, "broken")
        If broken Is Nothing OrElse broken.Count = 0 Then Return False
        Dim hasCtrl = False
        Dim ctrlCount = 0.0
        For Each kv In broken
            Dim key = kv.Key
            Dim val = kv.Value
            Select Case key
                Case "controlCharCount"
                    If Not TryGetBrokenNumber(val, ctrlCount) Then Return False
                    hasCtrl = True
                Case "controlCharLines"
                    If val IsNot Nothing AndAlso Not (TypeOf val Is System.Collections.IList) Then Return False
                Case "invalidUtf8Count", "replacementCount", "strayBomCount", "loneSurrogateCount", "c1Count", "nulCount"
                    If val IsNot Nothing Then
                        Dim zeroVal = 0.0
                        If Not TryGetBrokenNumber(val, zeroVal) OrElse zeroVal <> 0.0 Then Return False
                    End If
                Case "invalidUtf8Lines", "replacementLines", "strayBomLines", "loneSurrogateLines", "c1Lines", "nulLines"
                    If val IsNot Nothing Then
                        Dim listVal = TryCast(val, System.Collections.IList)
                        If listVal Is Nothing OrElse listVal.Count <> 0 Then Return False
                    End If
                Case "oddUtf16Bytes"
                    If val IsNot Nothing AndAlso (Not (TypeOf val Is Boolean) OrElse DirectCast(val, Boolean)) Then Return False
                Case Else
                    Return False
            End Select
        Next
        Return hasCtrl AndAlso ctrlCount > 0.0
    End Function

    Private Shared Function TryRebuildExactText(data As IReadOnlyDictionary(Of String, Object), ByRef rebuilt As String, ByRef fallbackReason As String) As Boolean
        rebuilt = ""
        fallbackReason = ""

        Dim encName = ""
        Dim encDict = GetDataDict(data, "encoding")
        If encDict IsNot Nothing Then
            encName = GetDataString(encDict, "name").ToLowerInvariant()
        End If
        If encName.Length > 0 AndAlso encName <> "utf-8" AndAlso encName <> "ascii" Then
            fallbackReason = "encoding-fallback"
            Return False
        End If

        Dim rawBroken As Object = Nothing
        If TryGetDataMember(data, "hasBroken", rawBroken) AndAlso TypeOf rawBroken Is Boolean AndAlso DirectCast(rawBroken, Boolean) AndAlso Not IsControlCharsOnly(data) Then
            fallbackReason = "utf8-broken"
            Return False
        End If

        Dim rawMixed As Object = Nothing
        If TryGetDataMember(data, "mixed", rawMixed) AndAlso TypeOf rawMixed Is Boolean AndAlso DirectCast(rawMixed, Boolean) Then
            fallbackReason = "eol-mixed"
            Return False
        End If

        Dim leObj As Object = Nothing
        Dim le = If(TryGetDataMember(data, "lineEndings", leObj) AndAlso TypeOf leObj Is String, DirectCast(leObj, String), "none").ToLowerInvariant()
        Dim trailObj As Object = Nothing
        Dim trail = If(TryGetDataMember(data, "trailingNewline", trailObj) AndAlso TypeOf trailObj Is String, DirectCast(trailObj, String), "none").ToLowerInvariant()
        If (le <> "lf" AndAlso le <> "crlf" AndAlso le <> "none") OrElse
           (trail <> "lf" AndAlso trail <> "crlf" AndAlso trail <> "none") Then
            fallbackReason = "eol-cr"
            Return False
        End If

        Dim textObj As Object = Nothing
        Dim text = If(TryGetDataMember(data, "text", textObj) AndAlso TypeOf textObj Is String, DirectCast(textObj, String), "")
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
            Dim resolved = ResolveManifest("read-text")
            If resolved.Resolved AndAlso resolved.Manifest IsNot Nothing Then
                Dim manifest = resolved.Manifest
                Dim hasOnly = manifest.HasOption("read-text", "--only")
                Dim hasKeepEol = manifest.HasOption("read-text", "--keep-eol")
                Dim useKeepEol = hasKeepEol AndAlso hasOnly
                Dim args As New List(Of String) From {"read-text", full}
                If hasOnly Then
                    args.Add("--only")
                    args.Add("text")
                End If
                If useKeepEol Then args.Add("--keep-eol")
                Try
                    Dim len = New FileInfo(full).Length
                    If len > 1048576L AndAlso len < (CLng(Integer.MaxValue) - 4096L) AndAlso manifest.HasOption("read-text", "--max-bytes") Then
                        args.Add("--max-bytes")
                        args.Add((len + 4096L).ToString(CultureInfo.InvariantCulture))
                    End If
                Catch
                End Try

                way = "filedo"
                Dim res = ExecuteEngine("read-text", args, isMutating:=False)
                exitCode = res.ProcessExitCode

                If res.ShouldFallback Then
                    way = "fallback"
                    reason = res.DiagnosticToken
                ElseIf res.OutcomeKind = FileEngineOutcomeKind.TargetMissing OrElse res.ProcessExitCode = 11 Then
                    Throw CreateOutcomeException("read-text", full, res)
                ElseIf res.ProcessExitCode = 10 AndAlso String.Equals(res.Reason, "binary-file", StringComparison.OrdinalIgnoreCase) Then
                    way = "fallback"
                    reason = "binary-file"
                    exitCode = 0
                ElseIf Not res.Succeeded Then
                    Throw CreateOutcomeException("read-text", full, res)
                Else
                    Dim textObj As Object = Nothing
                    If res.Data Is Nothing OrElse Not TryGetDataMember(res.Data, "text", textObj) OrElse Not (TypeOf textObj Is String) Then
                        way = "fallback"
                        reason = "invalid-data"
                        exitCode = 0
                    ElseIf useKeepEol Then
                        Dim encDict = GetDataDict(res.Data, "encoding")
                        Dim encName = If(encDict IsNot Nothing, GetDataString(encDict, "name").ToLowerInvariant(), "")
                        Dim brokenObj As Object = Nothing
                        Dim hasBroken = TryGetDataMember(res.Data, "hasBroken", brokenObj) AndAlso TypeOf brokenObj Is Boolean AndAlso DirectCast(brokenObj, Boolean)
                        If (Not hasBroken OrElse IsControlCharsOnly(res.Data)) AndAlso (encName.Length = 0 OrElse encName = "utf-8" OrElse encName = "ascii") Then
                            Return DirectCast(textObj, String)
                        End If
                        way = "fallback"
                        reason = If(hasBroken, "utf8-broken", "encoding-fallback")
                        exitCode = 0
                    Else
                        Dim rebuilt = ""
                        Dim rebuildReason = ""
                        If TryRebuildExactText(res.Data, rebuilt, rebuildReason) Then
                            Return rebuilt
                        End If
                        way = "fallback"
                        reason = rebuildReason
                        exitCode = 0
                    End If
                End If
            Else
                reason = resolved.DiagnosticToken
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
        Dim manifestTemp = ""
        Try
            Dim resolved = ResolveManifest("write-text")
            If resolved.Resolved AndAlso resolved.Manifest IsNot Nothing Then
                Dim manifest = resolved.Manifest
                If manifest.HasOption("write-text", "--writes-from") Then
                    manifestTemp = Path.GetTempFileName()
                    Using msBuf As New MemoryStream()
                        Using w As New Utf8JsonWriter(msBuf)
                            w.WriteStartObject()
                            w.WriteString("path", full)
                            w.WriteString("text", safeContent)
                            w.WriteEndObject()
                        End Using
                        File.WriteAllText(manifestTemp, Utf8NoBom.GetString(msBuf.ToArray()) & vbLf, Utf8NoBom)
                    End Using

                    Dim args As New List(Of String) From {"write-text", "--writes-from", manifestTemp}
                    If replace AndAlso manifest.HasOption("write-text", "--replace") Then args.Add("--replace")
                    way = "filedo"
                    Dim res = ExecuteEngine("write-text", args, isMutating:=True)
                    exitCode = res.ProcessExitCode
                    If res.ShouldFallback Then
                        way = "fallback"
                        reason = res.DiagnosticToken
                    ElseIf Not res.Succeeded Then
                        Throw CreateOutcomeException("write-text", full, res)
                    Else
                        Return
                    End If
                ElseIf manifest.HasOption("write-text", "--text") AndAlso
                       safeContent.Length <= MaxInlineWriteTextChars AndAlso
                       safeContent.IndexOf(ChrW(0)) < 0 Then
                    Dim args As New List(Of String) From {"write-text", full, "--text", safeContent}
                    If replace AndAlso manifest.HasOption("write-text", "--replace") Then args.Add("--replace")
                    way = "filedo"
                    Dim res = ExecuteEngine("write-text", args, isMutating:=True)
                    exitCode = res.ProcessExitCode
                    If res.ShouldFallback Then
                        way = "fallback"
                        reason = res.DiagnosticToken
                    ElseIf Not res.Succeeded Then
                        Throw CreateOutcomeException("write-text", full, res)
                    Else
                        Return
                    End If
                Else
                    reason = "unsupported-write-mode"
                End If
            Else
                reason = resolved.DiagnosticToken
            End If

            If Not replace AndAlso File.Exists(full) Then
                Throw New IOException("A file with that name already exists and could not be overwritten.")
            End If
            If replace Then
                AtomicFile.WriteAllBytes(full, Utf8NoBom.GetBytes(safeContent))
            Else
                Using fs As New FileStream(full, FileMode.CreateNew, FileAccess.Write, FileShare.None)
                    Dim bytes = Utf8NoBom.GetBytes(safeContent)
                    fs.Write(bytes, 0, bytes.Length)
                    fs.Flush(flushToDisk:=True)
                End Using
            End If
            exitCode = 0
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            Throw
        Finally
            If manifestTemp.Length > 0 AndAlso File.Exists(manifestTemp) Then
                Try
                    File.Delete(manifestTemp)
                Catch
                End Try
            End If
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
            Dim resolved = ResolveManifest("mkdir")
            If resolved.Resolved AndAlso resolved.Manifest IsNot Nothing Then
                Dim args As New List(Of String) From {"mkdir", full}
                If permanent AndAlso resolved.Manifest.HasOption("mkdir", "--permanent") Then args.Add("--permanent")
                way = "filedo"
                Dim res = ExecuteEngine("mkdir", args, isMutating:=True)
                exitCode = res.ProcessExitCode
                If res.ShouldFallback Then
                    way = "fallback"
                    reason = res.DiagnosticToken
                ElseIf Not res.Succeeded Then
                    Throw CreateOutcomeException("mkdir", full, res, missingIsDirectory:=True)
                Else
                    Return
                End If
            Else
                reason = resolved.DiagnosticToken
            End If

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
            Dim resolved = ResolveManifest("delete")
            If resolved.Resolved AndAlso resolved.Manifest IsNot Nothing Then
                Dim args As New List(Of String) From {"delete", full, "--yes"}
                If permanent AndAlso resolved.Manifest.HasOption("delete", "--permanent") Then args.Add("--permanent")
                If noUndo AndAlso resolved.Manifest.HasOption("delete", "--no-undo") Then args.Add("--no-undo")
                way = "filedo"
                Dim res = ExecuteEngine("delete", args, isMutating:=True)
                exitCode = res.ProcessExitCode
                If res.ShouldFallback Then
                    way = "fallback"
                    reason = res.DiagnosticToken
                ElseIf res.OutcomeKind = FileEngineOutcomeKind.TargetMissing OrElse res.ProcessExitCode = 11 Then
                    Return
                ElseIf Not res.Succeeded Then
                    If ignoreErrors Then Return
                    Throw CreateOutcomeException("delete", full, res)
                Else
                    Return
                End If
            Else
                reason = resolved.DiagnosticToken
            End If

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
            Dim resolved = ResolveManifest("list")
            If Not resolved.Resolved OrElse resolved.Manifest Is Nothing Then
                reason = resolved.DiagnosticToken
            ElseIf Not resolved.Manifest.HasOption("list", "--items-from") Then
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
                    If Not seenPatterns.Contains("*") Then
                        For Each pat In uniquePatterns
                            args.Add("--name")
                            args.Add(pat)
                        Next
                    End If
                    args.Add("--type")
                    args.Add("file")
                    Dim res = ExecuteEngine("list", args, isMutating:=False)
                    exitCode = res.ProcessExitCode

                    Dim truncatedObj As Object = Nothing
                    Dim isTruncated = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "truncated", truncatedObj) AndAlso TypeOf truncatedObj Is Boolean AndAlso DirectCast(truncatedObj, Boolean)
                    Dim rootsObj As Object = Nothing
                    Dim hasRoots = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "roots", rootsObj)
                    Dim okPayload = Not res.ShouldFallback AndAlso
                                    (res.ProcessExitCode = 0 OrElse res.ProcessExitCode = 11) AndAlso
                                    res.Data IsNot Nothing AndAlso
                                    Not isTruncated AndAlso
                                    hasRoots

                    If okPayload Then
                        Dim rootStatus As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
                        For Each rObj In GetDataArray(res.Data, "roots")
                            Dim rDict = TryCast(rObj, Dictionary(Of String, Object))
                            If rDict Is Nothing Then Continue For
                            Dim rp = GetDataString(rDict, "path")
                            If rp.Length = 0 Then Continue For
                            Try
                                rootStatus(NormalizeDirPath(rp)) = GetDataString(rDict, "status")
                            Catch
                            End Try
                        Next

                        Dim filesByRoot As New Dictionary(Of String, List(Of String))(StringComparer.OrdinalIgnoreCase)
                        For Each fObj In GetDataArray(res.Data, "files")
                            Dim fDict = TryCast(fObj, Dictionary(Of String, Object))
                            If fDict Is Nothing Then Continue For
                            Dim eRoot = GetDataString(fDict, "root")
                            Dim rel = GetDataString(fDict, "path")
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
                    reason = If(res.ShouldFallback, res.DiagnosticToken, If(res.UsableAnswer, "partial-result", "filedo-failed"))
                Catch ex As Exception
                    reason = "error"
                    Debug.WriteLine("[filedo-engine] batch list fell back to native")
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

    Public Shared Function ListChildFiles(dirPath As String, Optional filter As String = "*") As String()
        Return ListFiles(dirPath, filter, SearchOption.TopDirectoryOnly)
    End Function

    Public Shared Function ListFiles(dirPath As String, Optional filter As String = "*", Optional searchOption As SearchOption = SearchOption.TopDirectoryOnly) As String()
        Dim full = Path.GetFullPath(dirPath)
        If Not Directory.Exists(full) Then Return Array.Empty(Of String)()
        Dim pattern = If(String.IsNullOrEmpty(filter), "*", filter)
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim resolved = ResolveManifest("list")
            If Not resolved.Resolved OrElse resolved.Manifest Is Nothing Then
                reason = resolved.DiagnosticToken
            Else
                Try
                    Dim args As New List(Of String) From {"list", full}
                    If searchOption = SearchOption.TopDirectoryOnly Then
                        args.Add("--depth")
                        args.Add("1")
                    End If
                    If pattern <> "*" Then
                        args.Add("--name")
                        args.Add(pattern)
                    End If
                    args.Add("--type")
                    args.Add("file")
                    way = "filedo"
                    Dim res = ExecuteEngine("list", args, isMutating:=False)
                    exitCode = res.ProcessExitCode
                    If res.ShouldFallback Then
                        way = "fallback"
                        reason = res.DiagnosticToken
                    ElseIf res.OutcomeKind = FileEngineOutcomeKind.TargetMissing OrElse res.ProcessExitCode = 11 Then
                        Return Array.Empty(Of String)()
                    ElseIf Not res.Succeeded Then
                        Throw CreateOutcomeException("list", full, res, missingIsDirectory:=True)
                    Else
                        Dim truncatedObj As Object = Nothing
                        Dim incompleteObj As Object = Nothing
                        Dim isTrunc = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "truncated", truncatedObj) AndAlso TypeOf truncatedObj Is Boolean AndAlso DirectCast(truncatedObj, Boolean)
                        Dim isIncomp = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "incomplete", incompleteObj) AndAlso TypeOf incompleteObj Is Boolean AndAlso DirectCast(incompleteObj, Boolean)
                        If Not isTrunc AndAlso Not isIncomp AndAlso GetUnreadableCount(res) = 0L AndAlso res.Data IsNot Nothing Then
                            Dim found As New List(Of String)()
                            For Each entryObj In GetDataArray(res.Data, "files")
                                Dim entryDict = TryCast(entryObj, Dictionary(Of String, Object))
                                If entryDict Is Nothing Then Continue For
                                Dim rel = GetDataString(entryDict, "path")
                                If rel.Length = 0 Then Continue For
                                found.Add(Path.GetFullPath(Path.Combine(full, rel)))
                            Next
                            Return found.ToArray()
                        End If
                        way = "fallback"
                        reason = "partial-result"
                    End If
                Catch ex As Exception When TypeOf ex Is UnauthorizedAccessException OrElse TypeOf ex Is OperationCanceledException OrElse TypeOf ex Is DirectoryNotFoundException OrElse TypeOf ex Is IOException
                    Throw
                Catch
                    way = "fallback"
                    reason = "error"
                End Try
            End If

            way = "fallback"
            exitCode = 0
            Return Directory.GetFiles(full, pattern, searchOption)
        Finally
            sw.Stop()
            WriteStatRecord(If(searchOption = SearchOption.AllDirectories, "list-files-recursive", "list-files"), "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Function

    Public Shared Function ListChildDirectories(dirPath As String, Optional filter As String = "*") As String()
        Dim full = Path.GetFullPath(dirPath)
        If Not Directory.Exists(full) Then Return Array.Empty(Of String)()
        Dim pattern = If(String.IsNullOrEmpty(filter), "*", filter)
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim resolved = ResolveManifest("list")
            If Not resolved.Resolved OrElse resolved.Manifest Is Nothing Then
                reason = resolved.DiagnosticToken
            Else
                Try
                    Dim args As New List(Of String) From {"list", full, "--depth", "1"}
                    If pattern <> "*" Then
                        args.Add("--name")
                        args.Add(pattern)
                    End If
                    args.Add("--type")
                    args.Add("dir")
                    way = "filedo"
                    Dim res = ExecuteEngine("list", args, isMutating:=False)
                    exitCode = res.ProcessExitCode
                    If res.ShouldFallback Then
                        way = "fallback"
                        reason = res.DiagnosticToken
                    ElseIf res.OutcomeKind = FileEngineOutcomeKind.TargetMissing OrElse res.ProcessExitCode = 11 Then
                        Return Array.Empty(Of String)()
                    ElseIf Not res.Succeeded Then
                        Throw CreateOutcomeException("list", full, res, missingIsDirectory:=True)
                    Else
                        Dim truncatedObj As Object = Nothing
                        Dim incompleteObj As Object = Nothing
                        Dim isTrunc = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "truncated", truncatedObj) AndAlso TypeOf truncatedObj Is Boolean AndAlso DirectCast(truncatedObj, Boolean)
                        Dim isIncomp = res.Data IsNot Nothing AndAlso TryGetDataMember(res.Data, "incomplete", incompleteObj) AndAlso TypeOf incompleteObj Is Boolean AndAlso DirectCast(incompleteObj, Boolean)
                        If Not isTrunc AndAlso Not isIncomp AndAlso GetUnreadableCount(res) = 0L AndAlso res.Data IsNot Nothing Then
                            Dim entries = GetDataArray(res.Data, "entries")
                            If entries.Length = 0 Then entries = GetDataArray(res.Data, "files")
                            Dim found As New List(Of String)()
                            For Each entryObj In entries
                                Dim entryDict = TryCast(entryObj, Dictionary(Of String, Object))
                                If entryDict Is Nothing Then Continue For
                                Dim rel = GetDataString(entryDict, "path")
                                If rel.Length = 0 Then Continue For
                                found.Add(Path.GetFullPath(Path.Combine(full, rel)))
                            Next
                            Return found.ToArray()
                        End If
                        way = "fallback"
                        reason = "partial-result"
                    End If
                Catch ex As Exception When TypeOf ex Is UnauthorizedAccessException OrElse TypeOf ex Is OperationCanceledException OrElse TypeOf ex Is DirectoryNotFoundException OrElse TypeOf ex Is IOException
                    Throw
                Catch
                    way = "fallback"
                    reason = "error"
                End Try
            End If

            way = "fallback"
            exitCode = 0
            Return Directory.GetDirectories(full, pattern, SearchOption.TopDirectoryOnly)
        Finally
            sw.Stop()
            WriteStatRecord("list-dirs", "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Function

    ' A folder that answered less than this long ago is not asked again (CANONR-1195).
    Private Const ReadableFolderMs As Long = 10000
    Private Shared ReadOnly ReadableFolders As New System.Collections.Concurrent.ConcurrentDictionary(Of String, Long)(StringComparer.OrdinalIgnoreCase)

    Private Shared Function WasJustReadable(normDir As String) As Boolean
        Dim at As Long = 0
        Return ReadableFolders.TryGetValue(normDir, at) AndAlso Environment.TickCount64 - at < ReadableFolderMs
    End Function

    ''' <summary>
    ''' Asks about many folders with one FileDO call before ProbeDirectoryReadable is called for each. Only a folder
    ''' that surely opened is remembered; every other one is left to its own probe, which reports the reason.
    ''' </summary>
    Public Shared Sub PrimeReadableFolders(dirPaths As IEnumerable(Of String), force As Boolean)
        Dim asked As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each dirPath In dirPaths
            If String.IsNullOrWhiteSpace(dirPath) Then Continue For
            Try
                Dim norm = NormalizeDirPath(dirPath.Trim())
                If force Then ReadableFolders.TryRemove(norm, 0L)
                If Not WasJustReadable(norm) Then asked.Add(norm)
            Catch
                ' The folder's own probe reports a path that is not valid.
            End Try
        Next
        If asked.Count < 2 Then Return

        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Dim listFile = ""
        Try
            Dim resolved = ResolveManifest("list")
            If Not resolved.Resolved OrElse resolved.Manifest Is Nothing OrElse Not resolved.Manifest.HasOption("list", "--items-from") Then Return
            listFile = Path.GetTempFileName()
            File.WriteAllLines(listFile, asked, Utf8NoBom)
            Dim startedAt = Environment.TickCount64
            Dim res = ExecuteEngine("list", New String() {"list", "--items-from", listFile, "--depth", "1", "--limit", "1", "--type", "dir"}, isMutating:=False)
            exitCode = res.ProcessExitCode
            If res.ShouldFallback OrElse res.Data Is Nothing Then
                reason = If(res.ShouldFallback, res.DiagnosticToken, "filedo-failed")
                Return
            End If
            way = "filedo"
            ' A folder that refused to open is still "listed" among the roots; only "unreadable" names it.
            Dim refused As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
            Dim refusedRows = GetDataArray(res.Data, "unreadable")
            If refusedRows.Length < GetUnreadableCount(res) Then Return
            For Each row In refusedRows
                Dim refusedPath = GetDataString(TryCast(row, Dictionary(Of String, Object)), "path")
                If refusedPath.Length = 0 Then Return
                refused.Add(NormalizeDirPath(refusedPath))
            Next
            For Each row In GetDataArray(res.Data, "roots")
                Dim root = TryCast(row, Dictionary(Of String, Object))
                If Not String.Equals(GetDataString(root, "status"), "listed", StringComparison.Ordinal) Then Continue For
                Dim norm = NormalizeDirPath(GetDataString(root, "path"))
                If asked.Contains(norm) AndAlso Not refused.Contains(norm) Then ReadableFolders(norm) = startedAt
            Next
        Catch ex As Exception
            reason = "error"
            Debug.WriteLine("[filedo-engine] folder set probe left to single probes")
        Finally
            If listFile.Length > 0 Then
                Try
                    File.Delete(listFile)
                Catch
                End Try
            End If
            If way = "filedo" OrElse reason.Length > 0 Then
                WriteStatRecord("probe-dir-set", "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
            End If
        End Try
    End Sub

    Public Shared Sub ProbeDirectoryReadable(dirPath As String)
        Dim full = Path.GetFullPath(dirPath)
        Dim norm = NormalizeDirPath(full)
        If WasJustReadable(norm) Then Return
        Dim sw = Stopwatch.StartNew()
        Dim way = "fallback"
        Dim exitCode = 0
        Dim reason = ""
        Try
            Dim resolved = ResolveManifest("list")
            If resolved.Resolved AndAlso resolved.Manifest IsNot Nothing Then
                Dim args As New List(Of String) From {"list", full, "--depth", "1", "--limit", "1", "--type", "all"}
                way = "filedo"
                Dim res = ExecuteEngine("list", args, isMutating:=False)
                exitCode = res.ProcessExitCode
                If res.ShouldFallback Then
                    way = "fallback"
                    reason = res.DiagnosticToken
                ElseIf res.Succeeded Then
                    ReadableFolders(norm) = Environment.TickCount64
                    Return
                Else
                    Throw CreateOutcomeException("list", full, res, missingIsDirectory:=True)
                End If
            Else
                reason = resolved.DiagnosticToken
            End If

            Directory.EnumerateFileSystemEntries(full).Take(1).ToList()
            exitCode = 0
        Catch
            If exitCode = 0 Then exitCode = 1
            If way = "fallback" AndAlso reason.Length = 0 Then reason = "error"
            Throw
        Finally
            sw.Stop()
            WriteStatRecord("probe-dir", "list", way, sw.Elapsed.TotalMilliseconds, exitCode, reason)
        End Try
    End Sub
End Class
