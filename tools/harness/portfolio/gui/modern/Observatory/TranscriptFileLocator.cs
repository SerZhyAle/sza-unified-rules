#nullable enable
// CANONR-1006: finds the live transcript file of one worker pass, without locking it.
// Mirrors tools/harness/portfolio/lib/console.ps1 (Get-PqLiveTranscript, Find-PqCodexRollout, Find-PqAgyTranscript).
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Observatory
{
    public enum TranscriptKind
    {
        None,
        Claude,
        Codex,
        Antigravity,
    }

    public sealed class TranscriptLocation
    {
        public WorkerStreamMode Mode { get; init; }
        public TranscriptKind Kind { get; init; }
        /// <summary>Transcript path while LiveTranscript; may also name the expected file when it is not written yet.</summary>
        public string? Path { get; init; }
        /// <summary>Why the stream is heartbeat-only (empty while LiveTranscript).</summary>
        public string Reason { get; init; } = "";
    }

    public static class TranscriptFileLocator
    {
        /// <summary>The CLI writes its file a little after the pass starts; the harness allows the same slack.</summary>
        private static readonly TimeSpan Slack = TimeSpan.FromSeconds(15);
        private const int HeadBytes = 262144;

        public static TranscriptKind KindOfProvider(string? provider)
        {
            switch ((provider ?? "").Trim().ToLowerInvariant())
            {
                case "claude":
                case "zai":
                case "z.ai":
                case "z-ai":
                    return TranscriptKind.Claude;
                case "codex":
                    return TranscriptKind.Codex;
                case "agy":
                case "antigravity":
                case "gemini":
                    return TranscriptKind.Antigravity;
                default:
                    return TranscriptKind.None;
            }
        }

        public static TranscriptLocation Locate(string? provider, string repoPath, string ticketId, DateTime sinceUtc, string? homeDir = null)
        {
            var kind = KindOfProvider(provider);
            if (kind == TranscriptKind.None)
            {
                string name = string.IsNullOrWhiteSpace(provider) ? "this provider" : provider!.Trim();
                return Heartbeat(kind, null, name + " writes no live intermediate transcript");
            }
            try
            {
                string home = homeDir ?? DefaultHome();
                switch (kind)
                {
                    case TranscriptKind.Claude: return LocateClaude(repoPath, ticketId, home);
                    case TranscriptKind.Codex: return LocateCodex(repoPath, ticketId, sinceUtc, home);
                    default: return LocateAntigravity(repoPath, ticketId, sinceUtc, home);
                }
            }
            catch (Exception ex)
            {
                return Heartbeat(kind, null, "transcript lookup failed: " + ex.Message);
            }
        }

        private static TranscriptLocation Heartbeat(TranscriptKind kind, string? path, string reason) =>
            new TranscriptLocation { Mode = WorkerStreamMode.HeartbeatOnly, Kind = kind, Path = path, Reason = reason };

        private static TranscriptLocation Live(TranscriptKind kind, string path) =>
            new TranscriptLocation { Mode = WorkerStreamMode.LiveTranscript, Kind = kind, Path = path };

        private static string DefaultHome()
        {
            string? h = Environment.GetEnvironmentVariable("USERPROFILE");
            return string.IsNullOrWhiteSpace(h) ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) : h!;
        }

        /// <summary>Opens a file for reading without blocking the writer (the agent keeps appending to it).</summary>
        public static FileStream OpenSharedRead(string path) =>
            new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);

        private static string ReadHead(string path)
        {
            using var fs = OpenSharedRead(path);
            var buf = new byte[(int)Math.Min(HeadBytes, fs.Length)];
            int n = 0;
            while (n < buf.Length)
            {
                int r = fs.Read(buf, n, buf.Length - n);
                if (r <= 0) break;
                n += r;
            }
            return Encoding.UTF8.GetString(buf, 0, n);
        }

        private static string FirstLine(string head)
        {
            int nl = head.IndexOf('\n');
            return (nl >= 0 ? head.Substring(0, nl) : head).TrimEnd('\r');
        }

        private static string Str(JsonElement e, string name)
        {
            if (e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String)
                return v.GetString() ?? "";
            return "";
        }

        // Claude and Z.AI: the lease the runner took names the session; the session is the transcript file name.
        private static TranscriptLocation LocateClaude(string repoPath, string ticketId, string home)
        {
            string? sid = null;
            foreach (var rel in new[] { System.IO.Path.Combine(".sza", "leases"), System.IO.Path.Combine("temp", "leases") })
            {
                string lease = System.IO.Path.Combine(repoPath, rel, ticketId + ".json");
                if (!File.Exists(lease)) continue;
                try
                {
                    using var doc = JsonDocument.Parse(ReadHead(lease));
                    sid = Str(doc.RootElement, "sessionId");
                    if (!string.IsNullOrEmpty(sid)) break;
                }
                catch (JsonException) { }
                catch (IOException) { }
            }
            if (string.IsNullOrEmpty(sid))
                return Heartbeat(TranscriptKind.Claude, null, "the pass has not taken its lease yet (or took none)");
            string dir = System.IO.Path.Combine(home, ".claude", "projects", Regex.Replace(repoPath, "[^A-Za-z0-9]", "-"));
            if (!Directory.Exists(dir))
                return Heartbeat(TranscriptKind.Claude, null, "no transcript folder for this repository");
            string file = System.IO.Path.Combine(dir, sid + ".jsonl");
            if (!File.Exists(file))
                return Heartbeat(TranscriptKind.Claude, file, "the transcript is not written yet");
            return Live(TranscriptKind.Claude, file);
        }

        private static string NormDir(string p) =>
            System.IO.Path.GetFullPath(p).TrimEnd('\\', '/');

        // Codex headless: ~/.codex/sessions/<yyyy>/<MM>/<dd>/rollout-*.jsonl, first record names originator, cwd and the ticket.
        private static TranscriptLocation LocateCodex(string repoPath, string ticketId, DateTime sinceUtc, string home)
        {
            string? codexHome = Environment.GetEnvironmentVariable("CODEX_HOME");
            string baseDir = System.IO.Path.Combine(string.IsNullOrWhiteSpace(codexHome) ? System.IO.Path.Combine(home, ".codex") : codexHome!, "sessions");
            if (!Directory.Exists(baseDir))
                return Heartbeat(TranscriptKind.Codex, null, "no Codex session folder yet");
            var days = new HashSet<string>(StringComparer.Ordinal);
            foreach (var t in new[] { sinceUtc, sinceUtc.ToLocalTime(), DateTime.UtcNow, DateTime.Now })
                days.Add(System.IO.Path.Combine(baseDir, t.ToString("yyyy"), t.ToString("MM"), t.ToString("dd")));
            string want = NormDir(repoPath);
            DateTime from = sinceUtc - Slack;
            FileInfo? best = null;
            foreach (var dir in days)
            {
                if (!Directory.Exists(dir)) continue;
                foreach (var filePath in PqFileEngineBridge.ListFiles(dir, "rollout-*.jsonl"))
                {
                    var fi = new FileInfo(filePath);
                    if (fi.CreationTimeUtc < from) continue;
                    if (best != null && fi.CreationTimeUtc <= best.CreationTimeUtc) continue;
                    try
                    {
                        string head = ReadHead(fi.FullName);
                        using var doc = JsonDocument.Parse(FirstLine(head));
                        if (!doc.RootElement.TryGetProperty("payload", out var p)) continue;
                        if (Str(p, "originator") != "codex_exec") continue;
                        string cwd = Str(p, "cwd");
                        if (cwd.Length == 0 || !string.Equals(NormDir(cwd), want, StringComparison.OrdinalIgnoreCase)) continue;
                        if (head.IndexOf(ticketId, StringComparison.Ordinal) < 0) continue;
                        best = fi;
                    }
                    catch (Exception e) when (e is JsonException || e is IOException || e is ArgumentException || e is NotSupportedException) { }
                }
            }
            if (best == null)
                return Heartbeat(TranscriptKind.Codex, null, "the Codex rollout of this pass is not written yet");
            return Live(TranscriptKind.Codex, best.FullName);
        }

        // Antigravity: ~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl, first record USER_INPUT.
        private static TranscriptLocation LocateAntigravity(string repoPath, string ticketId, DateTime sinceUtc, string home)
        {
            string brain = System.IO.Path.Combine(home, ".gemini", "antigravity-cli", "brain");
            if (!Directory.Exists(brain))
                return Heartbeat(TranscriptKind.Antigravity, null, "no Antigravity session folder yet");
            DateTime from = sinceUtc - Slack;
            var idRx = new Regex(@"(?<![\w-])" + Regex.Escape(ticketId) + @"(?![\w-])");
            string root = NormDir(repoPath).Replace('\\', '/');
            var rootRx = new Regex(Regex.Escape(root) + @"(?![\w-])", RegexOptions.IgnoreCase);
            FileInfo? best = null;
            foreach (var dirPath in PqFileEngineBridge.ListDirectories(brain))
            {
                string file = System.IO.Path.Combine(dirPath, ".system_generated", "logs", "transcript_full.jsonl");
                var fi = new FileInfo(file);
                if (!fi.Exists || fi.LastWriteTimeUtc < from) continue;
                if (best != null && fi.LastWriteTimeUtc <= best.LastWriteTimeUtc) continue;
                try
                {
                    using var doc = JsonDocument.Parse(FirstLine(ReadHead(file)));
                    var r = doc.RootElement;
                    if (Str(r, "type") != "USER_INPUT") continue;
                    string created = Str(r, "created_at");
                    if (created.Length == 0) continue;
                    if (DateTimeOffset.Parse(created, System.Globalization.CultureInfo.InvariantCulture).UtcDateTime < from) continue;
                    string asked = Str(r, "content").Replace('\\', '/');
                    if (!idRx.IsMatch(asked) || !rootRx.IsMatch(asked)) continue;
                    best = fi;
                }
                catch (Exception e) when (e is JsonException || e is IOException || e is FormatException || e is ArgumentException) { }
            }
            if (best == null)
                return Heartbeat(TranscriptKind.Antigravity, null, "the Antigravity transcript of this pass is not written yet");
            return Live(TranscriptKind.Antigravity, best.FullName);
        }
    }
}
