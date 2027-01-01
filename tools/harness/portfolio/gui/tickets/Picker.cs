// "What is next" for one project, in the answer shape of spec_catalog/spec-next-preflight.ps1 -Format json (CANONR-1540).
//
// The rules belong to the scripts (_rank-projection.ps1, _auto-skip.ps1, _blocker-links.ps1, _status-sets.ps1,
// batch/_idle-runs.ps1, skip-cache.ps1, locks/ticket-lease.ps1); this file repeats them as the dispatcher asks them
// (SZA_PQ_PICKER=1, complete scan), and `pqtickets next --compare` holds the two against each other. Where the program
// cannot be sure to say the same it says supported:false with a reason, and the caller asks the scripts.
//
// Every file is looked at during the question. Only what a file holds is kept between questions, by its size and time.
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

/// <summary>The program leaves this question to the scripts.</summary>
internal sealed class Declined : Exception
{
    public Declined(string reason, string detail = "") : base(detail) => Reason = reason;
    public string Reason { get; }
}

/// <summary>What a file held, kept while its size and time stay.</summary>
internal sealed class FileCache<T> where T : class
{
    private readonly ConcurrentDictionary<string, (long Size, long Time, T Value)> _files = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Null: no such file.</summary>
    public T? Get(string path, Func<string, T> read) => Get(new FileInfo(path), read);

    public T? Get(FileInfo file, Func<string, T> read)
    {
        if (!file.Exists)
        {
            _files.TryRemove(file.FullName, out _);
            return null;
        }
        var (size, time) = (file.Length, file.LastWriteTimeUtc.Ticks);
        if (_files.TryGetValue(file.FullName, out var hit) && hit.Size == size && hit.Time == time) return hit.Value;
        var looked = DateTime.UtcNow;
        if (Portfolio.Read(file.FullName) is not { } data) return null;
        var value = read(Decode(data));
        // A file still being written, or written a moment ago, is read again at the next question.
        if (data.Length == size && Portfolio.Settled(time, looked)) _files[file.FullName] = (size, time, value);
        return value;
    }

    private static string Decode(byte[] data)
    {
        using var reader = new StreamReader(new MemoryStream(data), new UTF8Encoding(false), true);
        return reader.ReadToEnd();
    }
}

/// <summary>The values of a project's profile that decide the order, with the harness defaults under them.</summary>
internal sealed class PickProfile
{
    private static readonly string[] PathKeys =
    {
        "journal", "journalArchive", "burnedIds", "specsDir", "specArchiveDir", "releaseQueue", "releaseReady", "releaseQueueDone",
        "releasesDir", "tempDir", "locksDir", "leasesDir", "leaseHandoffDir", "lockHandoffDir", "agentChatDir", "queueRunsDir",
        "queueStopFile", "skipCache", "migrateDoneDir", "gateMetrics", "toolFailures", "contextSignalDir", "watchdogLog", "changelog",
        "documentRegistry", "contractsDir", "localDocumentRegistry", "docsMap", "sitemap", "allFeatures", "allFeaturesPrivate",
        "allFeaturesSchema", "allFeaturesFlavorsBaseline", "featureMatrix", "commandsDir", "probeBaseline", "specAllQueueLock",
    };
    private static readonly string[] GrammarKeys =
        { "ticketIdPattern", "specFilePattern", "specFileTemplate", "legacyTicketIdPatterns", "statusVocabulary", "closedStatuses" };
    private static readonly string[] RunnerKeys =
    {
        "passCeiling", "command", "promptTemplate", "decisionStatuses", "cheapStatuses", "cheapTierMax", "alwaysStrongStatuses",
        "strongTierMin", "shapeCheapTierMax", "complexityModels", "effortByModel", "instances", "argsTemplate", "headlessMatch",
        "limitResumeMarginSeconds", "limitPollMinutes", "idleRunThreshold", "idleOutcomes", "modelPolicy",
    };
    // Sections of the shipped profile, and the ones only a project's own scripts read.
    private static readonly string[] Sections =
    {
        "version", "projectName", "envPrefix", "paths", "grammar", "modules", "locks", "probes", "hooks", "runner", "commands",
        "releaseNote", "publishedDocs", "inventory", "site", "harness", "portfolio", "android", "temp", "ownProgramsGuard",
        "ownProgramsGuardPilot", "extraction", "codexContext", "concurrency", "trivial", "delivery",
    };

    private static readonly string[] DefaultIdle = { "ok", "timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost" };

    private readonly Dictionary<string, string> _paths;
    public Regex[] IdPatterns { get; }
    /// <summary>Every id shape without its anchors, as a piece of a larger pattern.</summary>
    public string Fragment { get; }
    public Regex QueueRow { get; }
    public Regex OldQueueRow { get; }
    public Regex IdInText { get; }
    public Regex WholeId { get; }
    public int IdleThreshold { get; }
    public HashSet<string> IdleOutcomes { get; }

    public string this[string key] => _paths[key];

