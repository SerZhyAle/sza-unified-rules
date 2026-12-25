#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;

namespace PQShell.Modern.Voice
{
    /// <summary>
    /// Language hint selected for local offline or opt-in fallback voice transcription.
    /// Matches V1 <c>VoiceLanguageMode</c> string values for shared <c>voice-settings.json</c>.
    /// </summary>
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum ModernVoiceLanguageMode
    {
        Auto = 0,
        Russian = 1,
        Ukrainian = 2,
        English = 3
    }

    /// <summary>
    /// Lifecycle states for an explicit user-triggered desktop voice capture session.
    /// </summary>
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum ModernVoiceCaptureState
    {
        Idle = 0,
        Recording = 1,
        Paused = 2,
        Transcribing = 3,
        Completed = 4,
        Cancelled = 5,
        Error = 6
    }

    /// <summary>
    /// Speech-to-text engine category. Defaults strictly to LocalOffline.
    /// </summary>
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum ModernVoiceEngineKind
    {
        LocalOffline = 0,
        CloudFallback = 1
    }

    /// <summary>
    /// Diagnostic microphone readiness status returned before or during capture.
    /// </summary>
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum ModernVoiceMicHealth
    {
        Ready = 0,
        NoMicrophone = 1,
        PermissionDenied = 2,
        DeviceBusy = 3
    }

    /// <summary>
    /// Persisted voice capture and local STT settings matching V1 <c>VoiceSettingsData</c>
    /// stored outside repositories in <c>voice-settings.json</c>.
    /// Carries zero credentials and defaults strictly to offline processing with audio preserved.
    /// </summary>
    public sealed class ModernVoiceSettingsData
    {
        public int SchemaVersion { get; set; } = ModernVoiceSettingsStore.CurrentSchemaVersion;
        public ModernVoiceLanguageMode DefaultLanguage { get; set; } = ModernVoiceLanguageMode.Auto;
        public ModernVoiceEngineKind EngineKind { get; set; } = ModernVoiceEngineKind.LocalOffline;
        public bool CloudFallbackEnabled { get; set; }
        public bool AlwaysAttachAudio { get; set; } = true;
        public string SelectedDeviceId { get; set; } = string.Empty;
        public bool HotkeyEnabled { get; set; }
        public string HotkeySpec { get; set; } = ModernVoiceSettingsStore.DefaultHotkeySpec;
        public string LocalCliPath { get; set; } = string.Empty;
        public string LocalModelPath { get; set; } = string.Empty;
        public string UpdatedAtUtc { get; set; } = string.Empty;

        public static ModernVoiceSettingsData CreateDefault()
        {
            return new ModernVoiceSettingsData();
        }

        public ModernVoiceSettingsData Clone()
        {
            return new ModernVoiceSettingsData
            {
                SchemaVersion = SchemaVersion,
                DefaultLanguage = DefaultLanguage,
                EngineKind = EngineKind,
                CloudFallbackEnabled = CloudFallbackEnabled,
                AlwaysAttachAudio = AlwaysAttachAudio,
                SelectedDeviceId = SelectedDeviceId ?? string.Empty,
                HotkeyEnabled = HotkeyEnabled,
                HotkeySpec = string.IsNullOrWhiteSpace(HotkeySpec)
                    ? ModernVoiceSettingsStore.DefaultHotkeySpec
                    : HotkeySpec.Trim(),
                LocalCliPath = LocalCliPath ?? string.Empty,
                LocalModelPath = LocalModelPath ?? string.Empty,
                UpdatedAtUtc = UpdatedAtUtc ?? string.Empty
            };
        }
    }

    /// <summary>
    /// Outcome of a completed or cancelled PCM WAV recording session.
    /// </summary>
    public sealed class ModernVoiceRecordingResult
    {
        public string WavPath { get; set; } = string.Empty;
        public double DurationSeconds { get; set; }
        public int SampleRateHz { get; set; } = ModernVoicePcmMath.DefaultSampleRateHz;
        public int BitsPerSample { get; set; } = ModernVoicePcmMath.DefaultBitsPerSample;
        public int Channels { get; set; } = ModernVoicePcmMath.DefaultChannels;
        public long ByteLength { get; set; }
        public double PeakLevel { get; set; }
        public ModernVoiceCaptureState State { get; set; } = ModernVoiceCaptureState.Idle;
        public bool Cancelled { get; set; }
        public string ErrorMessage { get; set; } = string.Empty;

