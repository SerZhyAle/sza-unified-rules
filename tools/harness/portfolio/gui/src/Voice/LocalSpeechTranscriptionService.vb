Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Text.RegularExpressions
Imports System.Threading

''' <summary>
''' Contract for speech-to-text transcription engines consuming preserved WAV recordings.
''' </summary>
Public Interface IVoiceTranscriptionEngine
    Function TranscribeAsync(
        wavPath As String,
        languageMode As VoiceLanguageMode,
        settings As VoiceSettingsData,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of VoiceTranscriptionResult)
End Interface

''' <summary>
''' Strictly opt-in cloud fallback seam. Never wired by default and invoked only when
''' VoiceSettingsData.CloudFallbackEnabled is explicitly True.
''' </summary>
Public Interface IVoiceCloudFallbackProvider
    ReadOnly Property ProviderName As String
    Function TranscribeAsync(
        wavPath As String,
        languageMode As VoiceLanguageMode,
        settings As VoiceSettingsData,
        cancellationToken As CancellationToken) As Task(Of VoiceTranscriptionResult)
End Interface

''' <summary>
''' Local-first offline speech transcription service.
''' Resolution chain:
'''   (a) Local offline whisper-cli / whisper.exe / vosk CLI (auto-discovered or configured LocalCliPath + LocalModelPath)
'''   (b) Local Windows offline System.Speech fallback via PowerShell when CLI is absent or yields nothing
'''   (c) Strictly opt-in cloud fallback seam (CloudFallbackEnabled = True only; default False)
''' Preserves spoken wording verbatim and always returns PreservedAudioPath intact on failure or empty output.
''' </summary>
Public Class LocalSpeechTranscriptionService
    Implements IVoiceTranscriptionEngine

    Private Shared ReadOnly TimestampPrefixRegex As New Regex(
        "^\[\d{2}:\d{2}:\d{2}(?:\.\d+)?\s*-->\s*\d{2}:\d{2}:\d{2}(?:\.\d+)?\]\s*",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly CliCandidates As String() = {
        "whisper-cli.exe",
        "whisper-cli",
        "whisper.exe",
        "vosk-transcriber.exe",
        "vosk.exe"
    }

    Private ReadOnly _cloudFallbackProvider As IVoiceCloudFallbackProvider

    Public Sub New(Optional cloudFallbackProvider As IVoiceCloudFallbackProvider = Nothing)
        _cloudFallbackProvider = cloudFallbackProvider
    End Sub

    Public Async Function TranscribeAsync(
        wavPath As String,
        languageMode As VoiceLanguageMode,
        settings As VoiceSettingsData,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of VoiceTranscriptionResult) Implements IVoiceTranscriptionEngine.TranscribeAsync

        Dim preservedPath = If(wavPath, "").Trim()
        If preservedPath.Length = 0 OrElse Not File.Exists(preservedPath) Then
            Return New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .ErrorMessage = "Audio recording file was not found. Please record again.",
                .PreservedAudioPath = preservedPath
            }
        End If

        Dim fileInfo As New FileInfo(preservedPath)
        If fileInfo.Length <= 44L Then
            Return New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .ErrorMessage = "Audio recording is empty. Original file is preserved for inspection.",
                .PreservedAudioPath = preservedPath
            }
        End If

        Dim effectiveSettings = If(settings, VoiceSettingsData.CreateDefault())
        Dim warnings As New List(Of String)()

        ' (a) Local offline whisper-cli / whisper.exe / vosk CLI.
        Dim cliPath = DiscoverLocalCli(effectiveSettings)
        If cliPath.Length > 0 Then
            Dim modelPath = DiscoverLocalModelPath(effectiveSettings, cliPath)
            Dim isWhisper = IsWhisperCli(cliPath)
            If Not isWhisper OrElse modelPath.Length > 0 Then
                Dim cliResult = Await RunLocalCliAsync(cliPath, modelPath, preservedPath, languageMode, cancellationToken).ConfigureAwait(False)
                If cliResult.Succeeded AndAlso cliResult.HasText Then
                    cliResult.PreservedAudioPath = preservedPath
                    Return cliResult
                End If
                If Not String.IsNullOrWhiteSpace(cliResult.ErrorMessage) Then
                    warnings.Add(cliResult.ErrorMessage)
                End If
            Else
                warnings.Add("Local whisper CLI found, but no offline model (.bin) was configured or discovered.")
            End If
        End If

        ' (b) Local Windows offline speech fallback when CLI is absent or failed.
        Dim winResult = Await RunWindowsOfflineSpeechAsync(preservedPath, languageMode, cancellationToken).ConfigureAwait(False)
        If winResult.Succeeded AndAlso winResult.HasText Then
            winResult.PreservedAudioPath = preservedPath
            If warnings.Count > 0 Then
                winResult.WarningMessage = String.Join(" ", warnings)
            End If
            Return winResult
        End If
        If Not String.IsNullOrWhiteSpace(winResult.ErrorMessage) Then
            warnings.Add(winResult.ErrorMessage)
        End If

        ' (c) Strictly opt-in cloud fallback seam (never runs when CloudFallbackEnabled is False).
        If ShouldInvokeCloudFallback(effectiveSettings, _cloudFallbackProvider IsNot Nothing, False) Then
            Try
                Dim cloudResult = Await _cloudFallbackProvider.TranscribeAsync(preservedPath, languageMode, effectiveSettings.Clone(), cancellationToken).ConfigureAwait(False)
                If cloudResult IsNot Nothing Then
                    cloudResult.PreservedAudioPath = preservedPath
                    cloudResult.EngineKind = VoiceEngineKind.CloudFallback
                    If cloudResult.Succeeded AndAlso cloudResult.HasText Then
                        cloudResult.VerbatimText = NormalizeVerbatimTranscript(cloudResult.VerbatimText)
                        Return cloudResult
                    End If
                    If Not String.IsNullOrWhiteSpace(cloudResult.ErrorMessage) Then
                        warnings.Add(cloudResult.ErrorMessage)
                    End If
                End If
            Catch ex As OperationCanceledException
                Return New VoiceTranscriptionResult With {
                    .Succeeded = False,
                    .EngineKind = VoiceEngineKind.CloudFallback,
                    .ErrorMessage = "Transcription cancelled. Original audio recording is preserved.",
                    .PreservedAudioPath = preservedPath
                }
            Catch ex As Exception
                warnings.Add($"Opt-in cloud fallback failed: {ex.Message}")
            End Try
        End If

        Return New VoiceTranscriptionResult With {
            .Succeeded = False,
            .EngineKind = VoiceEngineKind.LocalOffline,
            .EngineDetail = If(cliPath.Length > 0, Path.GetFileName(cliPath), "none"),
            .VerbatimText = "",
            .DetectedLanguage = VoiceMetadata.ToLanguageCode(languageMode),
            .WarningMessage = If(warnings.Count > 0, String.Join(" ", warnings), "No local offline speech transcript was produced."),
            .ErrorMessage = "Could not transcribe locally. Your original audio recording is preserved for attachment.",
            .PreservedAudioPath = preservedPath
        }
    End Function

    Public Shared Function DiscoverLocalCli(
        settings As VoiceSettingsData,
        Optional extraSearchDirs As IEnumerable(Of String) = Nothing) As String

        If settings IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(settings.LocalCliPath) Then
            Dim configured = settings.LocalCliPath.Trim()
            If File.Exists(configured) Then Return Path.GetFullPath(configured)
        End If

        Dim searchDirs As New List(Of String)()
        If extraSearchDirs IsNot Nothing Then
            For Each dirPath In extraSearchDirs
                If Not String.IsNullOrWhiteSpace(dirPath) Then searchDirs.Add(dirPath.Trim())
            Next
        End If

        Dim envPath = Environment.GetEnvironmentVariable("PATH")
        If Not String.IsNullOrWhiteSpace(envPath) Then
            For Each part In envPath.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
                searchDirs.Add(part.Trim())
            Next
        End If

        Dim localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
        Dim userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
        If Not String.IsNullOrWhiteSpace(localAppData) Then
            searchDirs.Add(Path.Combine(localAppData, "whisper"))
            searchDirs.Add(Path.Combine(localAppData, "vosk"))
        End If
        If Not String.IsNullOrWhiteSpace(userProfile) Then
            searchDirs.Add(Path.Combine(userProfile, ".sza", "tools", "whisper"))
            searchDirs.Add(Path.Combine(userProfile, ".sza", "tools", "vosk"))
        End If

        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each dirPath In searchDirs
            If String.IsNullOrWhiteSpace(dirPath) OrElse Not seen.Add(dirPath) Then Continue For
            If Not Directory.Exists(dirPath) Then Continue For
            For Each exeName In CliCandidates
                Dim candidate = Path.Combine(dirPath, exeName)
                If File.Exists(candidate) Then Return Path.GetFullPath(candidate)
            Next
        Next

        Return ""
    End Function

    Public Shared Function DiscoverLocalModelPath(settings As VoiceSettingsData, cliPath As String) As String
        If settings IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(settings.LocalModelPath) Then
            Dim configured = settings.LocalModelPath.Trim()
            If File.Exists(configured) Then Return Path.GetFullPath(configured)
        End If

        Dim probeDirs As New List(Of String)()
        If Not String.IsNullOrWhiteSpace(cliPath) Then
            Dim cliDir = Path.GetDirectoryName(cliPath)
            If Not String.IsNullOrEmpty(cliDir) Then
                probeDirs.Add(cliDir)
                probeDirs.Add(Path.Combine(cliDir, "models"))
            End If
        End If

        Dim userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
        If Not String.IsNullOrWhiteSpace(userProfile) Then
            probeDirs.Add(Path.Combine(userProfile, ".sza", "portfolio", "voice-models"))
        End If

        For Each dirPath In probeDirs
            If String.IsNullOrWhiteSpace(dirPath) OrElse Not Directory.Exists(dirPath) Then Continue For
            Try
                Dim bins = FileDoCli.ListChildFiles(dirPath, "ggml-*.bin")
                If bins.Length > 0 Then Return Path.GetFullPath(bins(0))
                Dim anyBin = FileDoCli.ListChildFiles(dirPath, "*.bin")
                If anyBin.Length > 0 Then Return Path.GetFullPath(anyBin(0))
            Catch
            End Try
        Next

        Return ""
    End Function

    Public Shared Function BuildCliArguments(
        cliPath As String,
        wavPath As String,
        languageMode As VoiceLanguageMode,
        modelPath As String) As List(Of String)

        Dim args As New List(Of String)()
        Dim langCode = VoiceMetadata.ToLanguageCode(languageMode)

        If IsWhisperCli(cliPath) Then
            If Not String.IsNullOrWhiteSpace(modelPath) Then
                args.Add("-m")
                args.Add(modelPath.Trim())
            End If
            args.Add("-f")
            args.Add(wavPath)
            args.Add("-l")
            args.Add(langCode)
            args.Add("-nt")
        Else
            ' Vosk CLI convention
            args.Add("-i")
            args.Add(wavPath)
            If languageMode <> VoiceLanguageMode.Auto Then
                args.Add("-l")
                args.Add(langCode)
            End If
            If Not String.IsNullOrWhiteSpace(modelPath) Then
                args.Add("-m")
                args.Add(modelPath.Trim())
            End If
        End If

        Return args
    End Function

    Public Shared Function MapLanguageToWindowsCulture(languageMode As VoiceLanguageMode) As String
        Select Case languageMode
            Case VoiceLanguageMode.Russian
                Return "ru-RU"
            Case VoiceLanguageMode.Ukrainian
                Return "uk-UA"
            Case VoiceLanguageMode.English
                Return "en-US"
            Case Else
                Return ""
        End Select
    End Function

    ''' <summary>
    ''' Cleans outer whitespace and strips whisper timestamp prefixes only.
    ''' Never rewrites, paraphrases, or alters spoken words.
    ''' </summary>
    Public Shared Function NormalizeVerbatimTranscript(rawText As String) As String
        If String.IsNullOrWhiteSpace(rawText) Then Return ""
        Dim normalized = rawText.Replace(vbCrLf, vbLf).Replace(vbCr, vbLf)
        Dim lines = normalized.Split(New Char() {ControlChars.Lf})
        Dim kept As New List(Of String)(lines.Length)

        For Each rawLine In lines
            Dim line = rawLine.Trim()
            If line.Length = 0 Then Continue For
            line = TimestampPrefixRegex.Replace(line, "")
            line = line.Trim()
            If line.Length > 0 Then
                kept.Add(line)
            End If
        Next

        Return String.Join(vbLf, kept).Trim()
    End Function

    Public Shared Function ShouldInvokeCloudFallback(
        settings As VoiceSettingsData,
        hasProvider As Boolean,
        localSucceeded As Boolean) As Boolean

        If settings Is Nothing OrElse Not hasProvider Then Return False
        If Not settings.CloudFallbackEnabled Then Return False
        Return (Not localSucceeded) OrElse (settings.EngineKind = VoiceEngineKind.CloudFallback)
    End Function

    Private Shared Function IsWhisperCli(cliPath As String) As Boolean
        Dim name = Path.GetFileName(If(cliPath, "")).ToLowerInvariant()
        Return name.Contains("whisper")
    End Function

    Private Shared Async Function RunLocalCliAsync(
        cliPath As String,
        modelPath As String,
        wavPath As String,
        languageMode As VoiceLanguageMode,
        cancellationToken As CancellationToken) As Task(Of VoiceTranscriptionResult)

        Dim cliArgs = BuildCliArguments(cliPath, wavPath, languageMode, modelPath)
        Dim psi As New ProcessStartInfo With {
            .FileName = cliPath,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .StandardOutputEncoding = Encoding.UTF8,
            .StandardErrorEncoding = Encoding.UTF8
        }
        For Each arg In cliArgs
            psi.ArgumentList.Add(arg)
        Next

        Return Await ExecuteTranscriptionProcessAsync(
            psi,
            Path.GetFileName(cliPath),
            VoiceMetadata.ToLanguageCode(languageMode),
            wavPath,
            timeoutSeconds:=90,
            cancellationToken:=cancellationToken).ConfigureAwait(False)
    End Function

    Private Shared Async Function RunWindowsOfflineSpeechAsync(
        wavPath As String,
        languageMode As VoiceLanguageMode,
        cancellationToken As CancellationToken) As Task(Of VoiceTranscriptionResult)

        Const psScript As String =
            "$ErrorActionPreference = 'Stop'; " &
            "Add-Type -AssemblyName System.Speech; " &
            "$culture = $env:SZA_VOICE_CULTURE; " &
            "$engine = if ($culture) { [System.Speech.Recognition.SpeechRecognitionEngine]::new([System.Globalization.CultureInfo]::new($culture)) } " &
            "else { [System.Speech.Recognition.SpeechRecognitionEngine]::new() }; " &
            "try { " &
            "$engine.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new()); " &
            "$engine.SetInputToWaveFile($env:SZA_VOICE_WAV); " &
            "$sb = [System.Text.StringBuilder]::new(); " &
            "while ($true) { $r = $engine.Recognize(); if ($null -eq $r) { break }; if ($r.Text) { if ($sb.Length -gt 0) { [void]$sb.Append(' ') }; [void]$sb.Append($r.Text) } } " &
            "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " &
            "[Console]::Write($sb.ToString()); " &
            "} finally { $engine.Dispose() }"

        Dim psi As New ProcessStartInfo With {
            .FileName = "powershell.exe",
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .StandardOutputEncoding = Encoding.UTF8,
            .StandardErrorEncoding = Encoding.UTF8
        }
        psi.ArgumentList.Add("-NoProfile")
        psi.ArgumentList.Add("-NonInteractive")
        psi.ArgumentList.Add("-Command")
        psi.ArgumentList.Add(psScript)
        psi.EnvironmentVariables("SZA_VOICE_WAV") = wavPath
        psi.EnvironmentVariables("SZA_VOICE_CULTURE") = MapLanguageToWindowsCulture(languageMode)

        Return Await ExecuteTranscriptionProcessAsync(
            psi,
            "windows-offline-speech",
            VoiceMetadata.ToLanguageCode(languageMode),
            wavPath,
            timeoutSeconds:=60,
            cancellationToken:=cancellationToken).ConfigureAwait(False)
    End Function

    Private Shared Async Function ExecuteTranscriptionProcessAsync(
        psi As ProcessStartInfo,
        engineDetail As String,
        detectedLanguage As String,
        wavPath As String,
        timeoutSeconds As Integer,
        cancellationToken As CancellationToken) As Task(Of VoiceTranscriptionResult)

        Dim proc As New Process() With {.StartInfo = psi}
        Try
            If Not proc.Start() Then
                Return New VoiceTranscriptionResult With {
                    .Succeeded = False,
                    .EngineKind = VoiceEngineKind.LocalOffline,
                    .EngineDetail = engineDetail,
                    .ErrorMessage = $"Failed to launch local speech engine '{engineDetail}'.",
                    .PreservedAudioPath = wavPath
                }
            End If

            Using linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
                linkedCts.CancelAfter(TimeSpan.FromSeconds(Math.Max(5, timeoutSeconds)))
                Dim stdoutTask = proc.StandardOutput.ReadToEndAsync()
                Dim stderrTask = proc.StandardError.ReadToEndAsync()

                Await proc.WaitForExitAsync(linkedCts.Token).ConfigureAwait(False)
                Dim stdoutText = Await stdoutTask.ConfigureAwait(False)
                Dim stderrText = Await stderrTask.ConfigureAwait(False)

                If proc.ExitCode <> 0 Then
                    Dim errMsg = If(String.IsNullOrWhiteSpace(stderrText), $"exit {proc.ExitCode}", stderrText.Trim())
                    Return New VoiceTranscriptionResult With {
                        .Succeeded = False,
                        .EngineKind = VoiceEngineKind.LocalOffline,
                        .EngineDetail = engineDetail,
                        .ErrorMessage = $"Local speech engine '{engineDetail}' failed: {errMsg}",
                        .PreservedAudioPath = wavPath
                    }
                End If

                Dim verbatim = NormalizeVerbatimTranscript(stdoutText)
                If verbatim.Length = 0 Then
                    Return New VoiceTranscriptionResult With {
                        .Succeeded = False,
                        .EngineKind = VoiceEngineKind.LocalOffline,
                        .EngineDetail = engineDetail,
                        .ErrorMessage = $"Local speech engine '{engineDetail}' returned an empty transcript.",
                        .PreservedAudioPath = wavPath
                    }
                End If

                Return New VoiceTranscriptionResult With {
                    .Succeeded = True,
                    .VerbatimText = verbatim,
                    .DetectedLanguage = detectedLanguage,
                    .EngineKind = VoiceEngineKind.LocalOffline,
                    .EngineDetail = engineDetail,
                    .PreservedAudioPath = wavPath
                }
            End Using
        Catch ex As OperationCanceledException
            Try
                If Not proc.HasExited Then proc.Kill(entireProcessTree:=True)
            Catch
            End Try
            Return New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .EngineDetail = engineDetail,
                .ErrorMessage = $"Local speech engine '{engineDetail}' timed out or was cancelled.",
                .PreservedAudioPath = wavPath
            }
        Catch ex As Exception
            Return New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .EngineDetail = engineDetail,
                .ErrorMessage = $"Local speech engine '{engineDetail}' unavailable: {ex.Message}",
                .PreservedAudioPath = wavPath
            }
        Finally
            proc.Dispose()
        End Try
    End Function
End Class
