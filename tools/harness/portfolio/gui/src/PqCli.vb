Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Runtime.InteropServices
Imports System.Text.RegularExpressions

Public Class CliResult
    Public Property ExitCode As Integer
    Public Property Output As String = ""
    Public Property ErrorOutput As String = ""
    Public ReadOnly Property Success As Boolean
        Get
            Return ExitCode = 0
        End Get
    End Property

    ' stderr when there is any, else stdout: pq names its errors on stderr, spec-draft prints them with Write-Host.
    Public ReadOnly Property Message As String
        Get
            Return If(Not String.IsNullOrWhiteSpace(ErrorOutput), ErrorOutput, Output).Trim()
        End Get
    End Property
End Class

Public Class PqCli
    Private Shared _pqScriptPath As String = ""
    Private Shared _pwshExePath As String = ""
    Private Shared _specDraftScriptPath As String = ""
    Private Shared _releaseQueueScriptPath As String = ""

    ' The checkout this panel was built for; the published exe runs from a deploy folder outside it.
    Private Const FallbackPortfolioDir As String = "P:\WEB\sza-unified-rules\tools\harness\portfolio"

    Public Shared Property PqScriptPath As String
        Get
            If String.IsNullOrWhiteSpace(_pqScriptPath) OrElse Not File.Exists(_pqScriptPath) Then
                _pqScriptPath = ResolvePqScriptPath()
            End If
            Return _pqScriptPath
        End Get
        Set(value As String)
            _pqScriptPath = value
        End Set
    End Property

    Public Shared Property SpecDraftScriptPath As String
        Get
            If String.IsNullOrWhiteSpace(_specDraftScriptPath) OrElse Not File.Exists(_specDraftScriptPath) Then
                _specDraftScriptPath = Path.Combine(PortfolioDir, "spec-draft.ps1")
            End If
            Return _specDraftScriptPath
        End Get
        Set(value As String)
            _specDraftScriptPath = value
        End Set
    End Property

    Public Shared Property ReleaseQueueScriptPath As String
        Get
            If String.IsNullOrWhiteSpace(_releaseQueueScriptPath) OrElse Not File.Exists(_releaseQueueScriptPath) Then
                _releaseQueueScriptPath = Path.GetFullPath(Path.Combine(PortfolioDir, "..", "spec_catalog", "release-queue.ps1"))
            End If
            Return _releaseQueueScriptPath
        End Get
        Set(value As String)
            _releaseQueueScriptPath = value
        End Set
    End Property

    Public Shared Property PwshExePath As String
        Get
            If String.IsNullOrWhiteSpace(_pwshExePath) OrElse Not File.Exists(_pwshExePath) Then
                _pwshExePath = ResolvePwshExe()
            End If
            Return _pwshExePath
        End Get
        Set(value As String)
            _pwshExePath = value
        End Set
    End Property

    ' The canon checkout pq.ps1 belongs to: tools/harness/portfolio is three levels below its root.
    Public Shared ReadOnly Property CanonRoot As String
        Get
            Return Path.GetFullPath(Path.Combine(PortfolioDir, "..", "..", ".."))
        End Get
    End Property

    Public Shared ReadOnly Property PortfolioDir As String
        Get
            Dim dir = Path.GetDirectoryName(PqScriptPath)
            Return If(String.IsNullOrEmpty(dir), FallbackPortfolioDir, dir)
        End Get
    End Property

    ' SZA_PQ_SCRIPT, then pq.ps1 beside the exe or in an ancestor checkout, then the fixed checkout path.
    Public Shared Function ResolvePqScriptPath() As String
        Dim env = Environment.GetEnvironmentVariable("SZA_PQ_SCRIPT")
        If Not String.IsNullOrWhiteSpace(env) AndAlso File.Exists(env) Then Return Path.GetFullPath(env)

        Dim dir = New DirectoryInfo(AppContext.BaseDirectory)
        While dir IsNot Nothing
            Dim candidate = Path.Combine(dir.FullName, "pq.ps1")
            If File.Exists(candidate) Then Return candidate
            candidate = Path.Combine(dir.FullName, "tools", "harness", "portfolio", "pq.ps1")
            If File.Exists(candidate) Then Return candidate
            dir = dir.Parent
        End While

        Return Path.Combine(FallbackPortfolioDir, "pq.ps1")
    End Function

    Public Shared Function ResolvePwshExe() As String
        Dim programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
        Dim paths = {
            Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"),
            Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe")
        }
        For Each p In paths
            If File.Exists(p) Then Return p
        Next
        Return "pwsh.exe"
    End Function

    Private Const AssocStrExecutable As Integer = 2
    Private Const AssocFlagNone As UInteger = 0UI

    <DllImport("shlwapi.dll", CharSet:=CharSet.Unicode, SetLastError:=True)>
    Private Shared Function AssocQueryStringW(flags As UInteger, str As Integer, pszAssoc As String, pszExtra As String, pszOut As StringBuilder, ByRef pcchOut As UInteger) As Integer
    End Function

    Public Shared Function GetGuidePath() As String
        Return Path.Combine(PortfolioDir, "README.md")
    End Function

    ' Returns True only when Windows maps the extension to a real handler executable (never OpenWith / rundll32).
    Public Shared Function HasFileAssociation(extension As String) As Boolean
        If String.IsNullOrWhiteSpace(extension) Then Return False
        Try
            Dim length As UInteger = 0UI
            Dim hr = AssocQueryStringW(AssocFlagNone, AssocStrExecutable, extension, Nothing, Nothing, length)
            If (hr <> 0 AndAlso hr <> 1) OrElse length <= 1UI Then Return False

            Dim sb As New StringBuilder(CInt(length))
            hr = AssocQueryStringW(AssocFlagNone, AssocStrExecutable, extension, Nothing, sb, length)
            If hr <> 0 Then Return False

            Dim exe = sb.ToString().Trim()
            If String.IsNullOrWhiteSpace(exe) Then Return False

            Dim exeName = Path.GetFileName(exe)
            If String.Equals(exeName, "OpenWith.exe", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(exeName, "rundll32.exe", StringComparison.OrdinalIgnoreCase) Then
                Return False
            End If
            Return True
        Catch
            Return False
        End Try
    End Function

    Public Shared Function HasMarkdownAssociation() As Boolean
        Return HasFileAssociation(".md")
    End Function

    ' Opens the operator guide in the associated Markdown viewer, or renders standalone HTML for the default browser.
    Public Shared Function OpenGuide(guidePath As String) As String
        If Not File.Exists(guidePath) Then Return $"not found: {guidePath}"
        If HasMarkdownAssociation() Then
            Dim directErr = OpenFileWithDefaultApp(guidePath)
            If directErr Is Nothing Then Return Nothing
        End If

        Dim renderErr As String = Nothing
        Dim htmlPath = GuideRenderer.RenderGuideHtmlFile(guidePath, renderErr)
        If String.IsNullOrEmpty(htmlPath) Then
            Return If(renderErr, "cannot render operator guide to HTML")
        End If
        Return OpenFileWithDefaultApp(htmlPath)
    End Function

    ' A visible terminal that stays open, for the verbs the owner watches (start) or that open an editor.
    ' Returns an error message, or Nothing when the window started.
    Public Shared Function LaunchInteractive(ParamArray arguments As String()) As String
        Dim script = PqScriptPath
        If Not File.Exists(script) Then Return $"pq.ps1 not found at {script}"

        Dim psi As New ProcessStartInfo With {
            .FileName = PwshExePath,
            .WorkingDirectory = Path.GetDirectoryName(script),
            .UseShellExecute = False
        }
        For Each a In {"-NoExit", "-NoProfile", "-File", script}
            psi.ArgumentList.Add(a)
        Next
        For Each a In arguments
            psi.ArgumentList.Add(a)
        Next
        Try
            Process.Start(psi)?.Dispose()
            Return Nothing
        Catch ex As Exception
            Return $"cannot start {PwshExePath}: {ex.Message}"
        End Try
    End Function

    ' Matches ECMA-48 ANSI escape sequences: CSI (ESC [ ...), OSC (ESC ] ... BEL/ST), and 2-byte ESC sequences.
    Private Shared ReadOnly AnsiEscapeRegex As New Regex("\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\^_])", RegexOptions.Compiled)

    Public Shared Function StripAnsi(text As String) As String
        If String.IsNullOrEmpty(text) Then Return If(text, "")
        If text.IndexOf(ChrW(27)) < 0 Then Return text
        Return AnsiEscapeRegex.Replace(text, "")
    End Function

    ' The script runs inside -EncodedCommand so its console output can be switched to UTF-8 and PlainText first: a
    ' redirected pwsh writes in the OEM code page (cp866 here) and emits ANSI colour escapes on formatted errors.
    ' A bare -Name argument stays a parameter name; every other argument goes in single quotes, verbatim.
    Public Shared Function BuildEncodedCommand(scriptPath As String, arguments As IEnumerable(Of String)) As String
        Dim sb As New StringBuilder()
        sb.Append("[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); if (Get-Variable -Name PSStyle -ErrorAction Ignore) { $PSStyle.OutputRendering = 'PlainText' }; & ")
        sb.Append(Quote(scriptPath))
        For Each a In arguments
            sb.Append(" "c)
            sb.Append(If(Regex.IsMatch(a, "^-[A-Za-z]+$"), a, Quote(a)))
        Next
        sb.Append("; exit $LASTEXITCODE")
        Return Convert.ToBase64String(Encoding.Unicode.GetBytes(sb.ToString()))
    End Function

    Private Shared Function Quote(value As String) As String
        Return "'" & value.Replace("'", "''") & "'"
    End Function

    Private Shared Async Function RunScriptSilentCoreAsync(scriptPath As String, workingDirectory As String, environmentOverrides As IDictionary(Of String, String), arguments As String()) As Task(Of CliResult)
        Dim res As New CliResult()
        If Not File.Exists(scriptPath) Then
            res.ExitCode = -1
            res.ErrorOutput = $"script not found: {scriptPath}"
            Return res
        End If

        Dim effectiveWorkDir = If(Not String.IsNullOrWhiteSpace(workingDirectory) AndAlso Directory.Exists(workingDirectory), workingDirectory, Path.GetDirectoryName(scriptPath))
        Dim psi As New ProcessStartInfo With {
            .FileName = PwshExePath,
            .WorkingDirectory = effectiveWorkDir,
            .RedirectStandardInput = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .StandardOutputEncoding = New UTF8Encoding(False),
            .StandardErrorEncoding = New UTF8Encoding(False)
        }
        psi.Environment("NO_COLOR") = "1"
        If environmentOverrides IsNot Nothing Then
            For Each kv In environmentOverrides
                If kv.Value Is Nothing Then
                    psi.Environment.Remove(kv.Key)
                Else
                    psi.Environment(kv.Key) = kv.Value
                End If
            Next
        End If
        ' -OutputFormat Text: with -EncodedCommand and a redirected stderr pwsh otherwise wraps every error and every
        ' Write-Host line in CLIXML, and the status line shows only its "#< CLIXML" header.
        For Each a In {"-NoProfile", "-NonInteractive", "-OutputFormat", "Text", "-EncodedCommand", BuildEncodedCommand(scriptPath, arguments)}
            psi.ArgumentList.Add(a)
        Next

        Try
            Using proc = Process.Start(psi)
                If proc Is Nothing Then
                    res.ExitCode = -1
                    res.ErrorOutput = "Failed to start process."
                    Return res
                End If
                proc.StandardInput.Close()

                Dim outTask = proc.StandardOutput.ReadToEndAsync()
                Dim errTask = proc.StandardError.ReadToEndAsync()
                Await proc.WaitForExitAsync()

                res.ExitCode = proc.ExitCode
                res.Output = StripAnsi(Await outTask)
                res.ErrorOutput = StripAnsi(Await errTask)
            End Using
        Catch ex As Exception
            res.ExitCode = -1
            res.ErrorOutput = ex.Message
        End Try

        Return res
    End Function

    Public Shared Function RunScriptSilentAsync(scriptPath As String, ParamArray arguments As String()) As Task(Of CliResult)
        Return RunScriptSilentCoreAsync(scriptPath, Nothing, Nothing, arguments)
    End Function

    Public Shared Function RunScriptSilentWithEnvAsync(scriptPath As String, environmentOverrides As IDictionary(Of String, String), ParamArray arguments As String()) As Task(Of CliResult)
        Return RunScriptSilentCoreAsync(scriptPath, Nothing, environmentOverrides, arguments)
    End Function

    Public Shared Function RunReleaseQueueAsync(projectRoot As String, ParamArray arguments As String()) As Task(Of CliResult)
        If String.IsNullOrWhiteSpace(projectRoot) OrElse Not Directory.Exists(projectRoot) Then
            Return Task.FromResult(New CliResult With {
                .ExitCode = -1,
                .ErrorOutput = $"project folder not found: {projectRoot}"
            })
        End If
        Dim fullRoot = Path.GetFullPath(projectRoot)
        Dim env As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase) From {
            {"SZA_PROJECT_ROOT", fullRoot},
            {"SZA_PROFILE_PATH", Nothing},
            {"SZA_SPEC_CATALOG_DIR", Nothing}
        }
        Return RunScriptSilentCoreAsync(ReleaseQueueScriptPath, fullRoot, env, arguments)
    End Function

    Public Shared Function RunSilentAsync(ParamArray arguments As String()) As Task(Of CliResult)
        Return RunScriptSilentAsync(PqScriptPath, arguments)
    End Function

    Public Shared Async Function DraftSpecAsync(projectKey As String, slug As String, textContent As String, complexity As String, pin As Boolean, Optional attachments As IEnumerable(Of String) = Nothing, Optional allowClosedDuplicate As Boolean = False) As Task(Of CliResult)
        ' The owner's words go through a file: spec-draft keeps them byte for byte, so no BOM is added.
        Dim tempFile = Path.Combine(Path.GetTempPath(), $"pq_spec_{Guid.NewGuid():N}.txt")
        FileDoCli.WriteAllText(tempFile, textContent, replace:=True)

        Dim args As New List(Of String) From {"-Project", projectKey, "-Slug", slug, "-TextFile", tempFile}
        If Not String.IsNullOrWhiteSpace(complexity) Then
            args.Add("-Complexity")
            args.Add(complexity)
        End If
        ' An urgent blocker (hotfix-) is pinned by spec-draft unless told otherwise; an unticked box is that word.
        If pin Then
            args.Add("-Pin")
        ElseIf slug.StartsWith("hotfix-", StringComparison.Ordinal) Then
            args.Add("-NoPin")
        End If
        If allowClosedDuplicate Then
            args.Add("-AllowClosedDuplicate")
        End If
        ' spec-draft copies each file into the ticket folder before it returns, so a temporary file may go after.
        If attachments IsNot Nothing Then
            Dim joined = String.Join(";", attachments)
            If joined.Length > 0 Then
                args.Add("-Attach")
                args.Add(joined)
            End If
        End If

        Try
            Return Await RunScriptSilentAsync(SpecDraftScriptPath, args.ToArray())
        Finally
            Try
                FileDoCli.DeletePath(tempFile, permanent:=True, noUndo:=True, ignoreErrors:=True)
            Catch
            End Try
        End Try
    End Function

    Public Shared Function OpenFileWithDefaultApp(path As String) As String
        If Not File.Exists(path) Then Return $"not found: {path}"
        Try
            Process.Start(New ProcessStartInfo With {.FileName = path, .UseShellExecute = True})?.Dispose()
            Return Nothing
        Catch ex As Exception
            Return ex.Message
        End Try
    End Function

    ' A web address in the user's default browser. Returns an error message, or Nothing when it was handed over.
    Public Shared Function OpenUrl(url As String) As String
        Try
            Process.Start(New ProcessStartInfo With {.FileName = url, .UseShellExecute = True})?.Dispose()
            Return Nothing
        Catch ex As Exception
            Return $"cannot open {url}: {ex.Message}"
        End Try
    End Function

    Public Shared Function OpenFolder(path As String) As String
        If Not Directory.Exists(path) Then Return $"not found: {path}"
        Try
            Dim psi As New ProcessStartInfo With {.FileName = "explorer.exe", .UseShellExecute = True}
            psi.ArgumentList.Add(path)
            Process.Start(psi)?.Dispose()
            Return Nothing
        Catch ex As Exception
            Return ex.Message
        End Try
    End Function

    ' An interactive Claude Code session in the project folder, in a terminal of its own: claude finds the project's
    ' own CLAUDE.md, commands and hooks there, and no editor window opens. The user's PowerShell profile loads (no
    ' -NoProfile), so claude is found the way a terminal the owner opens finds it; when it is not, the window stays
    ' open (-NoExit) with the error on screen.
    ' A prompt given (the portfolio quiz: "/sza:spec-quiz --all") starts the session on that command.
    Public Shared Function OpenClaudeSession(path As String, Optional prompt As String = Nothing) As String
        If Not Directory.Exists(path) Then Return $"not found: {path}"
        Dim psi As New ProcessStartInfo With {
            .FileName = PwshExePath,
            .WorkingDirectory = path,
            .UseShellExecute = False
        }
        Dim command = If(String.IsNullOrEmpty(prompt), "claude", $"claude '{prompt.Replace("'", "''")}'")
        For Each a In {"-NoExit", "-Command", command}
            psi.ArgumentList.Add(a)
        Next
        Try
            Process.Start(psi)?.Dispose()
            Return Nothing
        Catch ex As Exception
            Return $"cannot start {PwshExePath}: {ex.Message}"
        End Try
    End Function

    Public Shared Function ResolveVsCodeExe() As String
        Dim env = Environment.GetEnvironmentVariable("SZA_VSCODE_EXE")
        If Not String.IsNullOrWhiteSpace(env) AndAlso File.Exists(env) Then Return Path.GetFullPath(env)

        Dim localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
        Dim programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
        Dim programFilesX86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)

        Dim candidates = {
            Path.Combine(localAppData, "Programs", "Microsoft VS Code", "Code.exe"),
            Path.Combine(programFiles, "Microsoft VS Code", "Code.exe"),
            Path.Combine(programFilesX86, "Microsoft VS Code", "Code.exe"),
            Path.Combine(localAppData, "Programs", "Microsoft VS Code Insiders", "Code - Insiders.exe"),
            Path.Combine(programFiles, "Microsoft VS Code Insiders", "Code - Insiders.exe")
        }
        For Each c In candidates
            If File.Exists(c) Then Return c
        Next

        Dim pathEnv = Environment.GetEnvironmentVariable("PATH")
        If Not String.IsNullOrEmpty(pathEnv) Then
            For Each p In pathEnv.Split(";"c, StringSplitOptions.RemoveEmptyEntries)
                Try
                    Dim trimmed = p.Trim()
                    Dim codeExe = Path.Combine(trimmed, "Code.exe")
                    If File.Exists(codeExe) Then Return codeExe
                    Dim codeCmd = Path.Combine(trimmed, "code.cmd")
                    If File.Exists(codeCmd) Then
                        Dim parentDir = Path.GetDirectoryName(trimmed)
                        If Not String.IsNullOrEmpty(parentDir) Then
                            Dim parentExe = Path.Combine(parentDir, "Code.exe")
                            If File.Exists(parentExe) Then Return parentExe
                        End If
                        Return codeCmd
                    End If
                Catch
                End Try
            Next
        End If

        Return Nothing
    End Function

    ' How long a fresh VS Code start is watched for an early failure. A healthy first start stays alive as the main
    ' process, and a hand-over to a window that is already open exits 0, so only a failed start ends early with a code.
    Private Const VsCodeStartCheckMs As Integer = 3000

    ' The editor starts in a clean environment. A panel started from an Electron host (a VS Code or ZCode terminal,
    ' an agent session) inherits ELECTRON_RUN_AS_NODE=1, and Code.exe then runs as plain Node: it exits at once with
    ' a code, opens no window, writes no log, and Process.Start raises nothing. The host's own VSCODE_* variables
    ' point at the host's instance and must not steer the new one either.
    Private Shared Sub ScrubEditorEnvironment(psi As ProcessStartInfo)
        Dim doomed As New List(Of String)
        For Each key In psi.Environment.Keys
            If key.Equals("ELECTRON_RUN_AS_NODE", StringComparison.OrdinalIgnoreCase) OrElse key.StartsWith("VSCODE_", StringComparison.OrdinalIgnoreCase) Then doomed.Add(key)
        Next
        For Each key In doomed
            psi.Environment.Remove(key)
        Next
    End Sub

    ' Opens the folder in VS Code, watching the first seconds: returns an error message when the editor refused to
    ' start (an early non-zero exit), Nothing when it is up or handed the folder to a window that was already open.
    ' It waits up to VsCodeStartCheckMs, so call it off the UI thread.
    Public Shared Function OpenVsCode(path As String) As String
        If Not Directory.Exists(path) Then Return $"not found: {path}"
        Dim exe = ResolveVsCodeExe()
        Dim psi As New ProcessStartInfo With {.UseShellExecute = False, .CreateNoWindow = True}
        If Not String.IsNullOrEmpty(exe) AndAlso File.Exists(exe) AndAlso Not exe.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) Then
            psi.FileName = exe
            psi.ArgumentList.Add(path)
        Else
            ' code.cmd, or no install found and `code` left to the PATH: through cmd.exe, because the environment of a
            ' child can only be cleaned when the shell is not the one starting it. /s keeps the outer quotes intact.
            Dim launcher = If(String.IsNullOrEmpty(exe) OrElse Not File.Exists(exe), "code", exe)
            Dim q = """"
            psi.FileName = "cmd.exe"
            psi.Arguments = $"/s /c {q}{q}{launcher}{q} {q}{path}{q}{q}"
        End If
        ScrubEditorEnvironment(psi)
        Try
            Using proc = Process.Start(psi)
                If proc Is Nothing Then Return "VS Code was not started"
                If proc.WaitForExit(VsCodeStartCheckMs) AndAlso proc.ExitCode <> 0 Then
                    Return $"{System.IO.Path.GetFileName(psi.FileName)} exited at once with code {proc.ExitCode}: no window was opened"
                End If
            End Using
            Return Nothing
        Catch ex As Exception
            Return ex.Message
        End Try
    End Function
End Class
