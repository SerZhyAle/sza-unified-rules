// The ticket flow as data (TASK-FLOW section 78): the scheme and the registries of one project, the pointer to the
// version that is active for it, and the registries built into the program for a machine that has no catalog.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Threading;

namespace PQShell.Tickets;

internal static class Node
{
    public static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    public static bool True(JsonNode? n) => n is JsonValue v && v.TryGetValue<bool>(out var b) && b;

    public static IEnumerable<JsonObject> Objects(JsonNode? n) => n is JsonArray a ? a.OfType<JsonObject>() : Enumerable.Empty<JsonObject>();

    /// <summary>A string or a list of strings.</summary>
    public static IEnumerable<string> Strings(JsonNode? n) =>
        n is JsonArray a ? a.Select(Str).OfType<string>() : Str(n) is { } one ? new[] { one } : Enumerable.Empty<string>();

    public static JsonObject Parse(byte[] data) =>
        JsonNode.Parse(Encoding.UTF8.GetString(data).TrimStart('\uFEFF')) as JsonObject ?? throw new JsonException("not a JSON object");
}

/// <summary>One version of a workflow scheme: statuses, sets and which moves exist.</summary>
internal sealed class Scheme
{
    private readonly Dictionary<string, JsonObject> _statuses = new(StringComparer.Ordinal);
    private readonly Dictionary<string, HashSet<string>> _sets = new(StringComparer.Ordinal);
    private readonly Dictionary<string, HashSet<string>> _moves = new(StringComparer.Ordinal);

    public JsonObject Json { get; }
    public string Id { get; }
    public string Version { get; }
    public string Name => Id + "@" + Version;
    public IReadOnlyCollection<string> Statuses => _statuses.Keys;

    public Scheme(JsonObject json)
    {
        Json = json;
        Id = Node.Str(json["id"]) ?? "";
        Version = Node.Str(json["version"]) ?? "";
        foreach (var status in Node.Objects(json["statuses"]))
            if (Node.Str(status["id"]) is { } id) _statuses.TryAdd(id, status);
        if (json["sets"] is JsonObject sets)
            foreach (var (name, members) in sets) _sets[name] = Node.Strings(members).ToHashSet(StringComparer.Ordinal);
    }

    public bool Has(string status) => _statuses.ContainsKey(status);

    public JsonObject? Status(string status) => _statuses.GetValueOrDefault(status);

    public bool InSet(string set, string status) => _sets.TryGetValue(set, out var members) && members.Contains(status);

    /// <summary>The category of a current or a legacy status; null when the scheme does not know the value.</summary>
    public string? Category(string status)
    {
        if (_statuses.TryGetValue(status, out var current)) return Node.Str(current["category"]);
        foreach (var rule in Node.Objects(Json["legacy"]?["statuses"]))
        {
            if (Node.Str(rule["match"]) is not { } match) continue;
            var how = Node.True(rule["ignoreCase"]) ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
            if (Node.True(rule["prefix"]) ? status.StartsWith(match, how) : status.Equals(match, how)) return Node.Str(rule["category"]);
        }
        return null;
    }

    public bool Resolves(string status) => Category(status) != null;

    /// <summary>A status id, *, @set, !pattern, a comma list, or a list of those.</summary>
    public bool Matches(JsonNode? pattern, string status)
    {
        if (pattern is JsonArray list) return list.Any(p => Matches(p, status));
        if (Node.Str(pattern) is not { } text) return false;
        var parts = text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        bool One(string p) => p == "*" || p == status || (p.StartsWith('@') && InSet(p[1..], status));
        if (parts.Any(p => p[0] == '!' && One(p[1..]))) return false;
        var plain = parts.Where(p => p[0] != '!').ToList();
        return plain.Count == 0 ? parts.Length > 0 : plain.Any(One);
    }

    public IEnumerable<JsonObject> Rules(string from, string to) =>
        Node.Objects(Json["transitions"]).Where(t => Matches(t["from"], from) && Matches(t["to"], to));

