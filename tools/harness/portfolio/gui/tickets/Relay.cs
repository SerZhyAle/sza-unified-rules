// The call of an agent through FileDO (contract LOCAL-RELAY): plain arguments in, one JSON line out. The caller names no
// folder of the harness, no script and no variable; the program works them out.
// help, search, get, chain and now are answered by Server. `draft` and `status` run the script an agent would have run,
// in one process of lib/ticket-agent-run.ps1, so their rules and the files they write are those of the script.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal static class Relay
{
    public const int Version = 1;

    /// <summary>An answer is read by a person or a model: Cyrillic stays Cyrillic.</summary>
    public static readonly JsonSerializerOptions Readable = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    private static readonly TimeSpan RunLimit = TimeSpan.FromMinutes(9);

    private enum Kind { Text, Flag, Number, List, Path, Paths }

    /// <param name="Script">The script parameter it becomes; null: the action reads it itself.</param>
    private sealed record Argument(string Name, Kind Kind, string Help, string? Script = null);

    private sealed record Act(string About, Argument[] Arguments, string Example);

    /// <summary>The seven actions an agent may call: what help prints and what a call is checked against.</summary>
    private static readonly Dictionary<string, Act> Actions = new()
    {
        ["help"] = new("every action with its arguments", Array.Empty<Argument>(), "{}"),
        ["search"] = new("the best tickets for some words, closed ones included", new Argument[]
        {
            new("words", Kind.Text, "words of the symptom"),
            new("project", Kind.Text, "one project key"),
            new("status", Kind.Text, "a status, or open"),
            new("category", Kind.Text, "a status category"),
            new("type", Kind.Text, "a ticket type"),
            new("since", Kind.Text, "changed on or after this date, yyyy-MM-dd"),
            new("cites", Kind.Text, "tickets that name this text, or this ticket as <key>:<id>"),
            new("waits", Kind.Text, "tickets that wait for this id, or any"),
            new("field", Kind.Text, "a ledger field, id=value"),
            new("link", Kind.Text, "a link type"),
            new("limit", Kind.Number, "at most so many, default 20"),
            new("maxBytes", Kind.Number, "size of the answer, default 4096"),
        }, "{\"words\":\"device lease lost\",\"status\":\"open\"}"),
        ["get"] = new("one ticket by its present, former or spent id, read from the files as they are now", new[] { TicketId }, "{\"id\":\"canon:CANONR-0001\"}"),
        ["chain"] = new("what blocks a ticket and what waits for it, its parents and children, across projects", new[] { TicketId }, "{\"id\":\"canon:CANONR-0001\"}"),
        ["now"] = new("where a ticket stands: status, what it waits for, open steps, questions, last audit", new[] { TicketId }, "{\"id\":\"canon:CANONR-0001\"}"),
        ["draft"] = new("a new Draft ticket in one or more projects; the words go into section 0 unchanged. Search first", new Argument[]
        {
            new("text", Kind.Text, "the request word for word, any length; or textFile"),
            new("textFile", Kind.Path, "full path of a UTF-8 file with the request", "TextFile"),
            new("project", Kind.Text, "project key or full folder path; default: the caller's own project", "Project"),
            new("slug", Kind.Text, "3-5 English words with hyphens; hotfix-, feature- and the like set the priority", "Slug"),
            new("dedup", Kind.Text, "symptom words looked up in the project's tickets first; a closed hit refuses", "DedupQuery"),
            new("allowClosedDuplicate", Kind.Flag, "file it although a closed ticket matches: the defect is back", "AllowClosedDuplicate"),
            new("priority", Kind.Number, "0-100; default from the slug", "Priority"),
            new("complexity", Kind.Text, "two-digit grade and why", "Complexity"),
            new("verify", Kind.Text, "edit, build, emulator, device or stage", "Verify"),
            new("attach", Kind.Paths, "full paths of files to keep with the ticket", "Attach"),
            new("pin", Kind.Flag, "first in the queue", "Pin"),
            new("noPin", Kind.Flag, "a hotfix without the pin", "NoPin"),
            new("awaitApproval", Kind.Flag, "park it until the owner approves", "AwaitApproval"),
            new("approvalSummary", Kind.Text, "one line for the owner's decision", "ApprovalSummary"),
            new("projects", Kind.List, "several project keys: one ticket in each", "Projects"),
            new("allEnabled", Kind.Flag, "one ticket in every enabled project", "AllEnabled"),
            new("skip", Kind.List, "project keys left out of allEnabled", "SkipKeys"),
            new("parent", Kind.Text, "<key>:<id> that waits for the new tickets", "Parent"),
            new("releasePrep", Kind.Flag, "part of a release preparation", "ReleasePrep"),
            new("criticalDefect", Kind.Text, "a robot pass only: the defect that lifts its filing limit", "CriticalDefect"),
            new("followUpKind", Kind.Text, "a robot pass only: the kind of a follow-up", "FollowUpKind"),
            new("dryRun", Kind.Flag, "check and report, create nothing", "WhatIf"),
        }, "{\"project\":\"canon\",\"slug\":\"lease-lost-after-sleep\",\"text\":\"..\",\"dedup\":\"lease sleep\"}"),
        ["status"] = new("changes the status of one ticket; its gates may refuse", new Argument[]
        {
            TicketId,
            new("status", Kind.Text, "a word of the project's status list", "Status"),
            new("note", Kind.Text, "the reason; every Block status needs it", "StatusNote"),
            new("expected", Kind.Text, "change it only from this status", "ExpectedStatus"),
            new("check", Kind.Flag, "ask the gates, change nothing", "Check"),
        }, "{\"id\":\"canon:CANONR-0001\",\"status\":\"Approved\"}"),
    };

    private static Argument TicketId => new("id", Kind.Text, "<key>:<id>, or the id alone when its prefix tells the project");

    public static JsonObject Help()
    {
        var actions = new JsonObject();
        foreach (var (name, act) in Actions)
        {
            var arguments = new JsonObject();
            foreach (var a in act.Arguments)
                arguments[a.Name] = a.Kind switch { Kind.Flag => "true: ", Kind.Number => "number: ", Kind.List or Kind.Paths => "list: ", _ => "" } + a.Help;
            actions[name] = new JsonObject { ["about"] = act.About, ["args"] = arguments, ["example"] = JsonNode.Parse(act.Example) };
        }
        return new JsonObject
        {
            ["program"] = "pqtickets " + Query.Version,
            ["actions"] = actions,
            ["note"] = "draft and status take seconds. After a lost answer look with search before a second draft. Trackers and batch files: portfolio/spec-draft.ps1",
        };
    }

    /// <summary>The action of a call and its arguments, each of the kind help names.</summary>
    public static (string Action, JsonObject Args) Read(JsonObject request)
    {
        if (request["relayVersion"] is not JsonValue v || !v.TryGetValue<int>(out var version) || version != Version)
            throw new RequestError("relay-version", $"this program answers relayVersion {Version}");
        var action = Text(request, "action") ?? throw new RequestError("bad-request", "no action");
        if (!Actions.TryGetValue(action, out var act))
            throw new RequestError("unknown-action", $"no action {action}; there are {string.Join(", ", Actions.Keys)}");
        var args = request["args"] switch
        {
            null => new JsonObject(),
            JsonObject o => o,
            _ => throw new RequestError("bad-args", "args is a JSON object"),
        };
        foreach (var (name, value) in args)
        {
            var known = act.Arguments.FirstOrDefault(a => a.Name == name)
                ?? throw new RequestError("bad-args", $"{action} has no argument {name}; it takes {(act.Arguments.Length == 0 ? "none" : string.Join(", ", act.Arguments.Select(a => a.Name)))}");
            _ = Value(known, value);
        }
        return (action, args);
    }

    private static object Value(Argument argument, JsonNode? node)
    {
        switch (argument.Kind)
        {
            case Kind.Flag when node is JsonValue f && f.TryGetValue<bool>(out var flag): return flag;
            case Kind.Number when node is JsonValue n && n.TryGetValue<long>(out var number): return number;
            case Kind.Text when node is JsonValue t && t.TryGetValue<string>(out var text): return text;
            case Kind.Path when node is JsonValue p && p.TryGetValue<string>(out var path): return Whole(path);
            case Kind.List or Kind.Paths:
                var separator = argument.Kind == Kind.List ? ',' : ';';
                var items = node is JsonArray array && array.All(i => i is JsonValue s && s.TryGetValue<string>(out _)) ? array.Select(i => i!.GetValue<string>())
                    : node is JsonValue one && one.TryGetValue<string>(out var joined) ? joined.Split(separator) : null;
                if (items == null) break;
                var parts = items.Select(i => i.Trim()).Where(i => i.Length > 0).Select(i => argument.Kind == Kind.Paths ? Whole(i) : i).ToList();
                if (parts.FirstOrDefault(i => i.Contains(separator)) is { } odd) throw new RequestError("bad-args", $"{argument.Name}: '{odd}' holds a '{separator}'");
                return string.Join(separator, parts);
        }
        throw new RequestError("bad-args", argument.Name + " is " + argument.Kind switch
        {
            Kind.Flag => "true or false", Kind.Number => "a whole number", Kind.List or Kind.Paths => "a list of texts", _ => "a text",
        });

        string Whole(string path) => Path.IsPathFullyQualified(path) ? path
            : throw new RequestError("bad-args", $"{argument.Name}: '{path}' is not a full path, and the program does not know your folder");
    }

    /// <summary>The script parameters of a call; a flag that is false is left out.</summary>
    private static JsonObject Parameters(string action, JsonObject args)
    {
        var result = new JsonObject();
        foreach (var argument in Actions[action].Arguments)
        {
            if (argument.Script == null || !args.ContainsKey(argument.Name)) continue;
            switch (Value(argument, args[argument.Name]))
            {
                case bool flag: if (flag) result[argument.Script] = true; break;
                case long number: result[argument.Script] = number; break;
                case string text: result[argument.Script] = text; break;
            }
        }
        return result;
    }

    // ---- draft

    private static readonly Regex Drafted = new(@"^drafted (.+?):(\S+) file=(.+) priority=(\S+) pq=(.*)$", RegexOptions.CultureInvariant);

    public static async Task<JsonObject> Draft(JsonObject args, JsonObject? caller, IReadOnlyList<Project> projects)
    {
        var parameters = Parameters("draft", args);
        var text = Text(args, "text");
        if (text != null == parameters.ContainsKey("TextFile")) throw new RequestError("bad-args", "draft takes the words of the request once: as text, or as textFile");
        if (text != null && string.IsNullOrWhiteSpace(text)) throw new RequestError("bad-args", "text is empty");
        if (!parameters.ContainsKey("Project") && !parameters.ContainsKey("Projects") && !parameters.ContainsKey("AllEnabled"))
            parameters["Project"] = projects.FirstOrDefault(p => p.Key == Text(caller, "project"))?.Key
                ?? throw new RequestError("bad-args", "name the project: " + string.Join(", ", projects.Select(p => p.Key)));
        var target = Text(parameters, "Project");
        if (target != null && (target.StartsWith('.') || target.IndexOfAny(new[] { '\\', '/' }) >= 0) && !Path.IsPathFullyQualified(target))
            throw new RequestError("bad-args", $"project: '{target}' is neither a project key nor a full path");

        var project = projects.FirstOrDefault(p => p.Key == target);
        var root = project?.Root ?? (target != null && Directory.Exists(target) ? target : Path.GetTempPath());
        string? words = null;
        try
        {
            if (text != null)
            {
                words = Path.Combine(Path.GetTempPath(), "pqtickets-draft-" + Guid.NewGuid().ToString("N") + ".md");
                await File.WriteAllTextAsync(words, text, new UTF8Encoding(false)).ConfigureAwait(false);
                parameters["TextFile"] = words;
            }
            var (exit, lines) = await Run(projects, "portfolio/spec-draft.ps1", parameters, caller, root, null).ConfigureAwait(false);
            var tickets = new JsonArray();
            var output = new JsonArray();
            foreach (var line in lines)
            {
                var m = Drafted.Match(line);
                if (!m.Success)
                {
                    output.Add((JsonNode)JsonValue.Create(line)!);
                    continue;
                }
                var (key, file) = (m.Groups[1].Value, m.Groups[3].Value);
                var home = projects.FirstOrDefault(p => p.Key == key)?.Root ?? root;
                tickets.Add((JsonNode)new JsonObject
                {
                    ["project"] = key, ["id"] = m.Groups[2].Value, ["file"] = file, ["path"] = Path.GetFullPath(Path.Combine(home, file)),
                    ["priority"] = int.TryParse(m.Groups[4].Value, out var priority) ? priority : null, ["pq"] = m.Groups[5].Value,
                });
            }
            var data = new JsonObject { ["tickets"] = tickets, ["output"] = output };
            if (exit != 0) throw Refused(exit switch { 2 => "bad-args", 3 => "closed-duplicate", 4 => "throttled", _ => "refused" }, exit, lines, data);
            return data;
        }
        finally
        {
            if (words != null)
                try { File.Delete(words); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    // ---- status

    public static async Task<JsonObject> Status(JsonObject args, JsonObject? caller, IReadOnlyList<Project> projects, Project project, string id)
    {
        var parameters = Parameters("status", args);
        if (!parameters.ContainsKey("Status")) throw new RequestError("bad-args", "status needs the new status");
        parameters["Id"] = id;
        var (exit, lines) = await Run(projects, "spec_catalog/update.ps1", parameters, caller, project.Root, project.Root).ConfigureAwait(false);
        var data = new JsonObject
        {
            ["project"] = project.Key, ["id"] = id, ["output"] = new JsonArray(lines.Select(l => (JsonNode?)JsonValue.Create(l)).ToArray()),
        };
        if (exit != 0) throw Refused("refused", exit, lines, data);
        return data;
    }

    private static RequestError Refused(string code, int exit, List<string> lines, JsonObject data)
    {
        data["exit"] = exit;
        return new RequestError(code, lines.LastOrDefault(l => !Drafted.IsMatch(l)) ?? "exit code " + exit) { Detail = data };
    }

    // ---- the script

    private const string AnswerMark = "{\"agentRun\":1,";

    /// <summary>Runs one harness script as the calling agent would: its exit code and its lines.</summary>
    private static async Task<(int Exit, List<string> Lines)> Run(IReadOnlyList<Project> projects, string script, JsonObject parameters, JsonObject? caller,
        string folder, string? projectRoot)
    {
        var runner = Portfolio.HarnessFile(projects, "lib/ticket-agent-run.ps1");
        var harness = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(runner)!, ".."));
        var info = new ProcessStartInfo("pwsh")
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = folder,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        foreach (var a in new[] { "-NoProfile", "-NoLogo", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", runner }) info.ArgumentList.Add(a);
        Prepare(info.Environment, harness, caller, projectRoot);

        Process process;
        try { process = Process.Start(info) ?? throw new RequestError("script-failed", "pwsh did not start"); }
        catch (Win32Exception e) { throw new RequestError("script-failed", "pwsh did not start: " + e.Message); }
        using (process)
        {
            var errors = new StringBuilder();
            process.ErrorDataReceived += (_, e) => { lock (errors) if (e.Data != null && errors.Length < 4000) errors.AppendLine(e.Data); };
            process.BeginErrorReadLine();
            using var limit = new CancellationTokenSource(RunLimit);
            try
            {
                await process.StandardInput.WriteAsync(new JsonObject { ["script"] = Path.Combine(harness, script), ["params"] = parameters }.ToJsonString()).ConfigureAwait(false);
                process.StandardInput.Close();
                // The answer is one marked line. The end of the output is not waited for: a queue worker the script
                // started may keep it open long after.
                string? line;
                while ((line = await process.StandardOutput.ReadLineAsync(limit.Token).ConfigureAwait(false)) != null)
                    if (line.StartsWith(AnswerMark, StringComparison.Ordinal)) break;
                if (line == null)
                {
                    await process.WaitForExitAsync(limit.Token).ConfigureAwait(false);
                    lock (errors) throw new RequestError("script-failed", $"{script} gave no answer, exit {process.ExitCode}: {errors.ToString().Trim()}");
                }
                var answer = JsonNode.Parse(line)!.AsObject();
                return (answer["exit"]!.GetValue<int>(), Node.Strings(answer["lines"]).ToList());
            }
            catch (OperationCanceledException)
            {
                try { process.Kill(true); }
                catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
                throw new RequestError("timed-out", $"{script} ran over {RunLimit.TotalMinutes:0} minutes and was ended; look whether the change is there before you ask again");
            }
            catch (IOException e) { throw new RequestError("script-failed", script + ": " + e.Message); }
        }
    }

    private static readonly string[] Kept = { "SZA_PORTFOLIO_ROOT", "SZA_CONTRACTS_ROOT", "SZA_SYNC_MODE" };

    /// <summary>The script sees the caller's identity, not that of whatever started this program. FileDO names a ticket for
    /// a robot pass only, and such a call keeps the filing limits of a robot (TASK-FLOW section 71).</summary>
    private static void Prepare(IDictionary<string, string?> environment, string harness, JsonObject? caller, string? projectRoot)
    {
        foreach (var name in environment.Keys.Where(k => k.StartsWith("SZA_", StringComparison.OrdinalIgnoreCase) && !Kept.Contains(k, StringComparer.OrdinalIgnoreCase)
            || k.ToUpperInvariant() is "CLAUDE_CODE_SESSION_ID" or "CODEX_SESSION_ID").ToList()) environment.Remove(name);
        environment["SZA_HARNESS_ROOT"] = harness;
        if (projectRoot != null) environment["SZA_PROJECT_ROOT"] = projectRoot;
        if (Word("agent") is { } agent) environment["SZA_AGENT_ID"] = agent;
        if (Word("project") is { } project) environment["SZA_PROJECT_KEY"] = project;
        if (Word("ticket") is { } ticket)
        {
            environment["SZA_PASS_TICKET"] = ticket;
            environment["SZA_TICKET_SOURCE"] = "robot";
        }

        string? Word(string name) => Text(caller, name) is { } s && Regex.IsMatch(s, @"^[\w.:-]{1,200}$") ? s : null;
    }

    private static string? Text(JsonObject? o, string name) => o?[name] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
}