        public TimeSpan Duration =>
            DurationSeconds <= 0.0 || double.IsNaN(DurationSeconds) || double.IsInfinity(DurationSeconds)
                ? TimeSpan.Zero
                : TimeSpan.FromSeconds(DurationSeconds);

        public bool HasAudioFile =>
            !Cancelled && !string.IsNullOrWhiteSpace(WavPath) && ByteLength > ModernVoicePcmMath.WavHeaderByteLength;

        public ModernVoiceRecordingResult Clone()
        {
            return new ModernVoiceRecordingResult
            {
                WavPath = WavPath ?? string.Empty,
                DurationSeconds = DurationSeconds,
                SampleRateHz = SampleRateHz,
                BitsPerSample = BitsPerSample,
                Channels = Channels,
                ByteLength = ByteLength,
                PeakLevel = PeakLevel,
                State = State,
                Cancelled = Cancelled,
                ErrorMessage = ErrorMessage ?? string.Empty
            };
        }
    }

    /// <summary>
    /// Outcome of speech-to-text transcription. Always preserves <see cref="PreservedAudioPath"/>
    /// intact so spoken audio is never lost even when transcription fails or returns empty text.
    /// </summary>
    public sealed class ModernVoiceTranscriptionResult
    {
        public string VerbatimText { get; set; } = string.Empty;
        public string DetectedLanguage { get; set; } = string.Empty;
        public ModernVoiceEngineKind EngineKind { get; set; } = ModernVoiceEngineKind.LocalOffline;
        public string EngineDetail { get; set; } = string.Empty;
        public bool Succeeded { get; set; }
        public string WarningMessage { get; set; } = string.Empty;
        public string ErrorMessage { get; set; } = string.Empty;
        public string PreservedAudioPath { get; set; } = string.Empty;

        public bool HasText => !string.IsNullOrWhiteSpace(VerbatimText);

        public ModernVoiceTranscriptionResult Clone()
        {
            return new ModernVoiceTranscriptionResult
            {
                VerbatimText = VerbatimText ?? string.Empty,
                DetectedLanguage = DetectedLanguage ?? string.Empty,
                EngineKind = EngineKind,
                EngineDetail = EngineDetail ?? string.Empty,
                Succeeded = Succeeded,
                WarningMessage = WarningMessage ?? string.Empty,
                ErrorMessage = ErrorMessage ?? string.Empty,
                PreservedAudioPath = PreservedAudioPath ?? string.Empty
            };
        }
    }

    /// <summary>
    /// Metadata describing a discovered Win32 waveform input device.
    /// </summary>
    public sealed class ModernVoiceInputDeviceInfo
    {
        public string DeviceId { get; set; } = string.Empty;
        public int DeviceIndex { get; set; }
        public string Name { get; set; } = string.Empty;
        public int Channels { get; set; } = 1;
        public bool IsDefault { get; set; }

        public ModernVoiceInputDeviceInfo Clone()
        {
            return new ModernVoiceInputDeviceInfo
            {
                DeviceId = DeviceId ?? string.Empty,
                DeviceIndex = DeviceIndex,
                Name = Name ?? string.Empty,
                Channels = Channels,
                IsDefault = IsDefault
            };
        }

        public override string ToString()
        {
            string label = string.IsNullOrWhiteSpace(Name) ? $"Microphone {DeviceIndex + 1}" : Name.Trim();
            return IsDefault ? $"{label} (default)" : label;
        }
    }

    /// <summary>
    /// Microphone health report with plain-language novice guidance and Windows privacy URI.
    /// </summary>
    public sealed class ModernVoiceMicDiagnostic
    {
        public const string WindowsMicrophonePrivacyUri = "ms-settings:privacy-microphone";

        public ModernVoiceMicHealth Health { get; set; } = ModernVoiceMicHealth.NoMicrophone;
        public string GuidanceMessage { get; set; } = string.Empty;
        public string PrivacySettingsUri { get; set; } = WindowsMicrophonePrivacyUri;
        public List<ModernVoiceInputDeviceInfo> AvailableDevices { get; set; } = new List<ModernVoiceInputDeviceInfo>();
        public string SelectedDeviceId { get; set; } = string.Empty;
        public int RawErrorCode { get; set; }

        public bool IsReady => Health == ModernVoiceMicHealth.Ready;

