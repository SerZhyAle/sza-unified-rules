#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.Voice
{
    /// <summary>
    /// Contract for speech-to-text transcription engines consuming preserved WAV recordings.
    /// </summary>
    public interface IModernVoiceTranscriptionEngine
    {
        Task<ModernVoiceTranscriptionResult> TranscribeAsync(
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            ModernVoiceSettingsData settings,
            CancellationToken cancellationToken = default);
    }

    /// <summary>
    /// Strictly opt-in cloud fallback seam. Never wired by default and invoked only when
    /// <see cref="ModernVoiceSettingsData.CloudFallbackEnabled"/> is explicitly <c>true</c>.
    /// </summary>
    public interface IModernVoiceCloudFallbackProvider
    {
        string ProviderName { get; }

        Task<ModernVoiceTranscriptionResult> TranscribeAsync(
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            ModernVoiceSettingsData settings,
            CancellationToken cancellationToken);
    }


    /// Local-first offline speech transcription service matching V1 <c>LocalSpeechTranscriptionService</c>.
    /// Chain: (a) local whisper-cli/whisper.exe/vosk CLI, (b) Windows offline System.Speech fallback,
    /// (c) strictly opt-in <see cref="IModernVoiceCloudFallbackProvider"/> seam (<c>CloudFallbackEnabled = true</c> only).
    /// Preserves spoken wording verbatim and keeps <c>PreservedAudioPath</c> intact on failure.
    /// </summary>
    public sealed class LocalOfflineTranscriptionService : IModernVoiceTranscriptionEngine
    {
        private static readonly Regex TimestampPrefixRegex = new Regex(
            @"^\[\d{2}:\d{2}:\d{2}(?:\.\d+)?\s*-->\s*\d{2}:\d{2}:\d{2}(?:\.\d+)?\]\s*",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private static readonly string[] CliCandidates =
        {
            "whisper-cli.exe",
            "whisper-cli",
            "whisper.exe",
            "vosk-transcriber.exe",
            "vosk.exe"
        };

        private readonly IModernVoiceCloudFallbackProvider? _cloudFallbackProvider;

        public LocalOfflineTranscriptionService(IModernVoiceCloudFallbackProvider? cloudFallbackProvider = null)
        {
            _cloudFallbackProvider = cloudFallbackProvider;
        }

        public async Task<ModernVoiceTranscriptionResult> TranscribeAsync(
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            ModernVoiceSettingsData settings,
            CancellationToken cancellationToken = default)
        {
            string preservedPath = (wavPath ?? string.Empty).Trim();
            if (preservedPath.Length == 0 || !File.Exists(preservedPath))
            {
                return new ModernVoiceTranscriptionResult
                {
                    Succeeded = false,
                    EngineKind = ModernVoiceEngineKind.LocalOffline,
                    ErrorMessage = "Audio recording file was not found. Please record again.",
                    PreservedAudioPath = preservedPath
                };
            }

            var info = new FileInfo(preservedPath);
            if (info.Length <= ModernVoicePcmMath.WavHeaderByteLength)
            {
                return new ModernVoiceTranscriptionResult
                {
                    Succeeded = false,
                    EngineKind = ModernVoiceEngineKind.LocalOffline,
                    ErrorMessage = "Audio recording is empty. Original file is preserved for inspection.",
                    PreservedAudioPath = preservedPath
                };
            }

            ModernVoiceSettingsData effectiveSettings = settings ?? ModernVoiceSettingsData.CreateDefault();
            var warnings = new List<string>();

            // (a) Local offline whisper-cli / whisper.exe / vosk CLI.
            string cliPath = DiscoverLocalCli(effectiveSettings);
            if (cliPath.Length > 0)
            {
                string modelPath = DiscoverLocalModelPath(effectiveSettings, cliPath);
                bool isWhisper = IsWhisperCli(cliPath);
                if (!isWhisper || modelPath.Length > 0)
                {
                    ModernVoiceTranscriptionResult cliResult = await RunLocalCliAsync(
                        cliPath, modelPath, preservedPath, languageMode, cancellationToken).ConfigureAwait(false);
                    if (cliResult.Succeeded && cliResult.HasText)
                    {
                        cliResult.PreservedAudioPath = preservedPath;
                        return cliResult;
                    }
                    if (!string.IsNullOrWhiteSpace(cliResult.ErrorMessage))
                    {
                        warnings.Add(cliResult.ErrorMessage);
                    }
                }
                else
                {
                    warnings.Add("Local whisper CLI found, but no offline model (.bin) was configured or discovered.");
                }
            }

            // (b) Local Windows offline speech fallback when CLI is absent or failed.
            ModernVoiceTranscriptionResult winResult = await RunWindowsOfflineSpeechAsync(
                preservedPath, languageMode, cancellationToken).ConfigureAwait(false);
            if (winResult.Succeeded && winResult.HasText)
            {
                winResult.PreservedAudioPath = preservedPath;
                if (warnings.Count > 0)
                {
                    winResult.WarningMessage = string.Join(" ", warnings);
                }
                return winResult;
            }
            if (!string.IsNullOrWhiteSpace(winResult.ErrorMessage))
            {
                warnings.Add(winResult.ErrorMessage);
            }

            // (c) Strictly opt-in cloud fallback seam (never runs when CloudFallbackEnabled is false).
            if (ShouldInvokeCloudFallback(effectiveSettings, _cloudFallbackProvider != null, localSucceeded: false))
            {
                try
                {
                    ModernVoiceTranscriptionResult cloudResult = await _cloudFallbackProvider!.TranscribeAsync(
                        preservedPath, languageMode, effectiveSettings.Clone(), cancellationToken).ConfigureAwait(false);
                    if (cloudResult != null)
                    {
                        cloudResult.PreservedAudioPath = preservedPath;
                        cloudResult.EngineKind = ModernVoiceEngineKind.CloudFallback;
                        if (cloudResult.Succeeded && cloudResult.HasText)
                        {
                            cloudResult.VerbatimText = NormalizeVerbatimTranscript(cloudResult.VerbatimText);
                            return cloudResult;
                        }
                        if (!string.IsNullOrWhiteSpace(cloudResult.ErrorMessage))
                        {
                            warnings.Add(cloudResult.ErrorMessage);
                        }
                    }
                }
                catch (OperationCanceledException)
                {
                    return new ModernVoiceTranscriptionResult
                    {
                        Succeeded = false,
                        EngineKind = ModernVoiceEngineKind.CloudFallback,
                        ErrorMessage = "Transcription cancelled. Original audio recording is preserved.",
                        PreservedAudioPath = preservedPath
                    };
                }
                catch (Exception ex)
                {
                    warnings.Add($"Opt-in cloud fallback failed: {ex.Message}");
                }
            }

            return new ModernVoiceTranscriptionResult
            {
                Succeeded = false,
                EngineKind = ModernVoiceEngineKind.LocalOffline,
                EngineDetail = cliPath.Length > 0 ? Path.GetFileName(cliPath) : "none",
                VerbatimText = string.Empty,
                DetectedLanguage = ModernVoiceMetadata.ToLanguageCode(languageMode),
                WarningMessage = warnings.Count > 0 ? string.Join(" ", warnings) : "No local offline speech transcript was produced.",
                ErrorMessage = "Could not transcribe locally. Your original audio recording is preserved for attachment.",
                PreservedAudioPath = preservedPath
            };
        }

        public static string DiscoverLocalCli(
            ModernVoiceSettingsData? settings,
            IEnumerable<string>? extraSearchDirs = null)
        {
            if (settings != null && !string.IsNullOrWhiteSpace(settings.LocalCliPath))
            {
                string configured = settings.LocalCliPath.Trim();
                if (File.Exists(configured)) return Path.GetFullPath(configured);
            }

            var searchDirs = new List<string>();
            if (extraSearchDirs != null)
            {
                foreach (string dir in extraSearchDirs)
                {
                    if (!string.IsNullOrWhiteSpace(dir)) searchDirs.Add(dir.Trim());
                }
            }

            string? envPath = Environment.GetEnvironmentVariable("PATH");
            if (!string.IsNullOrWhiteSpace(envPath))
            {
                foreach (string part in envPath.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
                {
                    searchDirs.Add(part.Trim());
                }
            }

            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (!string.IsNullOrWhiteSpace(localAppData))
            {
                searchDirs.Add(Path.Combine(localAppData, "whisper"));
                searchDirs.Add(Path.Combine(localAppData, "vosk"));
            }
            if (!string.IsNullOrWhiteSpace(userProfile))
            {
                searchDirs.Add(Path.Combine(userProfile, ".sza", "tools", "whisper"));
                searchDirs.Add(Path.Combine(userProfile, ".sza", "tools", "vosk"));
            }

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string dir in searchDirs)
            {
                if (string.IsNullOrWhiteSpace(dir) || !seen.Add(dir) || !Directory.Exists(dir)) continue;
                foreach (string exeName in CliCandidates)
                {
                    string candidate = Path.Combine(dir, exeName);
                    if (File.Exists(candidate)) return Path.GetFullPath(candidate);
                }
            }

            return string.Empty;
        }

        public static string DiscoverLocalModelPath(ModernVoiceSettingsData? settings, string cliPath)
        {
            if (settings != null && !string.IsNullOrWhiteSpace(settings.LocalModelPath))
            {
                string configured = settings.LocalModelPath.Trim();
                if (File.Exists(configured)) return Path.GetFullPath(configured);
            }

            var probeDirs = new List<string>();
            if (!string.IsNullOrWhiteSpace(cliPath))
            {
                string? cliDir = Path.GetDirectoryName(cliPath);
                if (!string.IsNullOrEmpty(cliDir))
                {
                    probeDirs.Add(cliDir);
                    probeDirs.Add(Path.Combine(cliDir, "models"));
                }
            }

            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (!string.IsNullOrWhiteSpace(userProfile))
            {
                probeDirs.Add(Path.Combine(userProfile, ".sza", "portfolio", "voice-models"));
            }

            foreach (string dir in probeDirs)
            {
                if (string.IsNullOrWhiteSpace(dir) || !Directory.Exists(dir)) continue;
                try
                {
                    string[] bins = PqFileEngineBridge.ListFiles(dir, "ggml-*.bin");
                    if (bins.Length > 0) return Path.GetFullPath(bins[0]);
                    string[] anyBin = PqFileEngineBridge.ListFiles(dir, "*.bin");
                    if (anyBin.Length > 0) return Path.GetFullPath(anyBin[0]);
                }
                catch
                {
                    // Skip unreadable directory.
                }
            }

            return string.Empty;
        }

        public static List<string> BuildCliArguments(
            string cliPath,
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            string? modelPath)
        {
            var args = new List<string>();
            string langCode = ModernVoiceMetadata.ToLanguageCode(languageMode);

            if (IsWhisperCli(cliPath))
            {
                if (!string.IsNullOrWhiteSpace(modelPath))
                {
                    args.Add("-m");
                    args.Add(modelPath.Trim());
                }
                args.Add("-f");
                args.Add(wavPath);
                args.Add("-l");
                args.Add(langCode);
                args.Add("-nt");
            }
            else
            {
                args.Add("-i");
                args.Add(wavPath);
                if (languageMode != ModernVoiceLanguageMode.Auto)
                {
                    args.Add("-l");
                    args.Add(langCode);
                }
                if (!string.IsNullOrWhiteSpace(modelPath))
                {
                    args.Add("-m");
                    args.Add(modelPath.Trim());
                }
            }

            return args;
        }

        public static string NormalizeVerbatimTranscript(string? rawText)
        {
            if (string.IsNullOrWhiteSpace(rawText)) return string.Empty;
            string normalized = rawText.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
            string[] lines = normalized.Split('\n');
            var kept = new List<string>(lines.Length);

            foreach (string rawLine in lines)
            {
                string line = rawLine.Trim();
                if (line.Length == 0) continue;
                line = TimestampPrefixRegex.Replace(line, string.Empty).Trim();
                if (line.Length > 0) kept.Add(line);
            }

            return string.Join("\n", kept).Trim();
        }

        public static bool ShouldInvokeCloudFallback(
            ModernVoiceSettingsData? settings,
            bool hasProvider,
            bool localSucceeded)
        {
            if (settings == null || !hasProvider || !settings.CloudFallbackEnabled)
            {
                return false;
            }
            return !localSucceeded || settings.EngineKind == ModernVoiceEngineKind.CloudFallback;
        }

        private static bool IsWhisperCli(string? cliPath)
        {
            return Path.GetFileName(cliPath ?? string.Empty).IndexOf("whisper", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static Task<ModernVoiceTranscriptionResult> RunLocalCliAsync(
            string cliPath,
            string modelPath,
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            CancellationToken cancellationToken)
        {
            List<string> cliArgs = BuildCliArguments(cliPath, wavPath, languageMode, modelPath);
            var psi = new ProcessStartInfo
            {
                FileName = cliPath,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            foreach (string arg in cliArgs)
            {
                psi.ArgumentList.Add(arg);
            }

            return ExecuteTranscriptionProcessAsync(
                psi,
                Path.GetFileName(cliPath),
                ModernVoiceMetadata.ToLanguageCode(languageMode),
                wavPath,
                timeoutSeconds: 90,
                cancellationToken);
        }

        private static Task<ModernVoiceTranscriptionResult> RunWindowsOfflineSpeechAsync(
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            CancellationToken cancellationToken)
        {
            const string psScript =
                "$ErrorActionPreference = 'Stop'; " +
                "Add-Type -AssemblyName System.Speech; " +
                "$culture = $env:SZA_VOICE_CULTURE; " +
                "$engine = if ($culture) { [System.Speech.Recognition.SpeechRecognitionEngine]::new([System.Globalization.CultureInfo]::new($culture)) } " +
                "else { [System.Speech.Recognition.SpeechRecognitionEngine]::new() }; " +
                "try { " +
                "$engine.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new()); " +
                "$engine.SetInputToWaveFile($env:SZA_VOICE_WAV); " +
                "$sb = [System.Text.StringBuilder]::new(); " +
                "while ($true) { $r = $engine.Recognize(); if ($null -eq $r) { break }; if ($r.Text) { if ($sb.Length -gt 0) { [void]$sb.Append(' ') }; [void]$sb.Append($r.Text) } } " +
                "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " +
                "[Console]::Write($sb.ToString()); " +
                "} finally { $engine.Dispose() }";

            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-Command");
            psi.ArgumentList.Add(psScript);
            psi.EnvironmentVariables["SZA_VOICE_WAV"] = wavPath;
            psi.EnvironmentVariables["SZA_VOICE_CULTURE"] = ModernVoiceMetadata.MapLanguageToWindowsCulture(languageMode);

            return ExecuteTranscriptionProcessAsync(
                psi,
                "windows-offline-speech",
                ModernVoiceMetadata.ToLanguageCode(languageMode),
                wavPath,
                timeoutSeconds: 60,
                cancellationToken);
        }

        private static async Task<ModernVoiceTranscriptionResult> ExecuteTranscriptionProcessAsync(
            ProcessStartInfo psi,
            string engineDetail,
            string langCode,
            string wavPath,
            int timeoutSeconds,
            CancellationToken cancellationToken)
        {
            using var proc = new Process { StartInfo = psi };
            try
            {
                if (!proc.Start())
                {
                    return new ModernVoiceTranscriptionResult
                    {
                        Succeeded = false,
                        EngineKind = ModernVoiceEngineKind.LocalOffline,
                        EngineDetail = engineDetail,
                        ErrorMessage = $"Could not start {engineDetail}.",
                        PreservedAudioPath = wavPath
                    };
                }
            }
            catch (Exception ex)
            {
                return new ModernVoiceTranscriptionResult
                {
                    Succeeded = false,
                    EngineKind = ModernVoiceEngineKind.LocalOffline,
                    EngineDetail = engineDetail,
                    ErrorMessage = $"{engineDetail} unavailable: {ex.Message}",
                    PreservedAudioPath = wavPath
                };
            }

            Task<string> stdoutTask = proc.StandardOutput.ReadToEndAsync();
            Task<string> stderrTask = proc.StandardError.ReadToEndAsync();

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds));
            try
            {
                await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
                return new ModernVoiceTranscriptionResult
                {
                    Succeeded = false,
                    EngineKind = ModernVoiceEngineKind.LocalOffline,
                    EngineDetail = engineDetail,
                    ErrorMessage = cancellationToken.IsCancellationRequested
                        ? "Transcription cancelled. Original audio is preserved."
                        : $"{engineDetail} timed out. Original audio is preserved.",
                    PreservedAudioPath = wavPath
                };
            }

            string stdout = await stdoutTask.ConfigureAwait(false);
            string stderr = await stderrTask.ConfigureAwait(false);
            string cleaned = NormalizeVerbatimTranscript(stdout);

            if (proc.ExitCode == 0 && cleaned.Length > 0)
            {
                return new ModernVoiceTranscriptionResult
                {
                    Succeeded = true,
                    EngineKind = ModernVoiceEngineKind.LocalOffline,
                    EngineDetail = engineDetail,
                    VerbatimText = cleaned,
                    DetectedLanguage = langCode,
                    PreservedAudioPath = wavPath
                };
            }

            return new ModernVoiceTranscriptionResult
            {
                Succeeded = false,
                EngineKind = ModernVoiceEngineKind.LocalOffline,
                EngineDetail = engineDetail,
                DetectedLanguage = langCode,
                ErrorMessage = !string.IsNullOrWhiteSpace(stderr)
                    ? stderr.Trim()
                    : $"{engineDetail} exited {proc.ExitCode} without transcript text.",
                PreservedAudioPath = wavPath
            };
        }
    }

    /// <summary>
    /// C# <c>.NET 10</c> implementation of <see cref="IVoiceInputProvider"/> backed by Win32
    /// <c>winmm.dll</c> capture, shared <c>voice-settings.json</c>, and local offline STT.
    /// Preserves spoken wording verbatim and keeps original WAV recordings attached on error.
    /// </summary>
    public sealed class DesktopVoiceInputProvider : IVoiceInputProvider, IDisposable
    {
        public const string DefaultProviderId = "pqshell.modern.desktop-voice";
        public const string DefaultDisplayName = "Desktop Voice (Local Offline)";

        private readonly object _sync = new object();
        private readonly IModernVoiceAudioRecorder _recorder;
        private readonly bool _ownsRecorder;
        private readonly IModernVoiceTranscriptionEngine _transcriptionEngine;
        private readonly string? _portfolioRootOverride;
        private readonly string? _tempRootOverride;

        private ModernVoiceSettingsData _settings;
        private ModernVoiceLanguageMode _currentLanguageMode;
        private ModernVoiceCaptureState _captureState = ModernVoiceCaptureState.Idle;
        private VoiceInputState _inputState = VoiceInputState.Idle;
        private bool _isAvailable = true;
        private bool _disposed;
        private TaskCompletionSource<bool>? _activeStopSignal;
        private CancellationTokenSource? _activeCaptureCts;
        private ModernVoiceMicDiagnostic? _lastMicDiagnostic;
        private ModernVoiceRecordingResult? _lastRecordingResult;
        private ModernVoiceTranscriptionResult? _lastTranscriptionResult;

        public DesktopVoiceInputProvider(
            IModernVoiceAudioRecorder? recorder = null,
            IModernVoiceTranscriptionEngine? transcriptionEngine = null,
            string? portfolioRootOverride = null,
            string? tempRootOverride = null)
        {
            _portfolioRootOverride = portfolioRootOverride;
            _tempRootOverride = tempRootOverride;
            _settings = ModernVoiceSettingsStore.Load(_portfolioRootOverride);
            _currentLanguageMode = _settings.DefaultLanguage;

            if (recorder != null)
            {
                _recorder = recorder;
                _ownsRecorder = false;
            }
            else
            {
                _recorder = new Win32WaveInAudioRecorder(_tempRootOverride);
                _ownsRecorder = true;
            }

            _transcriptionEngine = transcriptionEngine ?? new LocalOfflineTranscriptionService();

            _recorder.LevelChanged += OnRecorderLevelChanged;
            _recorder.StateChanged += OnRecorderStateChanged;
        }

        public string ProviderId => DefaultProviderId;
        public string DisplayName => DefaultDisplayName;

        public bool IsAvailable
        {
            get { lock (_sync) { return _isAvailable && !_disposed; } }
        }

        public ModernVoiceSettingsData Settings
        {
            get { lock (_sync) { return _settings.Clone(); } }
        }

        public ModernVoiceLanguageMode CurrentLanguageMode
        {
            get { lock (_sync) { return _currentLanguageMode; } }
        }

        public ModernVoiceCaptureState CurrentCaptureState
        {
            get { lock (_sync) { return _captureState; } }
        }

        public VoiceInputState CurrentInputState
        {
            get { lock (_sync) { return _inputState; } }
        }

        public ModernVoiceMicDiagnostic? LastMicDiagnostic
        {
            get { lock (_sync) { return _lastMicDiagnostic?.Clone(); } }
        }

        public ModernVoiceRecordingResult? LastRecordingResult
        {
            get { lock (_sync) { return _lastRecordingResult?.Clone(); } }
        }

        public ModernVoiceTranscriptionResult? LastTranscriptionResult
        {
            get { lock (_sync) { return _lastTranscriptionResult?.Clone(); } }
        }

        public event EventHandler<bool>? AvailabilityChanged;
        public event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;
        public event EventHandler<ModernVoiceCaptureStateEventArgs>? CaptureStateChanged;
        public event EventHandler<ModernVoiceAudioLevelEventArgs>? AudioLevelChanged;

        public void SetAvailability(bool available)
        {
            bool changed;
            VoiceInputState nextInput;
            lock (_sync)
            {
                bool effective = available && !_disposed;
                changed = _isAvailable != effective;
                _isAvailable = effective;
                nextInput = effective ? VoiceInputState.Idle : VoiceInputState.Unavailable;
                if (changed)
                {
                    _inputState = nextInput;
                }
            }
            if (changed)
            {
                AvailabilityChanged?.Invoke(this, available && !_disposed);
                StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(nextInput, 0.0, TimeSpan.Zero, null, null));
            }
        }

        public ModernVoiceSettingsData ReloadSettings()
        {
            ModernVoiceSettingsData loaded = ModernVoiceSettingsStore.Load(_portfolioRootOverride);
            lock (_sync)
            {
                _settings = loaded;
                _currentLanguageMode = loaded.DefaultLanguage;
                return loaded.Clone();
            }
        }

        public void SetLanguageMode(ModernVoiceLanguageMode mode)
        {
            lock (_sync)
            {
                _currentLanguageMode = mode;
            }
        }

        public ModernVoiceMicDiagnostic ProbeMicrophoneHealth()
        {
            string deviceId;
            lock (_sync)
            {
                deviceId = _settings.SelectedDeviceId;
            }
            ModernVoiceMicDiagnostic diag = _recorder.ProbeMicrophoneHealth(deviceId);
            lock (_sync)
            {
                _lastMicDiagnostic = diag;
            }
            return diag;
        }

        public bool StartCapture(ModernVoiceLanguageMode? languageOverride = null)
        {
            ModernVoiceSettingsData settings = ReloadSettings();
            ModernVoiceLanguageMode lang = languageOverride ?? settings.DefaultLanguage;

            ModernVoiceMicDiagnostic diag = _recorder.ProbeMicrophoneHealth(settings.SelectedDeviceId);
            lock (_sync)
            {
                _lastMicDiagnostic = diag;
                _currentLanguageMode = lang;
            }

            if (!diag.IsReady)
            {
                TransitionCapture(ModernVoiceCaptureState.Error, VoiceInputState.Error, TimeSpan.Zero, diag.GuidanceMessage);
                return false;
            }

            string wavPath = ModernVoiceSettingsStore.CreateRecordingPath(_tempRootOverride);
            try
            {
                _recorder.StartRecording(wavPath, settings.SelectedDeviceId);
                TransitionCapture(ModernVoiceCaptureState.Recording, VoiceInputState.Listening, TimeSpan.Zero, "Listening..");
                return true;
            }
            catch (Exception ex)
            {
                TransitionCapture(ModernVoiceCaptureState.Error, VoiceInputState.Error, TimeSpan.Zero, ex.Message);
                return false;
            }
        }

        public void PauseCapture()
        {
            _recorder.Pause();
            TransitionCapture(ModernVoiceCaptureState.Paused, VoiceInputState.Listening, _recorder.Elapsed, "Paused.");
        }

        public void ResumeCapture()
        {
            _recorder.Resume();
            TransitionCapture(ModernVoiceCaptureState.Recording, VoiceInputState.Listening, _recorder.Elapsed, "Listening..");
        }

        public async Task<VoiceDictationResult> FinishActiveCaptureAsync(CancellationToken cancellationToken = default)
        {
            TaskCompletionSource<bool>? signal;
            lock (_sync)
            {
                signal = _activeStopSignal;
            }
            if (signal != null)
            {
                signal.TrySetResult(true);
            }

            ModernVoiceRecordingResult recording = _recorder.Finish();
            lock (_sync)
            {
                _lastRecordingResult = recording;
            }

            if (recording.Cancelled)
            {
                TransitionCapture(ModernVoiceCaptureState.Cancelled, VoiceInputState.Idle, TimeSpan.Zero, "Cancelled.");
                return VoiceDictationResult.FromCancel();
            }

            ModernVoiceSettingsData settings;
            ModernVoiceLanguageMode lang;
            lock (_sync)
            {
                settings = _settings.Clone();
                lang = _currentLanguageMode;
            }

            TransitionCapture(ModernVoiceCaptureState.Transcribing, VoiceInputState.Transcribing, recording.Duration, "Transcribing..");

            ModernVoiceTranscriptionResult stt = await _transcriptionEngine.TranscribeAsync(
                recording.WavPath, lang, settings, cancellationToken).ConfigureAwait(false);
            stt.PreservedAudioPath = string.IsNullOrWhiteSpace(stt.PreservedAudioPath)
                ? recording.WavPath
                : stt.PreservedAudioPath;

            lock (_sync)
            {
                _lastTranscriptionResult = stt;
            }

            if (stt.Succeeded && stt.HasText)
            {
                TransitionCapture(ModernVoiceCaptureState.Completed, VoiceInputState.Idle, recording.Duration, "Transcript ready.");
                return VoiceDictationResult.FromText(
                    stt.VerbatimText,
                    string.IsNullOrWhiteSpace(stt.PreservedAudioPath) ? null : stt.PreservedAudioPath,
                    string.IsNullOrWhiteSpace(stt.DetectedLanguage) ? ModernVoiceMetadata.ToLanguageCode(lang) : stt.DetectedLanguage);
            }

            string err = string.IsNullOrWhiteSpace(stt.ErrorMessage)
                ? "Could not transcribe locally. Your original audio recording is preserved."
                : stt.ErrorMessage;
            TransitionCapture(ModernVoiceCaptureState.Error, VoiceInputState.Error, recording.Duration, err);
            return VoiceDictationResult.FromError(err);
        }

        public async Task<VoiceDictationResult> CaptureOnceAsync(
            VoiceDictationRequest request,
            CancellationToken cancellationToken = default)
        {
            if (!IsAvailable)
            {
                return VoiceDictationResult.FromError("Voice input provider is unavailable.");
            }

            ModernVoiceSettingsData settings = ReloadSettings();
            ModernVoiceLanguageMode lang = request != null && !string.IsNullOrWhiteSpace(request.LanguageHint)
                ? ModernVoiceMetadata.ParseLanguageMode(request.LanguageHint)
                : settings.DefaultLanguage;

            var stopSignal = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);

            lock (_sync)
            {
                _activeStopSignal = stopSignal;
                _activeCaptureCts = linkedCts;
                _currentLanguageMode = lang;
            }

            try
            {
                if (!StartCapture(lang))
                {
                    ModernVoiceMicDiagnostic? diag = LastMicDiagnostic;
                    return VoiceDictationResult.FromError(
                        diag?.GuidanceMessage ?? "Microphone is unavailable.");
                }

                using (linkedCts.Token.Register(() => stopSignal.TrySetCanceled(linkedCts.Token)))
                {
                    try
                    {
                        await stopSignal.Task.ConfigureAwait(false);
                    }
                    catch (OperationCanceledException)
                    {
                        _recorder.Cancel();
                        TransitionCapture(ModernVoiceCaptureState.Cancelled, VoiceInputState.Idle, TimeSpan.Zero, "Cancelled.");
                        return VoiceDictationResult.FromCancel();
                    }
                }

                return await FinishActiveCaptureAsync(cancellationToken).ConfigureAwait(false);
            }
            finally
            {
                lock (_sync)
                {
                    if (ReferenceEquals(_activeStopSignal, stopSignal))
                    {
                        _activeStopSignal = null;
                    }
                    if (ReferenceEquals(_activeCaptureCts, linkedCts))
                    {
                        _activeCaptureCts = null;
                    }
                }
            }
        }

        public void CancelActiveCapture()
        {
            CancellationTokenSource? cts;
            TaskCompletionSource<bool>? signal;
            lock (_sync)
            {
                cts = _activeCaptureCts;
                signal = _activeStopSignal;
            }

            if (cts != null)
            {
                try { cts.Cancel(); } catch { }
            }
            if (signal != null)
            {
                signal.TrySetCanceled();
            }

            _recorder.Cancel();
            TransitionCapture(ModernVoiceCaptureState.Cancelled, VoiceInputState.Idle, TimeSpan.Zero, "Cancelled.");
        }

        public void Dispose()
        {
            lock (_sync)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
                _isAvailable = false;
                _inputState = VoiceInputState.Unavailable;
            }

            _recorder.LevelChanged -= OnRecorderLevelChanged;
            _recorder.StateChanged -= OnRecorderStateChanged;

            CancellationTokenSource? cts;
            lock (_sync)
            {
                cts = _activeCaptureCts;
            }
            if (cts != null)
            {
                try { cts.Cancel(); } catch { }
            }

            if (_ownsRecorder)
            {
                _recorder.Dispose();
            }
        }

        private void OnRecorderLevelChanged(object? sender, ModernVoiceAudioLevelEventArgs e)
        {
            AudioLevelChanged?.Invoke(this, e);
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(
                VoiceInputState.Listening,
                e.RmsLevel,
                e.Elapsed,
                null,
                null));
        }

        private void OnRecorderStateChanged(object? sender, ModernVoiceCaptureStateEventArgs e)
        {
            VoiceInputState mapped = e.CurrentState switch
            {
                ModernVoiceCaptureState.Recording => VoiceInputState.Listening,
                ModernVoiceCaptureState.Paused => VoiceInputState.Listening,
                ModernVoiceCaptureState.Transcribing => VoiceInputState.Transcribing,
                ModernVoiceCaptureState.Error => VoiceInputState.Error,
                _ => IsAvailable ? VoiceInputState.Idle : VoiceInputState.Unavailable
            };

            lock (_sync)
            {
                _captureState = e.CurrentState;
                _inputState = mapped;
            }

            CaptureStateChanged?.Invoke(this, e);
        }

        private void TransitionCapture(
            ModernVoiceCaptureState nextCapture,
            VoiceInputState nextInput,
            TimeSpan elapsed,
            string message)
        {
            ModernVoiceCaptureState prevCapture;
            lock (_sync)
            {
                prevCapture = _captureState;
                _captureState = nextCapture;
                _inputState = nextInput;
            }

            if (prevCapture != nextCapture)
            {
                CaptureStateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(prevCapture, nextCapture, elapsed, message));
            }
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(nextInput, _recorder.CurrentLevel, elapsed, null, message));
        }
    }
}