    public PickProfile(JsonObject json, string prefix)
    {
        if (json["version"] is { } version && version.ToString() != "1") throw new Declined("profile-version", version.ToString());
        Known(json, Sections, "");
        var paths = Section(json, "paths", PathKeys);
        var grammar = Section(json, "grammar", GrammarKeys);
        var runner = Section(json, "runner", RunnerKeys);

        var specs = (Text(paths, "specsDir") ?? "PLAN").Replace('\\', '/').Trim().TrimEnd('/');
        _paths = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["specsDir"] = Text(paths, "specsDir") ?? "PLAN",
            ["journal"] = Text(paths, "journal") ?? specs + "/spec-catalog.jsonl",
            ["journalArchive"] = Text(paths, "journalArchive") ?? specs + "/spec-catalog-archive.jsonl",
            ["releaseQueue"] = Text(paths, "releaseQueue") ?? specs + "/RELEASE_QUEUE.md",
            ["releaseReady"] = Text(paths, "releaseReady") ?? specs + "/RELEASE_READY.md",
            ["releaseQueueDone"] = Text(paths, "releaseQueueDone") ?? specs + "/RELEASE_QUEUE_DONE.md",
            ["tempDir"] = Text(paths, "tempDir") ?? "temp",
            ["leasesDir"] = Text(paths, "leasesDir") ?? "temp/SPEC-TICKET.LEASES",
            ["queueRunsDir"] = Text(paths, "queueRunsDir") ?? "temp/spec-queue",
            ["skipCache"] = Text(paths, "skipCache") ?? "temp/spec-next-skip-cache.json",
        };

        var shapes = new List<string> { Text(grammar, "ticketIdPattern") ?? (prefix.Length > 0 ? "^" + prefix + @"-\d{4}$" : @"^S\d{4}$") };
        foreach (var old in Node.Strings(grammar?["legacyTicketIdPatterns"]))
            if (old.Length > 0 && !shapes.Contains(old)) shapes.Add(old);
        IdPatterns = shapes.Select(s => new Regex(s, RegexOptions.IgnoreCase | RegexOptions.Compiled)).ToArray();
        var cores = shapes.Select(s => Regex.Replace(Regex.Replace(s, @"^\^", ""), @"\$$", "")).ToList();
        Fragment = cores.Count == 1 ? cores[0] : "(?:" + string.Join("|", cores) + ")";
        const string changed = @"(?:\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?|\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?)";
        QueueRow = new Regex(@"^\s*(?<t>" + Fragment + @"_\S*)\s+" + changed + @"\s+(?:\S.*?)\s*$", RegexOptions.IgnoreCase | RegexOptions.Compiled);
        OldQueueRow = new Regex(@"^\s*(?<r>\d+|--)\s+(?<t>" + Fragment + @"_\S*)\s+" + changed + @"\s+(?:\S.*?)\s*$", RegexOptions.IgnoreCase | RegexOptions.Compiled);
        IdInText = new Regex(@"\b" + Fragment + @"\b", RegexOptions.Compiled);
        WholeId = new Regex("^" + Fragment + "$", RegexOptions.IgnoreCase | RegexOptions.Compiled);

        IdleThreshold = runner?["idleRunThreshold"] is JsonValue n && n.TryGetValue<int>(out var threshold) && threshold >= 1 ? threshold : 2;
        var outcomes = Node.Strings(runner?["idleOutcomes"]).ToList();
        IdleOutcomes = new HashSet<string>(outcomes.Count > 0 ? outcomes : DefaultIdle, StringComparer.OrdinalIgnoreCase);
        // Two spellings of one outcome, and the ceiling that counts wherever the time limit does.
        if (IdleOutcomes.Contains("no-progress") || IdleOutcomes.Contains("no-progress-or-claim-lost"))
        {
            IdleOutcomes.Add("no-progress");
            IdleOutcomes.Add("no-progress-or-claim-lost");
        }
        if (IdleOutcomes.Contains("timeout")) IdleOutcomes.Add("ceiling-hit");
    }

    private static JsonObject? Section(JsonObject json, string name, string[] known)
    {
        if (json[name] is not { } node) return null;
        if (node is not JsonObject section) throw new Declined("profile-key", name);
        Known(section, known, name + ".");
        return section;
    }

    private static void Known(JsonObject section, string[] known, string at)
    {
        foreach (var (key, _) in section)
            if (!key.StartsWith('$') && !key.EndsWith("Comment", StringComparison.Ordinal) && !known.Contains(key)) throw new Declined("profile-key", at + key);
    }

    private static string? Text(JsonObject? section, string key)
    {
        if (section == null || !section.TryGetPropertyValue(key, out var node)) return null;
        return Node.Str(node) is { } text && text.Trim().Length > 0 ? text : throw new Declined("profile-value", key);
    }
}

/// <summary>A ledger row: the fields the order and the filters read.</summary>
internal sealed class PickRow
{
    public required JsonObject Json { get; init; }
    public required string Id { get; init; }
    public required string Status { get; init; }
    public string Name { get; init; } = "";
    public string File { get; init; } = "";
    public string Note { get; init; } = "";
    public string Updated { get; init; } = "";
    public string Package { get; init; } = "";
    public int Priority { get; init; }
    public int PackageOrder { get; init; }
    public string[] Former { get; init; } = Array.Empty<string>();
    public bool Published { get; init; }
    /// <summary>Every field the ranking reads without a test is there.</summary>
    public bool Whole { get; init; }
}

internal sealed class PickLedger
{
    public List<PickRow> Rows { get; } = new();
    /// <summary>Own ids first, then former ones: a former id never hides a row that carries it as its own.</summary>
    public Dictionary<string, PickRow> ById { get; } = new(StringComparer.OrdinalIgnoreCase);

