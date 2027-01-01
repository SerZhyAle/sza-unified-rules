// pqtickets evidence: was the night of comparison clean? Read from the logs that exist; nothing is written.
// Exit 0: no difference and at least 12 hours of comparison lines in the window. 1: anything else, with the reason.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PQShell.Tickets;

internal static class Evidence
{
    private const double NeededHours = 12;
    // Lines further apart than this do not cover the time between them: the night task runs every 30 minutes.
    private static readonly TimeSpan CoveredGap = TimeSpan.FromMinutes(65);
    private static readonly TimeSpan WakeAfter = TimeSpan.FromSeconds(60);

    public static int Run(Dictionary<string, string> options)
    {
        var since = DateTimeOffset.Now.AddHours(-24);
        if (options.TryGetValue("since", out var text)
            && !DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out since))
        {
            Console.Error.WriteLine("pqtickets: --since takes a date and time, such as 2026-12-31T16:00");
            return 2;
        }
        Console.WriteLine($"window: {since:yyyy-MM-dd HH:mm} .. {DateTimeOffset.Now:yyyy-MM-dd HH:mm}");

        var (differences, covered) = Comparisons(since);
        var timings = Timings(since);
        Selects(since, timings.Selects);
        Wakes(since, timings.Updates);
        Program();
        Fallbacks(since);

