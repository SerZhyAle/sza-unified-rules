// The writing actions: `update` changes one ticket by the harness's own update.ps1, `insert` and `capture` make new ones
// by insert.ps1 and capture-draft.ps1, each run in a warm PowerShell process the program keeps
// (lib/ticket-write-host.ps1). One queue per project puts the writes in order; the script takes the catalog lock
// of that project itself, the same named lock every writer takes, so no check and no ledger rule is repeated here.
// A change that needs more than the program covers answers supported:false before anything is written.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal sealed class Writer
{
    private static readonly TimeSpan Idle = TimeSpan.FromMinutes(15);
    private static readonly TimeSpan StartLimit = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan AnswerLimit = TimeSpan.FromMinutes(9);
    // A request made from inside another change (a release in a second project) holds that project's queue. It waits
    // only this long for this one, so two such requests in opposite directions never wait for each other for good.
    private static readonly TimeSpan NestedLimit = TimeSpan.FromSeconds(3);
    // With AnswerLimit less than the ten minutes a caller waits: no change is made for a caller that has gone.
    private static readonly TimeSpan QueueLimit = TimeSpan.FromSeconds(50);

    private sealed class Lane
    {
        public readonly SemaphoreSlim Gate = new(1, 1);
        public Host? Host;
        public DateTime Used;
    }

    private readonly Dictionary<string, Lane> _lanes = new(StringComparer.OrdinalIgnoreCase);

    private static string? Text(JsonObject o, string name) => o[name] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    private static JsonObject Unsupported(string reason) => new() { ["supported"] = false, ["reason"] = reason };

    /// <summary>The harness script each writing action runs.</summary>
    private static readonly Dictionary<string, string> Scripts = new(StringComparer.Ordinal)
    {
        ["update"] = "update.ps1",
        ["insert"] = "insert.ps1",
        ["capture"] = "capture-draft.ps1",
    };

    public async Task<JsonNode> Write(Project project, JsonObject args, string verb)
    {
        if (ModeStore.Of(project.Key).Write != "program") return Unsupported("mode");
        var harness = Text(args, "harness");
        var root = Text(args, "root");
        if (harness == null || root == null || args["params"] is not JsonObject change || args["env"] is not JsonObject env)
            throw new RequestError("bad-args", verb + " needs project, root, harness, params and env");
        static string Trim(string path) => Path.GetFullPath(path).TrimEnd('\\', '/');
        if (!string.Equals(Trim(root), Trim(project.Root), StringComparison.OrdinalIgnoreCase)) return Unsupported("root");
        if (!File.Exists(Path.Combine(harness, "lib", "ticket-write-host.ps1")) || !File.Exists(Path.Combine(harness, "spec_catalog", Scripts[verb])))
            return Unsupported("harness");

        Lane lane;
        lock (_lanes)
            if (!_lanes.TryGetValue(project.Key, out lane!)) _lanes[project.Key] = lane = new Lane();
        if (!await lane.Gate.WaitAsync(Text(env, "SZA_TICKET_IN_PROGRAM") == "1" ? NestedLimit : QueueLimit).ConfigureAwait(false))
            return Unsupported("busy");
        var asked = false;
        try
        {
            // CANONR-1577: the move is judged by the active scheme before the writer runs.
            var judged = verb == "update" ? Judge.Of(project, change, env) : Judgement.Open();
            if (judged.Refusal != null) return Refused(judged.Refusal);
            var stamp = Stamp(harness, root);
            if (lane.Host != null && (lane.Host.Stamp != stamp || !lane.Host.Alive))
            {
                lane.Host.Dispose();
                lane.Host = null;
            }
            lane.Host ??= await Host.Start(harness, root, stamp).ConfigureAwait(false);
            var request = new JsonObject { ["verb"] = verb, ["params"] = change.DeepClone(), ["env"] = env.DeepClone() };
            foreach (var name in new[] { "cwd", "processCwd" })
                if (Text(args, name) is { } folder) request[name] = folder;
            var variables = (JsonObject)request["env"]!;
            variables.Remove(Judge.ChecksVariable);
            if (judged.Checks.Count > 0) variables[Judge.ChecksVariable] = string.Join(";", judged.Checks);
            // A check-only run writes nothing, so the program makes it also for a change it leaves to the caller (-Sync),
            // whose own run would see neither the added checks nor a conditional refusal of the scheme.
            var host = lane.Host;
            Task<JsonNode> CheckOnly()
            {
                var probe = (JsonObject)request.DeepClone();
                var probed = (JsonObject)probe["params"]!;
                probed.Remove("Sync");
                probed["Check"] = true;
                return host.Ask(probe);
            }
            static bool Passed(JsonNode answer) =>
                Node.True(answer["supported"]) && answer["exit"] is JsonValue code && code.TryGetValue<int>(out var exit) && exit == 0;
            var named = change.ContainsKey("WriterScript");
            // A conditional refusal of the scheme: the scripts answer first, in their words. A named writer has no
            // check-only run and keeps its own judgement.
            if (judged.Deferred != null && !named)
            {
                var first = await CheckOnly().ConfigureAwait(false);
                return Passed(first) ? Refused(judged.Deferred) : first;
            }
            asked = true;
            var answer = await host.Ask(request).ConfigureAwait(false);
            if (judged.Checks.Count == 0 || Node.True(answer["supported"])) return answer;
            if (named)
                return Refused($"The scheme asks for checks on this move that {Text(change, "WriterScript")} cannot apply in this form. " +
                    "Run it without -Sync and SZA_SYNC_MODE=sync.");
            var check = await CheckOnly().ConfigureAwait(false);
            return Passed(check) ? answer : check;
        }
        catch (Exception e) when (e is IOException or OperationCanceledException or TimeoutException or System.Text.Json.JsonException
            or System.ComponentModel.Win32Exception or UnauthorizedAccessException or InvalidOperationException)
        {
            lane.Host?.Kill();
            lane.Host = null;
            // `host` tells the caller that the change may be made; before the warm process is asked nothing is.
            throw new RequestError(asked ? "host" : "host-start", e.Message);
        }
        finally
        {
            lane.Used = DateTime.UtcNow;
            lane.Gate.Release();
        }
    }

    /// <summary>A refusal of the program, in the form of a script run that refused.</summary>
    private static JsonObject Refused(string text) => new()
    {
        ["supported"] = true,
        ["exit"] = 1,
        ["output"] = new JsonArray(new JsonObject { ["s"] = "error", ["t"] = text }),
    };

    /// <summary>The check code a warm process has loaded: it is replaced when one of these files changes.</summary>
    private static string Stamp(string harness, string root)
    {
        long newest = 0, total = 0;
        var count = 0;
        var files = new[] { "spec_catalog", "lib" }
            .SelectMany(f => new DirectoryInfo(Path.Combine(harness, f)).EnumerateFiles("*.ps1", SearchOption.AllDirectories))
            .Append(new FileInfo(Path.Combine(harness, "_profile.ps1")))
            .Append(new FileInfo(Path.Combine(root, Project.ProfileName)));
        foreach (var file in files)
        {
            if (!file.Exists) continue;
            count++;
            total += file.Length;
            newest = Math.Max(newest, file.LastWriteTimeUtc.Ticks);
        }
        return harness + "|" + root + "|" + count + "|" + total + "|" + newest;
    }

    /// <summary>Ends the warm processes nobody has asked for a while.</summary>
    public void Sweep()
    {
        lock (_lanes)
            foreach (var lane in _lanes.Values)
            {
                if (!lane.Gate.Wait(0)) continue;
                if (lane.Host != null && DateTime.UtcNow - lane.Used > Idle)
                {
                    lane.Host.Dispose();
                    lane.Host = null;
                }
                lane.Gate.Release();
            }
    }

    public void Close()
    {
        lock (_lanes)
            foreach (var lane in _lanes.Values) lane.Host?.Dispose();
    }

    private sealed class Host : IDisposable
    {
        private readonly Process _process;
        private readonly NamedPipeServerStream _pipe;
        private readonly StreamReader _reader;

        private Host(Process process, NamedPipeServerStream pipe, string stamp)
        {
            _process = process;
            _pipe = pipe;
            _reader = new StreamReader(pipe, new UTF8Encoding(false));
            Stamp = stamp;
        }

        public string Stamp { get; }
        public bool Alive => !_process.HasExited && _pipe.IsConnected;

        public static async Task<Host> Start(string harness, string root, string stamp)
        {
            var name = "pqtickets-host-" + Environment.ProcessId + "-" + Guid.NewGuid().ToString("N");
            var pipe = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, 65536, 65536);
            Process? process = null;
            try
            {
                var info = new ProcessStartInfo("pwsh")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardInput = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    WorkingDirectory = root,
                };
                foreach (var a in new[] { "-NoProfile", "-NoLogo", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                    Path.Combine(harness, "lib", "ticket-write-host.ps1"), "-Pipe", name, "-Harness", harness, "-Root", root })
                    info.ArgumentList.Add(a);
                info.Environment["SZA_PROJECT_ROOT"] = root;
                info.Environment.Remove("SZA_PROFILE_PATH");
                process = Process.Start(info)!;
                process.StandardInput.Close();
                // Nothing is read from these; draining them keeps a chatty check from blocking the process.
                process.OutputDataReceived += (_, _) => { };
                process.ErrorDataReceived += (_, e) => { if (e.Data != null) Console.Error.WriteLine("write host: " + e.Data); };
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
                using var limit = new CancellationTokenSource(StartLimit);
                await pipe.WaitForConnectionAsync(limit.Token).ConfigureAwait(false);
                return new Host(process, pipe, stamp);
            }
            catch
            {
                try { process?.Kill(true); }
                catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
                pipe.Dispose();
                throw;
            }
        }

        public async Task<JsonNode> Ask(JsonObject request)
        {
            using var limit = new CancellationTokenSource(AnswerLimit);
            await _pipe.WriteAsync(Encoding.UTF8.GetBytes(request.ToJsonString() + "\n"), limit.Token).ConfigureAwait(false);
            await _pipe.FlushAsync(limit.Token).ConfigureAwait(false);
            var line = await _reader.ReadLineAsync(limit.Token).ConfigureAwait(false) ?? throw new IOException("the warm process ended");
            return JsonNode.Parse(line) ?? throw new IOException("the warm process gave no answer");
        }

        public void Kill()
        {
            try { _process.Kill(true); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
            Dispose();
        }

        // Closing the pipe ends the process at its next read; a change in work is never cut off by this.
        public void Dispose()
        {
            _pipe.Dispose();
            _process.Dispose();
        }
    }
}
