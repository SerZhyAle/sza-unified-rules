// pqtickets scheme check <file> | activate <file> --project k|--all | back --project k|--all | show
// Exit 0: accepted or done. 1: refused. 2: usage. 3: a file or the registry is unusable.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Threading;

namespace PQShell.Tickets;

internal static class SchemeCommand
{
    private const string Usage = "usage: pqtickets scheme check <file> [--project <key>] [--days <n>] [--json] | activate <file> --project <key> | --all | back --project <key> | --all | show [--project <key>] [--json]";

    private static int Fail(string message, int code)
    {
        Console.Error.WriteLine(message);
        return code;
    }

    public static int Run(string[] args)
    {
        var options = new Dictionary<string, string>();
        var words = new List<string>();
        for (var i = 0; i < args.Length; i++)
        {
            if (args[i] is "--json" or "--all") options[args[i][2..]] = "";
            else if (args[i] is "--project" or "--days" && i + 1 < args.Length) options[args[i][2..]] = args[++i];
            else if (args[i].StartsWith("--", StringComparison.Ordinal)) return Fail(Usage, 2);
            else words.Add(args[i]);
        }
        var verb = words.FirstOrDefault() ?? "";
        var needsFile = verb is "check" or "activate";
        if (verb is not ("check" or "activate" or "back" or "show") || words.Count != (needsFile ? 2 : 1)) return Fail(Usage, 2);
        var all = options.ContainsKey("all");
        options.TryGetValue("project", out var key);
        // A change names its projects: no default may switch every project.
        if (verb is "activate" or "back" && (key == null) != all) return Fail("pqtickets: " + verb + " takes --project <key> or --all", 2);
        var days = 7;
        if (options.TryGetValue("days", out var text) && !int.TryParse(text, out days)) return Fail(Usage, 2);
        var projects = Portfolio.Projects().Where(p => key == null || p.Key == key).ToList();
        if (projects.Count == 0) return Fail("pqtickets: no registered project " + key, 2);
        var json = options.ContainsKey("json");
        return verb switch
        {
            "check" => Check(words[1], projects, days, json, out _),
            "activate" => Activate(words[1], projects, days, json),
            "back" => Back(projects),
            _ => Show(projects, json),
        };
    }

