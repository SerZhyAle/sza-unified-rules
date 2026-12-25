Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions

''' <summary>
''' Output of a cross-runtime session state probe or transcript classification pass.
''' </summary>
Public Class SessionStateProbeResult
    Public Property State As SessionState = SessionState.Running
    Public Property RuntimeSessionId As String = ""
    Public Property Model As String = ""
    Public Property LastActivityUtc As DateTime?
    Public Property ExitCode As Integer?
    Public Property Detail As String = ""
    Public Property Source As String = ""
End Class

''' <summary>
''' Configurable root directories and time windows for SessionStateDetector (supports isolated test fixtures).
''' </summary>
Public Class SessionDetectorPaths
    Public Property ClaudeProjectsRoot As String = ""
    Public Property AgyOccupancyRoot As String = ""
    Public Property AgyBrainRoot As String = ""
    Public Property CodexSessionsRoot As String = ""
    Public Property GeminiSessionsRoot As String = ""
    Public Property PortfolioRoot As String = ""
    Public Property ActiveWindowSeconds As Integer = 180
    Public Property WorkingGraceSeconds As Integer = 15

    Public Shared Function CreateDefault(Optional portfolioRoot As String = Nothing) As SessionDetectorPaths
        Dim userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
        Dim envProfile = Environment.GetEnvironmentVariable("USERPROFILE")
        If Not String.IsNullOrWhiteSpace(envProfile) Then
            userProfile = envProfile.Trim()
        End If

        Dim codexHome = Environment.GetEnvironmentVariable("CODEX_HOME")
        Dim codexRoot = If(Not String.IsNullOrWhiteSpace(codexHome),
                           Path.Combine(codexHome.Trim(), "sessions"),
                           Path.Combine(userProfile, ".codex", "sessions"))

        Dim effectivePortfolio = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())

        Return New SessionDetectorPaths With {
            .ClaudeProjectsRoot = Path.Combine(userProfile, ".claude", "projects"),
            .AgyOccupancyRoot = Path.Combine(userProfile, ".gemini", "sza-occupancy"),
            .AgyBrainRoot = Path.Combine(userProfile, ".gemini", "antigravity-cli", "brain"),
            .CodexSessionsRoot = codexRoot,
            .GeminiSessionsRoot = Path.Combine(userProfile, ".gemini", "tmp"),
            .PortfolioRoot = effectivePortfolio,
            .ActiveWindowSeconds = 180,
            .WorkingGraceSeconds = 15
        }
    End Function
End Class

