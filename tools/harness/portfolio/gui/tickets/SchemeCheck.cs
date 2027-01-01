// The checks of a candidate scheme version (CANONR-1515 research/F03 section 5.3, steps 1 to 4): static, shape,
// version, and the read-only replay over every ledger and the recorded status moves. Nothing is written.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

internal sealed record Finding(string Check, string File, string Message);

internal sealed class Replayed
{
    public int Projects, Rows, Resolved, Open, Judged, RefusedBefore;
    /// <summary>Status and the moves it no longer has, to the open tickets that had them.</summary>
    public SortedDictionary<string, List<string>> Lost { get; } = new(StringComparer.Ordinal);
    public SortedDictionary<string, List<string>> Stranded { get; } = new(StringComparer.Ordinal);
    public SortedDictionary<string, List<string>> Unresolved { get; } = new(StringComparer.Ordinal);
    /// <summary>Recorded moves the candidate would refuse, by reason.</summary>
    public SortedDictionary<string, int> Refused { get; } = new(StringComparer.Ordinal);
    /// <summary>Recorded moves that would now meet a requirement the active version did not ask.</summary>
    public SortedDictionary<string, int> AsksMore { get; } = new(StringComparer.Ordinal);
}

internal static class SchemeCheck
{
    private static readonly string[] RequirementKinds = { "attr", "note", "note-token", "link", "owner-items", "gate" };
    private static readonly string[] EffectKinds = { "mirror", "stamp", "file-home", "ledger-home", "queue-row", "set-fields", "clear-fields",
        "link-attr", "backlink", "backlink-check", "reclassify", "owner-item", "marker", "section", "run", "release-dependents", "project", "event" };
    private static readonly string[] DynamicStatus = { "@link.was", "@from-if-active", "@header", "@to" };