    /// <summary>The versions in use now, with the hash each had when it was taken into use.</summary>
    private static List<Pin> Used(List<Project> projects)
    {
        var pointers = SchemeStore.Read();
        var used = pointers.Values.Select(p => p.Current).OfType<Pin>().ToList();
        used.AddRange(projects.Where(p => pointers.GetValueOrDefault(p.Key)?.Current == null)
            .Select(Flows.Published).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase).Select(Flows.Pinned).OfType<Pin>());
        return used;
    }

    private static int Check(string path, List<Project> projects, int days, bool json, out Pin? pin)
    {
        pin = null;
        var file = Path.GetFullPath(path);
        if (!File.Exists(file)) return Fail("pqtickets: no file " + file, 3);
        var findings = SchemeCheck.Static(file);
        Scheme? scheme = null;
        Replayed? replay = null;
        if (findings.Count == 0)
        {
            scheme = new Scheme(Node.Parse(Portfolio.Read(file)!));
            findings.AddRange(SchemeCheck.Shape(scheme, Path.GetFileName(file)));
            findings.AddRange(SchemeCheck.Version(scheme, file, Used(projects)));
            replay = SchemeCheck.Replay(projects, scheme, days);
        }
        var accepted = findings.Count == 0 && replay!.Stranded.Count == 0;
        if (json) Console.WriteLine(Report(file, scheme, findings, replay, days, accepted).ToJsonString());
        else Print(file, scheme, findings, replay, days, accepted);
        if (accepted) pin = Flows.Pinned(file);
        return accepted ? 0 : 1;
    }

    private static JsonObject Report(string file, Scheme? scheme, List<Finding> findings, Replayed? replay, int days, bool accepted)
    {
        static JsonObject Lists(SortedDictionary<string, List<string>> map)
        {
            var o = new JsonObject();
            foreach (var (name, tickets) in map) o[name] = new JsonArray(tickets.Select(t => (JsonNode?)JsonValue.Create(t)).ToArray());
            return o;
        }
        static JsonObject Counts(SortedDictionary<string, int> map)
        {
            var o = new JsonObject();
            foreach (var (name, count) in map) o[name] = count;
            return o;
        }
        var list = new JsonArray();
        foreach (var f in findings) list.Add((JsonNode)new JsonObject { ["check"] = f.Check, ["file"] = f.File, ["message"] = f.Message });
        var result = new JsonObject { ["scheme"] = scheme?.Name, ["file"] = file, ["accepted"] = accepted, ["findings"] = list };
        if (replay != null)
            result["replay"] = new JsonObject
            {
                ["projects"] = replay.Projects, ["rows"] = replay.Rows, ["resolved"] = replay.Resolved, ["open"] = replay.Open,
                ["lost"] = Lists(replay.Lost), ["stranded"] = Lists(replay.Stranded), ["unresolved"] = Lists(replay.Unresolved),
                ["days"] = days, ["moves"] = replay.Judged, ["refused"] = Counts(replay.Refused), ["refusedBefore"] = replay.RefusedBefore,
                ["asksMore"] = Counts(replay.AsksMore),
            };
        return result;
    }

    private static void Print(string file, Scheme? scheme, List<Finding> findings, Replayed? replay, int days, bool accepted)
    {
        Console.WriteLine($"scheme {scheme?.Name ?? "?"} from {file}");
        foreach (var check in new[] { "static", "shape", "version" })
            Console.WriteLine($"{check}: {findings.Count(f => f.Check == check)} findings" + (scheme == null && check != "static" ? " (not run)" : ""));
        foreach (var f in findings) Console.WriteLine($"  {f.Check} | {f.File} | {f.Message}");
        if (replay != null)
        {
            Console.WriteLine($"replay: {replay.Projects} projects, {replay.Rows} rows, {replay.Resolved} resolve a status; {replay.Open} open tickets, "
                + $"{replay.Lost.Values.Sum(l => l.Count)} lose a move, {replay.Stranded.Values.Sum(l => l.Count)} stranded");
            foreach (var (move, tickets) in replay.Lost) Console.WriteLine($"  lost {move} ({tickets.Count}): {string.Join(", ", tickets.Take(10))}{(tickets.Count > 10 ? ", .." : "")}");
            foreach (var (status, tickets) in replay.Stranded) Console.WriteLine($"  stranded in {status} ({tickets.Count}): {string.Join(", ", tickets)}");
            foreach (var (status, tickets) in replay.Unresolved) Console.WriteLine($"  unknown status '{status}' before and after ({tickets.Count}): {string.Join(", ", tickets.Take(10))}");
            Console.WriteLine($"moves of {days} days: {replay.Judged} judged, {replay.Refused.Values.Sum()} now refused, {replay.RefusedBefore} refused by the active version too, "
                + $"{replay.AsksMore.Values.Sum()} new requirements met");
            foreach (var (why, count) in replay.Refused) Console.WriteLine($"  refused: {why} ({count})");
            foreach (var (what, count) in replay.AsksMore) Console.WriteLine($"  now asked: {what} ({count})");
        }
        Console.WriteLine(accepted ? "accepted" : "refused");
    }

    /// <summary>Holds the project's catalog lock, so the pointer moves between two moves. False: it stayed busy.</summary>
    private static bool Locked(Project project, Action change)
    {
        using var mutex = SchemeStore.CatalogLock(project);
        try { if (!mutex.WaitOne(TimeSpan.FromSeconds(30))) return false; }
        catch (AbandonedMutexException) { }
        try { change(); }
        finally { mutex.ReleaseMutex(); }
        return true;
    }

    private static int Activate(string path, List<Project> projects, int days, bool json)
    {
        var code = Check(path, projects, days, json, out var pin);
        if (code != 0) return code;
        if (pin == null) return Fail("pqtickets: no history copy to point at", 3);
        var busy = 0;
        foreach (var project in projects)
        {
            if (!Locked(project, () =>
            {
                var pointer = SchemeStore.Read().GetValueOrDefault(project.Key);
                var current = pointer?.Current ?? (Flows.Published(project) is { } published ? Flows.Pinned(published) : null);
                if (pointer?.Current == pin) return;
                SchemeStore.Set(project.Key, new Pointer(pin, current == pin ? pointer?.Previous : current));
                if (!json) Console.WriteLine($"{project.Key}: {current?.Version ?? "none"} -> {pin.Version}");
            }))
            {
                busy++;
                Console.Error.WriteLine($"{project.Key}: a move holds the ledger lock, pointer unchanged");
            }
        }
        return busy == 0 ? 0 : 3;
    }

    private static int Back(List<Project> projects)
    {
        var moved = 0;
        var busy = 0;
        foreach (var project in projects)
        {
            if (!Locked(project, () =>
            {
                if (SchemeStore.Read().GetValueOrDefault(project.Key) is not { Current: not null, Previous: not null } pointer) return;
                SchemeStore.Set(project.Key, new Pointer(pointer.Previous, pointer.Current));
                moved++;
                Console.WriteLine($"{project.Key}: {pointer.Current.Version} -> {pointer.Previous.Version}");
            }))
            {
                busy++;
                Console.Error.WriteLine($"{project.Key}: a move holds the ledger lock, pointer unchanged");
            }
        }
        if (moved == 0 && busy == 0) Console.WriteLine("no pointer to move back");
        return busy > 0 ? 3 : moved > 0 ? 0 : 1;
    }

    private static int Show(List<Project> projects, bool json)
    {
        var pointers = SchemeStore.Read();
        var all = new JsonObject();
        foreach (var project in projects)
        {
            var flow = Flows.Of(project, pointers);
            var pointer = pointers.GetValueOrDefault(project.Key);
            var how = pointer?.Current is { } pin ? (pin.File == flow.File ? "pinned" : "pinned file is gone, published")
                : flow.Scheme != null ? "published" : "built-in";
            if (json) all[project.Key] = new JsonObject { ["scheme"] = flow.Scheme?.Name, ["how"] = how, ["file"] = flow.File, ["previous"] = pointer?.Previous?.Version };
            else Console.WriteLine($"{project.Key}: {flow.Scheme?.Name ?? "no scheme"} ({how}){(pointer?.Previous is { } p ? ", previous " + p.Version : "")}");
        }
        if (json) Console.WriteLine(new JsonObject { ["projects"] = all }.ToJsonString());
        return 0;
    }
}