''' <summary>
''' Cross-runtime state detector and external non-robot session discovery across Claude JSONL transcripts,
''' Antigravity occupancy/transcript files, Codex/Gemini process and rollout heuristics, and pq worker slots.
''' All live transcript reads use non-locking FileShare.ReadWrite Or FileShare.Delete streams.
''' </summary>
Public NotInheritable Class SessionStateDetector
    Private Const RobotTranscriptSignature As String = "an unattended queue pass"
    Private Const TailReadBytes As Integer = 64 * 1024
    Private Const HeadReadBytes As Integer = 16 * 1024

    Private Shared ReadOnly NonAlnumRegex As New Regex("[^A-Za-z0-9]", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly CodexSessionIdRegex As New Regex("([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})", RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Sub New()
    End Sub

    Public Shared Function SanitizeClaudeProjectFolder(repoPath As String) As String
        Return NonAlnumRegex.Replace(If(repoPath, ""), "-")
    End Function

    Public Shared Function SanitizeAgyOccupancyFolder(repoPath As String) As String
        Return NonAlnumRegex.Replace(If(repoPath, ""), "-").ToLowerInvariant()
    End Function

    Public Shared Function GetClaudeTranscriptDir(repoPath As String, Optional paths As SessionDetectorPaths = Nothing) As String
        If String.IsNullOrWhiteSpace(repoPath) Then Return ""
        Dim cfg = If(paths, SessionDetectorPaths.CreateDefault())
        If String.IsNullOrWhiteSpace(cfg.ClaudeProjectsRoot) OrElse Not Directory.Exists(cfg.ClaudeProjectsRoot) Then Return ""
        Dim dir = Path.Combine(cfg.ClaudeProjectsRoot, SanitizeClaudeProjectFolder(repoPath))
        Return If(Directory.Exists(dir), dir, "")
    End Function

    Public Shared Function GetAgyOccupancyDir(repoPath As String, Optional paths As SessionDetectorPaths = Nothing) As String
        If String.IsNullOrWhiteSpace(repoPath) Then Return ""
        Dim cfg = If(paths, SessionDetectorPaths.CreateDefault())
        If String.IsNullOrWhiteSpace(cfg.AgyOccupancyRoot) OrElse Not Directory.Exists(cfg.AgyOccupancyRoot) Then Return ""
        Dim dir = Path.Combine(cfg.AgyOccupancyRoot, SanitizeAgyOccupancyFolder(repoPath))
        Return If(Directory.Exists(dir), dir, "")
    End Function

    Public Shared Function LoadPassSessionIds(Optional portfolioRoot As String = Nothing) As HashSet(Of String)
        Dim result As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        If String.IsNullOrWhiteSpace(root) Then Return result
        Dim filePath = Path.Combine(root, "run", "pass-sessions.json")
        Dim text = ReadAllTextSharedSafe(filePath)
        If String.IsNullOrWhiteSpace(text) Then Return result

        Try
            Using doc = JsonDocument.Parse(text)
                If doc.RootElement.ValueKind = JsonValueKind.Array Then
                    For Each item In doc.RootElement.EnumerateArray()
                        If item.ValueKind <> JsonValueKind.String Then Continue For
                        Dim raw = If(item.GetString(), "")
                        For Each token In raw.Split(New Char() {" "c, ControlChars.Tab, ControlChars.Cr, ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries)
                            result.Add(token)
                        Next
                    Next
                End If
            End Using
        Catch
        End Try
        Return result
    End Function

    Public Shared Function IsRobotTranscriptFile(filePath As String) As Boolean
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return False
        Try
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Dim toRead = CInt(Math.Min(1024L, fs.Length))
                If toRead <= 0 Then Return False
                Dim buf(toRead - 1) As Byte
                Dim total = 0
                While total < toRead
                    Dim n = fs.Read(buf, total, toRead - total)
                    If n <= 0 Then Exit While
                    total += n
                End While
                Dim head = Encoding.UTF8.GetString(buf, 0, total)
                Return head.Contains(RobotTranscriptSignature, StringComparison.Ordinal)
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Shared Function ClassifyClaudeTranscriptLines(
        lines As IEnumerable(Of String),
        processAlive As Boolean,
        Optional exitCode As Integer? = Nothing,
        Optional lastWriteUtc As DateTime? = Nothing,
        Optional nowUtc As DateTime? = Nothing,
        Optional workingGraceSeconds As Integer = 15
    ) As SessionStateProbeResult
        Dim res As New SessionStateProbeResult With {
            .Source = "claude-jsonl",
            .ExitCode = exitCode,
            .LastActivityUtc = lastWriteUtc
        }
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)

        Dim lastType = ""
        Dim lastStopReason = ""
        Dim lastHasToolUse = False
        Dim lastHasAskUser = False
        Dim lastIsError = False
        Dim lastResultSubtype = ""

        If lines IsNot Nothing Then
            For Each raw In lines
                Dim line = If(raw, "").Trim()
                If line.Length = 0 OrElse Not line.StartsWith("{"c) Then Continue For
                Try
                    Using doc = JsonDocument.Parse(line)
                        Dim root = doc.RootElement
                        If root.ValueKind <> JsonValueKind.Object Then Continue For

                        Dim recType = GetStr(root, "type").ToLowerInvariant()
                        If recType.Length = 0 Then Continue For

                        Dim ts = ParseIsoUtc(GetStr(root, "timestamp"))
                        If ts.HasValue Then res.LastActivityUtc = ts.Value

                        Dim sid = GetStr(root, "sessionId")
                        If sid.Length > 0 Then res.RuntimeSessionId = sid

                        Dim msgEl As JsonElement
                        If recType = "assistant" AndAlso root.TryGetProperty("message", msgEl) AndAlso msgEl.ValueKind = JsonValueKind.Object Then
                            Dim mdl = GetStr(msgEl, "model")
                            If mdl.Length > 0 AndAlso Not String.Equals(mdl, "<synthetic>", StringComparison.OrdinalIgnoreCase) Then
                                res.Model = mdl
                            End If
                            lastType = recType
                            lastStopReason = GetStr(msgEl, "stop_reason").ToLowerInvariant()
                            lastHasToolUse = False
                            lastHasAskUser = False
                            lastIsError = False
                            Dim contentEl As JsonElement
                            If msgEl.TryGetProperty("content", contentEl) AndAlso contentEl.ValueKind = JsonValueKind.Array Then
                                For Each block In contentEl.EnumerateArray()
                                    If block.ValueKind <> JsonValueKind.Object Then Continue For
                                    If String.Equals(GetStr(block, "type"), "tool_use", StringComparison.OrdinalIgnoreCase) Then
                                        lastHasToolUse = True
                                        If String.Equals(GetStr(block, "name"), "AskUserQuestion", StringComparison.OrdinalIgnoreCase) Then
                                            lastHasAskUser = True
                                        End If
                                    End If
                                Next
                            End If
                        ElseIf recType = "result" Then
                            lastType = recType
                            lastIsError = GetBool(root, "is_error")
                            lastResultSubtype = GetStr(root, "subtype").ToLowerInvariant()
                            lastHasToolUse = False
                            lastHasAskUser = False
                            lastStopReason = ""
                        ElseIf recType = "user" OrElse recType = "progress" OrElse recType = "system" Then
                            lastType = recType
                            lastHasToolUse = False
                            lastHasAskUser = False
                            lastStopReason = ""
                            lastIsError = GetBool(root, "is_error")
                        End If
                    End Using
                Catch
                End Try
            Next
        End If

        If Not processAlive Then
            If (exitCode.HasValue AndAlso exitCode.Value <> 0) OrElse
               lastIsError OrElse
               (lastType = "result" AndAlso lastResultSubtype.Contains("error", StringComparison.Ordinal)) Then
                res.State = SessionState.Failed
                res.Detail = If(exitCode.HasValue AndAlso exitCode.Value <> 0, $"Exited with code {exitCode.Value}", "Session ended with error")
            Else
                res.State = SessionState.Finished
                res.Detail = "Finished"
            End If
            Return res
        End If

        If lastType = "result" Then
            If lastIsError OrElse lastResultSubtype.Contains("error", StringComparison.Ordinal) Then
                res.State = SessionState.Failed
                res.Detail = "Error result received"
            Else
                res.State = SessionState.WaitingForInput
                res.Detail = "Turn completed; waiting for owner input"
            End If
        ElseIf lastType = "assistant" Then
            If lastHasAskUser Then
                res.State = SessionState.WaitingForInput
                res.Detail = "Waiting for owner answer (AskUserQuestion)"
            ElseIf lastStopReason = "tool_use" OrElse lastHasToolUse Then
                res.State = SessionState.Running
                res.Detail = "Executing tool call"
            ElseIf lastStopReason = "end_turn" OrElse lastStopReason = "stop_sequence" OrElse lastStopReason.Length > 0 Then
                res.State = SessionState.WaitingForInput
                res.Detail = "Waiting for owner input"
            Else
                If IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds) Then
                    res.State = SessionState.Running
                    res.Detail = "Streaming response"
                Else
                    res.State = SessionState.WaitingForInput
                    res.Detail = "Idle after assistant message"
                End If
            End If
        ElseIf lastType = "user" OrElse lastType = "progress" OrElse lastType = "system" Then
            If lastType = "system" AndAlso lastIsError Then
                res.State = SessionState.Failed
                res.Detail = "System error reported"
            Else
                res.State = SessionState.Running
                res.Detail = If(lastType = "user", "Processing prompt", "Working")
            End If
        Else
            res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
            res.Detail = If(res.State = SessionState.Running, "Starting", "Waiting for owner input")
        End If

        Return res
    End Function

    Public Shared Function ClassifyAgyTranscriptLines(
        lines As IEnumerable(Of String),
        processAlive As Boolean,
        Optional exitCode As Integer? = Nothing,
        Optional lastWriteUtc As DateTime? = Nothing,
        Optional nowUtc As DateTime? = Nothing,
        Optional workingGraceSeconds As Integer = 15
    ) As SessionStateProbeResult
        Dim res As New SessionStateProbeResult With {
            .Source = "agy-transcript",
            .ExitCode = exitCode,
            .LastActivityUtc = lastWriteUtc
        }
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)

        Dim lastType = ""
        Dim lastToolName = ""
        Dim lastHasToolCalls = False
        Dim lastHasAskQuestion = False
        Dim lastHasError = False

        If lines IsNot Nothing Then
            For Each raw In lines
                Dim line = If(raw, "").Trim()
                If line.Length = 0 OrElse Not line.StartsWith("{"c) Then Continue For
                Try
                    Using doc = JsonDocument.Parse(line)
                        Dim root = doc.RootElement
                        If root.ValueKind <> JsonValueKind.Object Then Continue For

                        Dim recType = GetStr(root, "type").ToUpperInvariant()
                        If recType.Length = 0 Then Continue For

                        Dim ts = ParseIsoUtc(GetStr(root, "created_at"))
                        If Not ts.HasValue Then ts = ParseIsoUtc(GetStr(root, "timestamp"))
                        If ts.HasValue Then res.LastActivityUtc = ts.Value

                        Dim mdl = GetStr(root, "model")
                        If mdl.Length > 0 Then res.Model = mdl

                        lastType = recType
                        lastToolName = ""
                        lastHasToolCalls = False
                        lastHasAskQuestion = False
                        lastHasError = (recType = "ERROR" OrElse recType = "FAILED" OrElse GetStr(root, "error").Length > 0)

                        If recType = "TOOL_CALL" Then
                            lastToolName = GetStr(root, "name")
                            If lastToolName.Length = 0 Then lastToolName = GetStr(root, "tool")
                            If String.Equals(lastToolName, "ask_question", StringComparison.OrdinalIgnoreCase) Then
                                lastHasAskQuestion = True
                            End If
                        ElseIf recType = "PLANNER_RESPONSE" Then
                            Dim callsEl As JsonElement
                            If root.TryGetProperty("tool_calls", callsEl) AndAlso callsEl.ValueKind = JsonValueKind.Array AndAlso callsEl.GetArrayLength() > 0 Then
                                lastHasToolCalls = True
                                For Each callEl In callsEl.EnumerateArray()
                                    If callEl.ValueKind <> JsonValueKind.Object Then Continue For
                                    Dim nm = GetStr(callEl, "name")
                                    If String.Equals(nm, "ask_question", StringComparison.OrdinalIgnoreCase) Then
                                        lastHasAskQuestion = True
                                    End If
                                Next
                            End If
                        End If
                    End Using
                Catch
                End Try
            Next
        End If

        If Not processAlive Then
            If (exitCode.HasValue AndAlso exitCode.Value <> 0) OrElse lastHasError Then
                res.State = SessionState.Failed
                res.Detail = If(exitCode.HasValue AndAlso exitCode.Value <> 0, $"Exited with code {exitCode.Value}", "Session ended with error")
            Else
                res.State = SessionState.Finished
                res.Detail = "Finished"
            End If
            Return res
        End If

        Select Case lastType
            Case "ERROR", "FAILED"
                res.State = SessionState.Failed
                res.Detail = "Error in Antigravity session"
            Case "USER_INPUT", "TOOL_RESULT", "CHECKPOINT"
                res.State = SessionState.Running
                res.Detail = If(lastType = "USER_INPUT", "Processing prompt", "Working")
            Case "TOOL_CALL"
                If lastHasAskQuestion Then
                    res.State = SessionState.WaitingForInput
                    res.Detail = "Waiting for owner answer (ask_question)"
                Else
                    res.State = SessionState.Running
                    res.Detail = If(lastToolName.Length > 0, $"Running tool {lastToolName}", "Running tool")
                End If
            Case "PLANNER_RESPONSE"
                If lastHasAskQuestion Then
                    res.State = SessionState.WaitingForInput
                    res.Detail = "Waiting for owner answer (ask_question)"
                ElseIf lastHasToolCalls Then
                    res.State = SessionState.Running
                    res.Detail = "Executing tool call"
                Else
                    res.State = SessionState.WaitingForInput
                    res.Detail = "Waiting for owner input"
                End If
            Case "COMPLETED", "SESSION_END"
                res.State = SessionState.WaitingForInput
                res.Detail = "Waiting for owner input"
            Case Else
                res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
                res.Detail = If(res.State = SessionState.Running, "Working", "Waiting for owner input")
        End Select

        Return res
    End Function

    Public Shared Function ClassifyCodexRolloutLines(
        lines As IEnumerable(Of String),
        processAlive As Boolean,
        Optional exitCode As Integer? = Nothing,
        Optional lastWriteUtc As DateTime? = Nothing,
        Optional nowUtc As DateTime? = Nothing,
        Optional workingGraceSeconds As Integer = 15
    ) As SessionStateProbeResult
        Dim res As New SessionStateProbeResult With {
            .Source = "codex-rollout",
            .ExitCode = exitCode,
            .LastActivityUtc = lastWriteUtc
        }
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)

        Dim lastCategory = ""
        Dim lastPayloadType = ""
        Dim lastRole = ""
        Dim lastIsError = False

        If lines IsNot Nothing Then
            For Each raw In lines
                Dim line = If(raw, "").Trim()
                If line.Length = 0 OrElse Not line.StartsWith("{"c) Then Continue For
                Try
                    Using doc = JsonDocument.Parse(line)
                        Dim root = doc.RootElement
                        If root.ValueKind <> JsonValueKind.Object Then Continue For

                        Dim ts = ParseIsoUtc(GetStr(root, "timestamp"))
                        If ts.HasValue Then res.LastActivityUtc = ts.Value

                        Dim recType = GetStr(root, "type").ToLowerInvariant()
                        Dim payloadEl As JsonElement
                        If Not root.TryGetProperty("payload", payloadEl) OrElse payloadEl.ValueKind <> JsonValueKind.Object Then
                            Continue For
                        End If

                        If recType = "turn_context" Then
                            Dim mdl = GetStr(payloadEl, "model")
                            If mdl.Length > 0 Then res.Model = mdl
                        ElseIf recType = "session_meta" Then
                            Dim sid = GetStr(payloadEl, "id")
                            If sid.Length > 0 Then res.RuntimeSessionId = sid
                        ElseIf recType = "event_msg" Then
                            Dim pType = GetStr(payloadEl, "type").ToLowerInvariant()
                            If pType.Length > 0 Then
                                lastCategory = recType
                                lastPayloadType = pType
                                lastRole = ""
                                lastIsError = (pType = "error" OrElse pType = "task_failed" OrElse pType = "turn_aborted")
                            End If
                        ElseIf recType = "response_item" Then
                            Dim pType = GetStr(payloadEl, "type").ToLowerInvariant()
                            If pType.Length > 0 Then
                                lastCategory = recType
                                lastPayloadType = pType
                                lastRole = GetStr(payloadEl, "role").ToLowerInvariant()
                                lastIsError = False
                            End If
                        End If
                    End Using
                Catch
                End Try
            Next
        End If

        If Not processAlive Then
            If (exitCode.HasValue AndAlso exitCode.Value <> 0) OrElse lastIsError Then
                res.State = SessionState.Failed
                res.Detail = If(exitCode.HasValue AndAlso exitCode.Value <> 0, $"Exited with code {exitCode.Value}", $"Codex ended ({lastPayloadType})")
            Else
                res.State = SessionState.Finished
                res.Detail = "Finished"
            End If
            Return res
        End If

        If lastCategory = "event_msg" Then
            Select Case lastPayloadType
                Case "error", "task_failed", "turn_aborted"
                    res.State = SessionState.Failed
                    res.Detail = $"Codex event: {lastPayloadType}"
                Case "task_complete", "turn_complete", "agent_message"
                    res.State = SessionState.WaitingForInput
                    res.Detail = "Waiting for owner input"
                Case "user_message", "agent_reasoning", "token_count", "exec_command_begin", "task_started", "exec_command_end"
                    res.State = SessionState.Running
                    res.Detail = $"Codex working ({lastPayloadType})"
                Case Else
                    res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
                    res.Detail = If(res.State = SessionState.Running, "Working", "Waiting for owner input")
            End Select
        ElseIf lastCategory = "response_item" Then
            Select Case lastPayloadType
                Case "function_call", "custom_tool_call", "function_call_output"
                    res.State = SessionState.Running
                    res.Detail = "Executing tool call"
                Case "message"
                    If lastRole = "assistant" Then
                        res.State = SessionState.WaitingForInput
                        res.Detail = "Waiting for owner input"
                    Else
                        res.State = SessionState.Running
                        res.Detail = "Processing prompt"
                    End If
                Case Else
                    res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
                    res.Detail = If(res.State = SessionState.Running, "Working", "Waiting for owner input")
            End Select
        Else
            res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
            res.Detail = If(res.State = SessionState.Running, "Working", "Waiting for owner input")
        End If

        Return res
    End Function

    Public Shared Function ClassifyGeminiHeuristic(
        lines As IEnumerable(Of String),
        processAlive As Boolean,
        Optional exitCode As Integer? = Nothing,
        Optional lastWriteUtc As DateTime? = Nothing,
        Optional startedAtUtc As DateTime? = Nothing,
        Optional nowUtc As DateTime? = Nothing,
        Optional workingGraceSeconds As Integer = 15
    ) As SessionStateProbeResult
        Dim res As New SessionStateProbeResult With {
            .Source = "gemini-heuristic",
            .ExitCode = exitCode,
            .LastActivityUtc = If(lastWriteUtc, startedAtUtc)
        }
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)

        Dim lastMsgType = ""
        Dim lastHasToolCalls = False
        Dim hasAnyMessage = False

        If lines IsNot Nothing Then
            Dim allText = String.Join(Environment.NewLine, lines).Trim()
            If allText.StartsWith("{"c) Then
                Try
                    Using doc = JsonDocument.Parse(allText)
                        Dim messagesEl As JsonElement
                        If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                           doc.RootElement.TryGetProperty("messages", messagesEl) AndAlso
                           messagesEl.ValueKind = JsonValueKind.Array Then
                            For Each msg In messagesEl.EnumerateArray()
                                If msg.ValueKind <> JsonValueKind.Object Then Continue For
                                hasAnyMessage = True
                                lastMsgType = GetStr(msg, "type").ToLowerInvariant()
                                Dim mdl = GetStr(msg, "model")
                                If mdl.Length > 0 Then res.Model = mdl
                                Dim ts = ParseIsoUtc(GetStr(msg, "timestamp"))
                                If ts.HasValue Then res.LastActivityUtc = ts.Value
                                Dim tcEl As JsonElement
                                lastHasToolCalls = msg.TryGetProperty("toolCalls", tcEl) AndAlso tcEl.ValueKind = JsonValueKind.Array AndAlso tcEl.GetArrayLength() > 0
                            Next
                        End If
                    End Using
                Catch
                End Try
            End If

            If Not hasAnyMessage Then
                For Each raw In lines
                    Dim line = If(raw, "").Trim()
                    If line.Length = 0 OrElse Not line.StartsWith("{"c) Then Continue For
                    Try
                        Using doc = JsonDocument.Parse(line)
                            Dim root = doc.RootElement
                            If root.ValueKind <> JsonValueKind.Object Then Continue For
                            Dim msgType = GetStr(root, "type").ToLowerInvariant()
                            If msgType.Length = 0 Then msgType = GetStr(root, "role").ToLowerInvariant()
                            If msgType.Length = 0 Then Continue For
                            hasAnyMessage = True
                            lastMsgType = msgType
                            Dim mdl = GetStr(root, "model")
                            If mdl.Length > 0 Then res.Model = mdl
                            Dim ts = ParseIsoUtc(GetStr(root, "timestamp"))
                            If ts.HasValue Then res.LastActivityUtc = ts.Value
                            Dim tcEl As JsonElement
                            lastHasToolCalls = root.TryGetProperty("toolCalls", tcEl) AndAlso tcEl.ValueKind = JsonValueKind.Array AndAlso tcEl.GetArrayLength() > 0
                        End Using
                    Catch
                    End Try
                Next
            End If
        End If

        If Not processAlive Then
            If (exitCode.HasValue AndAlso exitCode.Value <> 0) OrElse lastMsgType = "error" Then
                res.State = SessionState.Failed
                res.Detail = If(exitCode.HasValue AndAlso exitCode.Value <> 0, $"Exited with code {exitCode.Value}", "Gemini session ended with error")
            Else
                res.State = SessionState.Finished
                res.Detail = "Finished"
            End If
            Return res
        End If

        If hasAnyMessage Then
            Select Case lastMsgType
                Case "error"
                    res.State = SessionState.Failed
                    res.Detail = "Error in Gemini session"
                Case "user"
                    res.State = SessionState.Running
                    res.Detail = "Processing prompt"
                Case "gemini", "model", "assistant"
                    If lastHasToolCalls Then
                        res.State = SessionState.Running
                        res.Detail = "Executing tool call"
                    Else
                        res.State = SessionState.WaitingForInput
                        res.Detail = "Waiting for owner input"
                    End If
                Case Else
                    res.State = If(IsWithinGrace(res.LastActivityUtc, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
                    res.Detail = If(res.State = SessionState.Running, "Working", "Waiting for owner input")
            End Select
        Else
            Dim referenceTime = If(lastWriteUtc, startedAtUtc)
            res.State = If(IsWithinGrace(referenceTime, refNow, workingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
            res.Detail = If(res.State = SessionState.Running, "Running Gemini process", "Gemini process waiting for input")
        End If

        Return res
    End Function

    Public Shared Function ClassifyRobotWorkerState(
        record As SessionRecord,
        workers As IEnumerable(Of WorkerInfo),
        Optional recentPasses As IEnumerable(Of PassInfo) = Nothing,
        Optional processAlive As Boolean = False,
        Optional exitCode As Integer? = Nothing
    ) As SessionStateProbeResult
        Dim res As New SessionStateProbeResult With {
            .Source = "pq-worker",
            .ExitCode = exitCode
        }
        If record Is Nothing Then
            res.State = SessionState.Finished
            Return res
        End If

        If workers IsNot Nothing Then
            For Each w In workers
                If w Is Nothing OrElse Not w.Alive Then Continue For
                Dim pidMatch = (record.ProcessId > 0 AndAlso w.Pid = record.ProcessId)
                Dim repoMatch = (Not String.IsNullOrWhiteSpace(record.RepoKey) AndAlso String.Equals(w.Repository, record.RepoKey, StringComparison.OrdinalIgnoreCase))
                Dim ticketMatch = (record.Scope = SessionScopeKind.Ticket AndAlso repoMatch AndAlso
                                   Not String.IsNullOrWhiteSpace(record.TicketId) AndAlso
                                   String.Equals(w.Ticket, record.TicketId, StringComparison.OrdinalIgnoreCase))
                Dim projectMatch = (record.Scope = SessionScopeKind.Project AndAlso repoMatch)

                If pidMatch OrElse ticketMatch OrElse projectMatch Then
                    res.State = SessionState.Running
                    res.Model = If(w.Model, "")
                    res.Detail = $"Worker slot {w.Slot.ToString(CultureInfo.InvariantCulture)} ({w.Agent}{If(String.IsNullOrWhiteSpace(w.Model), "", "/" & w.Model)})"
                    Return res
                End If
            Next
        End If

        If processAlive Then
            res.State = SessionState.Running
            res.Detail = "Robot pass process active"
            Return res
        End If

        Dim startedUtc = ParseIsoUtc(record.StartedAtUtc)
        If recentPasses IsNot Nothing Then
            Dim bestPass As PassInfo = Nothing
            Dim bestTime As DateTime = DateTime.MinValue
            For Each p In recentPasses
                If p Is Nothing Then Continue For
                If Not String.Equals(p.Repo, record.RepoKey, StringComparison.OrdinalIgnoreCase) Then Continue For
                If record.Scope = SessionScopeKind.Ticket AndAlso Not String.Equals(p.Id, record.TicketId, StringComparison.OrdinalIgnoreCase) Then Continue For
                Dim finUtc = ParseIsoUtc(p.FinishedAt)
                If Not finUtc.HasValue Then Continue For
                If startedUtc.HasValue AndAlso finUtc.Value < startedUtc.Value.AddSeconds(-5) Then Continue For
                If finUtc.Value > bestTime Then
                    bestTime = finUtc.Value
                    bestPass = p
                End If
            Next

            If bestPass IsNot Nothing Then
                Dim cls = PortfolioState.ClassifyPassOutcome(bestPass.Outcome, bestPass.Moved)
                res.State = If(cls = "danger", SessionState.Failed, SessionState.Finished)
                res.ExitCode = bestPass.ExitCode
                res.Model = If(bestPass.Model, "")
                res.LastActivityUtc = bestTime
                res.Detail = PortfolioState.FormatPassOutcomeLabel(bestPass.Outcome, bestPass.Moved)
                Return res
            End If
        End If

        If exitCode.HasValue AndAlso exitCode.Value <> 0 Then
            res.State = SessionState.Failed
            res.Detail = $"Robot pass exited with code {exitCode.Value}"
        Else
            res.State = SessionState.Finished
            res.Detail = "Robot pass finished"
        End If
        Return res
    End Function

    Public Shared Function DetectState(
        record As SessionRecord,
        Optional host As ISessionHostAdapter = Nothing,
        Optional paths As SessionDetectorPaths = Nothing,
        Optional workers As IEnumerable(Of WorkerInfo) = Nothing,
        Optional recentPasses As IEnumerable(Of PassInfo) = Nothing,
        Optional nowUtc As DateTime? = Nothing
    ) As SessionStateProbeResult
        If record Is Nothing Then
            Return New SessionStateProbeResult With {.State = SessionState.Finished, .Source = "none"}
        End If

        Dim cfg = If(paths, SessionDetectorPaths.CreateDefault())
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)
        Dim effectiveHost = If(host, SessionHostRegistry.ResolveHost(record.HostId))
        Dim processAlive As Boolean
        If record.IsExternalDiscovered AndAlso record.ProcessId <= 0 Then
            Dim lastUtc = ParseIsoUtc(record.LastActivityAtUtc)
            processAlive = lastUtc.HasValue AndAlso (refNow - lastUtc.Value).TotalSeconds <= cfg.ActiveWindowSeconds
        Else
            processAlive = If(effectiveHost IsNot Nothing, effectiveHost.IsAlive(record), ExternalTerminalSessionHost.IsSameProcessAlive(record.ProcessId, Nothing))
        End If

        Select Case record.Runtime
            Case SessionRuntimeKind.Claude
                Dim txPath = FindClaudeTranscriptForRecord(record, cfg)
                If txPath.Length > 0 Then
                    Dim lines = ReadTailLinesShared(txPath, TailReadBytes)
                    Dim lastWrite = GetLastWriteUtcSafe(txPath)
                    Dim probe = ClassifyClaudeTranscriptLines(lines, processAlive, record.ExitCode, lastWrite, refNow, cfg.WorkingGraceSeconds)
                    If probe.RuntimeSessionId.Length = 0 Then probe.RuntimeSessionId = Path.GetFileNameWithoutExtension(txPath)
                    Return probe
                End If

            Case SessionRuntimeKind.Antigravity
                Dim txPath = FindAgyTranscriptForRecord(record, cfg)
                If txPath.Length > 0 Then
                    Dim lines = ReadTailLinesShared(txPath, TailReadBytes)
                    Dim lastWrite = GetLastWriteUtcSafe(txPath)
                    Return ClassifyAgyTranscriptLines(lines, processAlive, record.ExitCode, lastWrite, refNow, cfg.WorkingGraceSeconds)
                End If

            Case SessionRuntimeKind.Codex
                Dim rolloutPath = FindCodexRolloutForRecord(record, cfg)
                If rolloutPath.Length > 0 Then
                    Dim lines = ReadTailLinesShared(rolloutPath, TailReadBytes)
                    Dim lastWrite = GetLastWriteUtcSafe(rolloutPath)
                    Dim probe = ClassifyCodexRolloutLines(lines, processAlive, record.ExitCode, lastWrite, refNow, cfg.WorkingGraceSeconds)
                    If probe.RuntimeSessionId.Length = 0 Then
                        Dim m = CodexSessionIdRegex.Match(Path.GetFileNameWithoutExtension(rolloutPath))
                        If m.Success Then probe.RuntimeSessionId = m.Groups(1).Value
                    End If
                    Return probe
                End If

            Case SessionRuntimeKind.Gemini
                Dim startedUtc = ParseIsoUtc(record.StartedAtUtc)
                Dim chatPath = FindGeminiSessionFileForRecord(record, cfg)
                If chatPath.Length > 0 Then
                    Dim lines = ReadTailLinesShared(chatPath, TailReadBytes)
                    Dim lastWrite = GetLastWriteUtcSafe(chatPath)
                    Return ClassifyGeminiHeuristic(lines, processAlive, record.ExitCode, lastWrite, startedUtc, refNow, cfg.WorkingGraceSeconds)
                End If
                Return ClassifyGeminiHeuristic(Nothing, processAlive, record.ExitCode, ParseIsoUtc(record.LastActivityAtUtc), startedUtc, refNow, cfg.WorkingGraceSeconds)

            Case SessionRuntimeKind.RobotPass
                Return ClassifyRobotWorkerState(record, workers, recentPasses, processAlive, record.ExitCode)
        End Select

        ' Generic process-only fallback when no transcript file is found yet.
        Dim fallback As New SessionStateProbeResult With {
            .Source = "process-fallback",
            .ExitCode = record.ExitCode,
            .LastActivityUtc = ParseIsoUtc(record.LastActivityAtUtc)
        }
        If Not processAlive Then
            fallback.State = If(record.ExitCode.HasValue AndAlso record.ExitCode.Value <> 0, SessionState.Failed, SessionState.Finished)
            fallback.Detail = If(fallback.State = SessionState.Failed, $"Exited with code {record.ExitCode.Value}", "Finished")
        Else
            Dim startedUtc = ParseIsoUtc(record.StartedAtUtc)
            fallback.State = If(IsWithinGrace(startedUtc, refNow, cfg.WorkingGraceSeconds), SessionState.Running, SessionState.WaitingForInput)
            fallback.Detail = If(fallback.State = SessionState.Running, "Process running", "Active process")
        End If
        Return fallback
    End Function

    Public Shared Function DiscoverExternalSessions(
        repos As IEnumerable(Of RepoInfo),
        Optional trackedRecords As IEnumerable(Of SessionRecord) = Nothing,
        Optional paths As SessionDetectorPaths = Nothing,
        Optional nowUtc As DateTime? = Nothing
    ) As List(Of SessionRecord)
        Dim discovered As New List(Of SessionRecord)()
        If repos Is Nothing Then Return discovered

        Dim cfg = If(paths, SessionDetectorPaths.CreateDefault())
        Dim refNow = If(nowUtc.HasValue, DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc), DateTime.UtcNow)
        Dim cutoffUtc = refNow.AddSeconds(-Math.Max(10, cfg.ActiveWindowSeconds))
        Dim passSessions = LoadPassSessionIds(cfg.PortfolioRoot)

        Dim knownRuntimeIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If trackedRecords IsNot Nothing Then
            For Each rec In trackedRecords
                If rec Is Nothing OrElse String.IsNullOrWhiteSpace(rec.RuntimeSessionId) Then Continue For
                knownRuntimeIds.Add(rec.RuntimeSessionId.Trim())
            Next
        End If

        Dim repoList = repos.Where(Function(r) r IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(r.Path)).ToList()
        For Each repo In repoList
            DiscoverClaudeForRepo(repo, cfg, cutoffUtc, refNow, passSessions, knownRuntimeIds, discovered)
            DiscoverAgyForRepo(repo, cfg, cutoffUtc, refNow, passSessions, knownRuntimeIds, discovered)
        Next

        DiscoverCodexForRepos(repoList, cfg, cutoffUtc, refNow, passSessions, knownRuntimeIds, discovered)
        Return discovered
    End Function

    Private Shared Sub DiscoverClaudeForRepo(
        repo As RepoInfo,
        cfg As SessionDetectorPaths,
        cutoffUtc As DateTime,
        refNow As DateTime,
        passSessions As HashSet(Of String),
        knownRuntimeIds As HashSet(Of String),
        discovered As List(Of SessionRecord)
    )
        Dim dir = GetClaudeTranscriptDir(repo.Path, cfg)
        If dir.Length = 0 Then Return

        Dim files As String()
        Try
            files = Directory.GetFiles(dir, "*.jsonl", SearchOption.TopDirectoryOnly)
        Catch
            Return
        End Try

        For Each f In files
            Dim sid = Path.GetFileNameWithoutExtension(f)
            If sid.Length = 0 OrElse passSessions.Contains(sid) OrElse knownRuntimeIds.Contains(sid) Then Continue For
            Dim lastWrite = GetLastWriteUtcSafe(f)
            If Not lastWrite.HasValue OrElse lastWrite.Value < cutoffUtc Then Continue For
            If IsRobotTranscriptFile(f) Then Continue For

            Dim lines = ReadTailLinesShared(f, TailReadBytes)
            Dim probe = ClassifyClaudeTranscriptLines(lines, processAlive:=True, exitCode:=Nothing, lastWriteUtc:=lastWrite, nowUtc:=refNow, workingGraceSeconds:=cfg.WorkingGraceSeconds)
            knownRuntimeIds.Add(sid)

            discovered.Add(New SessionRecord With {
                .SessionId = $"ext-claude-{sid}",
                .RuntimeSessionId = sid,
                .Scope = SessionScopeKind.Project,
                .Runtime = SessionRuntimeKind.Claude,
                .State = probe.State,
                .Safety = SessionSafetyKind.Routine,
                .RepoKey = repo.Key,
                .RepoPath = repo.Path,
                .PresetName = "External session",
                .Model = probe.Model,
                .HostId = ExternalTerminalSessionHost.DefaultHostId,
                .IsExternalDiscovered = True,
                .StartedAtUtc = lastWrite.Value.ToString("O", CultureInfo.InvariantCulture),
                .LastActivityAtUtc = If(probe.LastActivityUtc, lastWrite.Value).ToString("O", CultureInfo.InvariantCulture),
                .StatusDetail = probe.Detail
            })
        Next
    End Sub

    Private Shared Sub DiscoverAgyForRepo(
        repo As RepoInfo,
        cfg As SessionDetectorPaths,
        cutoffUtc As DateTime,
        refNow As DateTime,
        passSessions As HashSet(Of String),
        knownRuntimeIds As HashSet(Of String),
        discovered As List(Of SessionRecord)
    )
        Dim dir = GetAgyOccupancyDir(repo.Path, cfg)
        If dir.Length = 0 Then Return

        Dim files As String()
        Try
            files = Directory.GetFiles(dir, "*.json", SearchOption.TopDirectoryOnly)
        Catch
            Return
        End Try

        For Each f In files
            Dim sid = Path.GetFileNameWithoutExtension(f)
            If sid.Length = 0 OrElse passSessions.Contains(sid) OrElse knownRuntimeIds.Contains(sid) Then Continue For

            Dim txPath = ""
            Dim text = ReadAllTextSharedSafe(f)
            If text.Length > 0 Then
                Try
                    Using doc = JsonDocument.Parse(text)
                        If doc.RootElement.ValueKind = JsonValueKind.Object Then
                            txPath = GetStr(doc.RootElement, "transcript")
                        End If
                    End Using
                Catch
                    Continue For
                End Try
            End If

            Dim targetFile = If(txPath.Length > 0 AndAlso File.Exists(txPath), txPath, f)
            Dim lastWrite = GetLastWriteUtcSafe(targetFile)
            If Not lastWrite.HasValue OrElse lastWrite.Value < cutoffUtc Then Continue For
            If txPath.Length > 0 AndAlso File.Exists(txPath) AndAlso IsRobotTranscriptFile(txPath) Then Continue For

            Dim probe As SessionStateProbeResult
            If txPath.Length > 0 AndAlso File.Exists(txPath) Then
                probe = ClassifyAgyTranscriptLines(ReadTailLinesShared(txPath, TailReadBytes), processAlive:=True, exitCode:=Nothing, lastWriteUtc:=lastWrite, nowUtc:=refNow, workingGraceSeconds:=cfg.WorkingGraceSeconds)
            Else
                probe = New SessionStateProbeResult With {
                    .State = If(IsWithinGrace(lastWrite, refNow, cfg.WorkingGraceSeconds), SessionState.Running, SessionState.WaitingForInput),
                    .LastActivityUtc = lastWrite,
                    .Detail = "External Antigravity session",
                    .Source = "agy-occupancy"
                }
            End If

            knownRuntimeIds.Add(sid)
            discovered.Add(New SessionRecord With {
                .SessionId = $"ext-agy-{sid}",
                .RuntimeSessionId = sid,
                .Scope = SessionScopeKind.Project,
                .Runtime = SessionRuntimeKind.Antigravity,
                .State = probe.State,
                .Safety = SessionSafetyKind.Routine,
                .RepoKey = repo.Key,
                .RepoPath = repo.Path,
                .PresetName = "External session",
                .Model = probe.Model,
                .HostId = ExternalTerminalSessionHost.DefaultHostId,
                .IsExternalDiscovered = True,
                .StartedAtUtc = lastWrite.Value.ToString("O", CultureInfo.InvariantCulture),
                .LastActivityAtUtc = If(probe.LastActivityUtc, lastWrite.Value).ToString("O", CultureInfo.InvariantCulture),
                .StatusDetail = probe.Detail
            })
        Next
    End Sub

    Private Shared Sub DiscoverCodexForRepos(
        repos As List(Of RepoInfo),
        cfg As SessionDetectorPaths,
        cutoffUtc As DateTime,
        refNow As DateTime,
        passSessions As HashSet(Of String),
        knownRuntimeIds As HashSet(Of String),
        discovered As List(Of SessionRecord)
    )
        If repos.Count = 0 OrElse String.IsNullOrWhiteSpace(cfg.CodexSessionsRoot) OrElse Not Directory.Exists(cfg.CodexSessionsRoot) Then Return

        Dim files As String()
        Try
            files = Directory.GetFiles(cfg.CodexSessionsRoot, "rollout-*.jsonl", SearchOption.AllDirectories)
        Catch
            Return
        End Try

        For Each f In files
            Dim lastWrite = GetLastWriteUtcSafe(f)
            If Not lastWrite.HasValue OrElse lastWrite.Value < cutoffUtc Then Continue For

            Dim sid = ""
            Dim match = CodexSessionIdRegex.Match(Path.GetFileNameWithoutExtension(f))
            If match.Success Then sid = match.Groups(1).Value
            If sid.Length > 0 AndAlso (passSessions.Contains(sid) OrElse knownRuntimeIds.Contains(sid)) Then Continue For

            Dim headLines = ReadHeadLinesShared(f, 8, HeadReadBytes)
            Dim cwd = ExtractCodexCwd(headLines)
            If cwd.Length = 0 Then Continue For

            Dim matchedRepo = FindMatchingRepoByPath(repos, cwd)
            If matchedRepo Is Nothing Then Continue For
            If IsRobotTranscriptFile(f) Then Continue For

            Dim lines = ReadTailLinesShared(f, TailReadBytes)
            Dim probe = ClassifyCodexRolloutLines(lines, processAlive:=True, exitCode:=Nothing, lastWriteUtc:=lastWrite, nowUtc:=refNow, workingGraceSeconds:=cfg.WorkingGraceSeconds)
            If sid.Length = 0 Then sid = probe.RuntimeSessionId
            If sid.Length = 0 Then sid = Path.GetFileNameWithoutExtension(f)
            If passSessions.Contains(sid) OrElse knownRuntimeIds.Contains(sid) Then Continue For

            knownRuntimeIds.Add(sid)
            discovered.Add(New SessionRecord With {
                .SessionId = $"ext-codex-{sid}",
                .RuntimeSessionId = sid,
                .Scope = SessionScopeKind.Project,
                .Runtime = SessionRuntimeKind.Codex,
                .State = probe.State,
                .Safety = SessionSafetyKind.Routine,
                .RepoKey = matchedRepo.Key,
                .RepoPath = matchedRepo.Path,
                .PresetName = "External session",
                .Model = probe.Model,
                .HostId = ExternalTerminalSessionHost.DefaultHostId,
                .IsExternalDiscovered = True,
                .StartedAtUtc = lastWrite.Value.ToString("O", CultureInfo.InvariantCulture),
                .LastActivityAtUtc = If(probe.LastActivityUtc, lastWrite.Value).ToString("O", CultureInfo.InvariantCulture),
                .StatusDetail = probe.Detail
            })
        Next
    End Sub

    Private Shared Function FindClaudeTranscriptForRecord(record As SessionRecord, cfg As SessionDetectorPaths) As String
        Dim dir = GetClaudeTranscriptDir(record.RepoPath, cfg)
        If dir.Length = 0 Then Return ""

        If Not String.IsNullOrWhiteSpace(record.RuntimeSessionId) Then
            Dim exact = Path.Combine(dir, record.RuntimeSessionId.Trim() & ".jsonl")
            If File.Exists(exact) Then Return exact
        End If

        Dim startedUtc = ParseIsoUtc(record.StartedAtUtc)
        Return FindNewestFileSince(dir, "*.jsonl", startedUtc, SearchOption.TopDirectoryOnly)
    End Function

    Private Shared Function FindAgyTranscriptForRecord(record As SessionRecord, cfg As SessionDetectorPaths) As String
        Dim occDir = GetAgyOccupancyDir(record.RepoPath, cfg)
        If occDir.Length > 0 AndAlso Not String.IsNullOrWhiteSpace(record.RuntimeSessionId) Then
            Dim occFile = Path.Combine(occDir, record.RuntimeSessionId.Trim() & ".json")
            Dim occText = ReadAllTextSharedSafe(occFile)
            If occText.Length > 0 Then
                Try
                    Using doc = JsonDocument.Parse(occText)
                        Dim tx = GetStr(doc.RootElement, "transcript")
                        If tx.Length > 0 AndAlso File.Exists(tx) Then Return tx
                    End Using
                Catch
                End Try
            End If
        End If

        If Not String.IsNullOrWhiteSpace(cfg.AgyBrainRoot) AndAlso Directory.Exists(cfg.AgyBrainRoot) AndAlso Not String.IsNullOrWhiteSpace(record.RuntimeSessionId) Then
            Dim txFull = Path.Combine(cfg.AgyBrainRoot, record.RuntimeSessionId.Trim(), ".system_generated", "logs", "transcript_full.jsonl")
            If File.Exists(txFull) Then Return txFull
            Dim txCompact = Path.Combine(cfg.AgyBrainRoot, record.RuntimeSessionId.Trim(), ".system_generated", "logs", "transcript.jsonl")
            If File.Exists(txCompact) Then Return txCompact
        End If

        Return ""
    End Function

    Private Shared Function FindCodexRolloutForRecord(record As SessionRecord, cfg As SessionDetectorPaths) As String
        If String.IsNullOrWhiteSpace(cfg.CodexSessionsRoot) OrElse Not Directory.Exists(cfg.CodexSessionsRoot) Then Return ""
        If Not String.IsNullOrWhiteSpace(record.RuntimeSessionId) Then
            Try
                Dim matches = Directory.GetFiles(cfg.CodexSessionsRoot, $"rollout-*-{record.RuntimeSessionId.Trim()}.jsonl", SearchOption.AllDirectories)
                If matches.Length > 0 Then Return matches(0)
            Catch
            End Try
        End If
        Return ""
    End Function

    Private Shared Function FindGeminiSessionFileForRecord(record As SessionRecord, cfg As SessionDetectorPaths) As String
        If String.IsNullOrWhiteSpace(cfg.GeminiSessionsRoot) OrElse Not Directory.Exists(cfg.GeminiSessionsRoot) Then Return ""
        If Not String.IsNullOrWhiteSpace(record.RuntimeSessionId) Then
            Try
                Dim matches = Directory.GetFiles(cfg.GeminiSessionsRoot, $"*{record.RuntimeSessionId.Trim()}*.json*", SearchOption.AllDirectories)
                If matches.Length > 0 Then Return matches(0)
            Catch
            End Try
        End If
        Return ""
    End Function

    Private Shared Function FindNewestFileSince(dir As String, pattern As String, sinceUtc As DateTime?, optionMode As SearchOption) As String
        Try
            Dim files = Directory.GetFiles(dir, pattern, optionMode)
            Dim best = ""
            Dim bestTime = DateTime.MinValue
            Dim cutoff = If(sinceUtc.HasValue, sinceUtc.Value.AddSeconds(-5), DateTime.MinValue)
            For Each f In files
                Dim t = GetLastWriteUtcSafe(f)
                If Not t.HasValue OrElse t.Value < cutoff Then Continue For
                If t.Value > bestTime Then
                    bestTime = t.Value
                    best = f
                End If
            Next
            Return best
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function ExtractCodexCwd(lines As IEnumerable(Of String)) As String
        If lines Is Nothing Then Return ""
        For Each raw In lines
            Dim line = If(raw, "").Trim()
            If line.Length = 0 OrElse Not line.StartsWith("{"c) Then Continue For
            Try
                Using doc = JsonDocument.Parse(line)
                    Dim root = doc.RootElement
                    If root.ValueKind <> JsonValueKind.Object Then Continue For
                    Dim recType = GetStr(root, "type").ToLowerInvariant()
                    Dim payloadEl As JsonElement
                    If (recType = "session_meta" OrElse recType = "turn_context") AndAlso
                       root.TryGetProperty("payload", payloadEl) AndAlso
                       payloadEl.ValueKind = JsonValueKind.Object Then
                        Dim cwd = GetStr(payloadEl, "cwd")
                        If cwd.Length > 0 Then Return cwd
                    End If
                End Using
            Catch
            End Try
        Next
        Return ""
    End Function

    Private Shared Function FindMatchingRepoByPath(repos As List(Of RepoInfo), candidatePath As String) As RepoInfo
        Dim normCandidate = NormalizePath(candidatePath)
        If normCandidate.Length = 0 Then Return Nothing

        Dim best As RepoInfo = Nothing
        Dim bestLen = -1
        For Each r In repos
            Dim normRepo = NormalizePath(r.Path)
            If normRepo.Length = 0 Then Continue For
            If String.Equals(normCandidate, normRepo, StringComparison.OrdinalIgnoreCase) OrElse
               normCandidate.StartsWith(normRepo & Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) Then
                If normRepo.Length > bestLen Then
                    bestLen = normRepo.Length
                    best = r
                End If
            End If
        Next
        Return best
    End Function

    Private Shared Function NormalizePath(pathValue As String) As String
        If String.IsNullOrWhiteSpace(pathValue) Then Return ""
        Try
            Return Path.GetFullPath(pathValue.Trim()).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
        Catch
            Return pathValue.Trim().TrimEnd("\"c, "/"c)
        End Try
    End Function

    Private Shared Function IsWithinGrace(activityUtc As DateTime?, nowUtc As DateTime, graceSeconds As Integer) As Boolean
        If Not activityUtc.HasValue Then Return False
        Return (nowUtc - activityUtc.Value).TotalSeconds <= Math.Max(1, graceSeconds)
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

    Private Shared Function ReadTailLinesShared(filePath As String, maxBytes As Integer) As String()
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return Array.Empty(Of String)()
        Try
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Dim start = Math.Max(0L, fs.Length - CLng(maxBytes))
                fs.Seek(start, SeekOrigin.Begin)
                Using sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=(start = 0L))
                    Dim lines = sr.ReadToEnd().Split(New String() {vbCrLf, vbLf}, StringSplitOptions.None)
                    If start > 0L AndAlso lines.Length > 0 Then
                        Return lines.Skip(1).ToArray()
                    End If
                    Return lines
                End Using
            End Using
        Catch
            Return Array.Empty(Of String)()
        End Try
    End Function

    Private Shared Function ReadHeadLinesShared(filePath As String, maxLines As Integer, maxBytes As Integer) As String()
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return Array.Empty(Of String)()
        Try
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Dim toRead = CInt(Math.Min(CLng(maxBytes), fs.Length))
                If toRead <= 0 Then Return Array.Empty(Of String)()
                Dim buf(toRead - 1) As Byte
                Dim total = 0
                While total < toRead
                    Dim n = fs.Read(buf, total, toRead - total)
                    If n <= 0 Then Exit While
                    total += n
                End While
                Dim text = Encoding.UTF8.GetString(buf, 0, total)
                Return text.Split(New String() {vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries).Take(Math.Max(1, maxLines)).ToArray()
            End Using
        Catch
            Return Array.Empty(Of String)()
        End Try
    End Function

    Private Shared Function GetLastWriteUtcSafe(filePath As String) As DateTime?
        If String.IsNullOrWhiteSpace(filePath) Then Return Nothing
        Try
            If Not File.Exists(filePath) Then Return Nothing
            Return File.GetLastWriteTimeUtc(filePath)
        Catch
            Return Nothing
        End Try
    End Function

    Private Shared Function ParseIsoUtc(value As String) As DateTime?
        If String.IsNullOrWhiteSpace(value) Then Return Nothing
        Dim parsed As DateTimeOffset
        If DateTimeOffset.TryParse(value.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
            Return parsed.UtcDateTime
        End If
        Return Nothing
    End Function

    Private Shared Function GetStr(el As JsonElement, propertyName As String) As String
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propertyName, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String
                Return If(v.GetString(), "")
            Case JsonValueKind.Null, JsonValueKind.Undefined
                Return ""
            Case Else
                Return v.GetRawText()
        End Select
    End Function

    Private Shared Function GetBool(el As JsonElement, propertyName As String) As Boolean
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propertyName, v) Then Return False
        Return v.ValueKind = JsonValueKind.True
    End Function
End Class