    /// <summary>The same rules as CTR-SCHEME of tools/check-contracts.ps1, for one scheme file and its registries.</summary>
    public static List<Finding> Static(string schemeFile)
    {
        var found = new List<Finding>();
        var folder = Flows.Folder(schemeFile);
        void Report(string file, string message) => found.Add(new Finding("static", file, message));

        JsonObject? Read(string path, string name, string format)
        {
            var bytes = Portfolio.Read(path);
            if (bytes == null) { Report(name, "missing"); return null; }
            JsonObject document;
            try { document = Node.Parse(bytes); }
            catch (JsonException e) { Report(name, "not valid JSON: " + e.Message); return null; }
            if (Node.Str(document["format"]) != format) { Report(name, $"format is '{Node.Str(document["format"])}', expected '{format}'"); return null; }
            if (document["schemaVersion"]?.ToString() != "1") { Report(name, $"unknown schemaVersion '{document["schemaVersion"]}'"); return null; }
            return document;
        }
        void Pattern(string file, string pattern)
        {
            try { _ = new Regex(pattern); }
            catch (ArgumentException) { Report(file, "pattern does not compile: " + pattern); }
        }
        List<string> Ids(string name, string format, string list)
        {
            var document = Read(Path.Combine(folder, name), name, format);
            var ids = Node.Objects(document?[list]).Select(o => Node.Str(o["id"]) ?? "").ToList();
            foreach (var twice in ids.GroupBy(i => i).Where(g => g.Count() > 1)) Report(name, $"duplicate id '{twice.Key}'");
            if (name == "links.registry.json")
                foreach (var link in Node.Objects(document?[list]))
                    foreach (var p in Node.Strings(link["patterns"])) Pattern(name, p);
            return ids;
        }

        var fieldIds = Ids("fields.registry.json", "sza-field-registry", "fields");
        var linkIds = Ids("links.registry.json", "sza-link-registry", "links");
        var gateIds = Ids("gates.registry.json", "sza-gate-registry", "gates");
        var registry = Gates(folder, Report);
        var file = Path.GetFileName(schemeFile);
        var s = Read(schemeFile, file, "sza-workflow-scheme");
        if (s == null) return found;

        var id = Node.Str(s["id"]);
        var version = Node.Str(s["version"]) ?? "";
        if (file != id + ".scheme.json" && file != $"{id}@{version}.json") Report(file, $"id '{id}' does not match the file name");
        if (!Regex.IsMatch(version, @"^\d+\.\d+$")) Report(file, $"version '{version}' is not MAJOR.MINOR");
        else
        {
            var copy = Portfolio.Read(Path.Combine(folder, "history", $"{id}@{version}.json"));
            if (copy == null) Report(file, "no history copy for version " + version);
            else if (!copy.AsSpan().SequenceEqual(Portfolio.Read(schemeFile))) Report(file, $"history copy of version {version} differs - a published version is never rewritten");
        }

        var statuses = Node.Objects(s["statuses"]).Select(o => Node.Str(o["id"]) ?? "").ToList();
        var categories = Node.Strings(s["categories"]).ToHashSet(StringComparer.Ordinal);
        var sets = s["sets"] as JsonObject ?? new JsonObject();
        var actors = (s["actors"] as JsonObject)?.Select(a => a.Key).ToHashSet(StringComparer.Ordinal) ?? new HashSet<string>();
        var items = (s["ownerItems"] as JsonObject)?.Select(a => a.Key).ToHashSet(StringComparer.Ordinal) ?? new HashSet<string>();

        foreach (var twice in statuses.GroupBy(i => i).Where(g => g.Count() > 1)) Report(file, $"duplicate status '{twice.Key}'");
        foreach (var status in Node.Objects(s["statuses"]))
            if (!categories.Contains(Node.Str(status["category"]) ?? "")) Report(file, $"status '{Node.Str(status["id"])}' names unknown category '{Node.Str(status["category"])}'");
        foreach (var (name, members) in sets)
            foreach (var member in Node.Strings(members))
                if (!statuses.Contains(member)) Report(file, $"set '{name}' names unknown status '{member}'");
        foreach (var list in new[] { "transitions", "automatic", "holds" })
            foreach (var twice in Node.Objects(s[list]).Select(o => Node.Str(o["id"]) ?? "").GroupBy(i => i).Where(g => g.Count() > 1))
                Report(file, $"duplicate {list} id '{twice.Key}'");

        void Status(JsonNode? value, string where)
        {
            if (value is JsonArray array) { foreach (var one in array) Status(one, where); return; }
            if (value is JsonObject choice) { Status(choice["to"], where); return; }
            if (Node.Str(value) is not { } text) return;
            foreach (var part in text.Split(','))
            {
                var p = part.Trim().TrimStart('!');
                if (p == "*" || statuses.Contains(p) || DynamicStatus.Contains(p) || (p.StartsWith('@') && sets.ContainsKey(p[1..]))) continue;
                Report(file, $"{where} names unknown status or set '{p}'");
            }
        }
        void Field(JsonNode? value, string where)
        {
            foreach (var name in Node.Strings(value))
                if (!fieldIds.Contains(name)) Report(file, $"{where} names unknown field '{name}'");
        }
        void Actor(JsonNode? value, string where)
        {
            foreach (var name in Node.Strings(value))
                if (!actors.Contains(name)) Report(file, $"{where} names unknown actor '{name}'");
        }
        void Requirement(JsonNode? list, string where)
        {
            foreach (var q in Node.Objects(list))
            {
                var kind = Node.Str(q["kind"]) ?? "";
                if (!RequirementKinds.Contains(kind)) { Report(file, $"{where} has unknown requirement kind '{kind}'"); continue; }
                if (kind == "gate" && !gateIds.Contains(Node.Str(q["gate"]) ?? "")) Report(file, $"{where} names unknown gate '{Node.Str(q["gate"])}'");
                if (kind == "attr") { Field(q["field"], where); Field(q["anyOf"], where); }
                if (kind == "link" && !linkIds.Contains(Node.Str(q["type"]) ?? "")) Report(file, $"{where} names unknown link type '{Node.Str(q["type"])}'");
                foreach (var p in Node.Strings(q["anyPattern"])) Pattern(file, p);
            }
        }
        // Only what binds (requires, reaffirm) has to be carried out by a check; advice does not.
        void Binding(JsonNode? list, string where)
        {
            Requirement(list, where);
            foreach (var q in Node.Objects(list))
                if (registry != null && !registry.Carries(q))
                    Report(file, $"{where} requirement '{Node.Str(q["kind"])} {Node.Str(q["gate"]) ?? Node.Str(q["field"]) ?? Node.Str(q["type"]) ?? ""}' maps to no registered check");
        }
        void Effect(JsonNode? list, string where)
        {
            foreach (var e in Node.Objects(list))
            {
                var kind = Node.Str(e["kind"]) ?? "";
                if (!EffectKinds.Contains(kind)) { Report(file, $"{where} has unknown effect kind '{kind}'"); continue; }
                if (kind is "mirror" or "stamp") Field(e["field"], where);
                if (kind is "set-fields" or "clear-fields") Field(e["fields"], where);
                if (kind == "link-attr" && !linkIds.Contains(Node.Str(e["type"]) ?? "")) Report(file, $"{where} names unknown link type '{Node.Str(e["type"])}'");
                if (kind == "run" && !gateIds.Contains(Node.Str(e["gate"]) ?? "")) Report(file, $"{where} names unknown gate '{Node.Str(e["gate"])}'");
                if (kind == "owner-item" && Node.Str(e["item"]) is { } item && !items.Contains(item)) Report(file, $"{where} names unknown owner item '{item}'");
            }
        }

        foreach (var row in Node.Objects(s["initial"]))
        {
            var where = $"initial '{Node.Str(row["status"])}'";
            Status(row["status"], where);
            Status(row["fallback"], where);
            Actor(row["actors"], where);
            Binding(row["requires"], where);
            Effect(row["effects"], where);
        }
        var transitionIds = Node.Objects(s["transitions"]).Select(o => Node.Str(o["id"]) ?? "").ToList();
        foreach (var t in Node.Objects(s["transitions"]))
        {
            var where = $"transition '{Node.Str(t["id"])}'";
            Status(t["from"], where);
            Status(t["to"], where);
            Actor(t["actors"], where);
            Binding(t["requires"], where);
            Requirement(t["advice"], where);
            Binding(t["reaffirm"], where);
            Effect(t["effects"], where);
            if (t["when"] is JsonObject when)
            {
                Field(when["field"], where);
                if (Node.Str(when["ownerItem"]) is { } item && !items.Contains(item)) Report(file, $"{where} names unknown owner item '{item}'");
            }
            if (Node.Str(t["includes"]) is { } included && !transitionIds.Contains(included)) Report(file, $"{where} includes unknown rule '{included}'");
        }
        Effect(s["always"]?["effects"], "always");
        foreach (var a in Node.Objects(s["automatic"]))
        {
            var where = $"automatic '{Node.Str(a["id"])}'";
            Status(a["from"], where);
            Status(a["to"], where);
            Status(a["onRefusal"], where);
            Actor(a["actor"], where);
            Effect(a["effects"], where);
        }
        foreach (var h in Node.Objects(s["holds"]))
        {
            if (h["when"] is not JsonObject when) continue;
            var where = $"hold '{Node.Str(h["id"])}'";
            Status(when["status"], where);
            Field(when["field"], where);
        }
        if (s["release"]?["blockerStatus"] is JsonObject blockers)
            foreach (var (status, _) in blockers) Status(JsonValue.Create(status), "release");
        if (s["release"]?["waitUntil"] is JsonObject waits)
            foreach (var (_, wait) in waits) Status(wait?["exclude"], "release");
        return found;
    }