        public ModernVoiceMicDiagnostic Clone()
        {
            var copy = new ModernVoiceMicDiagnostic
            {
                Health = Health,
                GuidanceMessage = GuidanceMessage ?? string.Empty,
                PrivacySettingsUri = string.IsNullOrWhiteSpace(PrivacySettingsUri)
                    ? WindowsMicrophonePrivacyUri
                    : PrivacySettingsUri.Trim(),
                AvailableDevices = new List<ModernVoiceInputDeviceInfo>(),
                SelectedDeviceId = SelectedDeviceId ?? string.Empty,
                RawErrorCode = RawErrorCode
            };
            if (AvailableDevices != null)
            {
                foreach (ModernVoiceInputDeviceInfo dev in AvailableDevices)
                {
                    if (dev != null)
                    {
                        copy.AvailableDevices.Add(dev.Clone());
                    }
                }
            }
            return copy;
        }
    }

    /// <summary>
    /// Real-time RMS and peak audio level event payload normalized to <c>0.0..1.0</c>.
    /// </summary>
    public sealed class ModernVoiceAudioLevelEventArgs : EventArgs
    {
        public ModernVoiceAudioLevelEventArgs(
            double rmsLevel,
            double peakLevel,
            TimeSpan elapsed,
            ModernVoiceCaptureState state)
        {
            RmsLevel = ClampLevel(rmsLevel);
            PeakLevel = ClampLevel(peakLevel);
            Elapsed = elapsed < TimeSpan.Zero ? TimeSpan.Zero : elapsed;
            State = state;
        }

        public double RmsLevel { get; }
        public double PeakLevel { get; }
        public TimeSpan Elapsed { get; }
        public ModernVoiceCaptureState State { get; }

        private static double ClampLevel(double value)
        {
            if (double.IsNaN(value) || double.IsInfinity(value)) return 0.0;
            if (value < 0.0) return 0.0;
            if (value > 1.0) return 1.0;
            return value;
        }
    }

    /// <summary>
    /// Event payload emitted whenever <see cref="ModernVoiceCaptureState"/> transitions.
    /// </summary>
    public sealed class ModernVoiceCaptureStateEventArgs : EventArgs
    {
        public ModernVoiceCaptureStateEventArgs(
            ModernVoiceCaptureState previousState,
            ModernVoiceCaptureState currentState,
            TimeSpan elapsed,
            string? message = null)
        {
            PreviousState = previousState;
            CurrentState = currentState;
            Elapsed = elapsed < TimeSpan.Zero ? TimeSpan.Zero : elapsed;
            Message = message ?? string.Empty;
        }

        public ModernVoiceCaptureState PreviousState { get; }
        public ModernVoiceCaptureState CurrentState { get; }
        public TimeSpan Elapsed { get; }
        public string Message { get; }
    }

    /// <summary>
    /// Shared language codes, credential guards, and plain-language microphone diagnostic copy.
    /// </summary>
    public static class ModernVoiceMetadata
    {
        private static readonly Regex SecretTokenRegex = new Regex(
            @"(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PRIVATE_KEY|PASSWORD)\s*[:=]\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*|\bsk-[A-Za-z0-9_-]{12,}|\bghp_[A-Za-z0-9]{12,})",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        public static string ToLanguageCode(ModernVoiceLanguageMode mode)
        {
            return mode switch
            {
                ModernVoiceLanguageMode.Russian => "ru",
                ModernVoiceLanguageMode.Ukrainian => "uk",
                ModernVoiceLanguageMode.English => "en",
                _ => "auto"
            };
        }

        public static ModernVoiceLanguageMode ParseLanguageMode(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return ModernVoiceLanguageMode.Auto;
            }
            return raw.Trim().ToLowerInvariant() switch
            {
                "ru" or "ru-ru" or "rus" or "russian" => ModernVoiceLanguageMode.Russian,
                "uk" or "uk-ua" or "ua" or "ukr" or "ukrainian" => ModernVoiceLanguageMode.Ukrainian,
                "en" or "en-us" or "en-gb" or "eng" or "english" => ModernVoiceLanguageMode.English,
                _ => ModernVoiceLanguageMode.Auto
            };
        }

        public static string GetLanguageDisplayName(ModernVoiceLanguageMode mode)
        {
            return mode switch
            {
                ModernVoiceLanguageMode.Russian => "Russian",
                ModernVoiceLanguageMode.Ukrainian => "Ukrainian",
                ModernVoiceLanguageMode.English => "English",
                _ => "Auto"
            };
        }

