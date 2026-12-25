Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions

''' <summary>
''' Post-run quick actions of the PQShell launcher: open the output folder, build a Deliver to Phone action,
''' file a pre-filled bug ticket from a failed run, and hand a failed run to an AI session. The text builders are
''' pure and bounded; the two window entry points only open the existing New Specification and session dialogs.
''' </summary>
Public NotInheritable Class LauncherPostRunService
    Public Const DeliverActionId As String = "harness:build-deliver"
    Public Const FailureTailLines As Integer = 30
    Public Const FailureTailMaxChars As Integer = 4000
    Public Const ExcerptLines As Integer = 8
    Public Const ExcerptMaxChars As Integer = 600
    Public Const CommandMaxChars As Integer = 300
    Public Const AttachmentFolderName As String = "pqshell-failure-logs"

    Private Shared ReadOnly AnsiRegex As New Regex("\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)", RegexOptions.Compiled)
    Private Shared ReadOnly ControlRegex As New Regex("[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]", RegexOptions.Compiled)
    Private Shared ReadOnly ErrorLineRegex As New Regex("\b(error|fail(ed|ure)?|exception|fatal|denied|cannot|could not|not found)\b", RegexOptions.Compiled Or RegexOptions.IgnoreCase)
    Private Shared ReadOnly KnownArtifactDirs As String() = {"dist", "out", "artifacts", "release", "build\outputs", "app\build\outputs", "bin\Release", "build"}

    Private Sub New()
    End Sub

    ' ---- Open Output Folder ----

    ''' <summary>
    ''' Folder for Open Output Folder: the run's or action's OutputDirHint, else the first known artifact folder under the
    ''' project, else the project root. Empty only when nothing exists on disk.
    ''' </summary>
    Public Shared Function ResolveOutputFolder(record As LauncherRunRecord, action As LauncherAction, repoPath As String) As String
        Dim root = FirstNonBlank(repoPath,
                                 If(record IsNot Nothing, record.RepoPath, ""),
                                 If(record IsNot Nothing, record.WorkingDirectory, ""),
                                 If(action IsNot Nothing, action.WorkingDirectory, ""))
        Dim hints As New List(Of String)()
        If record IsNot Nothing Then hints.Add(record.OutputDirHint)
        If action IsNot Nothing Then hints.Add(action.OutputDirHint)
        For Each hint In hints
            Dim resolved = ResolveExistingFolder(hint, root)
            If resolved.Length > 0 Then Return resolved
        Next

        If root.Length > 0 Then
            Dim fullRoot = ResolveExistingFolder(root, "")
            If fullRoot.Length = 0 Then Return ""
            For Each rel In KnownArtifactDirs
                Dim candidate = ResolveExistingFolder(Path.Combine(fullRoot, rel), "")
                If candidate.Length > 0 Then Return candidate
            Next
            Return fullRoot
        End If
        Return ""
    End Function

    ''' <summary>Opens an existing folder in Explorer; never starts anything for a missing or malformed path.</summary>
    Public Shared Function OpenOutputFolder(folderPath As String) As Boolean
        Dim folder = ResolveExistingFolder(folderPath, "")
        If folder.Length = 0 Then Return False
        Try
            Process.Start(New ProcessStartInfo With {
                .FileName = "explorer.exe",
                .Arguments = """" & folder & """",
                .UseShellExecute = True
            })?.Dispose()
            Return True
        Catch
            Return False
        End Try
    End Function

    ' ---- Deliver to Phone ----

    ''' <summary>
    ''' Launcher action that runs build-deliver.ps1 for the project; Nothing when the project is not deliverable or the
    ''' script is missing. Same id and command shape as the discovered action, so history stays comparable.
    ''' </summary>
    Public Shared Function BuildDeliverToPhoneAction(repoKey As String, repoPath As String, Optional harnessRoot As String = Nothing) As LauncherAction
        Dim cleanKey = If(repoKey, "").Trim()
        Dim root = If(repoPath, "").Trim()
        If cleanKey.Length = 0 OrElse cleanKey.Contains(""""c) Then Return Nothing
        If root.Length = 0 OrElse Not Directory.Exists(root) Then Return Nothing
        Dim meta = LauncherDiscoveryService.InspectProjectMetadata(root)
        If meta Is Nothing OrElse Not meta.IsDeliverableProject Then Return Nothing
        Dim script = Path.Combine(LauncherDiscoveryService.ResolveHarnessRoot(harnessRoot), "portfolio", "build-deliver.ps1")
        If Not File.Exists(script) Then Return Nothing
        Dim args = $"-NoProfile -File ""{script}"" -Project ""{cleanKey}"""
        Return New LauncherAction With {
            .Id = DeliverActionId,
            .RepoKey = cleanKey,
            .Name = "Deliver Build to Phone",
            .Description = $"Runs build-deliver.ps1 for {cleanKey} and copies artifacts to the delivery folder.",
            .Category = LauncherCategory.DeliverToPhone,
            .CommandLine = "pwsh " & args,
            .Executable = "pwsh",
            .Arguments = args,
            .WorkingDirectory = root,
            .ScriptFilePath = script,
            .SourceKind = "harness-deliver",
            .ResourceNeed = LauncherResourceNeed.Build,
            .RequiredTools = New List(Of String) From {"pwsh"},
            .SortOrder = 20
        }
    End Function

    ' ---- Failure text builders (pure) ----

    ''' <summary>Log text without terminal escapes or control characters, credential lines withheld, LF line ends.</summary>
    Public Shared Function CleanLogText(logText As String) As String
        If String.IsNullOrEmpty(logText) Then Return ""
        Dim text = AnsiRegex.Replace(logText, "")
        text = ControlRegex.Replace(text.Replace(vbCrLf, vbLf).Replace(vbCr, vbLf), "")
        Dim lines = text.Split(ControlChars.Lf)
        For i = 0 To lines.Length - 1
            If LauncherCategoryMetadata.ContainsCredentialToken(lines(i)) Then lines(i) = LauncherHistoryStore.RedactedLine
        Next
        Return String.Join(vbLf, lines)
    End Function

    ''' <summary>Last lines of a log, bounded by line count and characters; empty log gives an empty tail.</summary>
    Public Shared Function BoundedTail(logText As String, Optional maxLines As Integer = FailureTailLines, Optional maxChars As Integer = FailureTailMaxChars) As String
        Dim clean = CleanLogText(logText)
        Dim lines = clean.Split(ControlChars.Lf).Select(Function(l) l.TrimEnd()).ToList()
        While lines.Count > 0 AndAlso lines(0).Length = 0
            lines.RemoveAt(0)
        End While
        While lines.Count > 0 AndAlso lines(lines.Count - 1).Length = 0
            lines.RemoveAt(lines.Count - 1)
        End While
        Dim keepLines = Math.Max(1, maxLines)
        Dim tail = String.Join(vbLf, lines.Skip(Math.Max(0, lines.Count - keepLines)))
        Dim limit = Math.Max(1, maxChars)
        If tail.Length > limit Then tail = tail.Substring(tail.Length - limit)
        Return tail
    End Function

    ''' <summary>Short error excerpt: the saved one, else the last error-looking lines of the log, else its last lines.</summary>
    Public Shared Function BuildErrorExcerpt(record As LauncherRunRecord, Optional logText As String = "") As String
        If record Is Nothing Then Return ""
        Dim saved = CleanLogText(record.ErrorExcerpt).Trim()
        Dim source = If(String.IsNullOrWhiteSpace(logText), record.LogTail, logText)
        Dim excerpt = saved
        If excerpt.Length = 0 Then
            Dim lines = BoundedTail(source).Split(ControlChars.Lf).Where(Function(l) l.Trim().Length > 0).ToList()
            Dim errors = lines.Where(Function(l) ErrorLineRegex.IsMatch(l)).ToList()
            Dim pick = If(errors.Count > 0, errors, lines)
            excerpt = String.Join(vbLf, pick.Skip(Math.Max(0, pick.Count - ExcerptLines)))
        End If
        If excerpt.Length > ExcerptMaxChars Then excerpt = excerpt.Substring(excerpt.Length - ExcerptMaxChars)
        Return excerpt.Trim()
    End Function

    ''' <summary>Short name hint for the bug ticket: the action name plus "failed"; FormNewSpec adds the bugfix- prefix.</summary>
    Public Shared Function BuildFailureSlug(record As LauncherRunRecord) As String
        Dim name = If(record IsNot Nothing, FirstNonBlank(record.ActionName, record.ActionId), "")
        Dim verdict = If(record IsNot Nothing AndAlso record.Verdict = LauncherRunVerdict.TimedOut, "timed out", "failed")
        Dim slug = FormNewSpec.BuildPrefillSlug(False, $"{name} {verdict}")
        If slug.Length = 0 Then slug = FormNewSpec.BuildPrefillSlug(False, $"launcher run {verdict}")
        Return slug
    End Function

    ''' <summary>Concise bug description: project, failed action, command, exit code, duration and an error excerpt.</summary>
    Public Shared Function BuildFailureDescription(record As LauncherRunRecord, Optional logText As String = "", Optional hasAttachment As Boolean = True) As String
        If record Is Nothing Then Return ""
        Dim sb As New StringBuilder()
        sb.AppendLine($"A PQShell launcher run failed in project {record.RepoKey}.")
        sb.AppendLine($"Action: {FirstNonBlank(record.ActionName, record.ActionId, "(unnamed)")}")
        sb.AppendLine($"Command: {DescribeCommand(record)}")
        sb.AppendLine($"Result: {DescribeResult(record)}")
        sb.AppendLine($"Duration: {record.DurationSeconds.ToString("0.0", CultureInfo.InvariantCulture)} s")
        Dim excerpt = BuildErrorExcerpt(record, logText)
        If excerpt.Length > 0 Then
            sb.AppendLine("Error excerpt:")
            sb.AppendLine(excerpt)
        End If
        If hasAttachment Then sb.AppendLine("The failure log is attached.")
        Return sb.ToString().TrimEnd().Replace(vbCrLf, vbLf)
    End Function

    ''' <summary>Diagnostic prompt for an AI session: project, failed command, exit code and a bounded error log tail.</summary>
    Public Shared Function BuildAiFixPrompt(record As LauncherRunRecord, Optional logText As String = "") As String
        If record Is Nothing Then Return ""
        Dim source = If(String.IsNullOrWhiteSpace(logText), record.LogTail, logText)
        Dim tail = BoundedTail(source)
        Dim sb As New StringBuilder()
        sb.AppendLine($"A launcher run failed in project {record.RepoKey}. Find the cause and fix it.")
        sb.AppendLine($"Failed action: {FirstNonBlank(record.ActionName, record.ActionId, "(unnamed)")}")
        sb.AppendLine($"Command: {DescribeCommand(record)}")
        sb.AppendLine($"Result: {DescribeResult(record)}")
        If Not String.IsNullOrWhiteSpace(record.WorkingDirectory) Then sb.AppendLine($"Working folder: {record.WorkingDirectory}")
        If tail.Length > 0 Then
            sb.AppendLine($"Last lines of the run output (at most {FailureTailLines}):")
            sb.AppendLine(tail)
        Else
            sb.AppendLine("The run left no output.")
        End If
        sb.AppendLine("Reproduce the failure first, explain what went wrong, then make the smallest fix and re-run the same command.")
        Return sb.ToString().TrimEnd().Replace(vbCrLf, vbLf)
    End Function

    ' ---- Failure log attachment ----

    ''' <summary>
    ''' Path of a clean failure log to attach: the saved run log when it still exists, else a fresh UTF-8 temp file written
    ''' from the given text or the saved tail. Empty when there is no log text at all.
    ''' </summary>
    Public Shared Function PrepareFailureLogAttachment(record As LauncherRunRecord, Optional logText As String = "", Optional tempFolder As String = Nothing) As String
        If record Is Nothing Then Return ""
        If String.IsNullOrWhiteSpace(logText) AndAlso Not String.IsNullOrWhiteSpace(record.LogFilePath) AndAlso
           File.Exists(record.LogFilePath) AndAlso Not record.LogFilePath.Contains(";"c) Then
            Return record.LogFilePath
        End If
        Dim clean = CleanLogText(If(String.IsNullOrWhiteSpace(logText), record.LogTail, logText)).Trim()
        If clean.Length = 0 Then Return ""
        Dim folder = If(String.IsNullOrWhiteSpace(tempFolder), Path.Combine(Path.GetTempPath(), AttachmentFolderName), tempFolder)
        FileDoCli.CreateDirectory(folder, permanent:=True)
        Dim repoSegment = LauncherResourceCoordinator.SanitizeTokenSegment(record.RepoKey)
        If repoSegment.Length = 0 Then repoSegment = "repo"
        Dim runSegment = LauncherResourceCoordinator.SanitizeTokenSegment(FirstNonBlank(record.RunId, Guid.NewGuid().ToString("N")))
        Dim target = Path.Combine(folder, $"failure-{repoSegment}-{runSegment}.log")
        FileDoCli.WriteAllText(target, clean & vbLf, replace:=True)
        Return target
    End Function

    ' ---- Window entry points ----

    ''' <summary>
    ''' Opens New Specification pre-filled as a bug for the failed run, with the failure log attached.
    ''' Returns True when a ticket was drafted.
    ''' </summary>
    Public Shared Function CreateBugTicketFromFailure(owner As IWin32Window, record As LauncherRunRecord, Optional logText As String = "", Optional portfolioRoot As String = Nothing) As Boolean
        If Not IsFailure(record) Then Return False
        Dim text = If(String.IsNullOrWhiteSpace(logText), LauncherHistoryStore.ReadLog(record.RunId, portfolioRoot), logText)
        Dim attachment = PrepareFailureLogAttachment(record, text)
        Dim attachments As New List(Of String)()
        If attachment.Length > 0 Then attachments.Add(attachment)
        Try
            Using form As New FormNewSpec(record.RepoKey)
                form.ApplyFailurePrefill(True, BuildFailureSlug(record), BuildFailureDescription(record, text, attachments.Count > 0), attachments)
                form.ShowDialog(owner)
                Return form.DialogResult = DialogResult.OK
            End Using
        Finally
            If attachment.Length > 0 AndAlso IsUnderAttachmentFolder(attachment) Then
                FileDoCli.DeletePath(attachment, permanent:=True, noUndo:=True, ignoreErrors:=True)
            End If
        End Try
    End Function

    ''' <summary>Opens the project session dialog on the custom prompt workflow, pre-filled with a diagnostic prompt.</summary>
    Public Shared Function AskAiSessionToFixFailure(owner As IWin32Window, record As LauncherRunRecord, Optional repoPath As String = "", Optional logText As String = "", Optional portfolioRoot As String = Nothing) As SessionLauncherResult
        If Not IsFailure(record) Then Return New SessionLauncherResult With {.Cancelled = True}
        Dim text = If(String.IsNullOrWhiteSpace(logText), LauncherHistoryStore.ReadLog(record.RunId, portfolioRoot), logText)
        Dim folder = FirstNonBlank(repoPath, record.RepoPath, record.WorkingDirectory)
        Return SessionLauncher.ShowForProject(
            owner,
            record.RepoKey,
            folder,
            portfolioRoot:=portfolioRoot,
            initialCustomPrompt:=BuildAiFixPrompt(record, text))
    End Function

    ' ---- Helpers ----

    Private Shared Function IsFailure(record As LauncherRunRecord) As Boolean
        If record Is Nothing OrElse String.IsNullOrWhiteSpace(record.RepoKey) Then Return False
        Return record.Verdict = LauncherRunVerdict.Failed OrElse record.Verdict = LauncherRunVerdict.TimedOut OrElse record.Verdict = LauncherRunVerdict.Cancelled
    End Function

    Private Shared Function IsUnderAttachmentFolder(filePath As String) As Boolean
        Try
            Dim folder = Path.GetFullPath(Path.Combine(Path.GetTempPath(), AttachmentFolderName)).TrimEnd("\"c) & "\"
            Return Path.GetFullPath(filePath).StartsWith(folder, StringComparison.OrdinalIgnoreCase)
        Catch
            Return False
        End Try
    End Function

    Private Shared Function DescribeCommand(record As LauncherRunRecord) As String
        Dim cmd = CleanLogText(record.CommandLine).Trim()
        If cmd.Length = 0 Then Return "(not recorded)"
        If cmd.Length > CommandMaxChars Then cmd = cmd.Substring(0, CommandMaxChars) & " (cut)"
        Return cmd
    End Function

    Private Shared Function DescribeResult(record As LauncherRunRecord) As String
        Dim exitText = If(record.ExitCode.HasValue, $"exit code {record.ExitCode.Value.ToString(CultureInfo.InvariantCulture)}", "no exit code")
        Return $"{record.Verdict}, {exitText}"
    End Function

    Private Shared Function ResolveExistingFolder(candidate As String, root As String) As String
        Dim raw = If(candidate, "").Trim().Trim(""""c)
        If raw.Length = 0 Then Return ""
        Try
            Dim full = If(Path.IsPathRooted(raw) OrElse String.IsNullOrWhiteSpace(root), raw, Path.Combine(root, raw))
            full = Path.GetFullPath(full)
            If File.Exists(full) Then full = If(Path.GetDirectoryName(full), "")
            Return If(full.Length > 0 AndAlso Directory.Exists(full), full, "")
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function FirstNonBlank(ParamArray values() As String) As String
        For Each v In values
            If Not String.IsNullOrWhiteSpace(v) Then Return v.Trim()
        Next
        Return ""
    End Function
End Class
