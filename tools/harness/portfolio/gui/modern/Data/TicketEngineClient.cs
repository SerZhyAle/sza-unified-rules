// The panel's connection to the resident ticket program (pqtickets serve). It plugs itself into TicketLedgerSource;
// every failure means "read the file". The protocol and the pipe name are those of gui/tickets/Server.cs.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;

namespace PQShell.Modern.Data
{
    internal static class TicketEngineClient
    {
        private const int ConnectMs = 100;
        private const int AnswerMs = 3000;
        private const int WaitMs = 30000;
        // Not readonly: the suite shortens it.
        private static TimeSpan RetryAfter = TimeSpan.FromSeconds(5);

        private static readonly object Gate = new object();
        private static readonly Connection Asking = new Connection();
        private static readonly Dictionary<string, (long Size, long Ticks, string Text)> Cache =
            new Dictionary<string, (long, long, string)>(StringComparer.OrdinalIgnoreCase);
        private static DateTime _retryAt = DateTime.MinValue;
        private static int _watching;

        [ModuleInitializer]
        internal static void Register()
        {
            TicketLedgerSource.Program = ReadLedger;
            TicketLedgerSource.ProgramLine = StatusLine;
            PQShell.Modern.FlowBoard.TicketFlowBoardService.DefaultProjectNextProvider = ReadProjectNext;
        }

        internal static JsonObject? ReadProjectNext(string projectKey)
        {
            try
            {
                if (Off || string.IsNullOrWhiteSpace(projectKey)) return null;
                lock (Gate)
                {
                    JsonObject? data = Ask("next", new JsonObject { ["project"] = projectKey.Trim() });
                    if (data == null || data["supported"]?.GetValue<bool>() != true) return null;
                    return data;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException
                or ArgumentException or NotSupportedException or NullReferenceException or FormatException)
            {
                return null;
            }
        }

        private static bool Off => Environment.GetEnvironmentVariable("SZA_TICKET_ENGINE") == "off";

        private static string PortfolioRoot()
        {
            string? root = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (string.IsNullOrWhiteSpace(root))
                root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sza", "portfolio");
            return Path.GetFullPath(root);
        }

        private static string PipeName()
        {
            string root = PortfolioRoot().TrimEnd('\\').ToLowerInvariant();
            string hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(root))).Substring(0, 16);
            using var identity = WindowsIdentity.GetCurrent();
            return $"pqtickets-{identity.User!.Value}-{hash}";
        }

        private static string? ReadLedger(string ledgerPath)
        {
            try
            {
                if (Off || !ledgerPath.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)) return null;
                string full = Path.GetFullPath(ledgerPath);
                var file = new FileInfo(full);
                if (!file.Exists) return null;
                lock (Gate)
                {
                    if (Cache.TryGetValue(full, out var hit) && hit.Size == file.Length && hit.Ticks == file.LastWriteTimeUtc.Ticks)
                        return hit.Text;
                    string? project = ProjectOf(full);
                    if (project == null) return null;
                    string kind = Path.GetFileName(full).Contains("archive", StringComparison.OrdinalIgnoreCase) ? "archive" : "active";
                    JsonObject? data = Ask("rows", new JsonObject { ["project"] = project, ["ledger"] = kind });
                    // The program answers for the ledger of its own profile; another file is read here.
                    if (data == null || data["rows"] is not JsonArray rows
                        || !string.Equals(Path.GetFullPath(data["file"]!.GetValue<string>()), full, StringComparison.OrdinalIgnoreCase))
                        return null;
                    var text = new StringBuilder();
                    foreach (JsonNode? row in rows) text.Append(row!.GetValue<string>()).Append('\n');
                    string result = text.ToString();
                    Cache[full] = (data["size"]!.GetValue<long>(), data["mtimeTicks"]!.GetValue<long>(), result);
                    StartWatching();
                    return result;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException
                or ArgumentException or NotSupportedException or NullReferenceException or FormatException)
            {
                return null;
            }
        }