        public static string MapLanguageToWindowsCulture(ModernVoiceLanguageMode mode)
        {
            return mode switch
            {
                ModernVoiceLanguageMode.Russian => "ru-RU",
                ModernVoiceLanguageMode.Ukrainian => "uk-UA",
                ModernVoiceLanguageMode.English => "en-US",
                _ => string.Empty
            };
        }

        public static bool ContainsCredentialToken(string? value)
        {
            if (string.IsNullOrWhiteSpace(value))
            {
                return false;
            }
            return SecretTokenRegex.IsMatch(value);
        }

        public static void AssertNoCredentialTokens(string? value, string fieldName)
        {
            if (string.IsNullOrWhiteSpace(value))
            {
                return;
            }
            if (ContainsCredentialToken(value))
            {
                string label = string.IsNullOrWhiteSpace(fieldName) ? "voice setting" : fieldName.Trim();
                throw new ArgumentException($"Credentials or secret tokens are not allowed in {label}.", label);
            }
        }

        public static string BuildMicGuidanceMessage(ModernVoiceMicHealth health, string? deviceName = null)
        {
            string devLabel = string.IsNullOrWhiteSpace(deviceName) ? "your microphone" : deviceName.Trim();
            return health switch
            {
                ModernVoiceMicHealth.Ready =>
                    $"Microphone ready: {devLabel}. Tap Record only when you want to dictate.",
                ModernVoiceMicHealth.NoMicrophone =>
                    "No microphone was found. Connect a microphone or headset and try again. Typing and file attachments keep working without blocking.",
                ModernVoiceMicHealth.PermissionDenied =>
                    $"Microphone access is blocked by Windows privacy settings. Open {ModernVoiceMicDiagnostic.WindowsMicrophonePrivacyUri} to allow desktop apps to access the microphone. Typing and file attachments keep working without blocking.",
                ModernVoiceMicHealth.DeviceBusy =>
                    $"Microphone ({devLabel}) is busy in another app or temporarily unavailable. Close the other audio app and try again. Typing and file attachments keep working without blocking.",
                _ =>
                    "Microphone status could not be verified. Typing and file attachments keep working without blocking."
            };
        }
    }

    /// <summary>
    /// Thread-safe persistence for the shared <c>voice-settings.json</c> schema (identical to V1
    /// <c>VoiceSettingsStore.vb</c>) and managed <c>%TEMP%\pq_voice\</c> recording paths.
    /// Completed recordings are preserved intact; only cancelled captures are deleted.
    /// </summary>
    public static class ModernVoiceSettingsStore
    {
        public const string FileName = "voice-settings.json";
        public const int CurrentSchemaVersion = 1;
        public const string DefaultHotkeySpec = "Ctrl+Shift+V";
        public const string RecordingFolderName = "pq_voice";

        private static readonly object StoreLock = new object();
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly JsonSerializerOptions JsonOptions = CreateJsonOptions();

        private static JsonSerializerOptions CreateJsonOptions()
        {
            var opts = new JsonSerializerOptions
            {
                WriteIndented = true,
                PropertyNameCaseInsensitive = true
            };
            opts.Converters.Add(new JsonStringEnumConverter());
            return opts;
        }

        public static string GetStorePath(string? portfolioRoot = null)
        {
            string root = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ModernUiStateStore.ResolvePortfolioRoot()
                : Path.GetFullPath(portfolioRoot.Trim());
            return Path.Combine(root, FileName);
        }

        public static ModernVoiceSettingsData Load(string? portfolioRoot = null)
        {
            lock (StoreLock)
            {
                return LoadCore(GetStorePath(portfolioRoot));
            }
        }

        public static void Save(ModernVoiceSettingsData settings, string? portfolioRoot = null)
        {
            if (settings == null)
            {
                throw new ArgumentNullException(nameof(settings));
            }

            AssertSettingsHaveNoCredentials(settings);
            ModernVoiceSettingsData sanitized = SanitizeSettings(settings);
            sanitized.UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture);

            lock (StoreLock)
            {
                SaveCore(GetStorePath(portfolioRoot), sanitized);
            }
        }

        public static string GetRecordingsDirectory(string? tempRoot = null)
        {
            string baseTemp = string.IsNullOrWhiteSpace(tempRoot) ? Path.GetTempPath() : tempRoot.Trim();
            return Path.GetFullPath(Path.Combine(baseTemp, RecordingFolderName));
        }

