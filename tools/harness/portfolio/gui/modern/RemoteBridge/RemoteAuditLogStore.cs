#nullable enable
// CANONR-1018 (child 1/6 of CANONR-0943): the append-only local audit log of remote requests (REMOTE-CONTROL rule 11).
// One JSON line per request: who, when, which verb, its risk, the outcome. Secrets and free text never reach the file
// (CLI-EVENT-STREAM rule 13): credential-looking names and values are masked, spoken or typed text is logged by length only.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.RemoteBridge
{
    public static class RemoteRedactor
    {
        public const string Mask = "[redacted]";
        public const int MaxValueLength = 512;

        private static readonly Regex SecretName = new Regex(
            "(secret|token|passw|pwd|credential|apikey|api-key|api_key|private|bearer|authorization|cookie|signature|pairing|otp|cert|pfx|dpapi)|(^|[-_.])key($|[-_.])",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly Regex FreeTextName = new Regex(
            "^(text|note|body|message|answer|transcript|prompt|feedback|reason|observed|screenshot-base64|audioBase64|audio-base64)$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly Regex BearerValue = new Regex(
            "\\b(bearer|basic)\\s+[A-Za-z0-9._~+/=-]{8,}",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly Regex SecretPair = new Regex(
            "\\b(password|passwd|pwd|secret|token|apikey|api-key|api_key|key|credential|authorization|pairing)\\s*[=:]\\s*\\S+",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly Regex PasswordToken = new Regex(
            "(?<![A-Za-z0-9])p:\\S+",
            RegexOptions.CultureInvariant);

        private static readonly Regex OpaqueRun = new Regex(
            "(?<![A-Za-z0-9+/_=-])[A-Za-z0-9+/_=-]{40,}(?![A-Za-z0-9+/_=-])",
            RegexOptions.CultureInvariant);

        public static bool IsSecretName(string? name)
        {
            return !string.IsNullOrEmpty(name) && SecretName.IsMatch(name);
        }

        public static string RedactText(string? text)
        {
            if (string.IsNullOrEmpty(text)) return "";
            string value = text!;
            value = BearerValue.Replace(value, "$1 " + Mask);
            value = SecretPair.Replace(value, "$1=" + Mask);
            value = PasswordToken.Replace(value, "p:" + Mask);
            value = OpaqueRun.Replace(value, Mask);
            if (value.Length > MaxValueLength) value = value.Substring(0, MaxValueLength);
            return value;
        }

        public static Dictionary<string, string> RedactArgs(IDictionary<string, string>? args)
        {
            var result = new Dictionary<string, string>();
            if (args == null) return result;
            foreach (KeyValuePair<string, string> pair in args)
            {
                string name = pair.Key ?? "";
                string value = pair.Value ?? "";
                if (IsSecretName(name)) result[name] = Mask;
                else if (FreeTextName.IsMatch(name)) result[name] = "[" + value.Length + " chars]";
                else result[name] = RedactText(value);
            }
            return result;
        }
    }

    public sealed class RemoteAuditLogStore
    {
        public const string FileName = "remote-audit.jsonl";

        private readonly object gate = new object();
        private readonly string path;
        private readonly Func<DateTimeOffset> clock;

        public RemoteAuditLogStore(string portfolioRoot, Func<DateTimeOffset>? clock = null)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot)) throw new ArgumentException("portfolioRoot is required", nameof(portfolioRoot));
            path = Path.Combine(portfolioRoot, FileName);
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public string FilePath { get { return path; } }

        /// <summary>Builds the entry for one judged request. The controller may be unknown, so the device record is optional.</summary>
        public RemoteAuditEntry BuildEntry(EnrolledDeviceRecord? device, RemoteCommandEnvelope request, RemotePermissionDecision decision, RemoteCommandResult result)
        {
            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(request.Verb);
            return new RemoteAuditEntry
            {
                TimeUtc = clock(),
                DeviceId = device != null ? device.DeviceId : request.ControllerDeviceId,
                DeviceName = device != null ? device.DeviceName : "",
                Verb = RemoteCommandCatalog.NormalizeVerb(request.Verb),
                RiskClass = spec != null ? spec.RiskClass : (decision.RiskClass.Length > 0 ? decision.RiskClass : "unknown"),
                Tier = spec != null ? spec.Tier : RemoteRiskTier.LocalOnly,
                Outcome = result.Outcome,
                ExitCode = result.ExitCode,
                Reason = result.Reason.Length > 0 ? result.Reason : decision.Reason,
                Args = request.Args ?? new Dictionary<string, string>(),
            };
        }

        /// <summary>Appends one line. The entry is redacted here, whatever the caller passed, and nothing already written is touched.</summary>
        public void Append(RemoteAuditEntry entry)
        {
            if (entry == null) throw new ArgumentNullException(nameof(entry));
            var safe = new RemoteAuditEntry
            {
                TimeUtc = entry.TimeUtc == DateTimeOffset.MinValue ? clock() : entry.TimeUtc,
                DeviceId = RemoteRedactor.RedactText(entry.DeviceId),
                DeviceName = RemoteRedactor.RedactText(entry.DeviceName),
                Verb = RemoteRedactor.RedactText(entry.Verb),
                RiskClass = RemoteRedactor.RedactText(entry.RiskClass),
                Tier = entry.Tier,
                Outcome = entry.Outcome,
                ExitCode = entry.ExitCode,
                Reason = RemoteRedactor.RedactText(entry.Reason),
                Origin = string.IsNullOrEmpty(entry.Origin) ? null : RemoteRedactor.RedactText(entry.Origin),
                CallerPid = entry.CallerPid,
                Args = RemoteRedactor.RedactArgs(entry.Args),
            };
            string line = JsonSerializer.Serialize(safe, RemoteJson.Options);
            lock (gate)
            {
                RemoteFileIo.AppendLine(path, line);
            }
        }

        /// <summary>The newest entries, oldest first, for the External control window's audit viewer.</summary>
        public IReadOnlyList<RemoteAuditEntry> ReadRecent(int max)
        {
            var all = new List<RemoteAuditEntry>();
            lock (gate)
            {
                if (!File.Exists(path)) return all;
                string text;
                try
                {
                    text = RemoteFileIo.ReadAllTextShared(path);
                }
                catch (IOException)
                {
                    return all;
                }
                foreach (string raw in text.Split('\n'))
                {
                    string line = raw.Trim();
                    if (line.Length == 0) continue;
                    try
                    {
                        RemoteAuditEntry? entry = JsonSerializer.Deserialize<RemoteAuditEntry>(line, RemoteJson.Options);
                        if (entry != null) all.Add(entry);
                    }
                    catch (JsonException)
                    {
                    }
                }
            }
            int skip = Math.Max(0, all.Count - Math.Max(0, max));
            return all.GetRange(skip, all.Count - skip);
        }
    }
}