        var reason = differences > 0 ? $"{differences} differences in the window"
            : covered < NeededHours ? string.Create(CultureInfo.InvariantCulture, $"{covered:0.0} hours of comparison lines, {NeededHours:0} needed")
            : null;
        Console.WriteLine(reason == null ? "evidence: clean" : "evidence: not clean - " + reason);
        return reason == null ? 0 : 1;
    }

    private static (long Differences, double Covered) Comparisons(DateTimeOffset since)
    {
        var lines = new List<(DateTimeOffset Time, long Differences, long Next, long Ms)>();
        var withNext = 0;
        foreach (var row in Rows(Query.LogPath()))
        {
            if (Time(row, "time") is not { } time || time < since) continue;
            if (row.TryGetProperty("nextDifferences", out _)) withNext++;
            lines.Add((time, Number(row, "differences"), Number(row, "nextDifferences"), Number(row, "ms")));
        }
        lines.Sort((a, b) => a.Time.CompareTo(b.Time));
        var covered = TimeSpan.Zero;
        var largest = TimeSpan.Zero;
        for (var i = 1; i < lines.Count; i++)
        {
            var gap = lines[i].Time - lines[i - 1].Time;
            if (gap <= CoveredGap) covered += gap;
            if (gap > largest) largest = gap;
        }
        var rows = lines.Sum(l => l.Differences);
        var next = lines.Sum(l => l.Next);
        Console.WriteLine(string.Create(CultureInfo.InvariantCulture,
            $"compare: {lines.Count} lines, {rows} differences, {covered.TotalHours:0.0} h covered, largest gap {largest.TotalMinutes:0} min, slowest {(lines.Count > 0 ? lines.Max(l => l.Ms) : 0)} ms"));
        foreach (var l in lines.Where(l => l.Differences + l.Next > 0).Take(10))
            Console.WriteLine($"  {l.Time:MM-dd HH:mm}: {l.Differences} row or file, {l.Next} next");
        Console.WriteLine(withNext == 0 ? "next: not compared (no line carries nextDifferences)" : $"next: {next} differences in {withNext} lines");
        return (rows + next, covered.TotalHours);
    }

    private static (int Selects, List<DateTimeOffset> Updates) Timings(DateTimeOffset since)
    {
        var selects = 0;
        var updates = new List<DateTimeOffset>();
        var path = Path.Combine(Portfolio.Root(), "cmd-timings.jsonl");
        // The text test first: the file holds tens of MB.
        foreach (var row in Rows(path, line => line.Contains("\"select\"") || line.Contains("\"update\"")))
        {
            if (Time(row, "ts") is not { } time || time < since) continue;
            var command = Text(row, "cmd");
            if (command == "select" && Text(row, "origin") == "runner") selects++;
            else if (command == "update") updates.Add(time);
        }
        updates.Sort();
        return (selects, updates);
    }

    private static void Selects(DateTimeOffset since, int selects)
    {
        var passes = Rows(Path.Combine(Portfolio.Root(), "runs.jsonl")).Count(r => Time(r, "finishedAt") is { } t && t >= since);
        Console.WriteLine(string.Create(CultureInfo.InvariantCulture,
            $"select (origin runner): {selects} starts, {passes} passes{(passes > 0 ? $", {(double)selects / passes:0.0} per pass" : "")}"));
    }

    /// <summary>From the last status command before a wait ended by a change to that end.</summary>
    private static void Wakes(DateTimeOffset since, List<DateTimeOffset> updates)
    {
        var seconds = new List<double>();
        var woken = 0;
        var folder = Path.Combine(Portfolio.Root(), "log");
        var files = Directory.Exists(folder) ? Directory.GetFiles(folder, "events-*.jsonl") : Array.Empty<string>();
        foreach (var file in files.Where(f => File.GetLastWriteTimeUtc(f) >= since.UtcDateTime))
            foreach (var row in Rows(file, line => line.Contains("\"wait.exit\"")))
            {
                if (Time(row, "ts") is not { } end || end < since || !row.TryGetProperty("d", out var d) || Text(d, "trigger") != "change") continue;
                woken++;
                var at = updates.BinarySearch(end);
                if (at < 0) at = ~at - 1;
                if (at >= 0 && end - updates[at] <= WakeAfter) seconds.Add((end - updates[at]).TotalSeconds);
            }
        seconds.Sort();
        Console.WriteLine(seconds.Count == 0
            ? $"blocker move to wake: {woken} waits ended by a change, none within {WakeAfter.TotalSeconds:0} s of a status command"
            : string.Create(CultureInfo.InvariantCulture,
                $"blocker move to wake: {woken} waits ended by a change, {seconds.Count} after a status command: median {seconds[seconds.Count / 2]:0.0} s, max {seconds[^1]:0.0} s"));
    }

    private static void Program()
    {
        const string none = "program: does not answer for this portfolio";
        try
        {
            using var pipe = new NamedPipeClientStream(".", Server.PipeName(), PipeDirection.InOut, PipeOptions.CurrentUserOnly);
            pipe.Connect(200);
            pipe.Write(Encoding.UTF8.GetBytes("{\"v\":1,\"id\":1,\"action\":\"info\"}\n"));
            using var reader = new StreamReader(pipe);
            var data = JsonNode.Parse(reader.ReadLine() ?? "null")?["data"];
            Console.WriteLine(data == null ? none : $"program: pid {data["pid"]}, working set {data["workingSetMb"]} MB, processor {data["cpuSeconds"]} s since {data["started"]}");
        }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException or JsonException) { Console.WriteLine(none); }
    }

    private static void Fallbacks(DateTimeOffset since)
    {
        var reasons = Rows(Path.Combine(Portfolio.Root(), "tickets", "fallback.jsonl"))
            .Where(r => Time(r, "time") is { } t && t >= since)
            .GroupBy(r => Text(r, "reason")).Select(g => $"{g.Count()} x {g.Key}").ToList();
        Console.WriteLine("fall-backs to the files: " + (reasons.Count == 0 ? "none recorded" : string.Join("; ", reasons)));
    }

    // ---- reading logs that robots are writing

    private static IEnumerable<JsonElement> Rows(string path, Func<string, bool>? wanted = null)
    {
        if (!File.Exists(path)) yield break;
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var reader = new StreamReader(stream);
        while (reader.ReadLine() is { } line)
        {
            if (line.Length == 0 || (wanted != null && !wanted(line))) continue;
            JsonElement row;
            try
            {
                using var doc = JsonDocument.Parse(line.TrimStart('\uFEFF'));
                row = doc.RootElement.Clone();
            }
            catch (JsonException) { continue; }
            if (row.ValueKind == JsonValueKind.Object) yield return row;
        }
    }

    private static string Text(JsonElement row, string name) =>
        row.ValueKind == JsonValueKind.Object && row.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";

    private static long Number(JsonElement row, string name) =>
        row.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out var n) ? n : 0;

    private static DateTimeOffset? Time(JsonElement row, string name) =>
        DateTimeOffset.TryParse(Text(row, name), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t) ? t : null;
}
