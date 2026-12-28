#nullable enable
// CANONR-1045 (child 1/5 of CANONR-0940): pure-.NET read-only DTOs, enums, options,
// and non-locking file helpers for the PQShell Test Lab, Devices, and Stage Control Center.
// Strictly read-only: zero UI framework, zero network/sockets, zero file writes, zero process launches.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Lab
{
    public enum LabTargetGroup
    {
        AndroidDevices,
        Emulators,
        WindowsStages,
        Computers,
        BrowserProfiles,
    }

    public enum LabTargetState
    {
        Online,
        Running,
        Sleeping,
        Offline,
        Unreachable,
        OwnerHeld,
        Unknown,
    }

    public enum LabLeaseLiveness
    {
        Free,
        Mine,
        ForeignLive,
        ForeignStale,
        OwnerHold,
        Undetermined,
    }

    /// <summary>Read-only view of one device lease record from &lt;portfolioRoot&gt;\devices\*.json.</summary>
    public sealed class LabLeaseInfo
    {
        public string Key { get; init; } = string.Empty;
        public string SessionId { get; init; } = string.Empty;
        public string Holder { get; init; } = string.Empty;
        public string Project { get; init; } = string.Empty;
        public string Host { get; init; } = string.Empty;
        public int Pid { get; init; }
        public string Reason { get; init; } = string.Empty;
        public DateTimeOffset? ClaimedAt { get; init; }
        public double AgeMinutes { get; init; }
        public double? LastSeenMinutes { get; init; }
        public LabLeaseLiveness Liveness { get; init; } = LabLeaseLiveness.Free;
        public bool IsStale { get; init; }
        public bool IsOwnerHold { get; init; }
        public string FilePath { get; init; } = string.Empty;
    }

    /// <summary>One holder file inside &lt;portfolioRoot&gt;\resources\{build,emulator,stage}\*.json.</summary>
    public sealed class LabResourceTokenHolder
    {
        public string RepoKey { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public int Pid { get; init; }
        public string PassId { get; init; } = string.Empty;
        public DateTimeOffset? HeldSince { get; init; }
        public bool IsStale { get; init; }
        public string FilePath { get; init; } = string.Empty;
    }

    /// <summary>Aggregate usage and capacity summary for one shared resource token pool.</summary>
    public sealed class LabResourceTokenSummary
    {
        public string Token { get; init; } = string.Empty;
        public int HeldCount { get; init; }
        public int Capacity { get; init; }
        public IReadOnlyList<LabResourceTokenHolder> Holders { get; init; } = Array.Empty<LabResourceTokenHolder>();
        public int StaleCount { get; init; }
        public int LiveTokenFileCount { get; init; }
        public int LiveLeaseCount { get; init; }
    }

    /// <summary>Optional cached last-known stage or host probe metadata merged without waking stages or running SSH.</summary>
    public sealed class LabStageProbeMetadata
    {
        public string StageKey { get; init; } = string.Empty;
        public LabTargetState? ObservedState { get; init; }
        public string Resolution { get; init; } = string.Empty;
        public string DisplayScale { get; init; } = string.Empty;
        public string FreeDiskText { get; init; } = string.Empty;
        public string OsVersion { get; init; } = string.Empty;
        public string UptimeText { get; init; } = string.Empty;
        public string UserInfo { get; init; } = string.Empty;
        public string ToolsSummary { get; init; } = string.Empty;
        public string Diagnostic { get; init; } = string.Empty;
        public DateTimeOffset? ProbedAt { get; init; }
    }

    /// <summary>Unified card DTO representing any Android device, emulator, Windows stage, computer, or browser profile.</summary>
    public sealed class LabTargetCard
    {
        public string Key { get; init; } = string.Empty;
        public string DisplayName { get; init; } = string.Empty;
        public LabTargetGroup Group { get; init; }
        public LabTargetState State { get; init; } = LabTargetState.Unknown;
        public string Transport { get; init; } = string.Empty;
        public string DeviceModel { get; init; } = string.Empty;
        public string OsVersion { get; init; } = string.Empty;
        public string SdkVersion { get; init; } = string.Empty;
        public string FormFactor { get; init; } = string.Empty;
        public int? BatteryPercent { get; init; }
        public string ScreenState { get; init; } = string.Empty;
        public string Resolution { get; init; } = string.Empty;
        public string DisplayScale { get; init; } = string.Empty;
        public string FreeDiskText { get; init; } = string.Empty;
        public string VmName { get; init; } = string.Empty;
        public string SshAlias { get; init; } = string.Empty;
        public string Role { get; init; } = string.Empty;
        public string Note { get; init; } = string.Empty;
        public bool AllowRestart { get; init; }
        public IReadOnlyList<string> ReadOnlyFolders { get; init; } = Array.Empty<string>();
        public bool SupportsWakeSleep { get; init; }
        public bool SupportsScreenshot { get; init; }
        public bool SupportsApkInstall { get; init; }
        public LabLeaseInfo? Lease { get; init; }
        public string Diagnostic { get; init; } = string.Empty;
        public DateTimeOffset? LastProbeAt { get; init; }
    }

    /// <summary>A delivered Android APK discovered under the delivery root LATEST pointer.</summary>
    public sealed class LabDeliveredApkOption
    {
        public string RepoKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string ApkPath { get; init; } = string.Empty;
        public string ApkFileName { get; init; } = string.Empty;
        public string Sha256 { get; init; } = string.Empty;
        public string PackageId { get; init; } = string.Empty;
    }

    /// <summary>Structured non-fatal diagnostic emitted when a lab source is missing, unreadable, or invalid.</summary>
    public sealed class LabWarning
    {
        public string Source { get; init; } = string.Empty;
        public string Code { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public string Path { get; init; } = string.Empty;
        public bool RetrySuggested { get; init; }
    }

    /// <summary>Complete passive snapshot of the portfolio test lab at a point in time.</summary>
    public sealed class LabInventorySnapshot
    {
        public DateTimeOffset CapturedAt { get; init; }
        public string PortfolioRoot { get; init; } = string.Empty;
        public IReadOnlyList<LabTargetCard> Targets { get; init; } = Array.Empty<LabTargetCard>();
        public IReadOnlyList<LabResourceTokenSummary> Tokens { get; init; } = Array.Empty<LabResourceTokenSummary>();
        public IReadOnlyList<LabLeaseInfo> StaleLeases { get; init; } = Array.Empty<LabLeaseInfo>();
        public IReadOnlyList<LabLeaseInfo> AllLeases { get; init; } = Array.Empty<LabLeaseInfo>();
        public IReadOnlyList<LabDeliveredApkOption> DeliveredApks { get; init; } = Array.Empty<LabDeliveredApkOption>();
        public IReadOnlyList<LabWarning> Warnings { get; init; } = Array.Empty<LabWarning>();

        public int StaleLeaseCount => StaleLeases.Count;
        public bool HasWarnings => Warnings.Count > 0;
    }

    /// <summary>Optional overrides and pure inputs for passive inventory reading and deterministic testing.</summary>
    public sealed class LabInventoryReadOptions
    {
        public string? StageConfigPath { get; init; }
        public string? DeliveryRoot { get; init; }
        public string? CurrentSessionId { get; init; }
        public string? CurrentHolder { get; init; }
        public DateTimeOffset? Now { get; init; }
        public string? AndroidDevicesJson { get; init; }
        public string? AdbDevicesLongOutput { get; init; }
        public bool AdbMissing { get; init; }
        public IReadOnlyList<string>? ConfiguredBrowserProfiles { get; init; }
        public string? NodeMapPath { get; init; }
        public IReadOnlyDictionary<string, LabStageProbeMetadata>? CachedStageProbes { get; init; }
        public IReadOnlyDictionary<string, LabStageProbeMetadata>? CachedHostProbes { get; init; }
        public Func<int, DateTimeOffset?, bool>? IsProcessAlive { get; init; }
        public Func<string, DateTimeOffset?>? GetTranscriptLastWrite { get; init; }
    }

    internal static class LabFileIo
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);
        private static readonly Regex UnixSecondsPattern = new Regex(@"^\d{9,11}$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex UnixMillisPattern = new Regex(@"^\d{12,14}$", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        internal static string ReadAllTextShared(string path)
        {
            using (var stream = new FileStream(
                path,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(stream, Utf8NoBom, detectEncodingFromByteOrderMarks: true))
            {
                return reader.ReadToEnd();
            }
        }

        internal static bool TryGetProperty(JsonElement obj, string name, out JsonElement value)
        {
            value = default;
            if (obj.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (obj.TryGetProperty(name, out value))
            {
                return true;
            }

            foreach (JsonProperty prop in obj.EnumerateObject())
            {
                if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
                {
                    value = prop.Value;
                    return true;
                }
            }

            return false;
        }

        internal static string GetString(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return string.Empty;
            }

            return value.ValueKind switch
            {
                JsonValueKind.String => value.GetString() ?? string.Empty,
                JsonValueKind.Number => value.GetRawText(),
                JsonValueKind.True => "true",
                JsonValueKind.False => "false",
                _ => string.Empty,
            };
        }

        internal static bool GetBool(JsonElement obj, string name, bool defaultValue = false)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            return value.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                JsonValueKind.Number => value.TryGetInt64(out long num) ? num != 0 : defaultValue,
                JsonValueKind.String => bool.TryParse(value.GetString(), out bool parsed) ? parsed : defaultValue,
                _ => defaultValue,
            };
        }

        internal static int GetInt32(JsonElement obj, string name, int defaultValue = 0)
        {
            int? parsed = GetNullableInt32(obj, name);
            return parsed ?? defaultValue;
        }

        internal static int? GetNullableInt32(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return null;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out int num))
            {
                return num;
            }

            if (value.ValueKind == JsonValueKind.String &&
                int.TryParse(value.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsed))
            {
                return parsed;
            }

            return null;
        }

        internal static long? GetNullableInt64(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return null;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long num))
            {
                return num;
            }

            if (value.ValueKind == JsonValueKind.String &&
                long.TryParse(value.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed))
            {
                return parsed;
            }

            return null;
        }

        internal static bool TryParseUnixMillis(JsonElement obj, string name, out DateTimeOffset result)
        {
            result = default;
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return false;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long ms))
            {
                return TryFromUnixMilliseconds(ms, out result);
            }

            if (value.ValueKind == JsonValueKind.String)
            {
                return TryParseTimestamp(value.GetString(), out result);
            }

            return false;
        }

        internal static bool TryParseTimestamp(string? text, out DateTimeOffset result)
        {
            result = default;
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            string trimmed = text.Trim();
            if (UnixMillisPattern.IsMatch(trimmed) &&
                long.TryParse(trimmed, NumberStyles.None, CultureInfo.InvariantCulture, out long ms))
            {
                return TryFromUnixMilliseconds(ms, out result);
            }

            if (UnixSecondsPattern.IsMatch(trimmed) &&
                long.TryParse(trimmed, NumberStyles.None, CultureInfo.InvariantCulture, out long seconds))
            {
                try
                {
                    result = DateTimeOffset.FromUnixTimeSeconds(seconds);
                    return true;
                }
                catch (ArgumentOutOfRangeException)
                {
                    return false;
                }
            }

            return DateTimeOffset.TryParse(
                trimmed,
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeLocal,
                out result);
        }

        internal static bool TryFromUnixMilliseconds(long ms, out DateTimeOffset result)
        {
            result = default;
            try
            {
                result = DateTimeOffset.FromUnixTimeMilliseconds(ms);
                return true;
            }
            catch (ArgumentOutOfRangeException)
            {
                return false;
            }
        }

        internal static bool DefaultIsProcessAlive(int pid, DateTimeOffset? referenceTime, bool exactProcStart)
        {
            if (pid <= 0)
            {
                return false;
            }

            try
            {
                using (Process proc = Process.GetProcessById(pid))
                {
                    if (proc.HasExited)
                    {
                        return false;
                    }

                    if (!referenceTime.HasValue)
                    {
                        return true;
                    }

                    DateTime startedUtc;
                    try
                    {
                        startedUtc = proc.StartTime.ToUniversalTime();
                    }
                    catch (Exception)
                    {
                        return true;
                    }

                    DateTime refUtc = referenceTime.Value.UtcDateTime;
                    if (exactProcStart)
                    {
                        return Math.Abs((startedUtc - refUtc).TotalSeconds) <= 2.0;
                    }

                    return startedUtc <= refUtc.AddMinutes(1);
                }
            }
            catch (ArgumentException)
            {
                return false;
            }
            catch (InvalidOperationException)
            {
                return false;
            }
            catch (Exception)
            {
                return true;
            }
        }

        internal static DateTimeOffset? DefaultGetTranscriptLastWrite(string transcriptPath)
        {
            if (string.IsNullOrWhiteSpace(transcriptPath))
            {
                return null;
            }

            DateTimeOffset? newest = null;
            try
            {
                if (File.Exists(transcriptPath))
                {
                    DateTime utc = File.GetLastWriteTimeUtc(transcriptPath);
                    newest = new DateTimeOffset(utc, TimeSpan.Zero);
                }
            }
            catch (Exception)
            {
                // Ignore unreadable transcript timestamps.
            }

            try
            {
                string? dir = Path.GetDirectoryName(transcriptPath);
                string baseName = Path.GetFileNameWithoutExtension(transcriptPath);
                if (!string.IsNullOrWhiteSpace(dir) && !string.IsNullOrWhiteSpace(baseName))
                {
                    string subagentDir = Path.Combine(Path.Combine(dir, baseName), "subagents");
                    if (Directory.Exists(subagentDir))
                    {
                        foreach (string file in PqFileEngineBridge.ListFiles(subagentDir, "*.jsonl", SearchOption.AllDirectories))
                        {
                            try
                            {
                                DateTime subUtc = File.GetLastWriteTimeUtc(file);
                                var dto = new DateTimeOffset(subUtc, TimeSpan.Zero);
                                if (!newest.HasValue || dto > newest.Value)
                                {
                                    newest = dto;
                                }
                            }
                            catch (Exception)
                            {
                                // Skip individual unreadable subagent transcript files.
                            }
                        }
                    }
                }
            }
            catch (Exception)
            {
                // Ignore inaccessible subagent directory.
            }

            return newest;
        }
    }
}
