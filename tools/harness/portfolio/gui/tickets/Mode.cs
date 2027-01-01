// Which way a project goes for "what is next" (pick) and for writing (write): the files, as before, or the program.
// Kept in <portfolio root>/tickets/mode.json, one atomic write per change; every change is a line of mode.jsonl.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;

namespace PQShell.Tickets;

internal sealed record Modes(string Pick, string Write)
{
    public static readonly Modes Files = new("files", "files");

    public JsonObject ToJson() => new() { ["pick"] = Pick, ["write"] = Write };
}

internal static class ModeStore
{
    public const string FileName = "mode.json";

    public static string Folder() => Path.Combine(Portfolio.Root(), "tickets");
    public static string FilePath() => Path.Combine(Folder(), FileName);
    public static string LogPath() => Path.Combine(Folder(), "mode.jsonl");

    public static bool IsMode(string? value) => value is "files" or "program";

    /// <summary>The projects that have a mode. An absent or unreadable file means every project is on the files.</summary>
    public static Dictionary<string, Modes> Read()
    {
        var result = new Dictionary<string, Modes>(StringComparer.Ordinal);
        try
        {
            var bytes = Portfolio.Read(FilePath());
            if (bytes == null || JsonNode.Parse(Encoding.UTF8.GetString(bytes).TrimStart('\uFEFF'))?["projects"] is not JsonObject projects) return result;
            foreach (var (key, value) in projects)
            {
                string Of(string name) => value?[name] is JsonValue v && v.TryGetValue<string>(out var s) && IsMode(s) ? s : "files";
                result[key] = new Modes(Of("pick"), Of("write"));
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException) { result.Clear(); }
        return result;
    }

    /// <summary>What an action that depends on a mode asks before it does anything.</summary>
    public static Modes Of(string project) => Read().GetValueOrDefault(project, Modes.Files);

    /// <summary>Null leaves that mode as it is. Returns the projects that moved.</summary>
    public static List<(string Project, Modes From, Modes To)> Set(IEnumerable<string> projects, string? pick, string? write, string caller)
    {
        using var mutex = new Mutex(false, @"Global\" + Server.PipeName() + "-mode");
        try { if (!mutex.WaitOne(10000)) throw new IOException("another mode change holds the file"); }
        catch (AbandonedMutexException) { }
        try
        {
            var modes = Read();
            var moved = new List<(string, Modes, Modes)>();
            foreach (var key in projects)
            {
                var from = modes.GetValueOrDefault(key, Modes.Files);
                var to = new Modes(pick ?? from.Pick, write ?? from.Write);
                if (to == from) continue;
                modes[key] = to;
                moved.Add((key, from, to));
            }
            if (moved.Count == 0) return moved;
            var all = new JsonObject();
            foreach (var (key, mode) in modes) all[key] = mode.ToJson();
            Directory.CreateDirectory(Folder());
            var temp = FilePath() + "." + Environment.ProcessId + ".tmp";
            File.WriteAllText(temp, new JsonObject { ["projects"] = all }.ToJsonString() + "\n", new UTF8Encoding(false));
            // A reader may hold the old file for a moment.
            for (var attempt = 0; ; attempt++)
            {
                try { File.Move(temp, FilePath(), true); break; }
                catch (Exception e) when (attempt < 20 && e is IOException or UnauthorizedAccessException) { Thread.Sleep(25); }
            }
            var time = DateTimeOffset.Now.ToString("o");
            var lines = new StringBuilder();
            foreach (var (key, from, to) in moved)
                lines.Append(new JsonObject { ["time"] = time, ["caller"] = caller, ["project"] = key, ["from"] = from.ToJson(), ["to"] = to.ToJson() }.ToJsonString()).Append('\n');
            File.AppendAllText(LogPath(), lines.ToString(), new UTF8Encoding(false));
            return moved;
        }
        finally { mutex.ReleaseMutex(); }
    }

    // ---- pqtickets mode

    public static int Run(Dictionary<string, string> options)
    {
        options.TryGetValue("pick", out var pick);
        options.TryGetValue("write", out var write);
        options.TryGetValue("project", out var key);
        var all = options.ContainsKey("all");
        var change = pick != null || write != null;
        if ((pick != null && !IsMode(pick)) || (write != null && !IsMode(write))) return Fail("pqtickets: a mode is files or program");
        // A change names its projects: no default may switch every project.
        if ((change && key == null && !all) || (key != null && all)) return Fail("pqtickets: mode changes take --project <key> or --all");
        var keys = new List<string>();
        foreach (var p in Portfolio.Projects())
            if (key == null || p.Key == key) keys.Add(p.Key);
        if (keys.Count == 0) return Fail("pqtickets: no registered project " + key);
        if (change)
        {
            var caller = Environment.GetEnvironmentVariable("SZA_AGENT_ID") ?? Environment.UserName;
            foreach (var (project, from, to) in Set(keys, pick, write, caller))
                if (!options.ContainsKey("json"))
                    Console.WriteLine($"{project}: pick {from.Pick} -> {to.Pick}, write {from.Write} -> {to.Write}");
        }
        var modes = Read();
        if (options.ContainsKey("json"))
        {
            var projects = new JsonObject();
            foreach (var project in keys) projects[project] = modes.GetValueOrDefault(project, Modes.Files).ToJson();
            Console.WriteLine(new JsonObject { ["projects"] = projects }.ToJsonString());
        }
        else
            foreach (var project in keys)
            {
                var m = modes.GetValueOrDefault(project, Modes.Files);
                Console.WriteLine($"{project}: pick={m.Pick} write={m.Write}");
            }
        if (Environment.GetEnvironmentVariable("SZA_TICKET_ENGINE") == "off")
            Console.Error.WriteLine("note: SZA_TICKET_ENGINE=off here - this caller uses the files whatever the mode");
        return 0;
    }

    private static int Fail(string message)
    {
        Console.Error.WriteLine(message);
        return 2;
    }
}