    private sealed record Registry(HashSet<string> Checks, JsonObject Document)
    {
        public bool Carries(JsonObject requirement)
        {
            var named = Flow.ChecksOf(Document, requirement).ToList();
            return named.Count > 0 && named.All(Checks.Contains);
        }
    }

    /// <summary>The checks of a registry 1.1 and the scripts it names; null for a 1.0 registry, which names none.</summary>
    private static Registry? Gates(string folder, Action<string, string> report)
    {
        const string name = "gates.registry.json";
        JsonObject document;
        try { if (Portfolio.Read(Path.Combine(folder, name)) is not { } bytes) return null; else document = Node.Parse(bytes); }
        catch (JsonException) { return null; }
        if (document["checks"] == null) return null;
        var checks = Node.Objects(document["checks"]).ToList();
        var gates = Node.Objects(document["gates"]).ToList();
        foreach (var twice in checks.GroupBy(c => Node.Str(c["id"])).Where(g => g.Count() > 1)) report(name, $"duplicate check id '{twice.Key}'");
        var harness = HarnessFolder();
        if (harness == null) report(name, "the harness folder is not found, so no script can be held against it - set SZA_HARNESS_ROOT");
        else
            foreach (var entry in gates.Concat(checks))
            {
                var script = Node.Str(entry["script"]) ?? "";
                if (script.StartsWith('@')) continue;
                if (script.Length == 0 || !File.Exists(Path.Combine(harness, script)))
                    report(name, $"'{Node.Str(entry["id"])}' names a missing script '{script}'");
            }
        return new Registry(checks.Select(c => Node.Str(c["id"]) ?? "").ToHashSet(StringComparer.Ordinal), document);
    }