        public static string EnsureRecordingsDirectory(string? tempRoot = null)
        {
            string dir = GetRecordingsDirectory(tempRoot);
            if (!Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }
            return dir;
        }

        public static string CreateRecordingPath(string? tempRoot = null, DateTime? timestampUtc = null)
        {
            string dir = EnsureRecordingsDirectory(tempRoot);
            DateTime stamp = timestampUtc.HasValue ? timestampUtc.Value.ToUniversalTime() : DateTime.UtcNow;
            string suffix = Guid.NewGuid().ToString("N", CultureInfo.InvariantCulture).Substring(0, 8);
            string fileName = string.Format(CultureInfo.InvariantCulture, "voice-{0:yyyyMMdd-HHmmss}-{1}.wav", stamp, suffix);
            return Path.Combine(dir, fileName);
        }

        public static bool IsManagedRecordingPath(string? wavPath, string? tempRoot = null)
        {
            if (string.IsNullOrWhiteSpace(wavPath))
            {
                return false;
            }
            try
            {
                string managedDir = GetRecordingsDirectory(tempRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                string managedPrefix = managedDir + Path.DirectorySeparatorChar;
                string fullCandidate = Path.GetFullPath(wavPath.Trim());
                if (!fullCandidate.StartsWith(managedPrefix, StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
                return string.Equals(Path.GetExtension(fullCandidate), ".wav", StringComparison.OrdinalIgnoreCase);
            }
            catch
            {
                return false;
            }
        }

        public static bool CleanupCancelledRecording(string? wavPath, string? tempRoot = null)
        {
            if (!IsManagedRecordingPath(wavPath, tempRoot))
            {
                return false;
            }
            string fullPath = Path.GetFullPath(wavPath!.Trim());
            if (!File.Exists(fullPath))
            {
                return false;
            }
            try
            {
                File.Delete(fullPath);
            }
            catch
            {
                // Best-effort cleanup of cancelled capture file.
            }
            return !File.Exists(fullPath);
        }

        private static ModernVoiceSettingsData LoadCore(string filePath)
        {
            ModernVoiceSettingsData fallback = ModernVoiceSettingsData.CreateDefault();
            if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
            {
                return fallback;
            }

            try
            {
                string json = ReadSharedText(filePath);
                if (string.IsNullOrWhiteSpace(json))
                {
                    return fallback;
                }
                ModernVoiceSettingsData? parsed = JsonSerializer.Deserialize<ModernVoiceSettingsData>(json, JsonOptions);
                return parsed == null ? fallback : SanitizeSettings(parsed);
            }
            catch
            {
                return fallback;
            }
        }

        private static string ReadSharedText(string filePath)
        {
            using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var sr = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return sr.ReadToEnd();
        }

        private static void SaveCore(string filePath, ModernVoiceSettingsData settings)
        {
            string? dir = Path.GetDirectoryName(filePath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }

            string json = JsonSerializer.Serialize(settings, JsonOptions);
            string tempPath = filePath + ".tmp";
            File.WriteAllText(tempPath, json, Utf8NoBom);
            File.Move(tempPath, filePath, overwrite: true);
        }

        private static ModernVoiceSettingsData SanitizeSettings(ModernVoiceSettingsData raw)
        {
            ModernVoiceSettingsData clean = ModernVoiceSettingsData.CreateDefault();
            clean.SchemaVersion = CurrentSchemaVersion;
            if (raw == null)
            {
                return clean;
            }

            if (Enum.IsDefined(typeof(ModernVoiceLanguageMode), raw.DefaultLanguage))
            {
                clean.DefaultLanguage = raw.DefaultLanguage;
            }

            clean.CloudFallbackEnabled = raw.CloudFallbackEnabled;
            if (clean.CloudFallbackEnabled && Enum.IsDefined(typeof(ModernVoiceEngineKind), raw.EngineKind))
            {
                clean.EngineKind = raw.EngineKind;
            }
            else
            {
                // Never permit CloudFallback engine selection while CloudFallbackEnabled is false.
                clean.EngineKind = ModernVoiceEngineKind.LocalOffline;
            }

            clean.AlwaysAttachAudio = raw.AlwaysAttachAudio;
            clean.HotkeyEnabled = raw.HotkeyEnabled;

            string deviceId = (raw.SelectedDeviceId ?? string.Empty).Trim();
            clean.SelectedDeviceId = ModernVoiceMetadata.ContainsCredentialToken(deviceId) ? string.Empty : deviceId;

            string hotkey = (raw.HotkeySpec ?? string.Empty).Trim();
            clean.HotkeySpec = hotkey.Length == 0 || ModernVoiceMetadata.ContainsCredentialToken(hotkey)
                ? DefaultHotkeySpec
                : hotkey;

            string cliPath = (raw.LocalCliPath ?? string.Empty).Trim();
            clean.LocalCliPath = ModernVoiceMetadata.ContainsCredentialToken(cliPath) ? string.Empty : cliPath;

            string modelPath = (raw.LocalModelPath ?? string.Empty).Trim();
            clean.LocalModelPath = ModernVoiceMetadata.ContainsCredentialToken(modelPath) ? string.Empty : modelPath;

            clean.UpdatedAtUtc = (raw.UpdatedAtUtc ?? string.Empty).Trim();
            return clean;
        }

        private static void AssertSettingsHaveNoCredentials(ModernVoiceSettingsData settings)
        {
            ModernVoiceMetadata.AssertNoCredentialTokens(settings.SelectedDeviceId, "voice selected device id");
            ModernVoiceMetadata.AssertNoCredentialTokens(settings.HotkeySpec, "voice hotkey specification");
            ModernVoiceMetadata.AssertNoCredentialTokens(settings.LocalCliPath, "voice local CLI path");
            ModernVoiceMetadata.AssertNoCredentialTokens(settings.LocalModelPath, "voice local model path");
        }
    }

    /// <summary>
    /// Pure math helpers for 16 kHz / 16-bit / mono PCM WAV headers, RMS/peak levels,
    /// pause-excluded duration, and Win32 MMRESULT microphone health mapping.
    /// </summary>
    public static class ModernVoicePcmMath
    {
        public const int DefaultSampleRateHz = 16000;
        public const int DefaultBitsPerSample = 16;
        public const int DefaultChannels = 1;
        public const int WavHeaderByteLength = 44;

        public static double ComputeRmsLevel(byte[]? pcmBytes, int byteCount)
        {
            if (pcmBytes == null || byteCount < 2) return 0.0;
            int usableBytes = Math.Min(byteCount, pcmBytes.Length);
            int sampleCount = usableBytes / 2;
            if (sampleCount <= 0) return 0.0;

            double sumSquares = 0.0;
            for (int i = 0; i < sampleCount; i++)
            {
                short sample = BitConverter.ToInt16(pcmBytes, i * 2);
                double normalized = sample / 32768.0;
                sumSquares += normalized * normalized;
            }

            double rms = Math.Sqrt(sumSquares / sampleCount);
            if (double.IsNaN(rms) || double.IsInfinity(rms)) return 0.0;
            return Math.Clamp(rms, 0.0, 1.0);
        }

        public static double ComputePeakLevel(byte[]? pcmBytes, int byteCount)
        {
            if (pcmBytes == null || byteCount < 2) return 0.0;
            int usableBytes = Math.Min(byteCount, pcmBytes.Length);
            int sampleCount = usableBytes / 2;
            if (sampleCount <= 0) return 0.0;

            double maxAbs = 0.0;
            for (int i = 0; i < sampleCount; i++)
            {
                short sample = BitConverter.ToInt16(pcmBytes, i * 2);
                double magnitude = Math.Abs((double)sample) / 32768.0;
                if (magnitude > maxAbs) maxAbs = magnitude;
            }

            return Math.Clamp(maxAbs, 0.0, 1.0);
        }

        public static byte[] BuildWavHeader(
            long dataByteLength,
            int sampleRateHz = DefaultSampleRateHz,
            int bitsPerSample = DefaultBitsPerSample,
            int channels = DefaultChannels)
        {
            if (dataByteLength < 0L) dataByteLength = 0L;
            if (sampleRateHz <= 0) sampleRateHz = DefaultSampleRateHz;
            if (bitsPerSample <= 0) bitsPerSample = DefaultBitsPerSample;
            if (channels <= 0) channels = DefaultChannels;

            uint safeDataLength = dataByteLength > (long)(uint.MaxValue - 36U)
                ? uint.MaxValue - 36U
                : (uint)dataByteLength;

            ushort blockAlign = (ushort)(channels * (bitsPerSample / 8));
            uint byteRate = (uint)sampleRateHz * blockAlign;
            uint riffSize = 36U + safeDataLength;

            var header = new byte[WavHeaderByteLength];
            WriteAscii(header, 0, "RIFF");
            WriteUInt32LE(header, 4, riffSize);
            WriteAscii(header, 8, "WAVE");
            WriteAscii(header, 12, "fmt ");
            WriteUInt32LE(header, 16, 16U);
            WriteUInt16LE(header, 20, 1);
            WriteUInt16LE(header, 22, (ushort)channels);
            WriteUInt32LE(header, 24, (uint)sampleRateHz);
            WriteUInt32LE(header, 28, byteRate);
            WriteUInt16LE(header, 32, blockAlign);
            WriteUInt16LE(header, 34, (ushort)bitsPerSample);
            WriteAscii(header, 36, "data");
            WriteUInt32LE(header, 40, safeDataLength);
            return header;
        }

        public static double ComputeDurationSeconds(
            long dataByteLength,
            int sampleRateHz = DefaultSampleRateHz,
            int bitsPerSample = DefaultBitsPerSample,
            int channels = DefaultChannels)
        {
            if (dataByteLength <= 0L || sampleRateHz <= 0 || bitsPerSample <= 0 || channels <= 0)
            {
                return 0.0;
            }
            double bytesPerSecond = sampleRateHz * channels * (bitsPerSample / 8.0);
            return bytesPerSecond <= 0.0 ? 0.0 : dataByteLength / bytesPerSecond;
        }

        public static TimeSpan ComputePauseExcludedDuration(IEnumerable<KeyValuePair<TimeSpan, TimeSpan>>? segments)
        {
            if (segments == null)
            {
                return TimeSpan.Zero;
            }
            long totalTicks = 0L;
            foreach (KeyValuePair<TimeSpan, TimeSpan> segment in segments)
            {
                TimeSpan span = segment.Value - segment.Key;
                if (span > TimeSpan.Zero)
                {
                    totalTicks += span.Ticks;
                }
            }
            return TimeSpan.FromTicks(totalTicks);
        }

        public static ModernVoiceMicHealth MapWaveInErrorToMicHealth(uint mmResult, int deviceCount, bool privacyDenied)
        {
            if (privacyDenied) return ModernVoiceMicHealth.PermissionDenied;
            if (deviceCount <= 0) return ModernVoiceMicHealth.NoMicrophone;
            if (mmResult == 0U) return ModernVoiceMicHealth.Ready;
            if (mmResult == 2U || mmResult == 6U) return ModernVoiceMicHealth.NoMicrophone;
            if (mmResult == 4U) return ModernVoiceMicHealth.DeviceBusy;
            return ModernVoiceMicHealth.DeviceBusy;
        }

        private static void WriteAscii(byte[] target, int offset, string text)
        {
            byte[] raw = Encoding.ASCII.GetBytes(text);
            Buffer.BlockCopy(raw, 0, target, offset, raw.Length);
        }

        private static void WriteUInt16LE(byte[] target, int offset, ushort value)
        {
            byte[] raw = BitConverter.GetBytes(value);
            Buffer.BlockCopy(raw, 0, target, offset, 2);
        }

        private static void WriteUInt32LE(byte[] target, int offset, uint value)
        {
            byte[] raw = BitConverter.GetBytes(value);
            Buffer.BlockCopy(raw, 0, target, offset, 4);
        }
    }

    /// <summary>
    /// Parses, normalizes, and matches configurable in-app dictation hotkey strings such as
    /// <c>Ctrl+Shift+V</c>.
    /// </summary>
    public static class ModernVoiceHotkeyParser
    {
        public static bool TryParse(
            string? spec,
            out bool ctrl,
            out bool alt,
            out bool shift,
            out string keyName)
        {
            ctrl = false;
            alt = false;
            shift = false;
            keyName = string.Empty;

            if (string.IsNullOrWhiteSpace(spec) || ModernVoiceMetadata.ContainsCredentialToken(spec))
            {
                return false;
            }

            string[] parts = spec.Split('+', StringSplitOptions.RemoveEmptyEntries);
            foreach (string rawPart in parts)
            {
                string part = rawPart.Trim();
                if (part.Length == 0)
                {
                    return false;
                }

                if (string.Equals(part, "Ctrl", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(part, "Control", StringComparison.OrdinalIgnoreCase))
                {
                    ctrl = true;
                }
                else if (string.Equals(part, "Alt", StringComparison.OrdinalIgnoreCase))
                {
                    alt = true;
                }
                else if (string.Equals(part, "Shift", StringComparison.OrdinalIgnoreCase))
                {
                    shift = true;
                }
                else if (keyName.Length == 0 && Regex.IsMatch(part, @"^(?:[A-Za-z0-9]|F(?:[1-9]|1[0-2])|Space)$"))
                {
                    keyName = part.Length == 1 ? part.ToUpperInvariant() : char.ToUpperInvariant(part[0]) + part.Substring(1).ToLowerInvariant();
                }
                else
                {
                    return false;
                }
            }

            // Require a non-empty key plus at least one modifier for a non-intrusive hotkey (unless F-key).
            bool isFunctionKey = keyName.Length >= 2 && keyName[0] == 'F';
            return keyName.Length > 0 && (ctrl || alt || shift || isFunctionKey);
        }

        public static string Normalize(string? spec)
        {
            if (!TryParse(spec, out bool ctrl, out bool alt, out bool shift, out string keyName))
            {
                return ModernVoiceSettingsStore.DefaultHotkeySpec;
            }

            var tokens = new List<string>(4);
            if (ctrl) tokens.Add("Ctrl");
            if (alt) tokens.Add("Alt");
            if (shift) tokens.Add("Shift");
            tokens.Add(keyName);
            return string.Join("+", tokens);
        }

        public static bool Matches(string? spec, bool ctrl, bool alt, bool shift, string? keyName)
        {
            if (string.IsNullOrWhiteSpace(keyName))
            {
                return false;
            }
            if (!TryParse(spec, out bool reqCtrl, out bool reqAlt, out bool reqShift, out string reqKey))
            {
                return false;
            }
            return reqCtrl == ctrl
                && reqAlt == alt
                && reqShift == shift
                && string.Equals(reqKey, keyName.Trim(), StringComparison.OrdinalIgnoreCase);
        }
    }

    /// <summary>
    /// Request passed to <see cref="IModernRemarksVoiceService.DictateRemarksAsync"/> for
    /// Quiz/Approval remarks boxes (CANONR-0937) and inline comments without filing tickets.
    /// </summary>
    public sealed class ModernRemarksVoiceRequest
    {
        public string SurfaceId { get; set; } = string.Empty;
        public string TargetId { get; set; } = string.Empty;
        public string ProjectKey { get; set; } = string.Empty;
        public string ExistingText { get; set; } = string.Empty;
        public string? LanguageHint { get; set; }
    }

    /// <summary>
    /// Outcome of inline remarks dictation. Never creates a separate unrelated ticket.
    /// </summary>
    public sealed class ModernRemarksVoiceResult
    {
        public bool Succeeded { get; set; }
        public bool Cancelled { get; set; }
        public string VerbatimText { get; set; } = string.Empty;
        public string MergedText { get; set; } = string.Empty;
        public string? PreservedAudioPath { get; set; }
        public string? DetectedLanguage { get; set; }
        public string? ErrorMessage { get; set; }
        public bool CreatedSeparateTicket => false;
    }

    /// <summary>
    /// Reusable adapter seam consumed by Quiz/Approval remarks boxes (CANONR-0937) to insert
    /// dictated wording directly without creating a separate ticket.
    /// </summary>
    public interface IModernRemarksVoiceService
    {
        bool IsAvailable { get; }
        event EventHandler<bool>? AvailabilityChanged;

        Task<ModernRemarksVoiceResult> DictateRemarksAsync(
            ModernRemarksVoiceRequest request,
            CancellationToken cancellationToken = default);
        void CancelActiveDictation();
    }

    /// <summary>
    /// Merges verbatim dictated text into an editable field without rewriting spoken words.
    /// </summary>
    public static class ModernVoiceTextMerger
    {
        public static string MergeInlineText(string? existing, string? dictated)
        {
            string left = existing ?? string.Empty;
            string right = (dictated ?? string.Empty).Trim();
            if (right.Length == 0)
            {
                return left;
            }
            if (string.IsNullOrWhiteSpace(left))
            {
                return right;
            }
            string trimmedLeft = left.TrimEnd();
            char last = trimmedLeft[trimmedLeft.Length - 1];
            if (last == '\n' || last == '\r')
            {
                return left + right;
            }
            return trimmedLeft + " " + right;
        }
    }
}
