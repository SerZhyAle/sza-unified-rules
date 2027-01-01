// pqtickets: the headless ticket store of PQShell.
// load [--project <key>] | compare [--project <key>] [--json] | export --to <folder> | find --project <key> --id <id> | serve | stop
// next [--project <key>] [--exclude <ids>] [--compare] [--json]: the queue; --compare holds it against today's picker
// mode [--pick files|program] [--write files|program] [--project <key> | --all] [--json] | evidence [--since <time>]
// scheme check|activate <file> | back | show (SchemeCommand.cs; exit 1: the version is refused)
// Exit 0: done, no difference. 1: compare found differences, find found nothing. 2: usage. 3: store or registry unusable.
// 4: serve refused, another instance serves this portfolio.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;

namespace PQShell.Tickets;

internal static class Program
{
    private const string Usage = "usage: pqtickets load [--project <key>] | compare [--project <key>] [--json] | export --to <folder> | find --project <key> --id <id> | serve | stop | search <words> | chain <id> | now <id> | get <id> | next [--project <key>] [--exclude <ids>] [--compare] [--json] | mode [--pick files|program] [--write files|program] [--project <key> | --all] [--json] | evidence [--since <time>] | scheme check|activate|back|show";

    private static int Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        if (args.Length > 0 && args[0] is "search" or "chain" or "now" or "get") return Client.Run(args[0], args[1..]);
        if (args.Length > 0 && args[0] == "scheme") return Scheme(args[1..]);
        var options = new Dictionary<string, string>();
        for (var i = 1; i < args.Length; i++)
        {
            if (args[i] == "--json") options["json"] = "";
            else if (args[i] == "--all") options["all"] = "";
            else if (args[i] == "--compare") options["compare"] = "";
            else if (args[i] is "--project" or "--to" or "--id" or "--pick" or "--write" or "--since" or "--exclude" && i + 1 < args.Length) options[args[i][2..]] = args[++i];
            else return Fail(Usage, 2);
        }
        var command = args.Length > 0 ? args[0] : "";
        if (command is not ("load" or "compare" or "export" or "find" or "serve" or "stop" or "mode" or "evidence" or "next")) return Fail(Usage, 2);
        if (command == "export" && !options.ContainsKey("to")) return Fail(Usage, 2);
        if (command == "find" && !(options.ContainsKey("project") && options.ContainsKey("id"))) return Fail(Usage, 2);
        try
        {
            if (command == "stop") return Server.Stop();
            // Neither needs the store: they answer also while it is being built.
            if (command == "mode") return ModeStore.Run(options);
            if (command == "evidence") return Evidence.Run(options);
            if (command == "next") return Next(options);
            Store.CheckFts5();
            if (command == "serve") return Server.Serve();
            var path = Portfolio.StorePath();
            try
            {
                return Run(command, options, path);
            }
            catch (SqliteException e) when (e.Message.Contains("malformed") || e.Message.Contains("not a database"))
            {
                Console.Error.WriteLine("store: damaged, building again (" + e.Message + ")");
                Store.Delete(path);
                return Run(command, options, path);
            }
        }
        catch (Exception e) when (e is InvalidOperationException or SqliteException or IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            return Fail("pqtickets: " + e.Message, 3);
        }
    }

    // Reads the files themselves: no store is needed, so it answers also while the store is being built.
    private static int Scheme(string[] args)
    {
        try
        {
            return SchemeCommand.Run(args);
        }
        catch (Exception e) when (e is InvalidOperationException or IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            return Fail("pqtickets: " + e.Message, 3);
        }
    }

    private static JsonObject AskNext(Project project, string exclude, bool compare) =>
        Client.Ask("next", new JsonObject { ["project"] = project.Key, ["exclude"] = exclude, ["compare"] = compare })
        ?? Picker.Next(project, new[] { exclude }, compare);

    private static int Next(Dictionary<string, string> options)
    {
        var projects = Portfolio.Projects();
        if (options.TryGetValue("project", out var key)) projects = projects.Where(p => p.Key == key).ToList();
        if (projects.Count == 0) return Fail("pqtickets: no registered project " + key, 2);
        var json = options.ContainsKey("json");
        if (!options.ContainsKey("compare"))
        {
            foreach (var project in projects)
            {
                var answer = AskNext(project, options.GetValueOrDefault("exclude", ""), false);
                Console.WriteLine(json ? answer.ToJsonString() : !Node.True(answer["supported"]) ? $"{project.Key}: the scripts answer ({answer["reason"]} {answer["detail"]})".Replace(" )", ")")
                    : $"{project.Key}: {answer["selected"]?["id"] ?? answer["selected_none_reason"]} {answer["selected"]?["title"]}");
            }
            return 0;
        }
        var results = NextCheck.Run(projects, p => AskNext(p, "", true));
        var total = results.Sum(r => r.Differences.Count);
        foreach (var r in results)
        {
            if (json)
            {
                Console.WriteLine(r.ToJson().ToJsonString());
                continue;
            }
            Console.WriteLine($"{r.Project}: " + (r.Declined.Length > 0 ? "not compared, the scripts answer: " + r.Declined
                : r.Moving ? "not compared, it changed during every attempt" : $"{r.Head}, {r.Differences.Count} differences, program {r.ProgramMs} ms, picker {r.ScriptMs} ms"));
            foreach (var d in r.Differences) Console.WriteLine("  " + d);
        }
        if (!json) Console.WriteLine($"TOTAL: {results.Count(r => r.Declined.Length == 0 && !r.Moving)} of {results.Count} projects compared, {total} differences");
        return total == 0 ? 0 : 1;
    }

    private static int Fail(string message, int code)
    {
        Console.Error.WriteLine(message);
        return code;
    }

    private static int Run(string command, Dictionary<string, string> options, string storePath)
    {
        var clock = Stopwatch.StartNew();
        var projects = Portfolio.Projects();
        var selected = projects;
        if (options.TryGetValue("project", out var key))
        {
            selected = projects.Where(p => p.Key == key).ToList();
            if (selected.Count == 0) return Fail("pqtickets: no registered project " + key, 2);
        }
        using var db = Store.Open(storePath);
        var loader = new Loader(db, projects);
        return command switch
        {
            "load" => Load(db, loader, projects, selected, options.ContainsKey("project"), clock),
            "compare" => Compare(db, loader, selected, options.ContainsKey("json"), clock),
            "export" => Export(db, projects, selected, options["to"]),
            _ => Find(db, selected[0].Key, options["id"]),
        };
    }

    private static int Load(Sqlite db, Loader loader, List<Project> all, List<Project> selected, bool one, Stopwatch clock)
    {
        var changed = 0;
        var rows = 0;
        if (!one)
        {
            foreach (var gone in db.Rows("select key from project").Select(r => (string)r[0]!).Where(k => all.All(p => p.Key != k)).ToList())
            {
                db.Rows("begin immediate");
                loader.Remove(gone);
                db.Rows("commit");
                changed++;
                Console.WriteLine($"{gone}: left the registry, removed");
            }
        }
        foreach (var project in selected)
        {
            var r = loader.Load(project);
            rows += r.Rows;
            if (r.Changed) changed++;
            Console.WriteLine($"{project.Key}: {(r.Changed ? "loaded" : "unchanged")}, {r.Rows} rows, {r.BodyLost} body lost"
                + (r.Unreadable > 0 ? $", {r.Unreadable} rows not readable as JSON" : ""));
        }
        if (changed > 0) loader.LinkSiblings();
        foreach (var gone in db.Rows("select distinct project from doc").Select(r => (string)r[0]!).Where(k => all.All(p => p.Key != k)).ToList())
            TextIndex.Remove(db, gone);
        foreach (var project in selected) TextIndex.Refresh(db, project);
        TextIndex.LoadPasses(db);
        ReportUnknown("ledger fields", loader.Unknown.Where(n => n.StartsWith("ledger:")).Select(n => n[7..]).ToList());
        ReportUnknown("header lines", loader.Unknown.Where(n => n.StartsWith("header:")).Select(n => n[7..]).ToList());
        var links = (long)db.Rows("select count(*) from link")[0][0]!;
        Console.WriteLine($"TOTAL: {selected.Count} projects, {changed} changed, {rows} rows, {links} links, {clock.ElapsedMilliseconds} ms");
        return 0;
    }

    private static void ReportUnknown(string what, List<string> names)
    {
        if (names.Count > 0)
            Console.WriteLine($"unknown {what} kept ({names.Count}, reported once): " + string.Join(", ", names.Take(20)) + (names.Count > 20 ? ", .." : ""));
    }

    private static int Compare(Sqlite db, Loader loader, List<Project> selected, bool json, Stopwatch clock)
    {
        var results = selected.Select(p => Comparer.Run(db, loader, p)).ToList();
        var total = results.Sum(r => r.Differences.Count);
        // A comparison of every project is a line of the log; of one project it is only an answer.
        var ms = clock.ElapsedMilliseconds;
        var next = selected.Count == Portfolio.Projects().Count ? Query.CompareNext(selected, p => AskNext(p, "", true)) : new JsonObject();
        if (selected.Count == Portfolio.Projects().Count) Query.LogComparison(results, ms, next);
        total += next["nextDifferences"]?.GetValue<int>() ?? 0;
        if (json)
        {
            var list = new JsonArray();
            foreach (var r in results)
            {
                var differences = new JsonArray();
                foreach (var d in r.Differences) differences.Add((JsonNode)new JsonObject { ["id"] = d.Id, ["what"] = d.What, ["path"] = d.Path });
                list.Add((JsonNode)new JsonObject { ["project"] = r.Project, ["rows"] = r.Rows, ["files"] = r.Files, ["bodyLost"] = r.BodyLost, ["differences"] = differences });
            }
            Console.WriteLine(new JsonObject
            {
                ["projects"] = list,
                ["rows"] = results.Sum(r => r.Rows),
                ["files"] = results.Sum(r => r.Files),
                ["differences"] = results.Sum(r => r.Differences.Count),
                ["next"] = next.Count > 0 ? next.DeepClone() : null,
                ["ms"] = ms,
            }.ToJsonString());
        }
        else
        {
            foreach (var r in results)
            {
                Console.WriteLine($"{r.Project}: {r.Rows} rows, {r.Files} files, {r.BodyLost} without a file, {r.Differences.Count} differences");
                foreach (var d in r.Differences.Take(20)) Console.WriteLine($"  {r.Project}:{d.Id} {d.What} ({d.Path})");
                if (r.Differences.Count > 20) Console.WriteLine($"  .. {r.Differences.Count - 20} more, see --json");
            }
            Console.WriteLine($"TOTAL: {results.Count} projects, {results.Sum(r => r.Rows)} rows, {results.Sum(r => r.Files)} files, {results.Sum(r => r.Differences.Count)} differences, {ms} ms");
            if (next.Count > 0) Console.WriteLine("next: " + (next["nextError"] is { } error ? "not compared, " + error : next.ToJsonString()));
        }
        return total == 0 ? 0 : 1;
    }

    private static int Export(Sqlite db, List<Project> all, List<Project> selected, string to)
    {
        var folder = Path.GetFullPath(to);
        // Ledgers are never written over: the export may not land inside a registered project.
        var inside = all.FirstOrDefault(p => (folder + Path.DirectorySeparatorChar).StartsWith(p.Root.TrimEnd('\\') + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase));
        if (inside != null) return Fail($"pqtickets: {folder} is inside the project {inside.Key}; export elsewhere", 2);
        var files = 0;
        foreach (var project in selected)
        {
            var target = Path.Combine(folder, project.Key);
            foreach (var source in db.Rows("select kind, path from source where project=?", project.Key))
            {
                var relative = (string)source[1]!;
                if (Path.IsPathRooted(relative) || relative.Contains("..")) relative = Path.GetFileName(relative);
                var (file, rows) = Columns.Rebuild(db, project.Key, (string)source[0]!);
                if (rows.Count == 0 && file.Length == 0) continue;
                var path = Path.Combine(target, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllBytes(path, file);
                files++;
            }
        }
        Console.WriteLine($"exported {files} ledger files of {selected.Count} projects to {folder}");
        return 0;
    }

    private static int Find(Sqlite db, string project, string id)
    {
        var found = Query.Lookup(db, project, id);
        foreach (var (_, ticket) in found) Console.WriteLine(ticket.ToJsonString());
        return found.Count > 0 ? 0 : 1;
    }
}
