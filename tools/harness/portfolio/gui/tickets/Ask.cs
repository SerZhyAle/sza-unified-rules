// The questions of the pipe actions search, chain and now, and the record over several projects both show.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

internal static class Ask
{
    private const int SearchBytes = 4096;
    private const int NowBytes = 1536;
    private const int ChainLimit = 100;
    private const string HistoryStart = "2026-10-28";

    private static readonly Regex Word = new("\"([^\"]+)\"|(\\S+)", RegexOptions.Compiled);
    private static readonly Regex Cyrillic = new("[\\u0430-\\u044f]", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex Ending = new("(?:\u0438\u044f\u043c\u0438|\u0430\u043c\u0438|\u044f\u043c\u0438|\u043e\u0433\u043e|\u0435\u0433\u043e|\u043e\u043c\u0443|\u0435\u043c\u0443|\u044b\u043c\u0438|\u0438\u043c\u0438|\u0435\u0442\u0441\u044f|\u0438\u0442\u0441\u044f|\u0430\u0442\u044c\u0441\u044f|\u0438\u0442\u044c|\u0430\u0442\u044c|\u0435\u0442\u044c|\u0430\u0435\u0442|\u0443\u0435\u0442|\u044f\u0435\u0442|\u0438\u044f|\u0438\u0438|\u0438\u0439|\u0438\u044e|\u0430\u0445|\u044f\u0445|\u043e\u0432|\u0435\u0432|\u0435\u0439|\u043e\u0439|\u044b\u0439|\u0430\u044f|\u044f\u044f|\u043e\u0435|\u0435\u0435|\u044b\u0435|\u0438\u0435|\u0443\u044e|\u043e\u043c|\u0435\u043c|\u0430\u043c|\u044f\u043c|\u0435\u0442|\u0438\u0442|\u0443\u0442|\u044e\u0442|\u0430\u0442|\u044f\u0442|\u043b\u0430|\u043b\u043e|\u043b\u0438|[\u0430\u044f\u043e\u0435\u044b\u0438\u0443\u044e\u044c\u0439\u043b])$", RegexOptions.Compiled);
    private static readonly Regex IdWord = new(@"^(?:([a-z0-9_-]+):)?([A-Z][A-Z0-9]{5}-\d{4}|SP-\d{4}|[SLET]\d{4})$", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    // An id of the new shape names one ticket of the whole portfolio; a legacy one only with its project.
    private static readonly Regex OwnPrefix = new(@"^[A-Z][A-Z0-9]{5}-\d{4}$", RegexOptions.Compiled);
    private static readonly Regex SinceForm = new(@"^(\d{4}-\d{2}-\d{2})(?:[T ]([01]\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?)?$", RegexOptions.Compiled);
    private static readonly Regex FirstWord = new(@"^[^\s(),;|.:]*", RegexOptions.Compiled);
    private const string Holds = "'blocked-by','depends-on'";
    private const string Branches = "'split-of','spawned-from','part-of'";

    // Ledger fields a field question reads from their column; the grade is the one parsed from the ticket.
    private static readonly Dictionary<string, string> Column = new(StringComparer.OrdinalIgnoreCase)
    {
        ["id"] = "id", ["name"] = "name", ["title"] = "title", ["status"] = "status", ["priority"] = "priority", ["source"] = "source",
        ["created"] = "created", ["updated"] = "updated", ["statusNote"] = "status_note", ["file"] = "file", ["grade"] = "grade",
    };

    private static readonly HashSet<string> Stop = new(StringComparer.OrdinalIgnoreCase)
    {
        "a", "an", "the", "is", "are", "was", "were", "be", "to", "of", "in", "on", "at", "and", "or", "for", "with", "when", "what", "which", "where",
        "who", "why", "how", "did", "does", "do", "we", "it", "that", "this", "about", "get", "gets",
        "\u0433\u0434\u0435", "\u043c\u044b", "\u043d\u0430\u0434", "\u043d\u0430", "\u0432\u043e", "\u0438\u043b\u0438", "\u043f\u0440\u0438", "\u0447\u0442\u043e", "\u043a\u0430\u043a", "\u043f\u043e", "\u0437\u0430", "\u0438\u0437", "\u043b\u0438",
    };

    /// <summary>Free words into an FTS5 query: a quoted term each, a plain word as a prefix, a Russian one without its ending.</summary>
    public static List<string> Terms(string words)
    {
        var terms = new List<string>();
        foreach (Match m in Word.Matches(TextIndex.Fold(words)))
        {
            var quoted = m.Groups[1].Success;
            var w = quoted ? m.Groups[1].Value : m.Groups[2].Value.Trim('.', ',', '?', '!', ':', ';', '(', ')', '\'', '"');
            if (w.Length < 2 || (!quoted && Stop.Contains(w)) || !w.Any(char.IsLetterOrDigit)) continue;
            // A plain word is a prefix; an id, a path or a version is a phrase of its parts.
            var prefix = !quoted && w.Length > 3 && w.All(char.IsLetter);
            if (prefix && Cyrillic.IsMatch(w))
            {
                var stem = Ending.Replace(w.ToLowerInvariant(), "");
                if (stem.Length >= 3) w = stem;
            }
            terms.Add("\"" + w.Replace("\"", "\"\"") + "\"" + (prefix ? "*" : ""));
        }
        return terms.Distinct().ToList();
    }

    private sealed record Info(string Project, string Id, string Status, string Title, string Date, string Ledger, long Key);

    private static Info? Ticket(Sqlite db, string project, string id)
    {
        const string sql = "select t.id, t.status, coalesce(t.title, t.name), coalesce(t.updated, t.created), t.ledger, t.key from alias a join ticket t on t.key=a.ticket where a.project=? and a.id=? order by a.kind limit 1";
        var rows = db.Rows(sql, project, id);
        if (rows.Count == 0 && id.ToUpperInvariant() is var upper && upper != id) rows = db.Rows(sql, project, upper);
        if (rows.Count == 0) return null;
        var r = rows[0];
        var ledger = (string)r[4]!;
        return new Info(project, r[0]?.ToString() ?? id, ledger == "burned" ? "spent id" : r[1]?.ToString() ?? "", r[2]?.ToString() ?? "", r[3]?.ToString() ?? "", ledger, (long)r[5]!);
    }

    /// <summary>Every id a ticket answers to: its own and the former ones no other ticket now carries.</summary>
    public static List<string> Names(Sqlite db, string project, string id)
    {
        if (Ticket(db, project, id) is not { } t) return new() { id };
        var names = db.Rows("select distinct a.id from alias a where a.project=?1 and a.ticket=?2"
            + " and not exists(select 1 from alias b where b.project=a.project and b.id=a.id and b.kind<a.kind and b.ticket<>a.ticket)", project, t.Key)
            .Select(r => (string)r[0]!).ToList();
        if (!names.Contains(t.Id)) names.Add(t.Id);
        return names;
    }

    private static string Marks(int count) => string.Join(",", Enumerable.Repeat("?", count));

    private static string Cut(string? text, int length)
    {
        text = (text ?? "").Trim();
        return text.Length <= length ? text : text[..(length - 2)] + "..";
    }

    public static JsonObject Search(Sqlite db, JsonObject args, Func<string, Flow> flowOf)
    {
        string? Arg(string name) => args[name] is JsonValue v && v.TryGetValue<string>(out var s) && s.Length > 0 ? s : null;
        long Num(string name, long fallback) => args[name] is JsonValue v && v.TryGetValue<long>(out var n) && n > 0 ? Math.Min(n, int.MaxValue) : fallback;
        var words = Arg("words") ?? "";
        var project = Arg("project");
        var status = Arg("status");
        var category = Arg("category");
        var type = Arg("type");
        var since = Arg("since");
        var cites = Arg("cites");
        var waits = Arg("waits");
        var field = Arg("field");
        var link = Arg("link");
        var limit = (int)Num("limit", 20);
        var maxBytes = (int)Num("maxBytes", SearchBytes);

        var terms = Terms(words);
        // Words that were all dropped would leave the whole selection standing as their answer.
        if (terms.Count == 0 && words.Trim().Length > 0)
            throw new RequestError("bad-args", $"nothing of \"{words.Trim()}\" is searched: one letter, a common word or a sign alone is dropped");
        var cited = cites == null ? null : "\"" + TextIndex.Fold(cites).Replace("\"", "\"\"") + "\"";
        if (terms.Count == 0 && cited == null && project == null && status == null && category == null && type == null && since == null && waits == null && field == null && link == null)
            throw new RequestError("bad-args", "search needs words or a filter");

        // A filter that names something unknown is refused: "0 tickets" would read as an answer.
        var projects = db.Rows("select key from project order by key").Select(r => (string)r[0]!).ToList();
        var flows = projects.Select(flowOf).Distinct().DefaultIfEmpty(Flows.BuiltIn).ToList();
        List<string> Stored(string sql, params object?[] values) => db.Rows(sql, values).Select(r => r[0]?.ToString() ?? "").Where(v => v.Length > 0).ToList();

        static string Known(string what, string value, IEnumerable<string> allowed)
        {
            var list = allowed.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(a => a, StringComparer.OrdinalIgnoreCase).ToList();
            return list.FirstOrDefault(a => a.Equals(value, StringComparison.OrdinalIgnoreCase))
                ?? throw new RequestError("bad-args", $"unknown {what} {value}; one of: {string.Join(", ", list)}");
        }

        if (project != null) project = Known("project", project, projects);
        if (status != null && !flows.Any(f => f.Scheme?.Resolves(status) == true))
            status = Known("status", status, flows.SelectMany(f => f.Scheme?.Statuses ?? (IReadOnlyCollection<string>)Array.Empty<string>())
                .Concat(Stored("select distinct status from ticket where ledger<>'burned'")).Concat(new[] { "open", "spent id", "file outside the ledger" }));
        if (category != null)
            category = Known("category", category, flows.SelectMany(f => Node.Objects(f.Scheme?.Json["statuses"])).Select(s => Node.Str(s["category"])).OfType<string>());
        static string First(string value) => FirstWord.Match(value.Trim().Trim('"', '*', '`').Trim()).Value;
        if (type != null)
            type = Known("type", type, flows.SelectMany(f => f.Fields.TryGetValue("kind", out var kind) ? kind.Values : Array.Empty<string>())
                .Concat(Stored("select distinct value from attr where lower(name) in ('type','kind')").Select(First).Where(v => v.Length > 0)));
        if (since != null)
        {
            var m = SinceForm.Match(since.Trim());
            if (!m.Success || !DateTime.TryParseExact(m.Groups[1].Value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out _))
                throw new RequestError("bad-args", $"since {since} is no date: yyyy-MM-dd, or yyyy-MM-dd HH:mm (a T between them is read too)");
            since = m.Groups[2].Success ? $"{m.Groups[1].Value} {m.Groups[2].Value}:{m.Groups[3].Value}" : m.Groups[1].Value;
        }

        var cache = new Dictionary<(string, string), Info?>();
        Info? Of(string p, string id) => cache.TryGetValue((p, id), out var t) ? t : cache[(p, id)] = Ticket(db, p, id);
        (string, string) Present(string p, string id) => (p, Of(p, id)?.Id ?? id);

        // The ticket an id of a filter names; null with no id shape, or with a bare id several projects carry.
        (string Project, Info Ticket)? Named(string filter, string value, bool must)
        {
            var m = IdWord.Match(value.Trim());
            if (!m.Success)
            {
                if (must) throw new RequestError("bad-args", $"{filter} takes a ticket as <key>:<id>{(filter == "waits" ? " or any" : "")}, not {value}");
                return null;
            }
            var id = m.Groups[2].Value.ToUpperInvariant();
            var keys = m.Groups[1].Success ? new List<string> { Known("project", m.Groups[1].Value, projects) }
                : Stored("select distinct project from alias where id=? order by project", id);
            var hits = keys.Select(k => (Project: k, Ticket: Of(k, id))).Where(h => h.Ticket != null).Select(h => (h.Project, h.Ticket!)).ToList();
            if (hits.Count == 1) return hits[0];
            if (m.Groups[1].Success || (must && hits.Count == 0)) throw new RequestError("bad-args", $"no ticket {value}");
            if (must) throw new RequestError("bad-args", $"{id} is a ticket of {string.Join(", ", hits.Select(h => h.Item1))}: name it as <key>:<id>");
            return null;
        }

        // The tickets a filter over the links leaves, each under its present id.
        var sets = new List<HashSet<(string, string)>>();
        if (link != null)
        {
            link = Known("link type", link, flows.SelectMany(f => f.Links.Keys).Concat(Stored("select distinct type from link")));
            var set = new HashSet<(string, string)>();
            foreach (var r in db.Rows("select a_project, a_id, b_project, b_id from link where type=?", link))
            {
                set.Add(Present((string)r[0]!, (string)r[1]!));
                set.Add(Present((string)r[2]!, (string)r[3]!));
            }
            sets.Add(set);
        }
        var anyWaits = waits != null && waits.Trim().Equals("any", StringComparison.OrdinalIgnoreCase);
        if (waits != null)
        {
            var set = new HashSet<(string, string)>();
            if (anyWaits)
            {
                foreach (var r in db.Rows($"select distinct a_project, a_id, b_project, b_id from link where type in ({Holds})"))
                {
                    var (waiter, blocker) = (Present((string)r[0]!, (string)r[1]!), Present((string)r[2]!, (string)r[3]!));
                    // A spent or unknown blocker is still waited for (the scheme keeps waiting).
                    if (waiter != blocker && !(Of(blocker.Item1, blocker.Item2) is { } other && flowOf(blocker.Item1).IsClosed(other.Status))) set.Add(waiter);
                }
            }
            else
            {
                var target = Named("waits", waits, true)!.Value;
                var names = Names(db, target.Project, target.Ticket.Id);
                foreach (var r in db.Rows($"select a_project, a_id from link where type in ({Holds}) and b_project=? and b_id in ({Marks(names.Count)})",
                    names.Prepend(target.Project).Cast<object?>().ToArray()))
                    set.Add(Present((string)r[0]!, (string)r[1]!));
                set.Remove((target.Project, target.Ticket.Id));
            }
            sets.Add(set);
        }
        // A cited ticket is found under every id it had, in the texts and among the links.
        List<(string Project, string Id, string Path, string Kind)>? citers = null;
        if (cites != null && Named("cites", cites, false) is { } about)
        {
            cited = null;
            citers = new();
            var names = Names(db, about.Project, about.Ticket.Id);
            static string Phrase(string value) => "\"" + value + "\"";
            var anywhere = names.Where(n => OwnPrefix.IsMatch(n)).Select(Phrase).Concat(names.Select(n => Phrase(about.Project + " " + n))).ToList();
            var home = names.Where(n => !OwnPrefix.IsMatch(n)).Select(Phrase).ToList();
            foreach (var (query, only) in new[] { (anywhere, (string?)null), (home, about.Project) })
            {
                if (query.Count == 0) continue;
                foreach (var r in db.Rows("select d.project, d.tid, d.path, d.kind from fts join doc d on d.id=fts.rowid where fts match ? order by bm25(fts, 8.0, 3.0, 1.0)", string.Join(" OR ", query)))
                    if (only == null || (string)r[0]! == only) citers.Add(((string)r[0]!, (string)r[1]!, (string)r[2]!, (string)r[3]!));
            }
            foreach (var r in db.Rows($"select distinct a_project, a_id from link where b_project=? and b_id in ({Marks(names.Count)})", names.Prepend(about.Project).Cast<object?>().ToArray()))
                citers.Add(((string)r[0]!, (string)r[1]!, "", "t"));
            sets.Add(citers.Select(c => Present(c.Project, c.Id)).ToHashSet());
        }

        // The field question is read once: its name, and how a value of that field is compared.
        Func<Info, bool>? fieldPasses = null;
        if (field != null)
        {
            var eq = field.IndexOf('=');
            var (name, value) = eq < 0 ? (field.Trim(), "") : (field[..eq].Trim(), field[(eq + 1)..].Trim());
            var registry = flows.SelectMany(f => f.Fields).ToList();
            if (!Column.ContainsKey(name) && !registry.Any(f => f.Key.Equals(name, StringComparison.OrdinalIgnoreCase))
                && db.Rows("select 1 from attr where lower(name)=lower(?) limit 1", name).Count == 0)
                Known("field", name, Column.Keys.Concat(registry.Select(f => f.Key)));
            var kind = registry.FirstOrDefault(f => f.Key.Equals(name, StringComparison.OrdinalIgnoreCase)).Value.Type ?? "text";
            if (name.Equals("priority", StringComparison.OrdinalIgnoreCase)) kind = "int";
            long number = 0;
            if (value.Length > 0 && kind is "int" or "grade" && !long.TryParse(value, out number))
                throw new RequestError("bad-args", $"field {name} is a number, not {value}");
            if (value.Length > 0 && kind == "enum")
                value = Known("value of " + name, value, registry.Where(f => f.Key.Equals(name, StringComparison.OrdinalIgnoreCase)).SelectMany(f => f.Value.Values)
                    .Concat(Stored("select distinct value from attr where lower(name)=lower(?)", name).Select(First).Where(v => v.Length > 0)));

            bool Same(string text, string column)
            {
                if (value.Length == 0) return text.Length > 0;
                if (kind is "int" or "grade") return long.TryParse(Regex.Match(text.Trim('"', ' '), @"^-?\d+").Value, out var n) && n == number;
                if (kind == "enum") return First(text).Equals(value, StringComparison.OrdinalIgnoreCase);
                if (column is "id" or "status") return text.Equals(value, StringComparison.OrdinalIgnoreCase);
                if (column is "created" or "updated") return text.StartsWith(value, StringComparison.Ordinal);
                return text.Contains(value, StringComparison.OrdinalIgnoreCase);
            }

            if (Column.TryGetValue(name, out var core))
                fieldPasses = t => t.Key != 0 && db.Rows($"select {core} from ticket where key=?", t.Key) is { Count: > 0 } r && Same(r[0][0]?.ToString() ?? "", core);
            else
                fieldPasses = t => db.Rows("select value from attr where ticket=? and lower(name)=lower(?)", t.Key, name).Any(r => Same(r[0]?.ToString() ?? "", ""));
        }

        bool Passes(Info t)
        {
            if (status != null && (status == "open"
                    ? t.Ledger != "active" || flowOf(t.Project).IsClosed(t.Status)
                    : !t.Status.Equals(status, StringComparison.OrdinalIgnoreCase))) return false;
            if (since != null && string.CompareOrdinal(t.Date, since) < 0) return false;
            if (category != null && !string.Equals(flowOf(t.Project).Scheme?.Category(t.Status), category, StringComparison.OrdinalIgnoreCase)) return false;
            if (type != null && !db.Rows("select value from attr where ticket=? and lower(name) in ('type','kind')", t.Key)
                    .Any(r => First(r[0]?.ToString() ?? "").Equals(type, StringComparison.OrdinalIgnoreCase))) return false;
            // A field or a link type of the registries is asked by its id.
            if (fieldPasses != null && !fieldPasses(t)) return false;
            // A closed ticket waits for nothing, whatever its text still says.
            if (anyWaits && (t.Ledger != "active" || flowOf(t.Project).IsClosed(t.Status))) return false;
            return sets.All(s => s.Contains((t.Project, t.Id)));
        }

        var found = new List<(Info Ticket, string Path)>();
        var seen = new HashSet<(string, string)>();
        var total = 0;

        void Take(string p, string id, string path, string kind)
        {
            if (project != null && p != project) return;
            var t = Of(p, id);
            if (t == null && kind == "n") t = new Info(p, id, "file outside the ledger", Path.GetFileNameWithoutExtension(path), "", "outside", 0);
            // Seen by the present id: a ticket with files under a former one is still one ticket.
            if (t == null || !seen.Add((p, t.Id)) || !Passes(t)) return;
            total++;
            if (found.Count < limit) found.Add((t, path));
        }

        // A ticket id in the question names its ticket before any text does.
        foreach (var raw in words.Split(' ', StringSplitOptions.RemoveEmptyEntries))
        {
            var m = IdWord.Match(raw.Trim('.', ',', '?', '!', ';', '(', ')'));
            if (!m.Success) continue;
            var id = m.Groups[2].Value.ToUpperInvariant();
            var keys = m.Groups[1].Success ? new List<string> { m.Groups[1].Value.ToLowerInvariant() } : Stored("select distinct project from alias where id=?", id);
            foreach (var key in keys)
                if (Of(key, id) is { } t) Take(key, t.Id, "", "t");
        }

        void Match(string query)
        {
            foreach (var r in db.Rows("select d.project, d.tid, d.path, d.kind from fts join doc d on d.id=fts.rowid where fts match ? order by bm25(fts, 8.0, 3.0, 1.0)", query))
                Take((string)r[0]!, (string)r[1]!, (string)r[2]!, (string)r[3]!);
        }

        var mode = "all words";
        if (terms.Count > 0 || cited != null)
        {
            var all = string.Join(" AND ", cited == null ? terms : terms.Append(cited));
            Match(all);
            if (total < 3 && terms.Count > 1)
            {
                mode = "any word";
                var any = "(" + string.Join(" OR ", terms) + ")";
                Match(cited == null ? any : any + " AND " + cited);
            }
        }
        else if (citers != null)
        {
            mode = "cites";
            foreach (var (p, id, path, kind) in citers) Take(p, id, path, kind);
        }
        else
        {
            mode = "filters";
            foreach (var r in db.Rows("select project, id from ticket where id is not null and ledger<>'burned' and (?1 is null or project=?1) order by coalesce(updated, created) desc", project))
                Take((string)r[0]!, r[1]!.ToString()!, "", "t");
        }

        var needles = terms.Concat(cited == null ? Enumerable.Empty<string>() : new[] { cited })
            .Select(t => t.TrimEnd('*').Trim('"')).Where(t => t.Length > 1).ToList();
        var list = new JsonArray();
        var size = 120;
        foreach (var (t, path) in found)
        {
            var file = path;
            if (file.Length == 0 && t.Key != 0)
            {
                var doc = db.Rows("select path from doc where project=? and tid=? and kind='t'", t.Project, t.Id);
                if (doc.Count > 0) file = (string)doc[0][0]!;
            }
            var item = new JsonObject
            {
                ["project"] = t.Project,
                ["id"] = t.Id,
                ["status"] = t.Status,
                ["date"] = t.Date,
                ["title"] = Cut(t.Title, 90),
                ["line"] = Cut(Context(file, needles), 110),
            };
            size += Encoding.UTF8.GetByteCount(item.ToJsonString()) + 1;
            if (size > maxBytes) break;
            list.Add((JsonNode)item);
        }
        return new JsonObject { ["total"] = total, ["shown"] = list.Count, ["matched"] = mode, ["tickets"] = list };
    }

    /// <summary>The first line of the file that holds a word of the question; the longest word is tried first.</summary>
    private static string Context(string path, List<string> needles)
    {
        if (path.Length == 0 || needles.Count == 0) return "";
        try
        {
            var data = Portfolio.Read(path);
            if (data == null) return "";
            var lines = Portfolio.Text(data).Split('\n');
            foreach (var needle in needles.OrderByDescending(n => n.Length))
                foreach (var line in lines)
                    if (TextIndex.Fold(line).Contains(needle, StringComparison.OrdinalIgnoreCase)) return line;
            return "";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; }
    }

    /// <summary>The other ends of the links of some types, from the ticket's side (up) or towards it (down), each under
    /// its present id: a link written with a former id is the same link.</summary>
    private static List<(string Project, string Id, string Type)> Edges(Sqlite db, string project, string id, bool up, string types = Holds)
    {
        var names = Names(db, project, id);
        var (from, to) = up ? ("a", "b") : ("b", "a");
        var present = Ticket(db, project, id)?.Id ?? id;
        return db.Rows($"select distinct {to}_project, {to}_id, type from link where {from}_project=? and {from}_id in ({Marks(names.Count)}) and type in ({types}) order by 1, 2",
                names.Prepend(project).Cast<object?>().ToArray())
            .Select(r => (Project: (string)r[0]!, Id: Ticket(db, (string)r[0]!, (string)r[1]!)?.Id ?? (string)r[1]!, Type: (string)r[2]!))
            .Where(e => e.Project != project || e.Id != present)
            .DistinctBy(e => (e.Project, e.Id)).ToList();
    }

    /// <summary>
    /// The one record a ticket is a part of (CANONR-1555): the copies filed under one name on one day in several
    /// projects, and the rows of a campaign checklist that tracks one of them. Every part keeps its own row, id and
    /// status; the record is closed when every part is. Null: the ticket stands alone.
    /// </summary>
    private static JsonObject? Record(Sqlite db, string project, Info ticket, Func<string, Flow> flowOf)
    {
        List<(string Project, string Id)> Pairs(string sql, params object?[] args) =>
            db.Rows(sql, args).Select(r => ((string)r[0]!, (string)r[1]!)).ToList();
        List<(string Project, string Id)> Tracked((string Project, string Id) by) =>
            Pairs("select b_project, b_id from link where a_project=? and a_id=? and type='tracks' and source='checklist'", by.Project, by.Id);

        var self = (Project: project, ticket.Id);
        var group = new List<(string Project, string Id)> { self };
        group.AddRange(Pairs("select b_project, b_id from link where type='sibling' and a_project=?1 and a_id=?2"
            + " union select a_project, a_id from link where type='sibling' and b_project=?1 and b_id=?2", project, ticket.Id));

        // The checklist is the ticket itself, or the one that names a member of its group by a present or former id.
        (string Project, string Id)? tracker = Tracked(self).Count > 0 ? self : null;
        foreach (var member in group)
        {
            if (tracker != null) break;
            var key = member == self ? ticket.Key : Ticket(db, member.Project, member.Id)?.Key ?? 0;
            var by = Pairs("select a_project, a_id from link where type='tracks' and source='checklist' and b_project=?1"
                + " and b_id in (select id from alias where project=?1 and ticket=?2) order by a_project, a_id limit 1", member.Project, key);
            if (by.Count > 0) tracker = by[0];
        }

        var named = new List<(string Project, string Id)>();
        if (tracker is { } head) named.AddRange(Tracked(head));
        if (tracker != self && (tracker != null || group.Count > 1)) named.AddRange(group);

        var parts = new Dictionary<(string, string), (string Text, bool Closed)>();
        foreach (var part in named)
        {
            var t = Ticket(db, part.Project, part.Id);
            var name = (part.Project, t?.Id ?? part.Id);
            var status = t?.Status ?? "unknown";
            if (name != tracker) parts[name] = (name.Item1 + ":" + name.Item2 + " " + status, t != null && flowOf(part.Project).IsClosed(status));
        }
        if (parts.Count == 0) return null;

        var open = parts.Values.Count(p => !p.Closed);
        var result = new JsonObject { ["state"] = open == 0 ? "closed" : "open", ["parts"] = parts.Count, ["open"] = open };
        if (tracker is { } by2 && by2 != self) result["tracker"] = by2.Project + ":" + by2.Id + " " + (Ticket(db, by2.Project, by2.Id)?.Status ?? "unknown");
        // Open parts first: a size limit cuts from the end.
        result["list"] = new JsonArray(parts.Values.OrderBy(p => p.Closed).ThenBy(p => p.Text, StringComparer.Ordinal)
            .Take(ChainLimit).Select(p => (JsonNode?)JsonValue.Create(p.Text)).ToArray());
        return result;
    }

    public static JsonObject Chain(Sqlite db, string project, string id, Func<string, Flow> flowOf)
    {
        var root = Ticket(db, project, id) ?? throw new RequestError("not-found", $"no ticket {project}:{id}");
        var total = new JsonObject();
        var cut = false;
        // The whole walk is made, so the count is of all; the list holds the nearest ones.
        JsonArray Walk(string name, bool up, string types)
        {
            var list = new JsonArray();
            var open = 0;
            var seen = new HashSet<(string, string)> { (project, root.Id) };
            var queue = new Queue<(string Project, string Id, int Depth)>();
            queue.Enqueue((project, root.Id, 0));
            while (queue.Count > 0)
            {
                var at = queue.Dequeue();
                foreach (var next in Edges(db, at.Project, at.Id, up, types))
                {
                    if (!seen.Add((next.Project, next.Id))) continue;
                    queue.Enqueue((next.Project, next.Id, at.Depth + 1));
                    var t = Ticket(db, next.Project, next.Id);
                    var status = t?.Status ?? "unknown";
                    if (t == null || !flowOf(next.Project).IsClosed(status)) open++;
                    if (list.Count >= ChainLimit)
                    {
                        cut = true;
                        continue;
                    }
                    var item = new JsonObject
                    {
                        ["depth"] = at.Depth + 1,
                        ["ticket"] = next.Project + ":" + next.Id,
                        ["status"] = status,
                        ["via"] = at.Project + ":" + at.Id,
                        ["title"] = Cut(t?.Title, 70),
                    };
                    if (types == Branches) item["relation"] = next.Type;
                    list.Add((JsonNode)item);
                }
            }
            total[name] = seen.Count - 1;
            total["open" + char.ToUpperInvariant(name[0]) + name[1..]] = open;
            return list;
        }
        var answer = new JsonObject
        {
            ["ticket"] = project + ":" + root.Id,
            ["status"] = root.Status,
            ["waitsFor"] = Walk("waitsFor", true, Holds),
            ["waitedForBy"] = Walk("waitedForBy", false, Holds),
            // The branches: what this ticket came from, and what came out of it.
            ["parents"] = Walk("parents", true, Branches),
            ["children"] = Walk("children", false, Branches),
        };
        answer["total"] = total;
        answer["truncated"] = cut;
        if (Record(db, project, root, flowOf) is { } record) answer["record"] = record;
        return answer;
    }

    public static JsonObject Now(Sqlite db, string project, string id, Func<string, Flow> flowOf)
    {
        var t = Ticket(db, project, id) ?? throw new RequestError("not-found", $"no ticket {project}:{id}");
        var row = db.Rows("select status_note, created, file from ticket where key=?", t.Key)[0];
        var doc = db.Rows("select path from doc where project=? and tid=? and kind='t'", project, t.Id);
        var body = "";
        var path = doc.Count > 0 ? (string)doc[0][0]! : "";
        // A file another program holds closed leaves its part of the answer empty.
        static string Body(string file)
        {
            try { return Portfolio.Read(file) is { } data ? Portfolio.Text(data) : ""; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; }
        }
        if (path.Length > 0) body = Body(path);

        var open = new List<string>();
        var phases = new List<string> { body };
        if (path.EndsWith(".md", StringComparison.OrdinalIgnoreCase) && Directory.Exists(path[..^3]))
            foreach (var file in Directory.EnumerateFiles(path[..^3], "PHASE_*.md"))
                phases.Add(Body(file));
        foreach (var text in phases)
        {
            var lines = text.Split('\n');
            var step = "";
            foreach (var line in lines)
            {
                if (Regex.Match(line, @"^\s*-\s*\[ \]\s*\**(Step\s+\d[^*\r]*)") is { Success: true } flat) open.Add(flat.Groups[1].Value);
                if (line.StartsWith("### Step ", StringComparison.Ordinal)) step = line[4..].Trim();
                if (step.Length > 0 && Regex.IsMatch(line, @"^\*\*Status:\*\*\s*`\[ \]`")) open.Add(step);
            }
        }
        var (questions, actions) = Moves.OwnerItems(string.Join("\n", phases), t.Status == "BlockQuestions" ? row[0]?.ToString() ?? "" : "");

        var blockers = new JsonArray();
        foreach (var b in Edges(db, project, t.Id, true))
        {
            var other = Ticket(db, b.Project, b.Id);
            if (other != null && flowOf(b.Project).IsClosed(other.Status)) continue;
            blockers.Add((JsonNode)JsonValue.Create(b.Project + ":" + b.Id + " " + (other?.Status ?? "unknown"))!);
        }
        var audit = db.Rows("select date, verdict from audit where project=? and tid=?", project, t.Id);
        var passes = db.Rows("select ts, frm, too, outcome from pass where project=? and tid=? order by ts desc limit 3", project, t.Id);
        var shipped = db.Rows("select version from shipment where project=? and tid=? order by date desc limit 3", project, t.Id);
        var created = row[1]?.ToString() ?? "";

        var result = new JsonObject
        {
            ["ticket"] = project + ":" + t.Id,
            ["status"] = t.Status,
            ["title"] = Cut(t.Title, 90),
            ["waitsOn"] = Cut(row[0]?.ToString(), 240),
            ["openStepCount"] = open.Count,
            ["openSteps"] = new JsonArray(open.Take(5).Select(s => (JsonNode?)JsonValue.Create(Cut(s, 70))).ToArray()),
            ["blockers"] = blockers,
            ["openQuestions"] = new JsonArray(questions.Take(3).Select(s => (JsonNode?)JsonValue.Create(Cut(s, 140))).ToArray()),
            ["openActions"] = new JsonArray(actions.Take(3).Select(s => (JsonNode?)JsonValue.Create(Cut(s, 100))).ToArray()),
            ["lastAudit"] = audit.Count > 0 && ((string)audit[0][0]! + " " + (audit[0][1]?.ToString() ?? "")).Trim() is { Length: > 0 } last ? last : null,
            ["shipped"] = new JsonArray(shipped.Select(r => (JsonNode?)JsonValue.Create((string)r[0]!)).ToArray()),
            ["passes"] = new JsonArray(passes.Select(r => (JsonNode?)JsonValue.Create($"{r[0]} {r[1]} -> {r[2]} {r[3]}")).ToArray()),
        };
        if (string.CompareOrdinal(created, HistoryStart) < 0) result["history"] = "unknown before " + HistoryStart;
        if (Record(db, project, t, flowOf) is { } record) result["record"] = record;
        Describe(db, flowOf(project), project, t, result);
        var fields = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var a in db.Rows("select name, value from attr where ticket=? and kind in ('header','ledger') order by kind, idx", t.Key))
        {
            var value = ((string)a[1]!).Trim('"');
            if (value.Length > 0 && value != "null") fields.TryAdd((string)a[0]!, value);
        }
        Moves.Describe(flowOf(project), new Facts(t.Status, fields, actions, blockers.Count), result);
        Fit(result);
        return result;
    }

    /// <summary>The size limit of "what now": what gives way first is listed first, and what was cut is named.</summary>
    private static void Fit(JsonObject result)
    {
        var cut = new JsonArray();
        bool Over() => Encoding.UTF8.GetByteCount(result.ToJsonString()) > NowBytes;
        void Named(string name)
        {
            if (!cut.Any(c => c!.GetValue<string>() == name)) cut.Add((JsonNode)JsonValue.Create(name)!);
            if (result["cut"] == null) result["cut"] = cut;
        }
        void Drop(string name)
        {
            if (Over() && result.Remove(name)) Named(name);
        }
        void Trim(string name)
        {
            // Of the record only its list is cut: the counts stay.
            var value = name == "record" ? result[name]?["list"] : result[name];
            while (Over() && value is JsonArray { Count: > 0 } list) { list.RemoveAt(list.Count - 1); Named(name); }
            while (Over() && value is JsonObject { Count: > 0 } map) { map.Remove(map.Last().Key); Named(name); }
        }
        // A part of every move line, such as what it does.
        void Strip(string word, string name)
        {
            if (!Over() || result["moves"] is not JsonArray moves) return;
            for (var i = 0; i < moves.Count; i++)
            {
                var line = moves[i]!.GetValue<string>();
                var shorter = Regex.Replace(line, $"(: |; ){word} [^;]*", "");
                if (shorter == line) continue;
                // The first part gone, the next one takes the colon.
                if (!shorter.Contains(':')) shorter = new Regex("; ").Replace(shorter, ": ", 1);
                moves[i] = shorter;
                Named(name);
            }
        }

        Drop("guidance");
        Drop("everyMove");
        Strip("does", "effects of the moves");
        foreach (var name in new[] { "shipped", "links", "fields", "record" }) Trim(name);
        Strip("advises", "advice of the moves");
        foreach (var name in new[] { "passes", "openSteps", "automatic", "holds" }) Trim(name);
        while (Over() && result["moves"] is JsonArray { Count: > 0 } left)
        {
            var line = left[^1]!.GetValue<string>();
            left.RemoveAt(left.Count - 1);
            Named("moves to " + line.Split(':')[0]);
        }
        foreach (var name in new[] { "openActions", "openQuestions", "blockers" }) Trim(name);
    }

    /// <summary>What the scheme and the registries add: the status, the indexed fields and the links other than blockers.</summary>
    private static void Describe(Sqlite db, Flow flow, string project, Info t, JsonObject result)
    {
        if (flow.Scheme?.Category(t.Status) is { } category) result["category"] = category;
        if (Node.Str(flow.Scheme?.Status(t.Status)?["guidance"]) is { } guidance) result["guidance"] = Cut(guidance, 160);

        var fields = new JsonObject();
        foreach (var a in db.Rows("select name, value from attr where ticket=? and kind in ('header','ledger') order by kind, idx", t.Key))
        {
            var (name, value) = ((string)a[0]!, ((string)a[1]!).Trim('"'));
            if (flow.Indexed.Contains(name) && value.Length > 0 && value != "null" && !fields.ContainsKey(name)) fields[name] = Cut(value, 60);
        }
        if (fields.Count > 0) result["fields"] = fields;

        var links = new SortedDictionary<string, List<string>>(StringComparer.Ordinal);
        var names = Names(db, project, t.Id);
        var listed = Marks(names.Count);
        var written = names.Prepend(project).Cast<object?>().ToList();
        foreach (var r in db.Rows($"select type, b_project, 0, source, b_id from link where a_project=? and a_id in ({listed}) union select type, a_project, 1, source, a_id from link where b_project=? and b_id in ({listed})",
            written.Concat(written).ToArray()))
        {
            var type = (string)r[0]!;
            var back = (long)r[2]! == 1;
            var other = (string)r[1]! + ":" + (Ticket(db, (string)r[1]!, (string)r[4]!)?.Id ?? (string)r[4]!);
            // Blockers and the parts of the record have their own lists; a mention is not worth the space.
            if (type is "mentions" or "sibling" || (result["record"] != null && r[3] as string == "checklist") || (!back && type is "blocked-by" or "depends-on")) continue;
            if (flow.Links.TryGetValue(type, out var words) && words.Weak) continue;
            var label = words.Out == null ? type : back ? words.In : words.Out;
            if (!links.TryGetValue(label, out var list)) links[label] = list = new List<string>();
            if (!list.Contains(other) && other != project + ":" + t.Id) list.Add(other);
        }
        if (links.Count == 0) return;
        var all = new JsonObject();
        foreach (var (label, list) in links) all[label] = string.Join(", ", list.Take(4)) + (list.Count > 4 ? ", .." : "");
        result["links"] = all;
    }
}
