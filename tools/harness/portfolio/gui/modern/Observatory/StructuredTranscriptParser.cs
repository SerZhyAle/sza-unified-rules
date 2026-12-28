#nullable enable
// CANONR-1006: incremental reading of a worker's JSONL transcript and its normalization into observatory entries.
// The tail reader never re-reads a file from byte 0 and never locks it; the normalizers know the Claude/Z.AI,
// Codex (rollout) and Antigravity record shapes of tools/harness/portfolio/lib/console.ps1.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Observatory
{
    /// <summary>Byte-offset tail of an append-only JSONL file: complete lines only, the partial last line is carried.</summary>
    public sealed class JsonlTailReader
    {
        public const int MaxBytesPerRead = 8 * 1024 * 1024;
        private byte[] carry = Array.Empty<byte>();

        public long Offset { get; private set; }
        public int CarryBytes => carry.Length;
        /// <summary>True when the last read stopped at the per-read cap and more bytes are waiting.</summary>
        public bool MoreAvailable { get; private set; }
        /// <summary>True when the last read found the file shorter than the offset and started over from byte 0.</summary>
        public bool WasTruncated { get; private set; }

        public void Reset()
        {
            Offset = 0;
            carry = Array.Empty<byte>();
            MoreAvailable = false;
            WasTruncated = false;
        }

        public List<string> ReadNewLines(string path)
        {
            var lines = new List<string>();
            WasTruncated = false;
            MoreAvailable = false;
            using var fs = TranscriptFileLocator.OpenSharedRead(path);
            long length = fs.Length;
            if (length < Offset)
            {
                Reset();
                WasTruncated = true;
            }
            if (length == Offset) return lines;
            long want = Math.Min(length - Offset, MaxBytesPerRead);
            var buf = new byte[carry.Length + want];
            Buffer.BlockCopy(carry, 0, buf, 0, carry.Length);
            fs.Seek(Offset, SeekOrigin.Begin);
            int got = 0;
            while (got < want)
            {
                int r = fs.Read(buf, carry.Length + got, (int)want - got);
                if (r <= 0) break;
                got += r;
            }
            int total = carry.Length + got;
            Offset += got;
            MoreAvailable = Offset < length;
            int lineStart = 0;
            for (int i = 0; i < total; i++)
            {
                if (buf[i] != (byte)'\n') continue;
                int end = i;
                if (end > lineStart && buf[end - 1] == (byte)'\r') end--;
                if (end > lineStart) lines.Add(Encoding.UTF8.GetString(buf, lineStart, end - lineStart));
                lineStart = i + 1;
            }
            carry = new byte[total - lineStart];
            Buffer.BlockCopy(buf, lineStart, carry, 0, carry.Length);
            return lines;
        }
    }

    /// <summary>List prices from batch/model-prices.json (USD per million tokens); the longest model-id prefix wins.</summary>
    public sealed class ModelPrices
    {
        private sealed class Rates
        {
            public double Input, Output, CacheRead, CacheWrite5m, CacheWrite1h, CacheWrite;
            public bool HasCacheRead, HasCacheWrite5m, HasCacheWrite1h, HasCacheWrite;
        }

        private readonly Dictionary<string, Rates> models = new Dictionary<string, Rates>(StringComparer.OrdinalIgnoreCase);

        public int Count => models.Count;

        /// <summary>Null when the file is absent or unreadable: the cost then stays unknown, never zero.</summary>
        public static ModelPrices? TryLoad(string? path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
            try
            {
                string text;
                using (var fs = TranscriptFileLocator.OpenSharedRead(path!))
                using (var sr = new StreamReader(fs, Encoding.UTF8)) text = sr.ReadToEnd();
                using var doc = JsonDocument.Parse(text);
                if (!doc.RootElement.TryGetProperty("models", out var m) || m.ValueKind != JsonValueKind.Object) return null;
                var prices = new ModelPrices();
                foreach (var p in m.EnumerateObject())
                {
                    if (p.Value.ValueKind != JsonValueKind.Object) continue;
                    var r = new Rates();
                    if (!Num(p.Value, "input", out r.Input) || !Num(p.Value, "output", out r.Output)) continue;
                    r.HasCacheRead = Num(p.Value, "cacheRead", out r.CacheRead);
                    r.HasCacheWrite5m = Num(p.Value, "cacheWrite5m", out r.CacheWrite5m);
                    r.HasCacheWrite1h = Num(p.Value, "cacheWrite1h", out r.CacheWrite1h);
                    r.HasCacheWrite = Num(p.Value, "cacheWrite", out r.CacheWrite);
                    prices.models[p.Name] = r;
                }
                return prices;
            }
            catch (Exception e) when (e is JsonException || e is IOException || e is UnauthorizedAccessException) { return null; }
        }

        private static bool Num(JsonElement e, string name, out double v)
        {
            v = 0;
            return e.TryGetProperty(name, out var x) && x.ValueKind == JsonValueKind.Number && x.TryGetDouble(out v);
        }

        private Rates? Find(string model)
        {
            Rates? best = null;
            int bestLen = -1;
            foreach (var kv in models)
            {
                bool hit = model.Equals(kv.Key, StringComparison.OrdinalIgnoreCase)
                    || model.StartsWith(kv.Key + "-", StringComparison.OrdinalIgnoreCase)
                    || model.StartsWith(kv.Key + "@", StringComparison.OrdinalIgnoreCase);
                if (hit && kv.Key.Length > bestLen) { best = kv.Value; bestLen = kv.Key.Length; }
            }
            return best;
        }

        /// <summary>List price in USD, or null when the model or a rate the request needs is unknown.</summary>
        public decimal? Cost(string model, long input, long output, long cacheRead, long cacheWrite5m, long cacheWrite1h, long cacheWriteFlat)
        {
            if (string.IsNullOrWhiteSpace(model)) return null;
            var r = Find(model);
            if (r == null) return null;
            double usd = input * r.Input + output * r.Output;
            if (cacheRead > 0) { if (!r.HasCacheRead) return null; usd += cacheRead * r.CacheRead; }
            if (cacheWrite5m > 0) { if (r.HasCacheWrite5m) usd += cacheWrite5m * r.CacheWrite5m; else if (r.HasCacheWrite) usd += cacheWrite5m * r.CacheWrite; else return null; }
            if (cacheWrite1h > 0) { if (r.HasCacheWrite1h) usd += cacheWrite1h * r.CacheWrite1h; else if (r.HasCacheWrite) usd += cacheWrite1h * r.CacheWrite; else return null; }
            if (cacheWriteFlat > 0) { if (r.HasCacheWrite) usd += cacheWriteFlat * r.CacheWrite; else if (r.HasCacheWrite5m) usd += cacheWriteFlat * r.CacheWrite5m; else return null; }
            return (decimal)(usd / 1000000.0);
        }
    }

    /// <summary>
    /// Turns the records of one transcript into <see cref="WorkerActivityEntry"/> lines (concise Summary, full RawDetail)
    /// and adds up the estimated cost. One instance follows one transcript file.
    /// </summary>
    public sealed class StructuredTranscriptParser
    {
        public const int SummaryMax = 160;
        public const int RawMax = 8000;

        private static readonly Regex TestCommand = new Regex(
            @"\b(pytest|jest|vitest|mocha|phpunit|Invoke-Pester)\b|\b(dotnet|go|cargo|npm|pnpm|yarn)\s+test\b|\.tests?\.(ps1|py)\b|run-tier",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex TestFailed = new Regex(
            @"\b[1-9]\d*\s+(failed|failures?)\b|\bFAIL(ED)?\b|Failed:\s*[1-9]|\bexit code[: ]+[1-9]",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex ReadCommand = new Regex(
            @"(^|[\s;|&""'])(Get-Content|cat|type|head|tail|less|more|sed\s+-n)\b", RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex PatchFile = new Regex(
            @"\*\*\* (Add|Update|Delete) File: ([^\r\n""']+)", RegexOptions.Compiled);
        private static readonly Regex ExitJson = new Regex(@"exit_code\\*""\s*:\s*([1-9]\d*)", RegexOptions.Compiled);
        private static readonly Regex ExitText = new Regex(@"(?:Exit code|exited with code)[: ]+([1-9]\d*)", RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex AgyCommandExit = new Regex(
            @"^\s*(?:Created At:[^\n]*\n(?:Completed At:[^\n]*\n)?)?(?:The tool's output was truncated[^\n]*\n+Here is a preview[^\n]*:\n)?Command exited with code (\d+)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex SearchNoMatchCommand = new Regex(
            @"(^|[\s;|&""'])(rg|grep|egrep|fgrep|findstr)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex AgyNoOutput = new Regex(
            @"Command exited with code 1\.?\s*(?:No output from the command\.?)?\s*$",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private readonly TranscriptKind kind;
        private readonly ModelPrices? prices;
        private readonly JsonlTailReader tail = new JsonlTailReader();
        private readonly Dictionary<string, (string Name, string Command)> pending = new Dictionary<string, (string, string)>();
        private readonly Dictionary<string, decimal> claudeCost = new Dictionary<string, decimal>();
        private string? currentPath;
        private string model = "";
        private string lastAgyCommand = "";
        private long[] codexTotals = new long[3]; // input, cached, output (cumulative)
        private decimal codexCost;
        private bool anyPriced;

        public StructuredTranscriptParser(TranscriptKind kind, ModelPrices? prices = null)
        {
            this.kind = kind;
            this.prices = prices;
        }

        public TranscriptKind Kind => kind;
        public long Offset => tail.Offset;
        public bool MoreAvailable => tail.MoreAvailable;
        /// <summary>Model named by the latest record that carries one.</summary>
        public string Model => model;
        /// <summary>Priced usage so far; null while no usage has been priced (no prices file, unknown model, or no usage yet).</summary>
        public decimal? EstimatedCostUsd
        {
            get
            {
                decimal sum = codexCost;
                foreach (var c in claudeCost.Values) sum += c;
                return anyPriced ? sum : (decimal?)null;
            }
        }

        /// <summary>Reads what was appended since the last call and returns its entries. Follows a changed path from its start.</summary>
        public IReadOnlyList<WorkerActivityEntry> Poll(string path)
        {
            if (!string.Equals(path, currentPath, StringComparison.Ordinal))
            {
                currentPath = path;
                tail.Reset();
                pending.Clear();
            }
            var entries = new List<WorkerActivityEntry>();
            foreach (var line in tail.ReadNewLines(path)) entries.AddRange(ParseLine(line));
            return entries;
        }

        public IReadOnlyList<WorkerActivityEntry> ParseLine(string line)
        {
            var list = new List<WorkerActivityEntry>();
            if (string.IsNullOrWhiteSpace(line)) return list;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var rec = doc.RootElement;
                if (rec.ValueKind != JsonValueKind.Object) return list;
                switch (kind)
                {
                    case TranscriptKind.Claude: ParseClaude(rec, list); break;
                    case TranscriptKind.Codex: ParseCodex(rec, list); break;
                    case TranscriptKind.Antigravity: ParseAgy(rec, list); break;
                }
            }
            catch (JsonException) { }
            return list;
        }

        // ---- shared helpers -------------------------------------------------------------------------------------

        public static string OneLine(string? text, int max = SummaryMax)
        {
            string s = Regex.Replace(text ?? "", @"\s+", " ").Trim();
            return s.Length > max ? s.Substring(0, max - 2) + ".." : s;
        }

        private static string Cap(string? text) => (text ?? "").Length > RawMax ? text!.Substring(0, RawMax) + ".." : (text ?? "");

        private static JsonElement? Get(JsonElement e, string name) =>
            e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) ? v : (JsonElement?)null;

        private static string Str(JsonElement e, string name)
        {
            var v = Get(e, name);
            return v.HasValue && v.Value.ValueKind == JsonValueKind.String ? v.Value.GetString() ?? "" : "";
        }

        private static long Long(JsonElement e, string name)
        {
            var v = Get(e, name);
            return v.HasValue && v.Value.ValueKind == JsonValueKind.Number && v.Value.TryGetInt64(out var n) ? n : 0;
        }

        private static DateTime Stamp(JsonElement rec, string name = "timestamp")
        {
            string s = Str(rec, name);
            if (s.Length > 0 && DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var d)) return d.UtcDateTime;
            return DateTime.UtcNow;
        }

        private static string FirstOf(JsonElement obj, params string[] names)
        {
            foreach (var n in names)
            {
                string v = Str(obj, n);
                if (v.Length > 0) return v;
            }
            return "";
        }

        private static WorkerActivityEntry Entry(DateTime t, WorkerActivityKind k, string summary, string raw, string tool = "", string target = "", bool err = false) =>
            new WorkerActivityEntry { TimestampUtc = t, Kind = k, Summary = OneLine(summary), RawDetail = Cap(raw), ToolName = tool, Target = target, IsError = err };

        private void Remember(string id, string name, string command)
        {
            if (id.Length == 0) return;
            if (pending.Count > 512) pending.Clear();
            pending[id] = (name, command);
        }

        private static WorkerActivityEntry TestEntry(DateTime t, string tool, string command, string output, bool isError)
        {
            bool failed = isError || TestFailed.IsMatch(output);
            string line = "";
            foreach (var l in output.Split('\n'))
            {
                string x = l.Trim();
                if (x.Length == 0) continue;
                if (!failed) { line = x; continue; }          // passed: the last non-empty line is the summary
                if (TestFailed.IsMatch(x)) { line = x; break; } // failed: the first line that says so
            }
            string verdict = failed ? "Tests failed" : "Tests passed";
            return Entry(t, WorkerActivityKind.TestOutcome, line.Length > 0 ? verdict + ": " + line : verdict, output, tool, command, failed);
        }

        // ---- Claude / Z.AI --------------------------------------------------------------------------------------

        private void ParseClaude(JsonElement rec, List<WorkerActivityEntry> list)
        {
            string type = Str(rec, "type");
            var msgN = Get(rec, "message");
            if (!msgN.HasValue || msgN.Value.ValueKind != JsonValueKind.Object) return;
            var msg = msgN.Value;
            DateTime t = Stamp(rec);
            var content = Get(msg, "content");
            if (type == "assistant")
            {
                string m = Str(msg, "model");
                if (m.Length > 0 && m != "<synthetic>") model = m;
                ClaudeUsage(msg);
                if (!content.HasValue) return;
                if (content.Value.ValueKind == JsonValueKind.String)
                {
                    string s = content.Value.GetString() ?? "";
                    if (s.Trim().Length > 0) list.Add(Entry(t, WorkerActivityKind.AgentNote, s, s));
                    return;
                }
                if (content.Value.ValueKind != JsonValueKind.Array) return;
                foreach (var b in content.Value.EnumerateArray())
                {
                    string bt = Str(b, "type");
                    if (bt == "text")
                    {
                        string s = Str(b, "text");
                        if (s.Trim().Length > 0) list.Add(Entry(t, WorkerActivityKind.AgentNote, s, s));
                    }
                    else if (bt == "tool_use") ClaudeToolUse(b, t, list);
                }
            }
            else if (type == "user" && content.HasValue && content.Value.ValueKind == JsonValueKind.Array)
            {
                foreach (var b in content.Value.EnumerateArray())
                {
                    if (Str(b, "type") != "tool_result") continue;
                    var ie = Get(b, "is_error");
                    bool isErr = ie.HasValue && ie.Value.ValueKind == JsonValueKind.True;
                    string text = ResultText(Get(b, "content"));
                    string id = Str(b, "tool_use_id");
                    pending.TryGetValue(id, out var call);
                    pending.Remove(id);
                    if (call.Name != null && TestCommand.IsMatch(call.Command ?? ""))
                        list.Add(TestEntry(t, call.Name, call.Command ?? "", text, isErr));
                    else if (isErr)
                        list.Add(Entry(t, WorkerActivityKind.ToolError, (call.Name != null ? call.Name + " failed: " : "Tool error: ") + text, text, call.Name ?? "", call.Command ?? "", true));
                }
            }
        }

        private static string ResultText(JsonElement? c)
        {
            if (!c.HasValue) return "";
            if (c.Value.ValueKind == JsonValueKind.String) return c.Value.GetString() ?? "";
            var sb = new StringBuilder();
            if (c.Value.ValueKind == JsonValueKind.Array)
                foreach (var x in c.Value.EnumerateArray()) { sb.Append(Str(x, "text")); sb.Append('\n'); }
            return sb.ToString().Trim();
        }

        private void ClaudeToolUse(JsonElement b, DateTime t, List<WorkerActivityEntry> list)
        {
            string name = Str(b, "name");
            string id = Str(b, "id");
            JsonElement input = Get(b, "input") ?? default;
            string raw = input.ValueKind == JsonValueKind.Object ? input.GetRawText() : "";
            string file = FirstOf(input, "file_path", "notebook_path", "path");
            switch (name)
            {
                case "Read": case "NotebookRead": case "Grep": case "Glob": case "LS":
                    string tgt = file.Length > 0 ? file : FirstOf(input, "pattern");
                    list.Add(Entry(t, WorkerActivityKind.FileRead, name + " " + tgt, raw, name, tgt));
                    break;
                case "Edit": case "Write": case "MultiEdit": case "NotebookEdit":
                    list.Add(Entry(t, WorkerActivityKind.FileEdit, name + " " + file, raw, name, file));
                    break;
                case "Bash": case "PowerShell":
                    string cmd = FirstOf(input, "command");
                    Remember(id, name, cmd);
                    list.Add(Entry(t, WorkerActivityKind.CommandRun, "Shell " + cmd, raw, name, cmd));
                    break;
                default:
                    Remember(id, name, "");
                    string arg = FirstOf(input, "description", "prompt", "url", "query", "pattern");
                    list.Add(Entry(t, WorkerActivityKind.AgentNote, name + (arg.Length > 0 ? " " + arg : ""), raw, name, ""));
                    break;
            }
        }

        private void ClaudeUsage(JsonElement msg)
        {
            var u = Get(msg, "usage");
            string id = Str(msg, "id");
            if (!u.HasValue || u.Value.ValueKind != JsonValueKind.Object || id.Length == 0 || model.Length == 0) return;
            var us = u.Value;
            long cw5 = 0, cw1 = 0, flat = Long(us, "cache_creation_input_tokens");
            var cc = Get(us, "cache_creation");
            if (cc.HasValue && cc.Value.ValueKind == JsonValueKind.Object)
            {
                cw5 = Long(cc.Value, "ephemeral_5m_input_tokens");
                cw1 = Long(cc.Value, "ephemeral_1h_input_tokens");
                if (cw5 + cw1 > 0) flat = 0;
            }
            decimal? c = prices?.Cost(model, Long(us, "input_tokens"), Long(us, "output_tokens"), Long(us, "cache_read_input_tokens"), cw5, cw1, flat);
            if (c == null) return;
            anyPriced = true;
            claudeCost[id] = c.Value; // the same message id repeats while it streams: the latest usage replaces the earlier one
        }

        // ---- Codex rollout --------------------------------------------------------------------------------------

        private void ParseCodex(JsonElement rec, List<WorkerActivityEntry> list)
        {
            string type = Str(rec, "type");
            var pN = Get(rec, "payload");
            if (!pN.HasValue || pN.Value.ValueKind != JsonValueKind.Object) return;
            var p = pN.Value;
            DateTime t = Stamp(rec);
            string pt = Str(p, "type");
            if (type == "turn_context")
            {
                string m = Str(p, "model");
                if (m.Length > 0) model = m;
                return;
            }
            if (type == "event_msg" && pt == "token_count") { CodexUsage(p); return; }
            if (type != "response_item") return;
            switch (pt)
            {
                case "message":
                    if (Str(p, "role") != "assistant") return;
                    var parts = Get(p, "content");
                    if (parts.HasValue && parts.Value.ValueKind == JsonValueKind.Array)
                        foreach (var b in parts.Value.EnumerateArray())
                        {
                            string s = Str(b, "text");
                            if (s.Trim().Length > 0) list.Add(Entry(t, WorkerActivityKind.AgentNote, s, s));
                        }
                    break;
                case "function_call":
                case "custom_tool_call":
                    CodexCall(p, t, list);
                    break;
                case "function_call_output":
                case "custom_tool_call_output":
                    CodexOutput(p, t, list);
                    break;
            }
        }

        private static string CodexCommandOf(string args)
        {
            try
            {
                using var d = JsonDocument.Parse(args);
                foreach (var k in new[] { "cmd", "command" })
                {
                    var v = Get(d.RootElement, k);
                    if (!v.HasValue) continue;
                    if (v.Value.ValueKind == JsonValueKind.String) return v.Value.GetString() ?? "";
                    if (v.Value.ValueKind == JsonValueKind.Array)
                    {
                        var parts = new List<string>();
                        foreach (var x in v.Value.EnumerateArray()) if (x.ValueKind == JsonValueKind.String) parts.Add(x.GetString() ?? "");
                        return string.Join(" ", parts);
                    }
                }
            }
            catch (JsonException) { }
            var m = Regex.Match(args, @"\b(?:cmd|command)\s*:\s*[""']((?:[^""'\\]|\\.)*)[""']");
            return m.Success ? m.Groups[1].Value : "";
        }

        private void CodexCall(JsonElement p, DateTime t, List<WorkerActivityEntry> list)
        {
            string name = Str(p, "name");
            string args = FirstOf(p, "arguments", "input");
            string id = Str(p, "call_id");
            bool any = false;
            foreach (Match m in PatchFile.Matches(args))
            {
                string f = m.Groups[2].Value.Trim();
                list.Add(Entry(t, WorkerActivityKind.FileEdit, "Edit " + f, args, name, f));
                any = true;
            }
            if (any) { Remember(id, name, ""); return; }
            string cmd = CodexCommandOf(args);
            Remember(id, name, cmd);
            if (cmd.Length > 0)
            {
                bool read = ReadCommand.IsMatch(cmd);
                list.Add(Entry(t, read ? WorkerActivityKind.FileRead : WorkerActivityKind.CommandRun, (read ? "Read " : "Shell ") + cmd, args, name, cmd));
            }
            else
                list.Add(Entry(t, WorkerActivityKind.AgentNote, name + " " + args, args, name));
        }

        private void CodexOutput(JsonElement p, DateTime t, List<WorkerActivityEntry> list)
        {
            string id = Str(p, "call_id");
            string text = "";
            var o = Get(p, "output");
            if (o.HasValue) text = o.Value.ValueKind == JsonValueKind.String ? o.Value.GetString() ?? "" : ResultText(o);
            pending.TryGetValue(id, out var call);
            pending.Remove(id);
            var m = ExitJson.Match(text);
            if (!m.Success) m = ExitText.Match(text);
            bool failedExit = m.Success;
            if (call.Name != null && TestCommand.IsMatch(call.Command ?? ""))
                list.Add(TestEntry(t, call.Name, call.Command ?? "", text, failedExit));
            else if (failedExit)
                list.Add(Entry(t, WorkerActivityKind.ToolError, "exit code " + m.Groups[1].Value + (string.IsNullOrEmpty(call.Command) ? "" : ": " + call.Command), text, call.Name ?? "", call.Command ?? "", true));
        }

        private void CodexUsage(JsonElement p)
        {
            var info = Get(p, "info");
            if (!info.HasValue || info.Value.ValueKind != JsonValueKind.Object) return;
            var tot = Get(info.Value, "total_token_usage");
            if (!tot.HasValue || tot.Value.ValueKind != JsonValueKind.Object || model.Length == 0) return;
            long inp = Long(tot.Value, "input_tokens"), cached = Long(tot.Value, "cached_input_tokens"), outp = Long(tot.Value, "output_tokens");
            long dIn = Math.Max(0, inp - codexTotals[0]), dCached = Math.Max(0, cached - codexTotals[1]), dOut = Math.Max(0, outp - codexTotals[2]);
            if (dIn + dOut == 0) return;
            codexTotals = new[] { inp, cached, outp };
            // Codex counts cached tokens inside input_tokens; price the uncached part at the input rate.
            decimal? c = prices?.Cost(model, Math.Max(0, dIn - dCached), dOut, dCached, 0, 0, 0);
            if (c != null) { codexCost += c.Value; anyPriced = true; }
        }

        // ---- Antigravity ----------------------------------------------------------------------------------------

        private static bool IsBenignAgyNoMatch(string command, int exitCode, string text) =>
            exitCode == 1 && command.Length > 0 && SearchNoMatchCommand.IsMatch(command) && AgyNoOutput.IsMatch(text);

        private void ParseAgy(JsonElement rec, List<WorkerActivityEntry> list)
        {
            string type = Str(rec, "type");
            DateTime t = Stamp(rec, "created_at");
            if (type == "PLANNER_RESPONSE")
            {
                string text = Str(rec, "content");
                if (text.Trim().Length > 0) list.Add(Entry(t, WorkerActivityKind.AgentNote, text, text));
                var calls = Get(rec, "tool_calls");
                bool hadCommand = false;
                if (calls.HasValue && calls.Value.ValueKind == JsonValueKind.Array)
                    foreach (var c in calls.Value.EnumerateArray())
                        if (AgyCall(c, t, list)) hadCommand = true;
                if (!hadCommand) lastAgyCommand = "";
            }
            else if (type == "GENERIC")
            {
                string text = Str(rec, "content");
                var m = AgyCommandExit.Match(text);
                if (!m.Success || !int.TryParse(m.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int exitCode))
                    return;
                bool failedExit = exitCode != 0;
                if (lastAgyCommand.Length > 0 && TestCommand.IsMatch(lastAgyCommand))
                    list.Add(TestEntry(t, "run_command", lastAgyCommand, text, failedExit));
                else if (failedExit && !IsBenignAgyNoMatch(lastAgyCommand, exitCode, text))
                    list.Add(Entry(t, WorkerActivityKind.ToolError, "exit code " + m.Groups[1].Value, text, "run_command", lastAgyCommand, true));
            }
        }

        private bool AgyCall(JsonElement c, DateTime t, List<WorkerActivityEntry> list)
        {
            string name = Str(c, "name");
            JsonElement args = Get(c, "args") ?? default;
            string raw = args.ValueKind == JsonValueKind.Object ? args.GetRawText() : "";
            string lower = name.ToLowerInvariant();
            if (lower.Contains("run_command") || lower == "command")
            {
                string cmd = FirstOf(args, "CommandLine", "command", "cmd");
                lastAgyCommand = cmd;
                list.Add(Entry(t, WorkerActivityKind.CommandRun, "Shell " + cmd, raw, name, cmd));
                return true;
            }
            string target = FirstOf(args, "Path", "path", "file_path", "TargetFile", "AbsolutePath", "Target", "query", "pattern", "url");
            if (Regex.IsMatch(lower, "write|edit|replace|create|delete|move|copy|rename"))
                list.Add(Entry(t, WorkerActivityKind.FileEdit, "Edit " + target, raw, name, target));
            else if (Regex.IsMatch(lower, "view|read|list|find|grep|search|info|checksum|compare|sizes"))
                list.Add(Entry(t, WorkerActivityKind.FileRead, "Read " + target, raw, name, target));
            else
                list.Add(Entry(t, WorkerActivityKind.AgentNote, name + (target.Length > 0 ? " " + target : ""), raw, name, ""));
            return false;
        }
    }
}
