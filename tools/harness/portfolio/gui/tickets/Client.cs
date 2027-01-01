// The thin command: pqtickets search|chain|now|get asks the running program, starting it when there is none.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;

namespace PQShell.Tickets;

internal static class Client
{
    private const string Usage = "usage: pqtickets search <words..> [--project k] [--status s|open] [--category c] [--type t] [--since date] [--cites id] [--waits id|any] [--field id=value] [--link type] [--limit n] [--max-bytes n] [--json]\n"
        + "       pqtickets chain|now|get <project:id> [--json]";

    private static readonly TimeSpan StartWait = TimeSpan.FromSeconds(10);

    public static int Run(string command, string[] args)
    {
        var request = new JsonObject();
        var words = new List<string>();
        var json = false;
        for (var i = 0; i < args.Length; i++)
        {
            var a = args[i];
            if (a == "--json") json = true;
            else if (a is "--project" or "--status" or "--category" or "--type" or "--since" or "--cites" or "--waits" or "--field" or "--link" && i + 1 < args.Length) request[a[2..]] = args[++i];
            else if (a is "--limit" or "--max-bytes" && i + 1 < args.Length && long.TryParse(args[i + 1], out var n)) { request[a == "--limit" ? "limit" : "maxBytes"] = n; i++; }
            else if (a.StartsWith("--", StringComparison.Ordinal)) return Fail(Usage, 2);
            else words.Add(a);
        }
        if (command == "search") request["words"] = string.Join(" ", words.Select(w => w.Contains(' ') && !w.Contains('"') && words.Count > 1 ? "\"" + w + "\"" : w));
        else if (words.Count == 1) request["id"] = words[0];
        else return Fail(Usage, 2);

        using var pipe = Connect();
        if (pipe == null) return Fail("pqtickets: the program does not answer", 3);
        var line = new JsonObject { ["v"] = 1, ["id"] = 1, ["action"] = command, ["args"] = request, ["caller"] = "cli" };
        pipe.Write(Encoding.UTF8.GetBytes(line.ToJsonString() + "\n"));
        using var reader = new StreamReader(pipe, new UTF8Encoding(false));
        if (JsonNode.Parse(reader.ReadLine() ?? "null") is not JsonObject answer) return Fail("pqtickets: no answer", 3);
        if (answer["ok"]?.GetValue<bool>() != true) return Fail("pqtickets: " + answer["error"]?["message"], 1);
        var data = answer["data"]!.AsObject();
        if (json) Console.WriteLine(data.ToJsonString());
        else Print(command, data);
        return command == "search" && data["total"]?.GetValue<int>() == 0 ? 1 : 0;
    }

    private static int Fail(string message, int code)
    {
        Console.Error.WriteLine(message);
        return code;
    }

    /// <summary>The data of one answer of the program that runs now; null when none runs or it does not know the action.</summary>
    public static JsonObject? Ask(string action, JsonObject args)
    {
        using var pipe = Try(100);
        if (pipe == null) return null;
        var line = new JsonObject { ["v"] = 1, ["id"] = 1, ["action"] = action, ["args"] = args, ["caller"] = "cli" };
        try
        {
            pipe.Write(Encoding.UTF8.GetBytes(line.ToJsonString() + "\n"));
            using var reader = new StreamReader(pipe, new UTF8Encoding(false));
            return JsonNode.Parse(reader.ReadLine() ?? "null") is JsonObject answer && Node.True(answer["ok"]) ? answer["data"]!.AsObject() : null;
        }
        catch (IOException) { return null; }
    }

    private static NamedPipeClientStream? Try(int ms)
    {
        var pipe = new NamedPipeClientStream(".", Server.PipeName(), PipeDirection.InOut);
        try
        {
            pipe.Connect(ms);
            return pipe;
        }
        catch (Exception e) when (e is TimeoutException or IOException)
        {
            pipe.Dispose();
            return null;
        }
    }

    private static NamedPipeClientStream? Connect()
    {
        if (Try(100) is { } running) return running;
        var exe = Environment.ProcessPath!;
        var arguments = "serve";
        // Under dotnet the program is the dll beside the command line's first word.
        if (Path.GetFileNameWithoutExtension(exe).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            arguments = "\"" + Environment.GetCommandLineArgs()[0] + "\" serve";
        // Through the shell, so that the program does not inherit the caller's output handles.
        Process.Start(new ProcessStartInfo(exe, arguments) { UseShellExecute = true, WindowStyle = ProcessWindowStyle.Hidden });
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < StartWait)
        {
            if (Try(200) is { } started) return started;
            Thread.Sleep(100);
        }
        return null;
    }

    private static void Print(string command, JsonObject data)
    {
        string T(JsonNode? n) => n?.ToString() ?? "";
        if (command == "search")
        {
            Console.WriteLine($"{data["total"]} tickets, {data["shown"]} shown ({data["matched"]})");
            foreach (var t in data["tickets"]!.AsArray())
                Console.WriteLine($"{T(t!["project"])}:{T(t["id"])} | {T(t["status"])} | {T(t["date"])} | {T(t["title"])} | {T(t["line"])}");
        }
        else if (command == "chain")
        {
            Console.WriteLine($"{data["ticket"]} | {data["status"]}");
            foreach (var (name, head) in new[] { ("waitsFor", "waits for"), ("waitedForBy", "waited for by"), ("parents", "came from"), ("children", "led to") })
            {
                if (data[name] is not JsonArray list) continue;
                var all = data["total"]?[name]?.GetValue<int>() ?? list.Count;
                var open = data["total"]?["open" + char.ToUpperInvariant(name[0]) + name[1..]]?.GetValue<int>() ?? 0;
                Console.WriteLine($"{head}: {all}" + (open > 0 ? $", {open} open" : "") + (all > list.Count ? $" (the nearest {list.Count} shown)" : ""));
                foreach (var t in list)
                    Console.WriteLine($"{new string(' ', 2 * t!["depth"]!.GetValue<int>())}{T(t["ticket"])} | {T(t["status"])} | {T(t["title"])}");
            }
            if (data["record"] is JsonObject record)
            {
                var tracker = record["tracker"] is { } by ? ", tracked by " + by : "";
                Console.WriteLine($"record: {record["parts"]} parts, {record["open"]} open ({record["state"]}){tracker}");
                foreach (var part in record["list"]!.AsArray()) Console.WriteLine("  " + T(part));
            }
        }
        else
            foreach (var (name, value) in data)
            {
                if (value is JsonArray { Count: 0 } || value == null || value.ToString().Length == 0) continue;
                if (value is JsonArray list)
                {
                    Console.WriteLine(name + ":");
                    foreach (var item in list) Console.WriteLine("  " + (item is JsonValue v && v.TryGetValue<string>(out var s) ? s : item!.ToJsonString()));
                }
                else Console.WriteLine($"{name}: {(value is JsonObject o ? o.ToJsonString() : value.ToString())}");
            }
    }
}