    private static string? HarnessFolder()
    {
        static bool Holds(string folder) => File.Exists(Path.Combine(folder, "spec_catalog", "update.ps1"));
        if (Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT") is { Length: > 0 } named) return Holds(named) ? named : null;
        for (var at = new DirectoryInfo(AppContext.BaseDirectory); at != null; at = at.Parent)
            if (Holds(Path.Combine(at.FullName, "tools", "harness"))) return Path.Combine(at.FullName, "tools", "harness");
            else if (Holds(at.FullName)) return at.FullName;
        return Portfolio.Projects().Select(p => Path.Combine(p.Root, "tools", "harness")).FirstOrDefault(Holds);
    }

    /// <summary>Every status keeps a way out, so a removed one is revivable; a waiting one names what ends the wait.</summary>
    public static List<Finding> Shape(Scheme scheme, string file)
    {
        var found = new List<Finding>();
        foreach (var status in scheme.Statuses)
        {
            if (scheme.Moves(status).Count == 0) found.Add(new Finding("shape", file, $"status '{status}' has no exit"));
            if (scheme.Category(status) == "waiting" && scheme.Status(status)?["waitsFor"] == null)
                found.Add(new Finding("shape", file, $"waiting status '{status}' does not say what ends the wait"));
        }
        return found;
    }

    private static (int Major, int Minor) Number(string version)
    {
        var parts = version.Split('.');
        return parts.Length == 2 && int.TryParse(parts[0], out var major) && int.TryParse(parts[1], out var minor) ? (major, minor) : (0, 0);
    }

    /// <summary>compat.previous: removed status to the one its tickets stand in now.</summary>
    public static Dictionary<string, string> Compat(Scheme scheme)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        var previous = scheme.Json["compat"]?["previous"];
        foreach (var entry in previous is JsonObject one ? new[] { one } : Node.Objects(previous).ToArray())
        {
            if (Node.Str(entry["from"]) is { } from && Node.Str(entry["to"]) is { } to) map[from] = to;
            else
                foreach (var (name, value) in entry)
                    if (Node.Str(value) is { } target) map[name] = target;
        }
        return map;
    }