    public static PickLedger Parse(string text)
    {
        var ledger = new PickLedger();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0) continue;
            if (JsonNode.Parse(line) is not JsonObject json) throw new Declined("ledger-row", "not an object");
            string Of(string name) => json[name] switch { null => "", JsonValue v => v.ToString(), { } other => other.ToJsonString() };
            if (!json.ContainsKey("status") || Of("id").Length == 0) throw new Declined("ledger-row", Of("id"));
            ledger.Rows.Add(new PickRow
            {
                Json = json,
                Id = Of("id"),
                Status = Of("status"),
                Name = Of("name"),
                File = Of("file"),
                Note = Of("statusNote"),
                Updated = Of("updated"),
                Package = Of("package"),
                Priority = Whole(json["priority"]),
                PackageOrder = Whole(json["packageOrder"]),
                Former = Node.Strings(json["formerIds"]).Where(f => f.Length > 0).ToArray(),
                Published = (json["shipments"] is JsonObject one ? new[] { one } : Node.Objects(json["shipments"])).Any(s => s["version"] is JsonValue v && v.ToString().Length > 0),
                Whole = Of("file").Length > 0 && json.ContainsKey("name") && json.ContainsKey("priority") && json.ContainsKey("updated"),
            });
        }
        ledger.Rows.Sort((a, b) => StringComparer.OrdinalIgnoreCase.Compare(a.Id, b.Id));
        foreach (var row in ledger.Rows) ledger.ById.TryAdd(row.Id, row);
        foreach (var row in ledger.Rows)
            foreach (var former in row.Former) ledger.ById.TryAdd(former, row);
        return ledger;
    }

    private static int Whole(JsonNode? node)
    {
        if (node == null) return 0;
        if (node is JsonValue v && v.TryGetValue<int>(out var n)) return n;
        if (double.TryParse(node.ToString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) return (int)Math.Round(d, MidpointRounding.ToEven);
        throw new Declined("ledger-row", "not a number: " + node.ToJsonString());
    }
}