    private IEnumerable<string> Targets(JsonNode? to) => to switch
    {
        JsonArray list => list.SelectMany(Targets),
        JsonObject choice => Targets(choice["to"]),
        _ => Node.Str(to) is not { } text ? Enumerable.Empty<string>()
            : text == "@link.was" ? _sets.GetValueOrDefault("active") ?? Enumerable.Empty<string>()
            : text.StartsWith('@') ? _sets.GetValueOrDefault(text[1..]) ?? Enumerable.Empty<string>()
            : text.Split(',', StringSplitOptions.TrimEntries),
    };

    private bool Automatic(string from, string to) =>
        Node.Objects(Json["automatic"]).Any(a => Matches(a["from"], from) && Targets(a["to"]).Contains(to));

    /// <summary>Why a caller may not make the move; null when it may. A conditional refusal does not forbid it.</summary>
    public string? Refusal(string from, string to)
    {
        if (!_statuses.ContainsKey(to)) return "no status " + to;
        // A legacy value has exits only, into any current status.
        if (!_statuses.ContainsKey(from)) return Resolves(from) ? null : "no status " + from;
        var rules = Rules(from, to).ToList();
        var refused = rules.FirstOrDefault(r => r["refuse"] != null && r["when"] == null);
        if (refused != null) return "refused by " + Node.Str(refused["id"]);
        return Node.Str(Json["transitionPolicy"]) == "closed" && rules.Count == 0 ? "no rule" : null;
    }

    public bool Allowed(string from, string to) => Automatic(from, to) || Refusal(from, to) == null;

    /// <summary>Every status a ticket in this one can reach in one move.</summary>
    public HashSet<string> Moves(string from)
    {
        if (!_moves.TryGetValue(from, out var moves))
            _moves[from] = moves = Resolves(from)
                ? _statuses.Keys.Where(to => to != from && Allowed(from, to)).ToHashSet(StringComparer.Ordinal)
                : new HashSet<string>(StringComparer.Ordinal);
        return moves;
    }

    /// <summary>The unconditional requirements of a move, as rule id and requirement.</summary>
    public IEnumerable<(string Rule, JsonObject Requirement)> Asks(string from, string to)
    {
        var all = Node.Objects(Json["transitions"]).ToList();
        foreach (var rule in Rules(from, to).Where(r => r["when"] == null))
        {
            var id = Node.Str(rule["id"]) ?? "";
            foreach (var q in Node.Objects(rule["requires"])) yield return (id, q);
            if (Node.Str(rule["includes"]) is { } included)
                foreach (var q in Node.Objects(all.FirstOrDefault(r => Node.Str(r["id"]) == included)?["requires"])) yield return (id, q);
        }
    }
}

/// <summary>What the store takes from the contract for one project.</summary>
internal sealed class Flow
{
    private static readonly HashSet<string> BuiltInClosed = new(StringComparer.OrdinalIgnoreCase) { "Implemented", "Verified", "Archived" };

