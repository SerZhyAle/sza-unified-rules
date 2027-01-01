// Questions both the command line and the pipe ask the store, and the comparison log.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Text.Json.Nodes;

namespace PQShell.Tickets;

internal static class Query
{
    public static string Version =>
        typeof(Query).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0";

    /// <summary>Every ticket answering to an id of a project: its own, a former one or a spent one.</summary>
    public static List<(long Key, JsonObject Ticket)> Lookup(Sqlite db, string project, string id)
    {
        var result = new List<(long, JsonObject)>();
        // An id typed in small letters is the same id.
        if (db.Rows("select 1 from alias where project=? and id=?", project, id).Count == 0) id = id.ToUpperInvariant();
        foreach (var r in db.Rows("select t.key, a.kind, t.id, t.status, t.ledger, t.body_lost, t.grade from alias a join ticket t on t.key=a.ticket where a.project=? and a.id=? order by a.kind", project, id))
        {
            var attrs = new JsonObject();
            foreach (var a in db.Rows("select name, value from attr where ticket=? order by kind, idx", r[0])) attrs.TryAdd((string)a[0]!, (string)a[1]!);
            var links = new JsonArray();
            var names = Ask.Names(db, project, r[2]?.ToString() ?? id);
            var listed = string.Join(",", names.Select(_ => "?"));
            var ends = names.Prepend(project).Cast<object?>().ToList();
            foreach (var l in db.Rows($"select distinct a_project||':'||a_id, type, b_project||':'||b_id from link where (a_project=? and a_id in ({listed})) or (b_project=? and b_id in ({listed}))", ends.Concat(ends).ToArray()))
                links.Add((JsonNode)new JsonObject { ["from"] = (string)l[0]!, ["type"] = (string)l[1]!, ["to"] = (string)l[2]! });
            result.Add(((long)r[0]!, new JsonObject
            {
                ["askedId"] = id,
                ["alias"] = (string)r[1]!,
                ["id"] = r[2]?.ToString(),
                ["status"] = r[3]?.ToString(),
                ["ledger"] = (string)r[4]!,
                ["bodyLost"] = (long)r[5]! == 1,
                ["grade"] = r[6] is long g ? JsonValue.Create(g) : null,
                ["attributes"] = attrs,
                ["links"] = links,
            }));
        }
        return result;
    }

    /// <summary>One line per comparison in tickets/compare.jsonl.</summary>
    public static JsonObject LogComparison(IReadOnlyList<Comparison> results, long ms, JsonObject? next = null)
    {
        var line = new JsonObject
        {
            ["time"] = DateTimeOffset.Now.ToString("o"),
            ["version"] = Version,
            ["projects"] = results.Count,
            ["rows"] = results.Sum(r => r.Rows),
            ["files"] = results.Sum(r => r.Files),
            ["differences"] = results.Sum(r => r.Differences.Count),
            ["ms"] = ms,
        };
        var reloaded = results.Where(r => r.Reloaded).Select(r => (JsonNode?)JsonValue.Create(r.Project)).ToArray();
        if (reloaded.Length > 0) line["reloaded"] = new JsonArray(reloaded);
        foreach (var (name, value) in next ?? new()) line[name] = value?.DeepClone();
        var path = LogPath();
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.AppendAllText(path, line.ToJsonString() + "\n", new UTF8Encoding(false));
        return line;
    }

    /// <summary>The next part of a comparison line. A comparison that could not be made carries no nextDifferences.</summary>
    public static JsonObject CompareNext(IReadOnlyList<Project> projects, Func<Project, JsonObject> ask)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            var results = NextCheck.Run(projects, ask);
            var part = new JsonObject
            {
                ["nextDifferences"] = results.Sum(r => r.Differences.Count),
                ["nextCompared"] = results.Count(r => r.Declined.Length == 0 && !r.Moving),
                ["nextMs"] = clock.ElapsedMilliseconds,
            };
            var moving = results.Where(r => r.Moving).Select(r => (JsonNode?)JsonValue.Create(r.Project)).ToArray();
            if (moving.Length > 0) part["nextMoving"] = new JsonArray(moving);
            var declined = new JsonObject();
            foreach (var r in results.Where(r => r.Declined.Length > 0)) declined[r.Project] = r.Declined;
            if (declined.Count > 0) part["nextDeclined"] = declined;
            var found = results.SelectMany(r => r.Differences.Select(d => (JsonNode?)JsonValue.Create(r.Project + ": " + d))).Take(20).ToArray();
            if (found.Length > 0) part["nextFound"] = new JsonArray(found);
            return part;
        }
        catch (InvalidOperationException e) { return new JsonObject { ["nextError"] = e.Message }; }
    }

    public static string LogPath() => Path.Combine(Portfolio.Root(), "tickets", "compare.jsonl");
}