/// <summary>What the text of a ticket says about being taken: read once per content of the file.</summary>
internal sealed class PickSpec
{
    private static readonly Regex Yaml = new(@"^---\s*\n(.*?)\n---\s*\n", RegexOptions.Singleline | RegexOptions.Compiled);
    private static readonly Regex YamlLine = new(@"^\s*([A-Za-z_][A-Za-z0-9_-]*)\s*:\s*(.+?)\s*$", RegexOptions.Compiled);
    private static readonly Regex TierLine = new(@"^\*\*Tier:\*\*\s*([^\r\n]+?)\s*$", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex[] Gates = new[]
    {
        @"автоматическая\s+передача\s+отключена", @"запуск\s+выполняется\s+отдельной\s+командой", @"owner\s+directive", @"manual\s+handoff\s+required",
    }.Select(p => new Regex(p, RegexOptions.IgnoreCase | RegexOptions.Compiled)).ToArray();
    private static readonly Regex NotBeforeLine = new(@"^(?:\*\*)?Not before:(?:\*\*)?[ \t]*(\d{4}-\d\d-\d\d)\b", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex WaitLine = new(@"^(?:\*\*)?Wait until:(?:\*\*)?[ \t]*(implemented|published)\b", RegexOptions.Multiline | RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex Heading = new(@"^##\s", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex StageLine = new(@"^\*\*Stage:\*\*[ \t]*([^\r\n]+?)[ \t]*\r?$", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex StageYaml = new(@"^---\s*\r?\n(.*?)\r?\n---\s*(?:\r?\n|$)", RegexOptions.Singleline | RegexOptions.Compiled);
    private static readonly Regex StageYamlLine = new(@"^\s*stage\s*:\s*([^\r\n#]+?)\s*$", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex DependsLine = new(@"\*\*Depends on:\*\*[ \t]*(?<v>[^\r\n]*(?:\r?\n(?![ \t]*(?:\r?$|#|\*\*|[-*+][ \t]|\||>))[^\r\n]*)*)", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex DependsList = new(@"\*\*Depends on:\*\*[ \t]*\r?\n(?:[ \t]*\r?\n)*(?<v>(?:[ \t]*[-*+][ \t][^\r\n]*(?:\r?\n|$))+)", RegexOptions.Multiline | RegexOptions.Compiled);
    internal static readonly Regex Section10 = new(@"^##\s+10\.[^\n]*\n(.+?)(?:\r?\n##\s|\z)", RegexOptions.Multiline | RegexOptions.Singleline | RegexOptions.Compiled);

    private const string Item = @"(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*";
    private const string Separator = @"\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*(?:\r?\n[ \t]*)?|[ \t]+)\**";
    private static readonly Regex Token = new(@"(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>" + Item + "(?:" + Separator + Item + ")*)", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex One = new(@"(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)", RegexOptions.Compiled);

    public bool Empty { get; }
    public bool Tier5 { get; }
    public bool OwnerGate { get; }
    public string NotBefore { get; } = "";
    public string WaitFor { get; } = "";
    public string Stage { get; } = "";
    private readonly string? _depends;
    private readonly List<(string Key, string Id)> _section = new();
    private readonly bool _qualified;

    public PickSpec(string text)
    {
        Empty = text.Length == 0;
        if (Empty) return;
        Tier5 = Regex.IsMatch(Tier(text), @"^\s*5");
        OwnerGate = Gates.Any(g => g.IsMatch(text));
        if (NotBeforeLine.Match(text) is { Success: true } day) NotBefore = day.Groups[1].Value;
        if (WaitLine.Match(text) is { Success: true } wait) WaitFor = wait.Groups[1].Value.ToLowerInvariant();
        Stage = StageOf(text);
        if (!Names(text)) return;
        _depends = Depends(text);
        if (Section10.Match(text) is { Success: true } section) _section = Tokens(section.Groups[1].Value);
        _qualified = Tokens(text).Any(t => t.Key.Length > 0);
    }

    private static string Tier(string text)
    {
        string? tier = null;
        if (Yaml.Match(text) is { Success: true } yaml)
            foreach (var line in yaml.Groups[1].Value.Split('\n'))
                if (YamlLine.Match(line) is { Success: true } m && m.Groups[1].Value.Equals("Tier", StringComparison.OrdinalIgnoreCase)) tier = m.Groups[2].Value.Trim();
        return tier ?? (TierLine.Match(text) is { Success: true } header ? header.Groups[1].Value.Trim() : "");
    }

    private static string StageOf(string text)
    {
        var header = Heading.Match(text) is { Success: true } body ? text[..body.Index] : text;
        if (StageLine.Match(header) is { Success: true } line) return line.Groups[1].Value.Trim().ToLowerInvariant();
        return StageYaml.Match(header) is { Success: true } yaml && StageYamlLine.Match(yaml.Groups[1].Value) is { Success: true } stage
            ? stage.Groups[1].Value.Trim().ToLowerInvariant() : "";
    }

    private static bool Names(string text) =>
        text.Contains("**Depends on:**", StringComparison.Ordinal) || text.Contains("blocker", StringComparison.OrdinalIgnoreCase) || text.Contains("блокер", StringComparison.OrdinalIgnoreCase);

    internal static string? Depends(string text)
    {
        if (DependsLine.Match(text) is not { Success: true } line) return null;
        if (line.Groups["v"].Value.Trim().Length > 0) return line.Groups["v"].Value;
        return DependsList.Match(text) is { Success: true } list ? list.Groups["v"].Value : "";
    }

    /// <summary>The ids of every blocker token, by the harness grammar: the list ends at the first word that is neither an
    /// id nor a separator. The loader of the store reads the same (CANONR-1525).</summary>
    internal static List<(string Key, string Id)> Tokens(string text) =>
        text.Length == 0 ? new() : Token.Matches(text).SelectMany(m => One.Matches(m.Groups["list"].Value)).Select(m => (m.Groups["k"].Value, m.Groups["i"].Value)).ToList();

    /// <summary>The ids of this project that the ticket waits for, and whether it names one of another project.</summary>
    public (List<string> Local, bool Qualified) Blockers(PickProfile profile, string note, string self)
    {
        var said = note.Length > 0 && Names(note) ? Tokens(note) : new();
        var ids = new List<string>();
        if (_depends != null) ids.AddRange(profile.IdInText.Matches(_depends).Select(m => m.Value));
        ids.AddRange(_section.Concat(said).Where(t => t.Key.Length == 0 && profile.WholeId.IsMatch(t.Id)).Select(t => t.Id));
        var local = ids.Distinct(StringComparer.OrdinalIgnoreCase).Where(i => !i.Equals(self, StringComparison.OrdinalIgnoreCase))
            .OrderBy(i => i, StringComparer.OrdinalIgnoreCase).ToList();
        return (local, _qualified || said.Any(t => t.Key.Length > 0));
    }
}

/// <summary>One line of a run journal.</summary>
internal sealed record PickRun(string Id, DateTime Finished, string Outcome, bool Moved, string Before, string After, string Hash);

internal static class Picker
{
    private const double StaleMinutes = 45;
    private const double CeilingMinutes = 480;
    private static readonly string[] Eligible = { "Draft", "Approved", "Tactical", "In Progress", "Partial", "Broken", "BlockByOtherTask" };
    private static readonly string[] Ready = { "Implemented", "Verified", "BlockNeedUserTest" };
    private static readonly string[] Parked = { "BlockQuestions", "BlockExternal", "BlockByOtherTask" };
    private static readonly string[] Neutral =
        { "limit-hit", "claim-lost-before-launch", "launch-failed", "idle-stall", "self-yield", "cross-audit-pass", "cross-audit-bounce", "drift-requeue", "device-wait" };
    private static readonly string[] Overridden = { "blocker-not-verified", "blocker-cross-repo", "not-before", "stage-", "finishing-" };
    private static readonly Regex Marker = new(@"\s*\[(?:idle|taken)\s[^\]]*\]\s*$", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex Package = new(@"^\s*(\d+|--)\s*$|^##\s+release\s+(\d+|--)\b", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex Phases = new(@"^\*\*Phases:\*\*\s*(\d+)\s*/\s*(\d+)\s*done", RegexOptions.Multiline | RegexOptions.Compiled);
    private static readonly Regex Bookkeeping = new(@"^(?:\*\*Status:\*\*|\*\*Status note:\*\*|\*\*Updated:\*\*|Updated:|\*\*Complexity:\*\*|<!--\s*BlockQuestions entered:.*-->$|[ \t]*-\s+Blocks:\s)", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    private static readonly FileCache<PickProfile> Profiles = new();
    private static readonly FileCache<PickLedger> Ledgers = new();
    private static readonly FileCache<PickSpec> Specs = new();
    private static readonly FileCache<List<(string Id, string Release)>> Queues = new();
    private static readonly FileCache<Dictionary<string, List<PickRun>>> Runs = new();
    private static readonly FileCache<Tuple<int, int>> Plans = new();

    /// <summary>The answer, or supported:false with its reason. Compare asks whatever the pick mode is.</summary>
    public static JsonObject Next(Project project, IEnumerable<string> exclude, bool compare = false) =>
        Answer(project, compare, () => Rank(project, exclude));

    private static JsonObject Answer(Project project, bool compare, Func<JsonObject> say)
    {
        try
        {
            if (!compare && ModeStore.Of(project.Key).Pick != "program") throw new Declined("mode");
            return say();
        }
        catch (Declined e) { return No(project, e.Reason, e.Message); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException or FormatException)
        {
            return No(project, "error", e.Message);
        }
    }

    private static JsonObject No(Project project, string reason, string detail) =>
        new() { ["supported"] = false, ["project"] = project.Key, ["reason"] = reason, ["detail"] = detail };

    /// <summary>The ledger row of an id as it is now, active ledger first; record null: no such ticket.</summary>
    public static JsonObject Record(Project project, string id) => Answer(project, false, () =>
    {
        var profile = ProfileOf(project);
        PickRow? Of(string key) => Ledger(project, profile, key).Rows.FirstOrDefault(r => r.Id == id);
        return new JsonObject { ["supported"] = true, ["project"] = project.Key, ["record"] = (Of("journal") ?? Of("journalArchive"))?.Json.DeepClone() };
    });

    /// <summary>The status of every ticket, archive included.</summary>
    public static JsonObject Statuses(Project project) => Answer(project, false, () =>
    {
        var profile = ProfileOf(project);
        var result = new JsonObject();
        foreach (var key in new[] { "journalArchive", "journal" })
            foreach (var row in Ledger(project, profile, key).Rows) result[row.Id] = row.Status;
        return new JsonObject { ["supported"] = true, ["project"] = project.Key, ["statuses"] = result };
    });

    private static PickProfile ProfileOf(Project project)
    {
        var found = Profiles.Get(project.Full(Project.ProfileName), text => new PickProfile(
            JsonNode.Parse(text, null, new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true }) as JsonObject
                ?? throw new Declined("profile-unreadable"), ""));
        if (found != null) return found;
        return project.Prefix.Length > 0 ? new PickProfile(new JsonObject(), project.Prefix) : throw new Declined("no-profile");
    }

    private static PickLedger Ledger(Project project, PickProfile profile, string key) =>
        Ledgers.Get(project.Full(profile[key]), PickLedger.Parse) ?? new PickLedger();

    private static JsonObject Rank(Project project, IEnumerable<string> exclude)
    {
        var profile = ProfileOf(project);
        var excluded = exclude.SelectMany(e => e.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var allowed = Preparation(project, profile);
        var ledger = Ledger(project, profile, "journal");
        var eligible = ledger.Rows.Where(r => Eligible.Contains(r.Status, StringComparer.OrdinalIgnoreCase)).ToList();
        if (eligible.FirstOrDefault(r => !r.Whole) is { } broken) throw new Declined("ledger-row", broken.Id);

        var places = eligible.Count > 0 ? Places(project, profile, ledger, eligible) : new();
        var night = eligible.Count > 0 ? NightFix(project.Key) : null;
        var ranked = eligible
            .OrderBy(r => night != null && r.Id == night ? 0 : 1)
            .ThenBy(r => !places.TryGetValue(r.Id, out var p) ? 9500
                : p.Side == "ready" ? 9000 : int.TryParse(p.Release, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? n : 9100)
            .ThenBy(r => places.TryGetValue(r.Id, out var p) ? p.Order : int.MaxValue)
            .ThenByDescending(r => r.Priority)
            .ThenByDescending(r => r.Updated, StringComparer.OrdinalIgnoreCase)
            .ThenBy(r => r.Id, StringComparer.OrdinalIgnoreCase).ToList();

        var skips = Skips(project, profile);
        var leases = eligible.Count > 0 ? Leases(project, profile) : new();
        var (cached, overridden, leased, live) = (new List<string>(), new List<string>(), new JsonArray(), new List<PickRow>());
        foreach (var row in ranked)
        {
            if (skips.TryGetValue(row.Id, out var skip))
            {
                if (!Overridden.Any(o => skip.Reason.StartsWith(o, StringComparison.OrdinalIgnoreCase)))
                {
                    cached.Add(row.Id);
                    continue;
                }
                overridden.Add(row.Id);
            }
            if (excluded.Contains(row.Id)) continue;
            if (leases.TryGetValue(row.Id, out var held))
            {
                var (lease, quiet) = held;
                leased.Add((JsonNode)new JsonObject
                {
                    ["id"] = row.Id,
                    ["sessionId"] = lease["sessionId"]?.ToString() ?? "",
                    ["host"] = lease["host"]?.ToString() ?? "",
                    ["reason"] = lease["reason"]?.ToString() ?? "",
                    ["last_seen_minutes"] = Math.Round(quiet, 1),
                    ["last_chat"] = null,
                });
                continue;
            }
            live.Add(row);
        }

        var archive = new Lazy<PickLedger>(() => Ledger(project, profile, "journalArchive"));
        PickRow? Find(string id) => ledger.ById.GetValueOrDefault(id) ?? archive.Value.ById.GetValueOrDefault(id);
        var runs = live.Count > 0 ? RunsOf(project, profile) : new();
        var today = DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        var (skipped, malformed) = (new JsonArray(), new List<string>());
        PickRow? selected = null;
        foreach (var row in live)
        {
            var file = new FileInfo(project.Full(row.File));
            (string Reason, string Detail)? verdict = Idle(profile, runs, row.Id, file);
            if (verdict == null)
            {
                var spec = profile.IdPatterns.Any(p => p.IsMatch(row.Id)) ? Specs.Get(file, text => new PickSpec(text)) : null;
                if (spec == null || spec.Empty)
                {
                    malformed.Add(row.Id);
                    continue;
                }
                verdict = Judge(project, profile, row, spec, Find, allowed, today);
            }
            if (verdict is { } no) skipped.Add((JsonNode)new JsonObject { ["id"] = row.Id, ["reason"] = no.Reason, ["detail"] = no.Detail });
            else selected ??= row;
        }

        var skipOut = new JsonObject();
        foreach (var (id, skip) in skips.OrderBy(s => s.Key, StringComparer.OrdinalIgnoreCase)) skipOut[id] = skip.Json.DeepClone();
        return new JsonObject
        {
            ["supported"] = true,
            ["project"] = project.Key,
            ["total"] = ledger.Rows.Count,
            ["eligible_count"] = eligible.Count,
            ["order_source"] = profile["releaseQueue"] + " (release package, then line order); catalog priority is the fallback",
            ["current_release"] = null,
            ["release_prep"] = new JsonObject { ["open"] = false, ["phase"] = null, ["freeze_active"] = false, ["warning"] = "" },
            ["ranked"] = new JsonArray(live.Select(r => (JsonNode?)Row(r, places)).ToArray()),
            ["skip_cache"] = skipOut,
            ["skip_cached_ids"] = List(cached),
            ["skip_cache_overridden_ids"] = List(overridden),
            ["excluded_ids"] = List(excluded.OrderBy(e => e, StringComparer.OrdinalIgnoreCase)),
            ["leased_ids"] = leased,
            ["auto_skipped"] = skipped,
            ["malformed"] = List(malformed),
            ["scan_complete"] = true,
            ["claim_lost"] = new JsonArray(),
            ["claimed"] = false,
            ["selected"] = selected == null ? null : Head(selected),
            ["selected_none_reason"] = selected != null ? null : eligible.Count == 0 ? "queue-exhausted" : live.Count == 0 && leased.Count > 0 ? "all-leased" : "no-candidate",
        };
    }

    private static JsonArray List(IEnumerable<string> ids) => new(ids.Select(i => (JsonNode?)JsonValue.Create(i)).ToArray());

    private static JsonObject Head(PickRow r) => new()
    {
        ["id"] = r.Id, ["name"] = r.Name, ["title"] = r.Json["title"]?.DeepClone(), ["status"] = r.Status, ["priority"] = r.Priority, ["updated"] = r.Updated,
    };

    private static JsonObject Row(PickRow r, Dictionary<string, (int Order, string Release, string Side)> places)
    {
        var row = Head(r);
        var placed = places.TryGetValue(r.Id, out var p);
        row["release"] = placed ? p.Release : null;
        row["side"] = placed ? p.Side : null;
        row["queue_order"] = placed ? p.Order : null;
        return row;
    }

    // ---- what decides the order

    /// <summary>The tickets that may write documentation outside a preparation. An open one is the scripts' to rank.</summary>
    private static HashSet<string> Preparation(Project project, PickProfile profile)
    {
        var allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (Portfolio.Read(Path.Combine(project.Full(profile["specsDir"]), "release-prep.json")) is not { } data) return allowed;
        JsonObject state;
        try { state = Node.Parse(data); }
        catch (JsonException) { throw new Declined("release-prep-unreadable"); }
        if (state["open"] is not JsonValue open || !open.TryGetValue<bool>(out var isOpen)) throw new Declined("release-prep-unreadable");
        if (isOpen) throw new Declined("release-prep", state["phase"]?.ToString() ?? "");
        var docs = state["docsAllowed"] is JsonObject one ? new[] { one } : Node.Objects(state["docsAllowed"]);
        foreach (var doc in docs)
            if (doc["id"]?.ToString() is { Length: > 0 } id) allowed.Add(id);
        return allowed;
    }

    private static Dictionary<string, (int Order, string Release, string Side)> Places(Project project, PickProfile profile, PickLedger ledger, List<PickRow> eligible)
    {
        // The scripts take the old plan files into the ledger on their own; until then the order is theirs to say.
        if (!PlanImported(project, profile)) throw new Declined("legacy-plan");
        var places = new Dictionary<string, (int, string, string)>(StringComparer.OrdinalIgnoreCase);
        var queue = Queues.Get(project.Full(profile["releaseQueue"]), text => Lines(text, profile)) ?? new();
        foreach (var (id, release) in queue) places.TryAdd(id, (places.Count, release, "queue"));
        if (eligible.Any(r => r.Package.Length > 0))
            foreach (var row in ledger.Rows.Where(r => r.Package.Length > 0).OrderBy(r => r.PackageOrder).ThenBy(r => r.Id, StringComparer.OrdinalIgnoreCase))
                places.TryAdd(row.Id, (places.Count, row.Package.Trim(), "ready"));
        return places;
    }

    private static List<(string Id, string Release)> Lines(string text, PickProfile profile)
    {
        var found = new List<(string, string)>();
        var section = "--";
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            while (line.Contains('[') && Marker.Match(line) is { Success: true } m) line = line[..m.Index];
            if (Package.Match(line) is { Success: true } heading) section = heading.Groups[1].Success ? heading.Groups[1].Value : heading.Groups[2].Value;
            else if (profile.QueueRow.Match(line) is { Success: true } row) found.Add((row.Groups["t"].Value.Split('_')[0], section));
            else if (profile.OldQueueRow.Match(line) is { Success: true } old) found.Add((old.Groups["t"].Value.Split('_')[0], old.Groups["r"].Value));
        }
        return found;
    }

    private static bool PlanImported(Project project, PickProfile profile)
    {
        var files = new[] { "releaseReady", "releaseQueueDone" }.Select(k => new FileInfo(project.Full(profile[k]))).ToList();
        if (files.All(f => !f.Exists)) return true;
        if (Portfolio.Read(Path.Combine(project.Full(profile["tempDir"]), "release-plan-imported.json")) is not { } stamp) return false;
        // The stamp names the journal as the harness spells it, so only what follows the path is held against the files.
        var now = string.Concat(files.Select(f => f.Exists ? $"|{f.Length}:{f.LastWriteTimeUtc.Ticks}" : "|-"));
        var text = Encoding.UTF8.GetString(stamp).TrimStart('\uFEFF').Trim();
        return text.EndsWith(now, StringComparison.Ordinal)
            && Path.GetFullPath(text[..^now.Length]).Equals(project.Full(profile["journal"]), StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>The ticket that repairs a red night check goes first.</summary>
    private static string? NightFix(string key)
    {
        try
        {
            if (Portfolio.Read(Path.Combine(Portfolio.Root(), "nightly.json")) is not { } data || Node.Parse(data)["rows"]?[key] is not JsonObject row) return null;
            var state = row["state"]?.ToString();
            if (state == "green" || (state != "red" && string.IsNullOrWhiteSpace(row["redSince"]?.ToString()))) return null;
            return row["ticket"]?.ToString().Trim() is { Length: > 0 } ticket ? ticket : null;
        }
        catch (Exception e) when (e is IOException or JsonException or InvalidOperationException) { return null; }
    }

    // ---- what takes a ticket out

    private static Dictionary<string, (string Reason, JsonObject Json)> Skips(Project project, PickProfile profile)
    {
        var result = new Dictionary<string, (string, JsonObject)>(StringComparer.OrdinalIgnoreCase);
        if (Portfolio.Read(project.Full(profile["skipCache"])) is not { } data) return result;
        JsonObject entries;
        try { entries = Node.Parse(data); }
        catch (JsonException) { return result; }
        foreach (var (id, node) in entries)
        {
            if (node is not JsonObject entry || entry["reason"] == null) throw new Declined("skip-cache", id);
            // No end, or one that cannot be read, keeps the entry.
            if (DateTime.TryParse(entry["expires"]?.ToString(), CultureInfo.InvariantCulture, DateTimeStyles.None, out var end) && end <= DateTime.Now) continue;
            result[id] = (entry["reason"]!.ToString(), entry);
        }
        return result;
    }

    /// <summary>The held tickets. Whether a quiet holder is still there is judged by ticket-lease.ps1 alone.</summary>
    private static Dictionary<string, (JsonObject Lease, double Quiet)> Leases(Project project, PickProfile profile)
    {
        var result = new Dictionary<string, (JsonObject, double)>(StringComparer.OrdinalIgnoreCase);
        var folder = new DirectoryInfo(project.Full(profile["leasesDir"]));
        if (!folder.Exists) return result;
        foreach (var file in folder.GetFiles("*.json"))
        {
            // Released between the listing and the read.
            if (Portfolio.Read(file.FullName) is not { } data) continue;
            JsonObject lease;
            try { lease = Node.Parse(data); }
            catch (JsonException) { throw new Declined("lease-doubt", file.Name); }
            var session = lease["sessionId"]?.ToString() ?? "";
            var now = DateTime.UtcNow;
            DateTime? At(string name) => lease[name] is JsonValue v && v.TryGetValue<long>(out var ms) && ms > 0 ? DateTimeOffset.FromUnixTimeMilliseconds(ms).UtcDateTime : null;
            // An id made from a process may be the asker's own, and its liveness is the process's.
            if (session.Length == 0 || session.StartsWith("host-", StringComparison.Ordinal) || session.StartsWith("pid-", StringComparison.Ordinal)
                || At("claimedAt") is not { } claimed || (now - claimed).TotalMinutes > CeilingMinutes) throw new Declined("lease-doubt", file.Name);
            var seen = new[] { At("lastSeenAt"), Transcript(lease["transcriptPath"]?.ToString()) }.Max();
            if (seen is not { } last || (now - last).TotalMinutes > StaleMinutes) throw new Declined("lease-doubt", file.Name);
            result[lease["id"]?.ToString() ?? ""] = (lease, Math.Max(0, (now - last).TotalMinutes));
        }
        return result;
    }

    private static DateTime? Transcript(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var file = new FileInfo(path);
        DateTime? newest = file.Exists ? file.LastWriteTimeUtc : null;
        // A session that handed its work on writes only in the files of its helpers.
        var helpers = new DirectoryInfo(Path.Combine(Path.GetDirectoryName(path) ?? "", Path.GetFileNameWithoutExtension(path), "subagents"));
        if (helpers.Exists)
            foreach (var helper in helpers.EnumerateFiles("*.jsonl", SearchOption.AllDirectories))
                if (newest == null || helper.LastWriteTimeUtc > newest) newest = helper.LastWriteTimeUtc;
        return newest;
    }

    private static List<Dictionary<string, List<PickRun>>> RunsOf(Project project, PickProfile profile)
    {
        var folder = new DirectoryInfo(project.Full(profile["queueRunsDir"]));
        if (!folder.Exists) return new();
        return folder.GetFiles("runs-*.jsonl").OrderBy(f => f.Name, StringComparer.OrdinalIgnoreCase)
            .Select(f => Runs.Get(f, ParseRuns)).OfType<Dictionary<string, List<PickRun>>>().ToList();
    }

    private static Dictionary<string, List<PickRun>> ParseRuns(string text)
    {
        var result = new Dictionary<string, List<PickRun>>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0) continue;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var row = doc.RootElement;
                if (row.ValueKind != JsonValueKind.Object) continue;
                string Of(string name) => row.TryGetProperty(name, out var v) && v.ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined) ? v.ToString() : "";
                bool On(string name) => row.TryGetProperty(name, out var v) && v.ValueKind switch
                {
                    JsonValueKind.True => true,
                    JsonValueKind.String => v.GetString()!.Length > 0,
                    JsonValueKind.Number => v.GetDouble() != 0,
                    _ => false,
                };
                if (Of("id") is not { Length: > 0 } id || id.Trim().Length == 0) continue;
                DateTime.TryParse(Of("finishedAt"), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var finished);
                if (!result.TryGetValue(id, out var list)) result[id] = list = new();
                list.Add(new PickRun(id, finished, Of("outcome"), On("moved") || On("progressed"), Of("statusBefore"), Of("statusAfter"), Of("specHash")));
            }
            catch (JsonException) { } // a line being written
        }
        return result;
    }

    /// <summary>Runs in a row that left the ticket where it was hold it, until its file is edited.</summary>
    private static (string, string)? Idle(PickProfile profile, List<Dictionary<string, List<PickRun>>> journals, string id, FileInfo file)
    {
        var runs = journals.SelectMany(j => j.GetValueOrDefault(id) ?? new()).OrderBy(r => r.Finished).ToList();
        var count = 0;
        PickRun? newest = null;
        for (var i = runs.Count - 1; i >= 0; i--)
        {
            var run = runs[i];
            bool Same(string status) => status.Equals(run.After, StringComparison.OrdinalIgnoreCase);
            // Entering the same parked status again is no progress.
            var again = run.Moved && Parked.Any(Same) && runs.Skip(Math.Max(0, i - 3)).Take(i - Math.Max(0, i - 3)).Any(p => Same(p.Before) || Same(p.After));
            if (run.Moved && !again) break;
            if (!again && Neutral.Contains(run.Outcome, StringComparer.OrdinalIgnoreCase)) continue;
            if (!again && !profile.IdleOutcomes.Contains(run.Outcome)) break;
            newest ??= run;
            count++;
        }
        if (newest == null || count < profile.IdleThreshold) return null;
        var at = new DateTime(newest.Finished.Ticks - newest.Finished.Ticks % TimeSpan.TicksPerSecond);
        if (at != DateTime.MinValue && file.Exists && file.LastWriteTime.Ticks > at.AddSeconds(60).Ticks
            && (newest.Hash.Trim().Length == 0 || SpecHash(file.FullName) != newest.Hash)) return null;
        var when = at == DateTime.MinValue ? "" : at.ToString("s", CultureInfo.InvariantCulture);
        return ("idle-hold", $"{count} run(s) in a row did not move the status, last outcome '{newest.Outcome}' at {when} - held until the spec file is edited or a run moves the status; an explicit id is never held");
    }

    /// <summary>The ticket's text without the lines the robots keep themselves.</summary>
    private static string SpecHash(string path)
    {
        if (Portfolio.Read(path) is not { } data) return "";
        var lines = Encoding.UTF8.GetString(data).TrimStart('\uFEFF').Replace("\r\n", "\n").Replace('\r', '\n').Split('\n').Where(l => !Bookkeeping.IsMatch(l));
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join("\n", lines)))).ToLowerInvariant();
    }

    private static (string, string)? Judge(Project project, PickProfile profile, PickRow row, PickSpec spec, Func<string, PickRow?> find, HashSet<string> allowed, string today)
    {
        if (spec.Tier5) return ("tier-5-epic", "Tier 5 epic-container, no code under its id");
        if (spec.OwnerGate) return ("owner-gate", "Spec explicitly forbids automatic handoff (§12 owner directive)");
        if (row.Name.StartsWith("talk-", StringComparison.OrdinalIgnoreCase)) return ("owner-gate", "Talk record (talk- name): history of a conversation, never a work item");

        var (blockers, qualified) = spec.Blockers(profile, row.Note, row.Id);
        var waits = new List<string>();
        foreach (var id in blockers)
            if (Holds(project, id, find(id), spec.WaitFor) is { } why) waits.Add(why);
        if (waits.Count > 0) return ("blocker-not-verified", "Depends on " + string.Join(", ", waits));
        // A blocker of another project is the dispatcher's to judge.
        if (row.Status.Equals("BlockByOtherTask", StringComparison.OrdinalIgnoreCase) && blockers.Count == 0 && !qualified)
            return ("blocker-unresolvable", "Status is BlockByOtherTask but no blocker is recorded in a directional channel: a `**Depends on:**` line, or a `Blocker: Sxxxx` / "
                + "`Blocker: <repoKey>:<id>` token in the statusNote (a qualified token is also read in the spec file). Naming the ticket in prose is not enough - "
                + "a related-tickets list records neighbours and consumers too, so it cannot state which way the dependency points");
        if (spec.NotBefore.Length > 0 && string.CompareOrdinal(spec.NotBefore, today) > 0) return ("not-before", "Not before " + spec.NotBefore);
        if (spec.Stage == "release-prep") return ("stage-release-prep", "Held for release preparation (project is in ordinary work; an explicit id always runs)");
        if (spec.Stage == "release-prep-docs" && !allowed.Contains(row.Id))
            return ("stage-release-prep-docs", "Held for release preparation documentation (project is in ordinary work; an explicit id or release-prep allow runs)");
        return null;
    }

    /// <summary>Null: this blocker holds nobody back any more.</summary>
    private static string? Holds(Project project, string id, PickRow? blocker, string waitFor)
    {
        if (blocker == null) return id + "(?)";
        bool Is(string status) => blocker.Status.Equals(status, StringComparison.OrdinalIgnoreCase);
        if (Is("Archived")) return null;
        if (!Ready.Any(Is)) return $"{id}({blocker.Status})";
        var plan = PlanOf(project, blocker.File);
        var half = plan != null && plan.Item1 < plan.Item2;
        if (half) return $"{id}({blocker.Status}, phases {plan!.Item1}/{plan.Item2})";
        return (waitFor == "implemented" && Is("BlockNeedUserTest")) || (waitFor == "published" && !blocker.Published) ? $"{id}({blocker.Status})" : null;
    }

    private static Tuple<int, int>? PlanOf(Project project, string file)
    {
        if (!file.EndsWith(".md", StringComparison.OrdinalIgnoreCase)) return null;
        var plan = Plans.Get(Path.Combine(project.Full(file[..^3]), "INDEX.md"), text => Phases.Match(text) is { Success: true } m
            ? Tuple.Create(int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture), int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture)) : Tuple.Create(0, 0));
        return plan;
    }
}