    /// <summary>The files read and their stamps; another value means every ticket of the project is read again.</summary>
    public string Key { get; init; } = "built-in";
    public Scheme? Scheme { get; init; }
    public string? File { get; init; }
    /// <summary>The gate registry beside the scheme; null when there is none to read.</summary>
    public JsonObject? Gates { get; init; }
    public List<(string Type, bool Reverse, Regex Pattern)> Patterns { get; } = new();
    /// <summary>Link type to the words read from each end.</summary>
    public Dictionary<string, (string Out, string In, bool Weak)> Links { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, string> HeaderFields { get; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Header labels read below the header lines too.</summary>
    public HashSet<string> Anywhere { get; } = new(StringComparer.OrdinalIgnoreCase);
    public HashSet<string> LedgerFields { get; } = new(Columns.Core);
    public HashSet<string> Indexed { get; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>The fields of the registry: how a value of each is compared, and the values an enum names.</summary>
    public Dictionary<string, (string Type, string[] Values)> Fields { get; } = new(StringComparer.OrdinalIgnoreCase);

    public bool IsClosed(string status) =>
        Scheme?.Category(status) is { } category ? category is "done" or "removed" : BuiltInClosed.Contains(status);

    /// <summary>The checks a gate registry names for a requirement: of its gate, or of the mapping that fits it.</summary>
    public static IEnumerable<string> ChecksOf(JsonObject registry, JsonObject requirement)
    {
        bool Fits(JsonObject mapping) => mapping.Where(p => p.Key != "checks").All(p =>
        {
            var asked = Node.Strings(requirement[p.Key]).ToList();
            return asked.Count > 0 && asked.All(Node.Strings(p.Value).Contains);
        });
        var entry = Node.Str(requirement["kind"]) == "gate"
            ? Node.Objects(registry["gates"]).FirstOrDefault(g => Node.Str(g["id"]) == Node.Str(requirement["gate"]))
            : Node.Objects(registry["requirements"]).FirstOrDefault(Fits);
        return Node.Strings(entry?["checks"]);
    }

    public void AddLinks(JsonObject registry)
    {
        foreach (var link in Node.Objects(registry["links"]))
        {
            var id = Node.Str(link["id"]) ?? throw new JsonException("a link without an id");
            var type = Node.Str(link["stores"]) ?? id;
            if (link["stores"] == null)
                Links[type] = (Node.Str(link["out"]) ?? type, Node.Str(link["in"]) ?? type, Node.True(link["weak"]));
            var reverse = Node.True(link["reverse"]);
            foreach (var p in Node.Strings(link["patterns"]))
                Patterns.Add((type, reverse, new Regex(p, RegexOptions.Multiline | RegexOptions.Compiled)));
        }
    }

    public void AddFields(JsonObject registry)
    {
        foreach (var field in Node.Objects(registry["fields"]))
        {
            var id = Node.Str(field["id"]) ?? throw new JsonException("a field without an id");
            Fields[id] = (Node.Str(field["type"]) ?? "text", Node.Strings(field["values"]).ToArray());
            foreach (var label in Node.Strings(field["labels"]))
            {
                HeaderFields.TryAdd(label, id);
                if (Node.Str(field["where"]) == "anywhere") Anywhere.Add(label);
            }
            if (Node.Str(field["ledger"]) is { } ledger) LedgerFields.Add(ledger);
            if (Node.True(field["indexed"])) Indexed.Add(id);
        }
        LedgerFields.UnionWith(new[] { "reason", "burned" });
    }
}

internal sealed record Pin(string Id, string Version, string File, string Sha);

internal sealed record Pointer(Pin? Current, Pin? Previous);

/// <summary>Which version of the scheme is active per project: &lt;portfolio root&gt;/tickets/scheme.json.</summary>
internal static class SchemeStore
{
    public const string FileName = "scheme.json";

    public static string FilePath() => Path.Combine(ModeStore.Folder(), FileName);

    /// <summary>For answering: an absent or unreadable file means no project is pinned.</summary>
    public static Dictionary<string, Pointer> Read()
    {
        try { return Load(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return new(StringComparer.Ordinal); }
    }

    private static Dictionary<string, Pointer> Load()
    {
        var result = new Dictionary<string, Pointer>(StringComparer.Ordinal);
        var bytes = Portfolio.Read(FilePath());
        if (bytes == null || Node.Parse(bytes)["projects"] is not JsonObject projects) return result;
        static Pin? One(JsonNode? n) => n is JsonObject o && Node.Str(o["id"]) is { } id && Node.Str(o["version"]) is { } version
            && Node.Str(o["file"]) is { } file ? new Pin(id, version, file, Node.Str(o["sha"]) ?? "") : null;
        foreach (var (key, value) in projects) result[key] = new Pointer(One(value?["current"]), One(value?["previous"]));
        return result;
    }

    /// <summary>Changes the pointer of one project and logs it. A move of a pinned project is made under that
    /// project's catalog lock; onlyNew never touches a project that has a pointer. A damaged file is not written over.</summary>
    public static void Set(string project, Pointer pointer, bool onlyNew = false)
    {
        using var mutex = new Mutex(false, @"Global\" + Server.PipeName() + "-scheme");
        try { if (!mutex.WaitOne(10000)) throw new IOException("another pointer change holds the file"); }
        catch (AbandonedMutexException) { }
        try
        {
            var pointers = Load();
            if (onlyNew && pointers.ContainsKey(project)) return;
            pointers[project] = pointer;
            static JsonObject? One(Pin? p) => p == null ? null : new JsonObject { ["id"] = p.Id, ["version"] = p.Version, ["file"] = p.File, ["sha"] = p.Sha };
            var all = new JsonObject();
            foreach (var (key, value) in pointers) all[key] = new JsonObject { ["current"] = One(value.Current), ["previous"] = One(value.Previous) };
            Directory.CreateDirectory(ModeStore.Folder());
            var temp = FilePath() + "." + Environment.ProcessId + ".tmp";
            System.IO.File.WriteAllText(temp, new JsonObject { ["projects"] = all }.ToJsonString() + "\n", new UTF8Encoding(false));
            // A reader may hold the old file for a moment.
            for (var attempt = 0; ; attempt++)
            {
                try { System.IO.File.Move(temp, FilePath(), true); break; }
                catch (Exception e) when (attempt < 20 && e is IOException or UnauthorizedAccessException) { Thread.Sleep(25); }
            }
            var line = new JsonObject { ["time"] = DateTimeOffset.Now.ToString("o"), ["project"] = project, ["current"] = One(pointer.Current), ["previous"] = One(pointer.Previous) };
            System.IO.File.AppendAllText(Path.ChangeExtension(FilePath(), ".jsonl"), line.ToJsonString() + "\n", new UTF8Encoding(false));
        }
        finally { mutex.ReleaseMutex(); }
    }

    /// <summary>The lock every writer of a project's ledger takes, so a pointer never moves during a move.</summary>
    public static Mutex CatalogLock(Project project) =>
        new(false, @"Global\FMS-SpecCatalog-" + Convert.ToHexString(MD5.HashData(Encoding.UTF8.GetBytes(project.Root.TrimEnd('\\').ToLowerInvariant()))));
}

/// <summary>Finds, reads and caches the flow of a project.</summary>
internal static class Flows
{
    public const string SchemeName = "canon-ticket.scheme.json";

    private static readonly object Gate = new();
    private static readonly Dictionary<string, Flow> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static Flow? _builtIn;

    public static Flow BuiltIn
    {
        get
        {
            lock (Gate)
            {
                if (_builtIn != null) return _builtIn;
                var flow = new Flow();
                flow.AddLinks(Resource("links.json"));
                flow.AddFields(Resource("fields.json"));
                return _builtIn = flow;
            }
        }
    }

    private static JsonObject Resource(string name)
    {
        using var stream = typeof(Flows).Assembly.GetManifestResourceStream(name) ?? throw new InvalidOperationException("missing resource " + name);
        using var buffer = new MemoryStream();
        stream.CopyTo(buffer);
        return Node.Parse(buffer.ToArray());
    }

    public static string CatalogRoot()
    {
        var value = Environment.GetEnvironmentVariable("SZA_CONTRACTS_ROOT");
        return string.IsNullOrWhiteSpace(value) ? @"P:\Contracts" : value;
    }

    /// <summary>The folder of the registries for a scheme file: its own, or the parent of history/.</summary>
    public static string Folder(string schemeFile)
    {
        var folder = Path.GetDirectoryName(Path.GetFullPath(schemeFile))!;
        return Path.GetFileName(folder).Equals("history", StringComparison.OrdinalIgnoreCase) ? Path.GetDirectoryName(folder)! : folder;
    }

    /// <summary>The published scheme a project follows without a pointer: its own contract copy, else the catalog.
    /// A project with a copy folder never follows the catalog, not even while the file in it is being replaced: Adopt
    /// would pin the foreign version for good.</summary>
    public static string? Published(Project project)
    {
        var own = Path.Combine(project.Root, "docs", "contracts", "task-flow", "scheme");
        var file = Path.Combine(Directory.Exists(own) ? own : Path.Combine(CatalogRoot(), "task-flow", "scheme"), SchemeName);
        return System.IO.File.Exists(file) ? file : null;
    }

    /// <summary>A scheme file as the pointer names it: the copy in history/, which never changes.</summary>
    public static Pin? Pinned(string schemeFile)
    {
        if (Portfolio.Read(schemeFile) is not { } data) return null;
        Scheme scheme;
        try { scheme = new Scheme(Node.Parse(data)); }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return null; }
        var copy = Path.Combine(Folder(schemeFile), "history", scheme.Name + ".json");
        return System.IO.File.Exists(copy) ? new Pin(scheme.Id, scheme.Version, copy, SchemeCheck.Sha(data)) : null;
    }

    /// <summary>A project that follows no version yet takes the published one and keeps it until an activate, so a new
    /// publication alone moves no project.</summary>
    public static void Adopt(Project project)
    {
        if (SchemeStore.Read().ContainsKey(project.Key) || Published(project) is not { } published || Pinned(published) is not { } pin) return;
        try { SchemeStore.Set(project.Key, new Pointer(pin, null), onlyNew: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            Console.Error.WriteLine($"{project.Key}: the scheme pointer is not written ({e.Message})");
        }
    }

    public static Flow Of(Project project, Dictionary<string, Pointer>? pointers = null)
    {
        var pin = (pointers ?? SchemeStore.Read()).GetValueOrDefault(project.Key)?.Current;
        var scheme = pin != null && System.IO.File.Exists(pin.File) ? pin.File : Published(project);
        if (scheme == null) return BuiltIn;
        var folder = Folder(scheme);
        var fields = Path.Combine(folder, "fields.registry.json");
        var links = Path.Combine(folder, "links.registry.json");
        var gates = Path.Combine(folder, "gates.registry.json");
        var key = string.Join("|", new[] { scheme, fields, links, gates }.Select(f =>
        {
            var info = new FileInfo(f);
            return info.Exists ? $"{f}:{info.Length}:{info.LastWriteTimeUtc.Ticks}" : f + ":-";
        }));
        lock (Gate)
        {
            if (Cache.TryGetValue(key, out var cached)) return cached;
            return Cache[key] = Build(key, scheme, fields, links, gates);
        }
    }

    private static Flow Build(string key, string schemeFile, string fields, string links, string gates)
    {
        Scheme? scheme = null;
        try { scheme = new Scheme(Node.Parse(Portfolio.Read(schemeFile) ?? throw new IOException("no file " + schemeFile))); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            Console.Error.WriteLine($"scheme: {schemeFile} is not used ({e.Message})");
        }
        JsonObject? checks = null;
        try { if (Portfolio.Read(gates) is { } data) checks = Node.Parse(data); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            Console.Error.WriteLine($"scheme: {gates} is not used ({e.Message})");
        }
        var flow = new Flow { Key = key, Scheme = scheme, File = schemeFile, Gates = checks };
        Registry(links, "links.json", flow.AddLinks);
        Registry(fields, "fields.json", flow.AddFields);
        return flow;
    }

    private static void Registry(string path, string builtIn, Action<JsonObject> add)
    {
        try
        {
            if (Portfolio.Read(path) is { } data)
            {
                var document = Node.Parse(data);
                // Read into a spare flow first: a registry that fails half way must not stay half applied.
                var spare = new Flow();
                if (builtIn == "links.json") spare.AddLinks(document);
                else spare.AddFields(document);
                add(document);
                return;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException)
        {
            Console.Error.WriteLine($"scheme: {path} is not used ({e.Message})");
        }
        add(Resource(builtIn));
    }
}