    private static bool Ranked(Scheme scheme, string status)
    {
        var row = scheme.Status(status);
        return scheme.InSet("queued", status) || scheme.InSet("releaseReady", status)
            || Node.True(row?["releaseReady"]) || Node.True(row?["queued"]) || Node.Str(row?["queued"]) != null;
    }

    /// <summary>Against the highest lower version (of history/ or in use), the contract block, and the hashes in use.</summary>
    public static List<Finding> Version(Scheme scheme, string schemeFile, IEnumerable<Pin> used)
    {
        var found = new List<Finding>();
        var file = Path.GetFileName(schemeFile);
        var folder = Flows.Folder(schemeFile);
        void Report(string message) => found.Add(new Finding("version", file, message));

        if (Portfolio.Read(Path.Combine(Path.GetDirectoryName(folder)!, "README.md")) is { } readme
            && Regex.Match(Encoding.UTF8.GetString(readme), @"^version:[ \t]*(\d+\.\d+)", RegexOptions.Multiline) is { Success: true } block
            && Node.Str(scheme.Json["contract"]?["version"]) is { } named && Number(named).CompareTo(Number(block.Groups[1].Value)) > 0)
            Report($"names contract version {named}, the contract block carries {block.Groups[1].Value}");

        var inUse = used.Where(p => p.Id == scheme.Id).DistinctBy(p => p.Version + p.Sha).ToList();
        foreach (var pin in inUse)
            if (Portfolio.Read(Path.Combine(folder, "history", $"{pin.Id}@{pin.Version}.json")) is { } now && pin.Sha.Length > 0 && Sha(now) != pin.Sha)
                Report($"history of version {pin.Version} is not the file that is in use - a published version is never rewritten");

        var history = Path.Combine(folder, "history");
        // A candidate folder without the older copies is still held against the version the projects follow.
        var previousFile = (Directory.Exists(history) ? Directory.EnumerateFiles(history, scheme.Id + "@*.json") : Enumerable.Empty<string>())
            .Concat(inUse.Select(p => p.File).Where(File.Exists))
            .Select(f => (File: f, Number: Number(Path.GetFileNameWithoutExtension(f)[(scheme.Id.Length + 1)..])))
            .Where(f => f.Number.CompareTo(Number(scheme.Version)) < 0).OrderByDescending(f => f.Number).Select(f => f.File).FirstOrDefault();
        if (previousFile == null) return found;
        Scheme previous;
        try { previous = new Scheme(Node.Parse(Portfolio.Read(previousFile)!)); }
        catch (JsonException e) { Report($"{Path.GetFileName(previousFile)} is not valid JSON: {e.Message}"); return found; }

        var major = Number(scheme.Version).Major > Number(previous.Version).Major;
        foreach (var status in scheme.Statuses.Where(s => !previous.Has(s)))
            if (!major && Ranked(scheme, status)) Report($"status '{status}' is added to a ranked set - a MAJOR version");
        var compat = Compat(scheme);
        foreach (var status in previous.Statuses.Where(s => !scheme.Has(s)))
        {
            if (!major) Report($"status '{status}' is removed - a MAJOR version");
            if (!compat.TryGetValue(status, out var target) || !scheme.Has(target)) Report($"removed status '{status}' has no compat.previous entry naming a current one");
        }
        if (!major && Node.Str(scheme.Json["transitionPolicy"]) != Node.Str(previous.Json["transitionPolicy"]))
            Report("transitionPolicy changed - a MAJOR version");
        return found;
    }

