// pqtickets serve: one resident reader per user and portfolio root, asked over a named pipe.
// One request is one JSON line, one answer is one JSON line. It writes only below <portfolio root>/tickets/.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal sealed class RequestError : Exception
{
    public RequestError(string code, string message) : base(message) => Code = code;
    public string Code { get; }
    /// <summary>What the caller may still use of a refused call (Relay).</summary>
    public JsonObject? Detail { get; init; }
}

internal sealed class Server
{
    private const int MaxLine = 16 * 1024 * 1024;
    private const int LogLimit = 20000;
    private const int Listeners = 4;
    private static readonly TimeSpan SweepEvery = TimeSpan.FromSeconds(60);

    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)))[..16];

    public static string PipeName() =>
        "pqtickets-" + WindowsIdentity.GetCurrent().User!.Value + "-" + Hash(Portfolio.Root().TrimEnd('\\').ToLowerInvariant());

    // The writer connection loads and compares, the reader connection answers: a load never holds a question up.
    private readonly object _write = new();
    private readonly object _read = new();
    private readonly object _log = new();
    private Sqlite _writer = null!;
    private Sqlite _reader = null!;
    private Loader _loader = null!;
    private List<Project> _projects = new();
    private string _registry = "";
    private readonly Steps _steps = new();
    private readonly Writer _writes = new();
    private readonly Dictionary<string, Dictionary<string, TicketState>> _states = new();
    private readonly Dictionary<string, (long Size, long Time, JsonObject Data)> _rows = new();
    private readonly List<FileSystemWatcher> _watchers = new();

    private readonly List<Change> _changes = new();
    private long _seq = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
    private long _floor;
    private TaskCompletionSource _signal = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private readonly HashSet<string> _dirty = new();
    private bool _dirtyRegistry;
    private readonly AutoResetEvent _wake = new(false);
    private readonly CancellationTokenSource _stop = new();
    private int _answering;
    private bool _restart;

    private readonly DateTimeOffset _started = DateTimeOffset.Now;
    private DateTimeOffset _lastSweep = DateTimeOffset.Now;
    private JsonObject? _lastCompare;
    private Dictionary<string, Modes> _modes = new();

    public static int Serve()
    {
        using var mutex = new Mutex(false, @"Global\" + PipeName());
        bool mine;
        try { mine = mutex.WaitOne(0); }
        catch (AbandonedMutexException) { mine = true; }
        if (!mine)
        {
            Console.Error.WriteLine("pqtickets: already serving this portfolio");
            return 4;
        }
        RunAtNormalPriority();
        var exe = Environment.ProcessPath!;
        var restart = false;
        try
        {
            var server = new Server();
            server.Run(exe);
            restart = server._restart;
        }
        finally { mutex.ReleaseMutex(); }
        if (restart) Process.Start(new ProcessStartInfo(exe, "serve") { UseShellExecute = false, CreateNoWindow = true });
        return 0;
    }

    /// <summary>The task scheduler and a robot pass start a program below normal. Beside builds that fill the processor it
    /// then gets none for many seconds, and every waiting runner goes back to asking by processes.</summary>
    private static void RunAtNormalPriority()
    {
        try
        {
            using var self = Process.GetCurrentProcess();
            if (self.PriorityClass is ProcessPriorityClass.BelowNormal or ProcessPriorityClass.Idle) self.PriorityClass = ProcessPriorityClass.Normal;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { Console.Error.WriteLine("priority: " + e.Message); }
    }

    private void Run(string exe)
    {
        _floor = _seq;
        var path = Portfolio.StorePath();
        _writer = Store.Open(path);
        _reader = Store.Open(path);
        // The pipe opens before the files are read again (that takes tens of seconds): search, chain and now answer
        // from the store of the last run at once, every other action waits for the read.
        // A registry or profile that another program holds closed for a moment does not end the start.
        for (var attempt = 0; ; attempt++)
            try
            {
                _projects = Portfolio.Projects();
                break;
            }
            catch (IOException e) when (attempt < 60)
            {
                Console.Error.WriteLine("pqtickets: " + e.Message);
                Thread.Sleep(500);
            }
        for (var i = 0; i < Listeners; i++) _ = Accept(NewPipe());
        _modes = ModeStore.Read();
        Reconcile(false);
        _ready.TrySetResult();
        _lastCompare = LastLogLine();
        GC.Collect(GC.MaxGeneration, GCCollectionMode.Aggressive, true, true);

        // Text is indexed after the rows: a first build takes minutes, and the first sweep does it.
        _indexing = true;
        var ownName = Path.GetFileNameWithoutExtension(exe);
        var ownTime = File.GetLastWriteTimeUtc(exe);
        var next = DateTime.UtcNow;
        while (!_stop.IsCancellationRequested)
        {
            var wait = next - DateTime.UtcNow;
            lock (_retry)
                if (_retry.Count > 0 && _retry.Values.Min(r => r.Due) - DateTime.UtcNow is var due && due < wait) wait = due;
            _wake.WaitOne(wait > TimeSpan.Zero ? wait : TimeSpan.Zero);
            if (_stop.IsCancellationRequested) break;
            Thread.Sleep(30); // one write is several events
            try
            {
                Drain();
                if (_rearm)
                {
                    _rearm = false;
                    Watch();
                }
                RetryDue();
                CheckModes();
                _writes.Sweep();
                if (DateTime.UtcNow < next) continue;
                next = DateTime.UtcNow + SweepEvery;
                Reconcile(true);
                _lastSweep = DateTimeOffset.Now;
                if (CompareDue()) RunComparison();
                // Only the published program replaces itself, not a dll run by dotnet.
                if (ownName == "pqtickets" && File.Exists(exe) && File.GetLastWriteTimeUtc(exe) != ownTime
                    && DateTime.UtcNow - File.GetLastWriteTimeUtc(exe) > TimeSpan.FromSeconds(5))
                {
                    _restart = true;
                    _stop.Cancel();
                }
            }
            catch (Exception e) { Console.Error.WriteLine("pqtickets: " + e.Message); }
        }
        var clock = Stopwatch.StartNew();
        // A change in work gets longer than a question: its answer tells the caller not to make it a second time.
        while (Volatile.Read(ref _answering) > 0 && clock.ElapsedMilliseconds < 30000) Thread.Sleep(10);
        _writes.Close();
        foreach (var w in _watchers) w.Dispose();
    }

    // ---- following the files

    private void Drain()
    {
        List<string> keys;
        bool registry;
        lock (_dirty)
        {
            keys = _dirty.ToList();
            _dirty.Clear();
            registry = _dirtyRegistry;
            _dirtyRegistry = false;
        }
        if (registry) Reconcile(false);
        foreach (var key in keys)
            if (_projects.FirstOrDefault(p => p.Key == key) is { } project) Refresh(project);
    }

    /// <summary>A mode set by any caller reaches waiting clients as a change of its project, with no ticket id.</summary>
    private void CheckModes()
    {
        var now = ModeStore.Read();
        var moved = now.Keys.Union(_modes.Keys)
            .Where(k => now.GetValueOrDefault(k, Modes.Files) != _modes.GetValueOrDefault(k, Modes.Files)).ToList();
        _modes = now;
        foreach (var key in moved) Publish(key, new (string, string[], string?)[] { ("", new[] { "mode" }, null) });
    }

    private static string Signature(List<Project> projects) =>
        string.Join("\n", projects.Select(p => p.Key + "|" + p.Root + "|" + p.Prefix + "|" + string.Join("|", p.Ledgers.Select(l => l.Relative))));

    /// <summary>The registry first; then, on a start or a sweep, every project.</summary>
    private void Reconcile(bool sweep)
    {
        List<Project> projects;
        try { projects = Portfolio.Projects(); }
        catch (Exception e) when (_projects.Count > 0 && e is IOException or JsonException or InvalidOperationException) { projects = _projects; }
        var signature = Signature(projects);
        var changed = signature != _registry;
        if (changed)
        {
            lock (_write)
            {
                var first = _loader == null;
                _projects = projects;
                _registry = signature;
                _loader = new Loader(_writer, projects);
                var stored = _writer.Rows("select key from project").Select(r => (string)r[0]!);
                foreach (var gone in stored.Union(_states.Keys).Where(k => projects.All(p => p.Key != k)).ToList())
                {
                    _writer.Rows("begin immediate");
                    _loader.Remove(gone);
                    TextIndex.Remove(_writer, gone);
                    _writer.Rows("commit");
                    if (_states.Remove(gone, out var state)) Publish(gone, Steps.Diff(state, new()));
                    lock (_rows)
                        foreach (var k in _rows.Keys.Where(k => k.StartsWith(gone + "|")).ToList()) _rows.Remove(k);
                }
                // Links name other projects, so another registry means every file is read again.
                foreach (var project in projects) Refresh(project, baseline: first, force: true, link: false);
                // Once for all of them: every project was built anew.
                try { _loader.LinkSiblings(); }
                catch (SqliteException e) { Console.Error.WriteLine("sibling links: " + e.Message); }
            }
            Watch();
        }
        else if (sweep)
        {
            // A watcher holds the folder it was made on: a folder removed and made anew is not that one. Every sweep
            // makes them again, before the files are read, so nothing falls between.
            Watch();
            // The watcher already indexes what it sees; the walk over every text file is for what it missed.
            var walk = _sweeps++ % 5 == 0;
            foreach (var project in projects) Refresh(project, text: walk);
            try { lock (_write) TextIndex.LoadPasses(_writer); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or SqliteException) { Console.Error.WriteLine("passes: " + e.Message); }
            _indexed = true;
        }
    }

    private readonly Dictionary<string, (int Count, double Ms)> _cost = new();

    private bool _indexing;
    private int _sweeps;
    private readonly TaskCompletionSource _ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private volatile bool _indexed;

    /// <summary>Reads the changed files of a project into the store. False: the store may still be behind them.</summary>
    private bool Refresh(Project project, bool baseline = false, bool force = false, bool text = true, bool link = true)
    {
        lock (_write)
        {
            var clock = Stopwatch.StartNew();
            try
            {
                var load = _loader.Load(project, force);
                if (load.Changed && link && _loader.SiblingsDue) _loader.LinkDueSiblings();
                var whole = load.Unread == 0;
                var now = _steps.Snapshot(_writer, project);
                var known = _states.TryGetValue(project.Key, out var was);
                _states[project.Key] = now;
                if (!baseline) Publish(project.Key, Steps.Diff(known ? was! : new(), now));
                // After the change is published: indexing never delays a waiting call.
                var walked = _indexing && text;
                if (walked) whole &= TextIndex.Refresh(_writer, project);
                Retry(project.Key, whole, walked);
                return true;
            }
            // Whatever goes wrong stays with its project: the others are read, and this one is tried again.
            catch (Exception e) when (e is not OutOfMemoryException)
            {
                Console.Error.WriteLine($"{project.Key}: {(e is AggregateException a ? a.InnerException?.Message : e.Message)}");
                Retry(project.Key, false, false);
                return false;
            }
            finally
            {
                lock (_cost)
                {
                    var was = _cost.GetValueOrDefault(project.Key);
                    _cost[project.Key] = (was.Count + 1, was.Ms + clock.Elapsed.TotalMilliseconds);
                }
            }
        }
    }

    // Projects with a file that could not be read, and when to look again: no event says it opened.
    private readonly Dictionary<string, (DateTime Due, int Tries)> _retry = new();

    private void Retry(string key, bool whole, bool walked)
    {
        lock (_retry)
        {
            if (whole)
            {
                if (walked) _retry.Remove(key);
                return;
            }
            // The wait doubles with each failed retry, up to a minute; a look an event asked for meanwhile counts none.
            var known = _retry.TryGetValue(key, out var was);
            if (known && was.Due > DateTime.UtcNow) return;
            var tries = was.Tries + 1;
            _retry[key] = (DateTime.UtcNow.AddSeconds(Math.Min(60, 1 << Math.Min(tries - 1, 6))), tries);
        }
    }

    private void RetryDue()
    {
        List<string> due;
        lock (_retry) due = _retry.Where(r => r.Value.Due <= DateTime.UtcNow).Select(r => r.Key).ToList();
        foreach (var key in due)
            if (_projects.FirstOrDefault(p => p.Key == key) is { } project) Refresh(project);
            else lock (_retry) _retry.Remove(key);
    }

    private void Publish(string project, IEnumerable<(string Id, string[] Kinds, string? Status)> found)
    {
        var list = found.ToList();
        if (list.Count == 0) return;
        TaskCompletionSource signal;
        lock (_log)
        {
            foreach (var c in list) _changes.Add(new Change(++_seq, project, c.Id, c.Kinds, c.Status));
            if (_changes.Count > LogLimit)
            {
                var drop = _changes.Count - LogLimit;
                _floor = _changes[drop - 1].Seq;
                _changes.RemoveRange(0, drop);
            }
            signal = _signal;
            _signal = new(TaskCreationOptions.RunContinuationsAsynchronously);
        }
        signal.TrySetResult();
    }

    private void Mark(string? key)
    {
        lock (_dirty)
        {
            if (key == null) _dirtyRegistry = true;
            else _dirty.Add(key);
        }
        _wake.Set();
    }

    private readonly HashSet<string> _lost = new(StringComparer.OrdinalIgnoreCase);
    private volatile bool _rearm;

    private void Watch()
    {
        var before = _watchers.ToList();
        _watchers.Clear();
        if (Directory.Exists(ModeStore.Folder()))
        {
            var modes = new FileSystemWatcher(ModeStore.Folder(), ModeStore.FileName) { EnableRaisingEvents = false };
            modes.Changed += (_, _) => _wake.Set();
            modes.Created += (_, _) => _wake.Set();
            modes.Renamed += (_, _) => _wake.Set();
            modes.Deleted += (_, _) => _wake.Set();
            modes.EnableRaisingEvents = true;
            _watchers.Add(modes);
            // A moved scheme pointer: every project is looked at again, between two requests.
            var schemes = new FileSystemWatcher(ModeStore.Folder(), SchemeStore.FileName);
            FileSystemEventHandler moved = (_, _) => { foreach (var p in _projects) Mark(p.Key); };
            schemes.Changed += moved;
            schemes.Created += moved;
            schemes.Renamed += (_, _) => { foreach (var p in _projects) Mark(p.Key); };
            schemes.EnableRaisingEvents = true;
            _watchers.Add(schemes);
        }
        Add(Portfolio.Root(), "repos.json", false, null);
        foreach (var project in _projects)
        {
            Add(project.Root, Project.ProfileName, false, null);
            foreach (var folder in project.Ledgers.Select(l => Path.GetDirectoryName(project.Full(l.Relative))!).Distinct(StringComparer.OrdinalIgnoreCase))
                Add(folder, "*", !string.Equals(folder.TrimEnd('\\'), project.Root.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase), project.Key);
        }
        // The new ones stand before the old ones go.
        foreach (var w in before) w.Dispose();

        void Add(string folder, string filter, bool deep, string? key)
        {
            if (!Directory.Exists(folder))
            {
                lock (_lost) _lost.Add(folder);
                return;
            }
            // A folder that is back was not watched while it was away: its project is read again.
            bool back;
            lock (_lost) back = _lost.Remove(folder);
            if (back) Mark(key);
            try
            {
                var w = new FileSystemWatcher(folder, filter)
                {
                    IncludeSubdirectories = deep,
                    InternalBufferSize = 32 * 1024,
                    NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size,
                };
                FileSystemEventHandler on = (_, e) =>
                {
                    // Folders and every file whose text is indexed (tickets, ledgers and profiles among them).
                    if (Path.GetExtension(e.Name) is not { Length: > 0 } extension || TextIndex.TextTypes.Contains(extension)) Mark(key);
                };
                w.Changed += on;
                w.Created += on;
                w.Deleted += on;
                w.Renamed += (_, _) => Mark(key);
                w.Error += (_, e) =>
                {
                    // A watcher that lost its folder is made again at once; one that only overflowed still stands.
                    if (e.GetException() is not InternalBufferOverflowException)
                    {
                        lock (_lost) _lost.Add(folder);
                        _rearm = true;
                    }
                    Mark(key);
                };
                w.EnableRaisingEvents = true;
                _watchers.Add(w);
            }
            catch (Exception e) when (e is IOException or ArgumentException) { Console.Error.WriteLine($"{folder}: not watched, the sweep covers it ({e.Message})"); }
        }
    }

    // ---- the comparison

    private static JsonObject? LastLogLine()
    {
        try
        {
            var line = File.Exists(Query.LogPath()) ? File.ReadLines(Query.LogPath()).LastOrDefault(l => l.Length > 0) : null;
            return line == null ? null : JsonNode.Parse(line) as JsonObject;
        }
        catch (Exception e) when (e is IOException or JsonException) { return null; }
    }

    private bool CompareDue() =>
        LastLogLine()?["time"]?.GetValue<string>() is not { } time || !DateTimeOffset.TryParse(time, out var at) || DateTimeOffset.Now - at > TimeSpan.FromDays(1);

    private JsonObject RunComparison()
    {
        List<Comparison> results;
        long ms;
        lock (_write)
        {
            var clock = Stopwatch.StartNew();
            results = _projects.Select(p => Comparer.Run(_writer, _loader, p)).ToList();
            ms = clock.ElapsedMilliseconds;
        }
        // The scripts take seconds: no change of a ticket waits for them.
        var line = Query.LogComparison(results, ms, Query.CompareNext(_projects, p => Picker.Next(p, Array.Empty<string>(), compare: true)));
        _lastCompare = (JsonObject)line.DeepClone();
        return line;
    }

    /// <summary>The queue of one project, or of every project under its key.</summary>
    private JsonNode Next(JsonObject args)
    {
        var exclude = Node.Strings(args["exclude"]).ToArray();
        var compare = Node.True(args["compare"]);
        if (Text(args, "project") is { } key) return Picker.Next(Find(key), exclude, compare);
        var all = new JsonObject();
        foreach (var project in _projects) all[project.Key] = Picker.Next(project, exclude, compare);
        return new JsonObject { ["projects"] = all };
    }

    // ---- the pipe

    private static NamedPipeServerStream NewPipe() => new(PipeName(), PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
        PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, 65536, 65536);

    private async Task Accept(NamedPipeServerStream pipe)
    {
        while (!_stop.IsCancellationRequested)
        {
            try { await pipe.WaitForConnectionAsync(_stop.Token).ConfigureAwait(false); }
            catch (OperationCanceledException) { break; }
            catch (IOException)
            {
                pipe.Dispose();
                pipe = NewPipe();
                continue;
            }
            var connected = pipe;
            pipe = NewPipe();
            _ = Task.Run(() => Talk(connected));
        }
        pipe.Dispose();
    }

    private async Task Talk(NamedPipeServerStream pipe)
    {
        using (pipe)
        {
            var buffer = new byte[65536];
            var line = new MemoryStream();
            try
            {
                int read;
                while ((read = await pipe.ReadAsync(buffer, _stop.Token).ConfigureAwait(false)) > 0)
                {
                    var from = 0;
                    while (from < read)
                    {
                        var lf = Array.IndexOf(buffer, (byte)'\n', from, read - from);
                        var end = lf < 0 ? read : lf;
                        if (line.Length + end - from > MaxLine)
                        {
                            await Send(pipe, Failure(null, "line-too-long", "a request line holds at most 16 MiB")).ConfigureAwait(false);
                            pipe.WaitForPipeDrain();
                            return;
                        }
                        line.Write(buffer, from, end - from);
                        from = end + 1;
                        if (lf < 0) break;
                        var request = line.ToArray();
                        line = new MemoryStream();
                        Interlocked.Increment(ref _answering);
                        bool stop;
                        try
                        {
                            var (answer, asked) = await Answer(request).ConfigureAwait(false);
                            stop = asked;
                            await Send(pipe, answer).ConfigureAwait(false);
                        }
                        finally { Interlocked.Decrement(ref _answering); }
                        if (stop)
                        {
                            _stop.Cancel();
                            _wake.Set();
                            return;
                        }
                    }
                }
            }
            catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException) { }
        }
    }

    private static async Task Send(NamedPipeServerStream pipe, JsonObject answer)
    {
        // An answer without `v` goes to an agent (Relay).
        var line = answer.ContainsKey("v") ? answer.ToJsonString() : answer.ToJsonString(Relay.Readable);
        await pipe.WriteAsync(Encoding.UTF8.GetBytes(line + "\n")).ConfigureAwait(false);
        await pipe.FlushAsync().ConfigureAwait(false);
    }

    private static JsonObject Failure(JsonNode? id, string code, string message) =>
        new() { ["v"] = 1, ["id"] = id, ["ok"] = false, ["error"] = new JsonObject { ["code"] = code, ["message"] = message } };

    private async Task<(JsonObject, bool)> Answer(byte[] line)
    {
        var clock = Stopwatch.StartNew();
        JsonNode? id = null;
        try
        {
            JsonObject? request;
            try { request = JsonNode.Parse(line) as JsonObject; }
            catch (JsonException e) { throw new RequestError("bad-request", e.Message); }
            if (request == null) throw new RequestError("bad-request", "a request is one JSON object");
            if (request.ContainsKey("relayVersion")) return (await Relayed(request, clock).ConfigureAwait(false), false);
            id = request["id"]?.DeepClone();
            var action = Text(request, "action") ?? throw new RequestError("bad-request", "no action");
            var args = request["args"] as JsonObject ?? new JsonObject();
            // A change needs the registry only, never the store: it does not wait for the first read.
            if (action is not ("search" or "chain" or "now" or "update" or "insert" or "capture" or "next" or "statuses" or "record")) await _ready.Task.ConfigureAwait(false);
            JsonNode data = action switch
            {
                "help" => Help(),
                "info" => Info(),
                "get" => Get(args),
                "rows" => Rows(args),
                "counts" => Counts(),
                "search" => Search(args),
                "chain" => Ticket(args, (db, project, ticket) => Ask.Chain(db, project, ticket, FlowsOf())),
                "now" => Ticket(args, (db, project, ticket) => Ask.Now(db, project, ticket, FlowsOf())),
                "next" => Next(args),
                "statuses" => Picker.Statuses(Find(Text(args, "project"))),
                "record" => Picker.Record(Find(Text(args, "project")), Text(args, "id") ?? throw new RequestError("bad-args", "no id")),
                "wait" => await Wait(args).ConfigureAwait(false),
                "compare" => RunComparison(),
                "update" or "insert" or "capture" => await _writes.Write(Find(Text(args, "project")), args, action).ConfigureAwait(false),
                "stop" => new JsonObject { ["stopping"] = true },
                _ => throw new RequestError("unknown-action", "no action " + action + "; action help lists them"),
            };
            return (new JsonObject { ["v"] = 1, ["id"] = id, ["ok"] = true, ["data"] = data, ["ms"] = Math.Round(clock.Elapsed.TotalMilliseconds, 2) }, action == "stop");
        }
        catch (RequestError e) { return (Failure(id, e.Code, e.Message), false); }
        catch (Exception e) { return (Failure(id, "internal", e.Message), false); }
    }

    /// <summary>A call of an agent through FileDO (contract LOCAL-RELAY). Only the actions of Relay are open to it.</summary>
    private async Task<JsonObject> Relayed(JsonObject request, Stopwatch clock)
    {
        RequestError fault;
        try
        {
            var (action, args) = Relay.Read(request);
            var caller = request["caller"] as JsonObject;
            JsonNode data = action switch
            {
                "help" => Relay.Help(),
                "search" => Search(args),
                "chain" => Ticket(args, (db, project, ticket) => Ask.Chain(db, project, ticket, FlowsOf())),
                "now" => Ticket(args, (db, project, ticket) => Ask.Now(db, project, ticket, FlowsOf())),
                "draft" => await Relay.Draft(args, caller, _projects).ConfigureAwait(false),
                "status" => await RelayedStatus(args, caller).ConfigureAwait(false),
                _ => await RelayedGet(args).ConfigureAwait(false),
            };
            return new JsonObject { ["ok"] = true, ["data"] = data, ["ms"] = Math.Round(clock.Elapsed.TotalMilliseconds, 2) };
        }
        catch (RequestError e) { fault = e; }
        catch (Exception e) { fault = new RequestError("internal", e.Message); }
        var answer = new JsonObject { ["ok"] = false, ["error"] = new JsonObject { ["code"] = fault.Code, ["message"] = fault.Message } };
        if (fault.Detail != null) answer["data"] = fault.Detail;
        return answer;
    }

    /// <summary>The ticket from the files as they are now, with the full path of its file.</summary>
    private async Task<JsonObject> RelayedGet(JsonObject args)
    {
        await _ready.Task.ConfigureAwait(false);
        var ticket = Get(new JsonObject { ["id"] = Text(args, "id"), ["fresh"] = true }).AsObject();
        ticket.Remove("row");
        ticket.Remove("fresh");
        if (Text(ticket, "file") is { Length: > 0 } file) ticket["path"] = Find(Text(ticket, "project")).Full(file);
        return ticket;
    }

    private async Task<JsonObject> RelayedStatus(JsonObject args, JsonObject? caller)
    {
        var (key, id) = Name(args);
        if (id == null) throw new RequestError("bad-args", "status needs the id as <key>:<id>");
        var project = Find(key);
        var data = await Relay.Status(args, caller, _projects, project, id).ConfigureAwait(false);
        // What stands in the files after the change, not what was asked for.
        if (!_ready.Task.IsCompleted || Node.True(args["check"])) return data;
        var now = await RelayedGet(new JsonObject { ["id"] = project.Key + ":" + id }).ConfigureAwait(false);
        foreach (var name in new[] { "id", "status", "file", "path" }) data[name] = now[name]?.DeepClone();
        return data;
    }

    private static string? Text(JsonObject o, string name) => o[name] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    private static long? Number(JsonObject o, string name) => o[name] is JsonValue v && v.TryGetValue<long>(out var n) ? n : null;

    private Project Find(string? key) => _projects.FirstOrDefault(p => string.Equals(p.Key, key, StringComparison.OrdinalIgnoreCase))
        ?? throw new RequestError("bad-args", key == null ? "no project is named and the id does not tell it: use <key>:<id>" : "no registered project " + key);

    /// <summary>An id without its project belongs to the project that has its prefix.</summary>
    private (string? Project, string? Id) Name(JsonObject args)
    {
        var id = Text(args, "id");
        var colon = id?.IndexOf(':') ?? -1;
        if (colon > 0) return (id![..colon], id[(colon + 1)..]);
        var key = Text(args, "project");
        var dash = id?.IndexOf('-') ?? -1;
        if (key == null && dash > 0) key = _projects.FirstOrDefault(p => p.Prefix.Equals(id![..dash], StringComparison.OrdinalIgnoreCase))?.Key;
        return (key, id);
    }

    private static JsonNode Help() => new JsonObject
    {
        ["help"] = "every action with its arguments",
        ["info"] = "no arguments: version, process, projects, row counts, modes, last sweep, last comparison, change number",
        ["get"] = "project, id (or id as <key>:<id>): one ticket; a former or spent id is found too; fresh: true reads changed files first",
        ["rows"] = "project, ledger (active|archive): the ledger rows byte for byte and the stamp of their file",
        ["counts"] = "no arguments: tickets by project, ledger and status",
        ["search"] = "words, project, status (or open), category, type, since (yyyy-MM-dd or yyyy-MM-dd HH:mm), cites (<key>:<id> or a text), waits (<key>:<id> or any), field (id=value), link (type), limit (20), maxBytes (4096): best tickets; a value it does not know is bad-args",
        ["chain"] = "id as <key>:<id>: what blocks a ticket and what waits for it, its parents and children, and the parts of its record, across projects; total counts all, a list holds 100",
        ["now"] = "id as <key>:<id>: status, what it waits for, open steps, blockers, questions, last audit, the parts of its record",
        ["wait"] = "since, project, id, kinds (status|steps|content|row|mode), timeoutMs: holds until a change",
        ["next"] = "project (or every project), exclude, compare: the queue in the answer shape of spec-next-preflight.ps1 -Format json; supported:false says why the scripts must be asked",
        ["statuses"] = "project: the status of every ticket, archive included, from the ledger files as they are now; supported:false as in next",
        ["record"] = "project, id: the ledger row of a ticket from the files as they are now (null: none); supported:false as in next",
        ["compare"] = "no arguments: compare the store with the files and next with today's picker, and log one line",
        ["update"] = "project, root, harness, params (those of update.ps1), env: change one ticket when the write mode is program; supported:false says why not",
        ["insert"] = "project, root, harness, params (those of insert.ps1), env, cwd, processCwd: a new ledger row when the write mode is program",
        ["capture"] = "the same with params of capture-draft.ps1: new tickets with their files, one or a batch",
        ["stop"] = "no arguments: end the program",
    };

    private JsonNode Info()
    {
        var projects = new JsonArray();
        foreach (var p in _projects) projects.Add((JsonNode)JsonValue.Create(p.Key)!);
        var rows = new JsonObject();
        lock (_read)
            foreach (var table in new[] { "ticket", "link", "attr", "alias" }) rows[table] = (long)_reader.Rows($"select count(*) from {table}")[0][0]!;
        using var self = Process.GetCurrentProcess();
        long change;
        lock (_log) change = _seq;
        var cost = new JsonObject();
        lock (_cost)
            foreach (var (key, c) in _cost) cost[key] = new JsonObject { ["refreshes"] = c.Count, ["ms"] = Math.Round(c.Ms) };
        var modes = new JsonObject();
        var set = ModeStore.Read();
        foreach (var p in _projects) modes[p.Key] = set.GetValueOrDefault(p.Key, Modes.Files).ToJson();
        return new JsonObject
        {
            ["modes"] = modes,
            ["cost"] = cost,
            ["version"] = Query.Version,
            ["indexed"] = _indexed,
            ["pid"] = Environment.ProcessId,
            ["started"] = _started.ToString("o"),
            ["projects"] = projects,
            ["rows"] = rows,
            ["change"] = change,
            ["lastSweep"] = _lastSweep.ToString("o"),
            ["lastCompare"] = _lastCompare?.DeepClone(),
            ["workingSetMb"] = self.WorkingSet64 / (1024 * 1024),
            ["cpuSeconds"] = Math.Round(self.TotalProcessorTime.TotalSeconds, 2),
        };
    }

    private JsonNode Search(JsonObject args)
    {
        lock (_read)
        {
            var result = Ask.Search(_reader, args, FlowsOf());
            if (!_indexed) result["indexing"] = true;
            return result;
        }
    }

    /// <summary>The flow of each project, looked up once per request.</summary>
    private Func<string, Flow> FlowsOf()
    {
        var seen = new Dictionary<string, Flow>();
        var pointers = SchemeStore.Read();
        return key => seen.TryGetValue(key, out var flow) ? flow
            : seen[key] = _projects.FirstOrDefault(p => p.Key == key) is { } project ? Flows.Of(project, pointers) : Flows.BuiltIn;
    }

    private JsonNode Ticket(JsonObject args, Func<Sqlite, string, string, JsonObject> ask)
    {
        var (key, id) = Name(args);
        if (id == null) throw new RequestError("bad-args", "needs the id as <key>:<id>");
        var project = Find(key);
        lock (_read) return ask(_reader, project.Key, id);
    }

    private JsonNode Get(JsonObject args)
    {
        var (key, id) = Name(args);
        if (id == null) throw new RequestError("bad-args", "get needs project and id");
        var project = Find(key);
        // The runner decides by this row right after a pass, so the watcher's delay must not show (CANONR-1525).
        var fresh = Node.True(args["fresh"]);
        if (fresh)
        {
            if (!Refresh(project, text: false)) throw new RequestError("not-fresh", $"the files of {project.Key} are not read");
            Mark(project.Key);
        }
        lock (_read)
        {
            var found = Query.Lookup(_reader, project.Key, id);
            if (found.Count == 0) throw new RequestError("not-found", $"no ticket {project.Key}:{id}");
            var (ticketKey, ticket) = found.OrderBy(f => Order((string)f.Ticket["alias"]!)).First();
            var r = _reader.Rows("select row, file from ticket where key=?", ticketKey)[0];
            ticket["project"] = project.Key;
            ticket["spent"] = (string)ticket["alias"]! == "spent";
            ticket["row"] = r[0] is byte[] row ? Encoding.UTF8.GetString(row) : null;
            ticket["file"] = r[1] as string;
            if (fresh) ticket["fresh"] = true;
            return ticket;
        }

        static int Order(string alias) => alias == "display" ? 0 : alias == "former" ? 1 : 2;
    }

    private JsonNode Rows(JsonObject args)
    {
        var project = Find(Text(args, "project"));
        var kind = Text(args, "ledger") ?? "active";
        var ledger = project.Ledgers.FirstOrDefault(l => l.Kind == kind && kind != "burned")
            ?? throw new RequestError("bad-args", "ledger is active or archive");
        var path = project.Full(ledger.Relative);
        var cacheKey = project.Key + "|" + kind;
        var looked = DateTime.UtcNow;
        var file = new FileInfo(path);
        var (size, time) = file.Exists ? (file.Length, file.LastWriteTimeUtc.Ticks) : (-1L, 0L);
        lock (_rows)
            if (_rows.TryGetValue(cacheKey, out var hit) && hit.Size == size && hit.Time == time) return hit.Data.DeepClone();
        lock (_write)
        {
            // The file may be newer than the store: read it before answering.
            Refresh(project, text: false);
            Mark(project.Key);
            var (bytes, rows) = Columns.Rebuild(_writer, project.Key, kind);
            var list = new JsonArray();
            foreach (var row in rows) list.Add((JsonNode)JsonValue.Create(Encoding.UTF8.GetString(row.Body))!);
            var data = new JsonObject
            {
                ["project"] = project.Key,
                ["ledger"] = kind,
                ["file"] = path,
                ["size"] = size,
                ["mtimeTicks"] = time,
                ["sha256"] = size < 0 ? null : Convert.ToHexString(SHA256.HashData(bytes)),
                ["rows"] = list,
            };
            if (size < 0 || Portfolio.Settled(time, looked))
                lock (_rows) _rows[cacheKey] = (size, time, data);
            return data.DeepClone();
        }
    }

    private JsonNode Counts()
    {
        var result = new JsonObject();
        lock (_read)
            foreach (var r in _reader.Rows("select project, ledger, coalesce(status,''), count(*) from ticket where ledger<>'burned' group by 1,2,3 order by 1,2,3"))
            {
                if (result[(string)r[0]!] is not JsonObject project) result[(string)r[0]!] = project = new JsonObject();
                if (project[(string)r[1]!] is not JsonObject ledger) project[(string)r[1]!] = ledger = new JsonObject();
                ledger[r[2]!.ToString()!] = (long)r[3]!;
            }
        return result;
    }

    private async Task<JsonNode> Wait(JsonObject args)
    {
        var (key, id) = Name(args);
        if (id != null && key == null) throw new RequestError("bad-args", "a ticket needs its project");
        Project? project = key == null ? null : Find(key);
        if (id != null)
            lock (_read)
            {
                var found = Query.Lookup(_reader, project!.Key, id);
                id = found.Select(f => (string?)f.Ticket["id"]).FirstOrDefault() ?? id;
            }
        var kinds = (args["kinds"] as JsonArray)?.Select(k => k?.ToString() ?? "").ToHashSet();
        var timeout = Math.Clamp(Number(args, "timeoutMs") ?? 30000, 0, 3600000);
        var clock = Stopwatch.StartNew();
        long since;
        lock (_log) since = Number(args, "since") ?? _seq;
        while (true)
        {
            Task signal;
            var reset = false;
            List<Change> found = new();
            long change;
            lock (_log)
            {
                change = _seq;
                signal = _signal.Task;
                // A number from another run of the program, or older than the log: the caller reads again.
                if (since < _floor || since > _seq) reset = true;
                else
                    found = _changes.Where(c => c.Seq > since && (key == null || c.Project == key) && (id == null || c.Id == id)
                        && (kinds == null || c.Kinds.Any(kinds.Contains))).ToList();
            }
            var left = timeout - clock.ElapsedMilliseconds;
            if (reset || found.Count > 0 || left <= 0 || _stop.IsCancellationRequested)
                return Waited(change, reset, found, project, id);
            try { await signal.WaitAsync(TimeSpan.FromMilliseconds(left), _stop.Token).ConfigureAwait(false); }
            catch (Exception e) when (e is TimeoutException or OperationCanceledException) { }
        }
    }

    private JsonNode Waited(long change, bool reset, List<Change> found, Project? project, string? id)
    {
        var tickets = new JsonArray();
        foreach (var group in found.Where(c => c.Id.Length > 0).GroupBy(c => (c.Project, c.Id)))
        {
            var kinds = new JsonArray();
            foreach (var k in group.SelectMany(c => c.Kinds).Distinct()) kinds.Add((JsonNode)JsonValue.Create(k)!);
            tickets.Add((JsonNode)new JsonObject { ["project"] = group.Key.Project, ["id"] = group.Key.Id, ["kinds"] = kinds, ["status"] = group.Last().Status });
        }
        var result = new JsonObject
        {
            ["change"] = change,
            ["timedOut"] = !reset && found.Count == 0,
            ["reset"] = reset,
            ["tickets"] = tickets,
        };
        var switched = found.Where(c => c.Id.Length == 0).Select(c => c.Project).Distinct().ToList();
        if (switched.Count > 0)
        {
            var modes = new JsonObject();
            var set = ModeStore.Read();
            foreach (var key in switched) modes[key] = set.GetValueOrDefault(key, Modes.Files).ToJson();
            result["modes"] = modes;
        }
        if (project != null && id != null)
        {
            string? status = null, file = null;
            lock (_read)
                if (_reader.Rows("select status, file from ticket where project=? and id=? and ledger<>'burned' order by ledger", project.Key, id) is { Count: > 0 } r)
                    (status, file) = (r[0][0]?.ToString(), r[0][1] as string);
            var steps = string.IsNullOrWhiteSpace(file) ? null : _steps.Count(project.Full(file)).Done;
            result["ticket"] = new JsonObject { ["project"] = project.Key, ["id"] = id, ["status"] = status, ["steps"] = steps is int n ? JsonValue.Create(n) : null };
        }
        return result;
    }

    // ---- pqtickets stop

    public static int Stop()
    {
        using var pipe = new NamedPipeClientStream(".", PipeName(), PipeDirection.InOut, PipeOptions.CurrentUserOnly);
        try { pipe.Connect(500); }
        catch (TimeoutException)
        {
            Console.WriteLine("pqtickets: not running");
            return 0;
        }
        pipe.Write(Encoding.UTF8.GetBytes("{\"v\":1,\"id\":1,\"action\":\"stop\"}\n"));
        using var reader = new StreamReader(pipe);
        Console.WriteLine(reader.ReadLine());
        return 0;
    }
}
