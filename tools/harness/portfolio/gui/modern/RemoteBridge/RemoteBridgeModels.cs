#nullable enable
// CANONR-1018 (child 1/6 of CANONR-0943): pure-.NET models and the config store of the PQShell remote bridge.
// Nothing here opens a network port, touches WPF or runs a process, so the fast test suite compiles this file on its own.
// The bridge ships OFF: a fresh, reset or imported configuration never carries Enabled = true or a grant
// (canon invariant 11, REMOTE-CONTROL rule 8).
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PQShell.Modern.RemoteBridge
{
    /// <summary>The three risk tiers the owner grants per device, plus the tier of verbs no remote caller may use.</summary>
    public enum RemoteRiskTier
    {
        ReadOnly,
        Everyday,
        HighRisk,
        LocalOnly,
    }

    /// <summary>What a paired device may do with a verb: nothing, only after the person says yes on the PC, or unconfirmed.</summary>
    public enum RemoteGrantLevel
    {
        None = 0,
        Ask = 1,
        Always = 2,
    }

    /// <summary>REMOTE-CONTROL rule 7: the grants decide, or the person confirms on the target's own screen every time.</summary>
    public enum RemoteConfirmMode
    {
        Grant,
        Device,
    }

    /// <summary>REMOTE-CONTROL 0.30 rule 37: local target access mode. Personal is the default; Strict restores stored grants.</summary>
    public enum RemoteAccessMode
    {
        Personal,
        Strict,
    }

    /// <summary>Who asks for a change of the configuration. Only the person at this PC may widen anything.</summary>
    public enum RemoteChangeOrigin
    {
        LocalPerson,
        RemoteRequest,
        ImportedFile,
    }

    /// <summary>Answer vocabulary of a remote request; the wire form is the kebab-case name (not-permitted, unknown-verb).</summary>
    public enum RemoteOutcome
    {
        Done,
        BadArgument,
        Busy,
        NotPermitted,
        UnknownVerb,
        Expired,
        Refused,
        Declined,
        SealedFailed,
        Failed,
    }

    public static class RemoteOutcomes
    {
        /// <summary>
        /// Exit codes reconciled with REMOTE-CONTROL rule 13 (done 0, failed 1, expired 2, busy 11, not-permitted 12,
        /// refused/declined/sealed-failed 16) and APP-COMMANDS rule 12 (bad-argument/unknown-verb 10).
        /// </summary>
        public static int ExitCodeOf(RemoteOutcome outcome)
        {
            switch (outcome)
            {
                case RemoteOutcome.Done: return 0;
                case RemoteOutcome.Failed: return 1;
                case RemoteOutcome.Expired: return 2;
                case RemoteOutcome.BadArgument: return 10;
                case RemoteOutcome.UnknownVerb: return 10;
                case RemoteOutcome.Busy: return 11;
                case RemoteOutcome.NotPermitted: return 12;
                case RemoteOutcome.Refused: return 16;
                case RemoteOutcome.Declined: return 16;
                case RemoteOutcome.SealedFailed: return 16;
                default: return 1;
            }
        }
    }

    public static class RemoteJson
    {
        public static readonly JsonSerializerOptions Options = Create(false);
        public static readonly JsonSerializerOptions IndentedOptions = Create(true);

        private static JsonSerializerOptions Create(bool indented)
        {
            var options = new JsonSerializerOptions
            {
                PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
                PropertyNameCaseInsensitive = true,
                WriteIndented = indented,
                DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
            };
            options.Converters.Add(new JsonStringEnumConverter(JsonNamingPolicy.KebabCaseLower));
            return options;
        }
    }

    internal static class RemoteFileIo
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);

        internal static UTF8Encoding Utf8 { get { return Utf8NoBom; } }

        /// <summary>Writes the whole file through a temp file in the same folder, so a reader never sees half a file.</summary>
        internal static void WriteAllTextAtomic(string path, string text)
        {
            WriteAllBytesAtomic(path, Utf8NoBom.GetBytes(text));
        }

        /// <summary>Writes raw bytes through a temp file in the same folder, so a reader never sees half a file.</summary>
        internal static void WriteAllBytesAtomic(string path, byte[] bytes)
        {
            string full = Path.GetFullPath(path);
            string? dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            string tmp = full + "." + Environment.ProcessId + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    fs.Write(bytes, 0, bytes.Length);
                    fs.Flush(true);
                }
                File.Move(tmp, full, true);
            }
            catch
            {
                try { if (File.Exists(tmp)) File.Delete(tmp); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                throw;
            }
        }

        /// <summary>Reads a file another writer may hold open for appending.</summary>
        internal static string ReadAllTextShared(string path)
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(fs, Utf8NoBom, true))
            {
                return reader.ReadToEnd();
            }
        }

        /// <summary>Reads all bytes from a file another writer may hold open for reading or replacing.</summary>
        internal static byte[] ReadAllBytesShared(string path)
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var ms = new MemoryStream())
            {
                fs.CopyTo(ms);
                return ms.ToArray();
            }
        }

        internal static void AppendLine(string path, string line)
        {
            string full = Path.GetFullPath(path);
            string? dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            byte[] bytes = Utf8NoBom.GetBytes(line + "\n");
            using (var fs = new FileStream(full, FileMode.Append, FileAccess.Write, FileShare.Read))
            {
                fs.Write(bytes, 0, bytes.Length);
                fs.Flush(true);
            }
        }
    }

    /// <summary>One paired device and what the person at the PC granted it. A new record grants nothing beyond the safe default.</summary>
    public sealed class EnrolledDeviceRecord
    {
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        /// <summary>SHA-256 of the device's public key, filled by the pairing child (CANONR-1019); a key change refuses the device.</summary>
        public string KeyFingerprint { get; set; } = "";
        /// <summary>Base64-encoded SubjectPublicKeyInfo DER of the enrolled ECDSA P-256 device public key.</summary>
        public string PublicKeySpkiBase64 { get; set; } = "";
        public DateTimeOffset EnrolledAtUtc { get; set; } = DateTimeOffset.MinValue;
        public bool Revoked { get; set; }
        public DateTimeOffset? RevokedAtUtc { get; set; }
        /// <summary>REMOTE-CONTROL 0.30 rule 37: true when enrolled while the target was in personal mode; cleared on revoke.</summary>
        public bool PersonalLinked { get; set; }
        public RemoteGrantLevel ReadOnlyGrant { get; set; } = RemoteGrantLevel.None;
        public RemoteGrantLevel EverydayGrant { get; set; } = RemoteGrantLevel.None;
        public RemoteGrantLevel HighRiskGrant { get; set; } = RemoteGrantLevel.None;
        /// <summary>Per-verb override of the tier grant, by canonical verb name (for example "worker kill").</summary>
        public Dictionary<string, RemoteGrantLevel> VerbGrants { get; set; } = new Dictionary<string, RemoteGrantLevel>();

        public RemoteGrantLevel GrantForTier(RemoteRiskTier tier)
        {
            switch (tier)
            {
                case RemoteRiskTier.ReadOnly: return ReadOnlyGrant;
                case RemoteRiskTier.Everyday: return EverydayGrant;
                case RemoteRiskTier.HighRisk: return HighRiskGrant;
                default: return RemoteGrantLevel.None;
            }
        }

        public bool TryGetVerbGrant(string verb, out RemoteGrantLevel level)
        {
            level = RemoteGrantLevel.None;
            if (VerbGrants == null) return false;
            foreach (KeyValuePair<string, RemoteGrantLevel> pair in VerbGrants)
            {
                if (string.Equals(pair.Key, verb, StringComparison.OrdinalIgnoreCase))
                {
                    level = pair.Value;
                    return true;
                }
            }
            return false;
        }

        public EnrolledDeviceRecord Clone()
        {
            var copy = new EnrolledDeviceRecord
            {
                DeviceId = DeviceId,
                DeviceName = DeviceName,
                KeyFingerprint = KeyFingerprint,
                PublicKeySpkiBase64 = PublicKeySpkiBase64,
                EnrolledAtUtc = EnrolledAtUtc,
                Revoked = Revoked,
                RevokedAtUtc = RevokedAtUtc,
                PersonalLinked = PersonalLinked,
                ReadOnlyGrant = ReadOnlyGrant,
                EverydayGrant = EverydayGrant,
                HighRiskGrant = HighRiskGrant,
                VerbGrants = new Dictionary<string, RemoteGrantLevel>(),
            };
            if (VerbGrants != null)
            {
                foreach (KeyValuePair<string, RemoteGrantLevel> pair in VerbGrants) copy.VerbGrants[pair.Key] = pair.Value;
            }
            return copy;
        }
    }

    /// <summary>The persisted configuration of the bridge. Every default is the safe one: off, TLS required, no devices.</summary>
    public sealed class RemoteBridgeConfig
    {
        public const int CurrentSchemaVersion = 1;
        public const string DefaultBindAddress = "127.0.0.1";

        public int SchemaVersion { get; set; } = CurrentSchemaVersion;
        public bool Enabled { get; set; } = false;
        public int ListenPort { get; set; } = 0;
        public string BindAddress { get; set; } = DefaultBindAddress;
        public string PublicHost { get; set; } = "";
        public string LanAddress { get; set; } = "";
        /// <summary>The LAN address the program itself filled in. Only a LanAddress equal to it is refreshed; a typed one is not.</summary>
        public string DetectedLanAddress { get; set; } = "";
        public bool RequireTls { get; set; } = true;
        public RemoteAccessMode AccessMode { get; set; } = RemoteAccessMode.Personal;
        public List<EnrolledDeviceRecord> Devices { get; set; } = new List<EnrolledDeviceRecord>();

        public static RemoteBridgeConfig CreateDefault()
        {
            return new RemoteBridgeConfig();
        }

        public static bool IsValidPort(int port)
        {
            return port >= 1024 && port <= 65535;
        }

        public EnrolledDeviceRecord? FindDevice(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId) || Devices == null) return null;
            foreach (EnrolledDeviceRecord device in Devices)
            {
                if (string.Equals(device.DeviceId, deviceId, StringComparison.Ordinal)) return device;
            }
            return null;
        }

        /// <summary>
        /// Brings any loaded or imported shape back inside the safe envelope: TLS stays required, a port outside 1024-65535
        /// is unset, an address with characters outside a host name is dropped, and the switch cannot be on without a port.
        /// </summary>
        public RemoteBridgeConfig Normalize()
        {
            SchemaVersion = CurrentSchemaVersion;
            RequireTls = true;
            if (!Enum.IsDefined(typeof(RemoteAccessMode), AccessMode)) AccessMode = RemoteAccessMode.Personal;
            if (!IsValidPort(ListenPort)) ListenPort = 0;
            BindAddress = CleanAddress(BindAddress, true);
            if (BindAddress.Length == 0) BindAddress = DefaultBindAddress;
            PublicHost = CleanAddress(PublicHost, false);
            LanAddress = CleanAddress(LanAddress, false);
            DetectedLanAddress = CleanAddress(DetectedLanAddress, false);
            if (Devices == null) Devices = new List<EnrolledDeviceRecord>();
            Devices.RemoveAll(d => d == null || string.IsNullOrWhiteSpace(d.DeviceId));
            foreach (EnrolledDeviceRecord device in Devices)
            {
                if (device.DeviceName == null) device.DeviceName = "";
                if (device.KeyFingerprint == null) device.KeyFingerprint = "";
                if (device.PublicKeySpkiBase64 == null) device.PublicKeySpkiBase64 = "";
                if (device.VerbGrants == null) device.VerbGrants = new Dictionary<string, RemoteGrantLevel>();
                if (device.Revoked) device.PersonalLinked = false;
            }
            if (ListenPort == 0) Enabled = false;
            return this;
        }

        private static string CleanAddress(string? value, bool allowPercent)
        {
            string text = (value ?? "").Trim();
            if (text.Length == 0 || text.Length > 253) return "";
            foreach (char c in text)
            {
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-' || c == ':' || (allowPercent && c == '%');
                if (!ok) return "";
            }
            return text;
        }

        public RemoteBridgeConfig Clone()
        {
            var copy = new RemoteBridgeConfig
            {
                SchemaVersion = SchemaVersion,
                Enabled = Enabled,
                ListenPort = ListenPort,
                BindAddress = BindAddress,
                PublicHost = PublicHost,
                LanAddress = LanAddress,
                DetectedLanAddress = DetectedLanAddress,
                RequireTls = RequireTls,
                AccessMode = AccessMode,
                Devices = new List<EnrolledDeviceRecord>(),
            };
            if (Devices != null)
            {
                foreach (EnrolledDeviceRecord device in Devices) copy.Devices.Add(device.Clone());
            }
            return copy;
        }
    }

    public sealed class RemoteDoubleConfirmation
    {
        public string FirstId { get; set; } = "";
        public DateTimeOffset FirstAtUtc { get; set; } = DateTimeOffset.MinValue;
        public string SecondId { get; set; } = "";
        public DateTimeOffset SecondAtUtc { get; set; } = DateTimeOffset.MinValue;
        public string TargetWorkerId { get; set; } = "";
    }

    public sealed class RemoteCommandEnvelope
    {
        public string RequestId { get; set; } = "";
        public string ControllerDeviceId { get; set; } = "";
        public string Verb { get; set; } = "";
        public Dictionary<string, string> Args { get; set; } = new Dictionary<string, string>();
        public DateTimeOffset IssuedAtUtc { get; set; } = DateTimeOffset.MinValue;
        public int TtlSeconds { get; set; } = 60;
        public RemoteDoubleConfirmation? DoubleConfirmation { get; set; }
    }

    public sealed class RemoteCommandResult
    {
        public string RequestId { get; set; } = "";
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.Refused;
        public int ExitCode { get; set; } = 1;
        public string Reason { get; set; } = "";
        /// <summary>The verb's answer as JSON text, at most 65536 bytes of UTF-8 (REMOTE-CONTROL rule 5); null when it has none.</summary>
        public string? Data { get; set; }

        public static RemoteCommandResult Create(string requestId, RemoteOutcome outcome, string reason, string? data = null)
        {
            return new RemoteCommandResult
            {
                RequestId = requestId,
                Outcome = outcome,
                ExitCode = RemoteOutcomes.ExitCodeOf(outcome),
                Reason = reason,
                Data = data,
            };
        }
    }

    /// <summary>One line of the local audit log: who, when, which verb, how risky, and what came of it. Never a secret.</summary>
    public sealed class RemoteAuditEntry
    {
        public DateTimeOffset TimeUtc { get; set; } = DateTimeOffset.MinValue;
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public string Verb { get; set; } = "";
        public string RiskClass { get; set; } = "";
        public RemoteRiskTier Tier { get; set; } = RemoteRiskTier.LocalOnly;
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.Refused;
        public int ExitCode { get; set; } = 1;
        public string Reason { get; set; } = "";
        public string? Origin { get; set; }
        public int? CallerPid { get; set; }
        public Dictionary<string, string> Args { get; set; } = new Dictionary<string, string>();
    }

    public enum RemoteConfigLoadStatus
    {
        Missing,
        Ok,
        Corrupt,
        UnsupportedSchema,
    }

    public sealed class RemoteConfigLoadResult
    {
        public RemoteBridgeConfig Config { get; set; } = RemoteBridgeConfig.CreateDefault();
        public RemoteConfigLoadStatus Status { get; set; } = RemoteConfigLoadStatus.Missing;
    }

    public sealed class RemoteConfigImportResult
    {
        public RemoteBridgeConfig Config { get; set; } = RemoteBridgeConfig.CreateDefault();
        public bool Parsed { get; set; }
        public bool RefusedEnabled { get; set; }
        public bool RefusedGrants { get; set; }
        public bool RefusedAccessMode { get; set; }
        public bool RefusedLinkMarks { get; set; }
    }

    public sealed class RemoteConfigChangeResult
    {
        public bool Applied { get; set; }
        public string Reason { get; set; } = "";
    }

    /// <summary>
    /// Reads and writes remote-bridge-config.json in the portfolio root. Writes are atomic. An imported file can set the
    /// network fields, never the switch and never a grant; only the person at this PC turns the bridge on or widens a device.
    /// </summary>
    public sealed class RemoteBridgeConfigStore
    {
        public const string FileName = "remote-bridge-config.json";

        private readonly object gate = new object();
        private readonly string path;

        public RemoteBridgeConfigStore(string portfolioRoot)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot)) throw new ArgumentException("portfolioRoot is required", nameof(portfolioRoot));
            path = Path.Combine(portfolioRoot, FileName);
        }

        public string FilePath { get { return path; } }

        public RemoteConfigLoadResult Load()
        {
            lock (gate)
            {
                return LoadUnlocked();
            }
        }

        private RemoteConfigLoadResult LoadUnlocked()
        {
            var result = new RemoteConfigLoadResult();
            if (!File.Exists(path)) return result;
            RemoteBridgeConfig? parsed;
            try
            {
                parsed = JsonSerializer.Deserialize<RemoteBridgeConfig>(RemoteFileIo.ReadAllTextShared(path), RemoteJson.Options);
            }
            catch (JsonException)
            {
                result.Status = RemoteConfigLoadStatus.Corrupt;
                return result;
            }
            catch (IOException)
            {
                result.Status = RemoteConfigLoadStatus.Corrupt;
                return result;
            }
            if (parsed == null)
            {
                result.Status = RemoteConfigLoadStatus.Corrupt;
                return result;
            }
            if (parsed.SchemaVersion > RemoteBridgeConfig.CurrentSchemaVersion)
            {
                result.Status = RemoteConfigLoadStatus.UnsupportedSchema;
                return result;
            }
            result.Config = parsed.Normalize();
            result.Status = RemoteConfigLoadStatus.Ok;
            return result;
        }

        public void Save(RemoteBridgeConfig config)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            lock (gate)
            {
                SaveUnlocked(config);
            }
        }

        private void SaveUnlocked(RemoteBridgeConfig config)
        {
            RemoteBridgeConfig safe = config.Clone().Normalize();
            RemoteFileIo.WriteAllTextAtomic(path, JsonSerializer.Serialize(safe, RemoteJson.IndentedOptions) + "\n");
        }

        /// <summary>Back to the factory state: switched off, no port, no devices.</summary>
        public RemoteBridgeConfig Reset()
        {
            lock (gate)
            {
                RemoteBridgeConfig fresh = RemoteBridgeConfig.CreateDefault();
                SaveUnlocked(fresh);
                return fresh;
            }
        }

        /// <summary>Turns the switch. Only the person at this PC can; turning it on needs a valid port.</summary>
        public RemoteConfigChangeResult TrySetEnabled(bool enabled, RemoteChangeOrigin origin)
        {
            lock (gate)
            {
                if (origin != RemoteChangeOrigin.LocalPerson)
                {
                    return new RemoteConfigChangeResult { Applied = false, Reason = "switch-is-local-only" };
                }
                RemoteBridgeConfig current = LoadUnlocked().Config;
                if (enabled && !RemoteBridgeConfig.IsValidPort(current.ListenPort))
                {
                    return new RemoteConfigChangeResult { Applied = false, Reason = "port-not-set" };
                }
                current.Enabled = enabled;
                SaveUnlocked(current);
                return new RemoteConfigChangeResult { Applied = true, Reason = "" };
            }
        }

        /// <summary>Changes the target access mode. Only the person at this PC can change it.</summary>
        public RemoteConfigChangeResult TrySetAccessMode(RemoteAccessMode mode, RemoteChangeOrigin origin)
        {
            lock (gate)
            {
                if (origin != RemoteChangeOrigin.LocalPerson)
                {
                    return new RemoteConfigChangeResult { Applied = false, Reason = "mode-is-local-only" };
                }
                if (!Enum.IsDefined(typeof(RemoteAccessMode), mode))
                {
                    return new RemoteConfigChangeResult { Applied = false, Reason = "invalid-mode" };
                }
                RemoteBridgeConfig current = LoadUnlocked().Config;
                current.AccessMode = mode;
                SaveUnlocked(current);
                return new RemoteConfigChangeResult { Applied = true, Reason = "" };
            }
        }

        /// <summary>
        /// Enrols a device or changes its record. A request or an imported file may narrow a record but never widen it and
        /// never create one (RemotePermissionEvaluator.EvaluateGrantUpdate).
        /// </summary>
        public RemoteConfigChangeResult TryUpdateDevice(RemoteChangeOrigin origin, EnrolledDeviceRecord proposed)
        {
            if (proposed == null) throw new ArgumentNullException(nameof(proposed));
            lock (gate)
            {
                RemoteBridgeConfig current = LoadUnlocked().Config;
                EnrolledDeviceRecord? existing = current.FindDevice(proposed.DeviceId);
                RemoteGrantUpdateDecision decision = RemotePermissionEvaluator.EvaluateGrantUpdate(origin, existing, proposed);
                if (!decision.Allowed)
                {
                    return new RemoteConfigChangeResult { Applied = false, Reason = decision.Reason };
                }
                if (existing != null) current.Devices.Remove(existing);
                current.Devices.Add(proposed.Clone());
                SaveUnlocked(current);
                return new RemoteConfigChangeResult { Applied = true, Reason = "" };
            }
        }

        /// <summary>
        /// Merges an imported settings file into the stored configuration. The network fields it names come across; the switch
        /// and the devices with their grants never do. The result says what was refused.
        /// </summary>
        public RemoteConfigImportResult ImportAndSave(string json)
        {
            var result = new RemoteConfigImportResult();
            RemoteBridgeConfig? imported;
            var present = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                imported = JsonSerializer.Deserialize<RemoteBridgeConfig>(json ?? "", RemoteJson.Options);
                using (JsonDocument doc = JsonDocument.Parse(json ?? ""))
                {
                    if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        foreach (JsonProperty property in doc.RootElement.EnumerateObject()) present.Add(property.Name);
                    }
                }
            }
            catch (JsonException)
            {
                imported = null;
            }
            lock (gate)
            {
                RemoteBridgeConfig current = LoadUnlocked().Config;
                result.Config = current;
                if (imported == null) return result;
                result.Parsed = true;
                result.RefusedEnabled = imported.Enabled;
                result.RefusedGrants = imported.Devices != null && imported.Devices.Count > 0;
                result.RefusedAccessMode = present.Contains("accessMode");
                bool hasLinkMark = false;
                if (imported.Devices != null)
                {
                    foreach (EnrolledDeviceRecord dev in imported.Devices)
                    {
                        if (dev != null && dev.PersonalLinked)
                        {
                            hasLinkMark = true;
                            break;
                        }
                    }
                }
                result.RefusedLinkMarks = hasLinkMark;
                if (present.Contains("listenPort")) current.ListenPort = imported.ListenPort;
                if (present.Contains("bindAddress")) current.BindAddress = imported.BindAddress;
                if (present.Contains("publicHost")) current.PublicHost = imported.PublicHost;
                if (present.Contains("lanAddress") && !string.Equals(current.LanAddress, imported.LanAddress, StringComparison.Ordinal))
                {
                    current.LanAddress = imported.LanAddress;
                    current.DetectedLanAddress = "";
                }
                current.Normalize();
                SaveUnlocked(current);
                result.Config = current;
                return result;
            }
        }
    }
}