    public static string Sha(byte[] data) => Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(data));

    private static void Put(SortedDictionary<string, List<string>> map, string key, string ticket)
    {
        if (!map.TryGetValue(key, out var list)) map[key] = list = new List<string>();
        list.Add(ticket);
    }

    /// <summary>Every ledger row and the recorded moves of the last days, judged by the candidate. Read-only.</summary>
    public static Replayed Replay(List<Project> projects, Scheme candidate, int days)
    {
        var result = new Replayed { Projects = projects.Count };
        var compat = Compat(candidate);
        var pointers = SchemeStore.Read();
        var active = projects.ToDictionary(p => p.Key, p => Flows.Of(p, pointers).Scheme ?? candidate);
        string Mapped(string status) => candidate.Resolves(status) ? status : compat.GetValueOrDefault(status, status);

        foreach (var project in projects)
        {
            var old = active[project.Key];
            foreach (var ledger in project.Ledgers.Where(l => l.Kind != "burned"))
                foreach (var line in LedgerText.Split(Portfolio.Read(project.Full(ledger.Relative)) ?? Array.Empty<byte>()).Lines)
                {
                    if (Row(line.Body) is not { } row || Field(row, "id") is not { } id) continue;
                    var status = Field(row, "status") ?? "";
                    var ticket = project.Key + ":" + id;
                    var now = Mapped(status);
                    result.Rows++;
                    var open = ledger.Kind == "active" && old.Category(status) is not ("done" or "removed");
                    if (open) result.Open++;
                    if (candidate.Resolves(now)) result.Resolved++;
                    else
                    {
                        // A ticket this version would leave without a status refuses it; a value nobody knows is only named.
                        Put(old.Resolves(status) ? result.Stranded : result.Unresolved, status, ticket);
                        continue;
                    }
                    if (!open) continue;
                    var had = old.Moves(status);
                    var has = candidate.Moves(now);
                    if (has.Count == 0 && had.Count > 0) Put(result.Stranded, status, ticket);
                    var lost = had.Where(m => !has.Contains(m) && m != now).OrderBy(m => m, StringComparer.Ordinal).ToList();
                    if (lost.Count > 0) Put(result.Lost, status + " -> " + string.Join(", ", lost), ticket);
                }
        }

        var runs = Path.Combine(Portfolio.Root(), "runs.jsonl");
        var from = DateTimeOffset.Now.AddDays(-days);
        foreach (var line in LedgerText.Split(Portfolio.Read(runs) ?? Array.Empty<byte>()).Lines)
        {
            if (Row(line.Body) is not { } row) continue;
            var project = Field(row, "repo") ?? "";
            var before = Field(row, "statusBefore") ?? "";
            var after = Field(row, "statusAfter") ?? "";
            if (before.Length == 0 || after.Length == 0 || before == after || !active.TryGetValue(project, out var old)) continue;
            if (!DateTimeOffset.TryParse(Field(row, "finishedAt"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var at) || at < from) continue;
            result.Judged++;
            var (wasFrom, wasTo) = (Mapped(before), Mapped(after));
            if (!candidate.Allowed(wasFrom, wasTo))
            {
                if (!old.Allowed(before, after)) { result.RefusedBefore++; continue; }
                var why = candidate.Refusal(wasFrom, wasTo) ?? "no rule";
                result.Refused[why] = result.Refused.GetValueOrDefault(why) + 1;
                continue;
            }
            var asked = old.Asks(before, after).Select(a => a.Requirement.ToJsonString()).ToHashSet();
            foreach (var what in candidate.Asks(wasFrom, wasTo).Where(a => !asked.Contains(a.Requirement.ToJsonString()))
                         .Select(a => a.Rule + ": " + Node.Str(a.Requirement["kind"]) + " " + (Node.Str(a.Requirement["gate"]) ?? Node.Str(a.Requirement["field"]) ?? Node.Str(a.Requirement["type"]) ?? "")).Distinct())
                result.AsksMore[what] = result.AsksMore.GetValueOrDefault(what) + 1;
        }
        return result;
    }

    private static JsonObject? Row(byte[] line)
    {
        try { return Node.Parse(line); }
        catch (JsonException) { return null; }
    }

    private static string? Field(JsonObject row, string name) => Node.Str(row[name]);
}