        private static string? ProjectOf(string ledgerPath)
        {
            string registry = Path.Combine(PortfolioRoot(), "repos.json");
            if (!File.Exists(registry)) return null;
            using var stream = new FileStream(registry, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using JsonDocument doc = JsonDocument.Parse(stream);
            foreach (JsonElement repo in doc.RootElement.GetProperty("repos").EnumerateArray())
            {
                if (!repo.TryGetProperty("path", out JsonElement path) || !repo.TryGetProperty("key", out JsonElement key)) continue;
                string? root = path.GetString();
                if (string.IsNullOrWhiteSpace(root)) continue;
                if (ledgerPath.StartsWith(Path.GetFullPath(root).TrimEnd('\\', '/') + "\\", StringComparison.OrdinalIgnoreCase))
                    return key.GetString();
            }
            return null;
        }

        // Call under Gate.
        private static JsonObject? Ask(string action, JsonObject args)
        {
            if (DateTime.UtcNow < _retryAt) return null;
            JsonObject? data = Asking.Call(action, args, AnswerMs, out bool broken);
            if (broken) _retryAt = DateTime.UtcNow + RetryAfter;
            return data;
        }

        private static string StatusLine()
        {
            if (Off) return "Ticket program: turned off (SZA_TICKET_ENGINE=off)";
            JsonObject? info;
            lock (Gate) info = Ask("info", new JsonObject());
            if (info == null) return "Ticket program: not running - the panel reads the ledger files";
            string last = info["lastCompare"] is JsonObject compare
                ? $"last comparison {compare["time"]}, {compare["differences"]} differences"
                : "no comparison yet";
            return $"Ticket program: running, version {info["version"]}, {info["rows"]?["ticket"]} rows, {last}";
        }

        private static void StartWatching()
        {
            if (Interlocked.Exchange(ref _watching, 1) != 0) return;
            new Thread(Watch) { IsBackground = true, Name = "pqtickets wait" }.Start();
        }

        // A wait holds its pipe for half a minute, so it has its own; it ends when the program does.
        private static void Watch()
        {
            var connection = new Connection();
            long? since = null;
            try
            {
                while (true)
                {
                    var args = new JsonObject { ["timeoutMs"] = WaitMs, ["kinds"] = new JsonArray("status", "row") };
                    if (since != null) args["since"] = since.Value;
                    JsonObject? data = connection.Call("wait", args, WaitMs + 5000, out _);
                    if (data == null) return;
                    since = data["change"]!.GetValue<long>();
                    if (data["timedOut"]?.GetValue<bool>() != true) TicketLedgerSource.RaiseChanged();
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("pqtickets wait ended: " + ex.Message);
            }
            finally
            {
                connection.Close();
                Interlocked.Exchange(ref _watching, 0);
            }
        }

        private sealed class Connection
        {
            private NamedPipeClientStream? _pipe;
            private StreamReader? _reader;
            private int _call;

            // broken: the program did not answer. A refusal of one request is not that.
            public JsonObject? Call(string action, JsonObject args, int timeoutMs, out bool broken)
            {
                broken = false;
                // A kept connection may belong to a program that was restarted since: one new connection is tried.
                for (int attempt = 0; attempt < 2; attempt++)
                {
                    bool kept = _pipe != null;
                    try
                    {
                        if (_pipe == null)
                        {
                            _pipe = new NamedPipeClientStream(".", PipeName(), PipeDirection.InOut,
                                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                            _pipe.Connect(ConnectMs);
                            _reader = new StreamReader(_pipe, new UTF8Encoding(false));
                        }
                        var request = new JsonObject
                        {
                            ["v"] = 1, ["id"] = ++_call, ["action"] = action, ["args"] = args.DeepClone(), ["caller"] = "panel",
                        };
                        byte[] bytes = Encoding.UTF8.GetBytes(request.ToJsonString() + "\n");
                        _pipe.Write(bytes, 0, bytes.Length);
                        var read = _reader!.ReadLineAsync();
                        if (!read.Wait(timeoutMs)) break;
                        if (read.Result == null)
                        {
                            Close();
                            if (kept) continue;
                            break;
                        }
                        var answer = JsonNode.Parse(read.Result) as JsonObject;
                        return answer?["ok"]?.GetValue<bool>() == true ? answer["data"] as JsonObject : null;
                    }
                    catch (Exception ex) when (ex is TimeoutException or IOException or UnauthorizedAccessException
                        or AggregateException or ObjectDisposedException or InvalidOperationException or JsonException)
                    {
                        Close();
                        if (!kept) break;
                    }
                }
                Close();
                broken = true;
                return null;
            }

            public void Close()
            {
                _pipe?.Dispose();
                _pipe = null;
                _reader = null;
            }
        }
    }
}
