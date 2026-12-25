Option Explicit On
Option Strict On

Imports System.Text.RegularExpressions

''' <summary>
''' Pure, deterministic CLI launch and resume argument builder across Claude, Codex, Gemini, Antigravity,
''' and one-shot robot passes (pq start -Ticket / -Repo) with optional Model/Effort overrides and zero credential storage.
''' </summary>
Public NotInheritable Class SessionCommandBuilder
    Private Shared ReadOnly ForbiddenCredentialArgRegex As New Regex(
        "(?i)(?:^|\s)(?:--?(?:api[-_]?key|access[-_]?token|auth[-_]?token|bearer|client[-_]?secret|password|secret|token)(?:=|\s|$))",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly ForbiddenCredentialEnvNames As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "ANTHROPIC_API_KEY",
        "ANTHROPIC_CREDITS_API_KEY",
        "ANTHROPIC_AUTH_TOKEN",
        "OPENAI_API_KEY",
        "OPENAI_ADMIN_KEY",
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "GOOGLE_APPLICATION_CREDENTIALS",
        "MISTRAL_API_KEY",
        "META_API_KEY",
        "GITHUB_TOKEN",
        "GH_TOKEN"
    }

    Private Sub New()
    End Sub

    Public Shared Function IsForbiddenCredentialEnvName(name As String) As Boolean
        If String.IsNullOrWhiteSpace(name) Then Return False
        Dim trimmed = name.Trim()
        If ForbiddenCredentialEnvNames.Contains(trimmed) Then Return True
        Return trimmed.EndsWith("_API_KEY", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.EndsWith("_ACCESS_TOKEN", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.EndsWith("_AUTH_TOKEN", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.EndsWith("_SECRET", StringComparison.OrdinalIgnoreCase) OrElse
               trimmed.EndsWith("_PASSWORD", StringComparison.OrdinalIgnoreCase)
    End Function

    Public Shared Function ContainsCredentialFlag(value As String) As Boolean
        If String.IsNullOrWhiteSpace(value) Then Return False
        Return ForbiddenCredentialArgRegex.IsMatch(value)
    End Function

    Public Shared Sub AssertNoCredentialTokens(value As String, fieldName As String)
        If String.IsNullOrWhiteSpace(value) Then Return
        If ContainsCredentialFlag(value) Then
            Throw New ArgumentException($"Credential flags are not allowed in {fieldName}.", fieldName)
        End If
    End Sub

    Public Shared Sub ValidateNoCredentials(spec As SessionCommandSpec)
        If spec Is Nothing Then Throw New ArgumentNullException(NameOf(spec))
        If spec.Arguments IsNot Nothing Then
            For Each arg In spec.Arguments
                If ContainsCredentialFlag(arg) Then
                    Throw New InvalidOperationException($"Refusing command containing credential flag in argument '{arg}'.")
                End If
            Next
        End If
        If spec.EnvironmentOverrides IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In spec.EnvironmentOverrides
                If IsForbiddenCredentialEnvName(kv.Key) Then
                    Throw New InvalidOperationException($"Refusing command containing credential environment variable '{kv.Key}'.")
                End If
            Next
        End If
    End Sub

    Public Shared Function QuotePowerShellArgument(value As String) As String
        If value Is Nothing Then Return "''"
        If value.Length = 0 Then Return "''"
        Return "'" & value.Replace("'", "''") & "'"
    End Function

    Public Shared Function QuoteWindowsArgument(value As String) As String
        If String.IsNullOrEmpty(value) Then Return """"""
        Dim needsQuotes = False
        For Each ch In value
            If Char.IsWhiteSpace(ch) OrElse ch = """"c Then
                needsQuotes = True
                Exit For
            End If
        Next
        If Not needsQuotes Then Return value

        Dim sb As New StringBuilder(value.Length + 4)
        sb.Append(""""c)
        Dim backslashCount = 0
        For Each ch In value
            If ch = "\"c Then
                backslashCount += 1
            ElseIf ch = """"c Then
                If backslashCount > 0 Then
                    sb.Append("\"c, backslashCount * 2)
                    backslashCount = 0
                End If
                sb.Append("\""")
            Else
                If backslashCount > 0 Then
                    sb.Append("\"c, backslashCount)
                    backslashCount = 0
                End If
                sb.Append(ch)
            End If
        Next
        If backslashCount > 0 Then
            sb.Append("\"c, backslashCount * 2)
        End If
        sb.Append(""""c)
        Return sb.ToString()
    End Function

    Public Shared Function FormatDisplayCommandLine(executable As String, arguments As IEnumerable(Of String)) As String
        Dim parts As New List(Of String) From {QuoteWindowsArgument(If(executable, ""))}
        If arguments IsNot Nothing Then
            For Each arg In arguments
                parts.Add(QuoteWindowsArgument(If(arg, "")))
            Next
        End If
        Return String.Join(" ", parts)
    End Function

    Public Shared Function FormatPowerShellCommand(executable As String, arguments As IEnumerable(Of String)) As String
        Dim parts As New List(Of String)()
        Dim exe = If(executable, "")
        If exe.Contains(" "c) OrElse exe.Contains("\"c) OrElse exe.Contains("/"c) OrElse exe.Contains("'"c) Then
            parts.Add("& " & QuotePowerShellArgument(exe))
        Else
            parts.Add(exe)
        End If
        If arguments IsNot Nothing Then
            For Each arg In arguments
                parts.Add(QuotePowerShellArgument(If(arg, "")))
            Next
        End If
        Return String.Join(" ", parts)
    End Function

    Public Shared Function RenderPrompt(request As SessionLaunchRequest, Optional preset As SessionPreset = Nothing) As String
        If request Is Nothing Then Return ""
        If request.Runtime = SessionRuntimeKind.RobotPass Then Return ""

        Dim directPrompt = If(request.Prompt, "").Trim()
        Dim customPrompt = If(request.CustomPrompt, "").Trim()

        Dim raw As String
        If directPrompt.Length > 0 Then
            raw = directPrompt
        ElseIf preset IsNot Nothing Then
            If request.Runtime = SessionRuntimeKind.Claude AndAlso Not String.IsNullOrWhiteSpace(preset.SlashCommand) Then
                raw = preset.SlashCommand.Trim()
            ElseIf Not String.IsNullOrWhiteSpace(preset.PromptTemplate) Then
                raw = preset.PromptTemplate.Trim()
            ElseIf Not String.IsNullOrWhiteSpace(preset.SlashCommand) Then
                raw = preset.SlashCommand.Trim()
            Else
                raw = customPrompt
            End If
        Else
            raw = customPrompt
        End If

        If raw.Length = 0 Then Return ""

        Dim expanded = raw.
            Replace("{ticketId}", If(request.TicketId, "").Trim()).
            Replace("{repoKey}", If(request.RepoKey, "").Trim()).
            Replace("{repoPath}", If(request.RepoPath, "").Trim()).
            Replace("{customPrompt}", customPrompt)

        If preset IsNot Nothing AndAlso
           directPrompt.Length = 0 AndAlso
           customPrompt.Length > 0 AndAlso
           Not raw.Contains("{customPrompt}", StringComparison.Ordinal) Then
            expanded = expanded.Trim() & Environment.NewLine & Environment.NewLine & customPrompt
        End If

        Return expanded.Trim()
    End Function

    Public Shared Function Build(request As SessionLaunchRequest, Optional preset As SessionPreset = Nothing, Optional pqScriptPath As String = Nothing, Optional pwshExePath As String = Nothing) As SessionCommandSpec
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))
        If request.IsResume Then
            Return BuildResume(request, preset, pqScriptPath, pwshExePath)
        End If
        Return BuildLaunch(request, preset, pqScriptPath, pwshExePath)
    End Function

    Public Shared Function BuildLaunch(request As SessionLaunchRequest, Optional preset As SessionPreset = Nothing, Optional pqScriptPath As String = Nothing, Optional pwshExePath As String = Nothing) As SessionCommandSpec
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))

        Dim model = ResolveOverride(request.ModelOverride, If(preset IsNot Nothing, preset.DefaultModel, ""), "model override")
        Dim effort = ResolveOverride(request.EffortOverride, If(preset IsNot Nothing, preset.DefaultEffort, ""), "effort override")
        Dim prompt = RenderPrompt(request, preset)

        Dim spec As New SessionCommandSpec With {
            .Runtime = request.Runtime,
            .IsResume = False,
            .WorkingDirectory = If(request.RepoPath, "").Trim()
        }

        Select Case request.Runtime
            Case SessionRuntimeKind.Claude
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Claude)
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--effort")
                    spec.Arguments.Add(effort)
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Codex
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Codex)
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--config")
                    spec.Arguments.Add($"model_reasoning_effort=""{effort}""")
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Gemini
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Gemini)
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Warnings.Add($"Gemini CLI does not accept a separate effort flag; ignoring effort override '{effort}'.")
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add("--prompt-interactive")
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Antigravity
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Antigravity)
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--effort")
                    spec.Arguments.Add(effort)
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add("--prompt-interactive")
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.RobotPass
                PopulateRobotPassSpec(spec, request, model, effort, pqScriptPath, pwshExePath)

            Case Else
                Throw New ArgumentOutOfRangeException(NameOf(request), $"Unsupported runtime '{request.Runtime}'.")
        End Select

        spec.DisplayCommandLine = FormatDisplayCommandLine(spec.Executable, spec.Arguments)
        spec.PowerShellCommand = FormatPowerShellCommand(spec.Executable, spec.Arguments)
        ValidateNoCredentials(spec)
        Return spec
    End Function

    Public Shared Function BuildResume(request As SessionLaunchRequest, Optional preset As SessionPreset = Nothing, Optional pqScriptPath As String = Nothing, Optional pwshExePath As String = Nothing) As SessionCommandSpec
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))

        Dim model = ResolveOverride(request.ModelOverride, If(preset IsNot Nothing, preset.DefaultModel, ""), "model override")
        Dim effort = ResolveOverride(request.EffortOverride, If(preset IsNot Nothing, preset.DefaultEffort, ""), "effort override")
        Dim resumeId = SanitizeOptionToken(request.ResumeSessionId, "resume session id", allowEmpty:=True)
        Dim prompt = RenderPrompt(request, preset)

        Dim spec As New SessionCommandSpec With {
            .Runtime = request.Runtime,
            .IsResume = True,
            .WorkingDirectory = If(request.RepoPath, "").Trim()
        }

        Select Case request.Runtime
            Case SessionRuntimeKind.Claude
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Claude)
                If resumeId.Length > 0 Then
                    spec.Arguments.Add("--resume")
                    spec.Arguments.Add(resumeId)
                Else
                    spec.Arguments.Add("--continue")
                    spec.Warnings.Add("No session id recorded; continuing the most recent Claude session in this folder.")
                End If
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--effort")
                    spec.Arguments.Add(effort)
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Codex
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Codex)
                spec.Arguments.Add("resume")
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--config")
                    spec.Arguments.Add($"model_reasoning_effort=""{effort}""")
                End If
                If resumeId.Length > 0 Then
                    spec.Arguments.Add(resumeId)
                Else
                    spec.Arguments.Add("--last")
                    spec.Warnings.Add("No session id recorded; resuming the latest Codex session.")
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Gemini
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Gemini)
                spec.Arguments.Add("--resume")
                If resumeId.Length > 0 Then
                    spec.Arguments.Add(resumeId)
                Else
                    spec.Arguments.Add("latest")
                    spec.Warnings.Add("No session id recorded; resuming the latest Gemini session.")
                End If
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Warnings.Add($"Gemini CLI does not accept a separate effort flag; ignoring effort override '{effort}'.")
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add("--prompt-interactive")
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.Antigravity
                spec.Executable = SessionRuntimeMetadata.GetDefaultExecutable(SessionRuntimeKind.Antigravity)
                If resumeId.Length > 0 Then
                    spec.Arguments.Add("--resume")
                    spec.Arguments.Add(resumeId)
                Else
                    spec.Arguments.Add("--continue")
                    spec.Warnings.Add("No conversation id recorded; continuing the most recent Antigravity session.")
                End If
                If model.Length > 0 Then
                    spec.Arguments.Add("--model")
                    spec.Arguments.Add(model)
                End If
                If effort.Length > 0 Then
                    spec.Arguments.Add("--effort")
                    spec.Arguments.Add(effort)
                End If
                If prompt.Length > 0 Then
                    spec.Arguments.Add("--prompt-interactive")
                    spec.Arguments.Add(prompt)
                End If

            Case SessionRuntimeKind.RobotPass
                PopulateRobotPassSpec(spec, request, model, effort, pqScriptPath, pwshExePath)
                spec.Warnings.Add("Robot passes are stateless; re-running pq start for the saved target.")

            Case Else
                Throw New ArgumentOutOfRangeException(NameOf(request), $"Unsupported runtime '{request.Runtime}'.")
        End Select

        spec.DisplayCommandLine = FormatDisplayCommandLine(spec.Executable, spec.Arguments)
        spec.PowerShellCommand = FormatPowerShellCommand(spec.Executable, spec.Arguments)
        ValidateNoCredentials(spec)
        Return spec
    End Function

    Public Shared Function BuildResume(record As SessionRecord, Optional followUpPrompt As String = Nothing, Optional pqScriptPath As String = Nothing, Optional pwshExePath As String = Nothing) As SessionCommandSpec
        If record Is Nothing Then Throw New ArgumentNullException(NameOf(record))
        Dim req As New SessionLaunchRequest With {
            .SessionId = record.SessionId,
            .Scope = record.Scope,
            .Runtime = record.Runtime,
            .RepoKey = record.RepoKey,
            .RepoPath = record.RepoPath,
            .TicketId = record.TicketId,
            .TicketTitle = record.TicketTitle,
            .PresetId = record.PresetId,
            .PresetName = record.PresetName,
            .Prompt = If(followUpPrompt, ""),
            .ModelOverride = record.Model,
            .EffortOverride = record.Effort,
            .Safety = record.Safety,
            .ResumeSessionId = record.RuntimeSessionId,
            .IsResume = True
        }
        Return BuildResume(req, Nothing, pqScriptPath, pwshExePath)
    End Function

    Private Shared Sub PopulateRobotPassSpec(spec As SessionCommandSpec, request As SessionLaunchRequest, model As String, effort As String, pqScriptPath As String, pwshExePath As String)
        Dim resolvedPwsh = If(String.IsNullOrWhiteSpace(pwshExePath), PqCli.PwshExePath, pwshExePath.Trim())
        Dim resolvedPq = If(String.IsNullOrWhiteSpace(pqScriptPath), PqCli.PqScriptPath, pqScriptPath.Trim())
        Dim repoKey = SanitizeOptionToken(request.RepoKey, "repository key", allowEmpty:=False)

        spec.Executable = resolvedPwsh
        If String.IsNullOrWhiteSpace(spec.WorkingDirectory) Then
            Dim pqDir = Path.GetDirectoryName(resolvedPq)
            If Not String.IsNullOrEmpty(pqDir) Then spec.WorkingDirectory = pqDir
        End If

        spec.Arguments.Add("-NoExit")
        spec.Arguments.Add("-NoProfile")
        spec.Arguments.Add("-File")
        spec.Arguments.Add(resolvedPq)
        spec.Arguments.Add("start")

        If request.Scope = SessionScopeKind.Ticket Then
            Dim ticketId = SanitizeOptionToken(request.TicketId, "ticket id", allowEmpty:=False)
            spec.Arguments.Add("-Ticket")
            spec.Arguments.Add($"{repoKey}:{ticketId}")
        Else
            spec.Arguments.Add("-Repo")
            spec.Arguments.Add(repoKey)
            If request.RobotDrain Then
                spec.Arguments.Add("-Drain")
            End If
        End If

        If model.Length > 0 Then
            spec.Warnings.Add($"Robot passes select models via agent routing; ignoring model override '{model}'.")
        End If
        If effort.Length > 0 Then
            spec.Warnings.Add($"Robot passes select effort via agent routing; ignoring effort override '{effort}'.")
        End If
    End Sub

    Private Shared Function ResolveOverride(explicitValue As String, defaultValue As String, fieldName As String) As String
        Dim raw = If(String.IsNullOrWhiteSpace(explicitValue), If(defaultValue, ""), explicitValue)
        Return SanitizeOptionToken(raw, fieldName, allowEmpty:=True)
    End Function

    Private Shared Function SanitizeOptionToken(value As String, fieldName As String, allowEmpty As Boolean) As String
        Dim trimmed = If(value, "").Trim()
        If trimmed.Length = 0 Then
            If allowEmpty Then Return ""
            Throw New ArgumentException($"{fieldName} cannot be empty.", fieldName)
        End If
        If trimmed.IndexOf(ChrW(13)) >= 0 OrElse trimmed.IndexOf(ChrW(10)) >= 0 OrElse trimmed.IndexOf(ChrW(0)) >= 0 Then
            Throw New ArgumentException($"{fieldName} must not contain control line breaks or NUL.", fieldName)
        End If
        For Each ch In trimmed
            If Char.IsWhiteSpace(ch) Then
                Throw New ArgumentException($"{fieldName} must not contain whitespace.", fieldName)
            End If
        Next
        If trimmed.StartsWith("-"c) Then
            Throw New ArgumentException($"{fieldName} must not start with '-'.", fieldName)
        End If
        AssertNoCredentialTokens(trimmed, fieldName)
        Return trimmed
    End Function
End Class
