// Reads the files of one project into the store. Nothing under a project is ever written.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal sealed record Link(string AProject, string AId, string Type, string BProject, string BId, string? Was, string? Since, string? Released, string Source);

/// <summary>Unread: ticket files that could not be opened this time; they are not stamped, so the next load reads them.</summary>
internal sealed record LoadResult(bool Changed, int Rows, int BodyLost, int Unreadable, int Unread = 0);

internal sealed class Loader
{
    private const int HeaderLines = 60;
    private const string IdShapes = @"[A-Z][A-Z0-9]{5}-\d{4}|SP-\d{4}|TASK-\d{4}|[SLET]\d{4}";

    private static readonly Regex HeaderLine = new(@"^[ \t]*(?:[-*] )?\*\*([^*:\n]{1,40}):\*\*[ \t]*(.*?)[ \t]*\r?$", RegexOptions.Compiled);
    private static readonly Regex WholeId = new("^(?:" + IdShapes + ")$", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex NoteClosure = new(@"^(duplicate of|done in) (.+)", RegexOptions.Compiled);
    private static readonly Regex Was = new(@"was: *([^|]+?) *(?:\||$)", RegexOptions.Compiled);
    private static readonly Regex Since = new(@"since: *([^ |]+)", RegexOptions.Compiled);
    private static readonly Regex Released = new(@"released: *([^ |]+)", RegexOptions.Compiled);
    // The table the tracking form of spec-draft writes, with the header Read-CampaignTable demands.
    private static readonly Regex Checklist = new(@"^## Campaign checklist\r?\n(?:\r?\n)?\| Repo \| Needs work\? \| Check \| Done \|\r?\n\| --- \| --- \| --- \| --- \|(?:\r?\n\|[^\r\n]*)+",
        RegexOptions.Compiled | RegexOptions.Multiline);

    private readonly Sqlite _db;
    private readonly Regex _ref;
    private readonly Dictionary<string, string> _prefixes = new();
    /// <summary>Link patterns and field names of the project being loaded.</summary>
    private Flow _flow = Flows.BuiltIn;

    /// <summary>Field names met for the first time in this store.</summary>
    public List<string> Unknown { get; } = new();

    public Loader(Sqlite db, IReadOnlyList<Project> projects)
    {
        _db = db;
        foreach (var p in projects.Where(p => p.Prefix.Length > 0)) _prefixes.TryAdd(p.Prefix, p.Key);
        var keys = string.Join("|", projects.Select(p => Regex.Escape(p.Key)).OrderByDescending(k => k.Length));
        _ref = new Regex(@"(?<![\w:-])(?:(" + (keys.Length > 0 ? keys : "(?!)") + @"):)?(" + IdShapes + @")(?![\w-])", RegexOptions.Compiled);
    }

    private static string Sha(byte[] data) => Convert.ToHexString(SHA256.HashData(data));

    private sealed record Stamp(long Size, long Time, string Sha)
    {
        /// <summary>A time that does not tell a later write apart is not kept: 0 equals no file's time.</summary>
        public static Stamp Of(byte[]? data, (long Size, long Time) stat, DateTime looked) => Of(data == null ? null : Loader.Sha(data), stat, looked);

        public static Stamp Of(string? sha, (long Size, long Time) stat, DateTime looked) =>
            sha == null ? new Stamp(-1, 0, "") : new Stamp(stat.Size, Kept(stat.Time, looked), sha);

        public static long Kept(long time, DateTime looked) => Portfolio.Settled(time, looked) ? time : 0;
    }

    /// <summary>Size and time of many files, read folder by folder. A missing file is (-1, 0). The time is the later
    /// of the write and creation times: a file copied over another one can bring the old write time with it
    /// (CANONR-1550).</summary>
    private static Dictionary<string, (long Size, long Time)> Stat(IEnumerable<string> paths)
    {
        var result = new Dictionary<string, (long, long)>(StringComparer.OrdinalIgnoreCase);
        foreach (var folder in paths.GroupBy(p => Path.GetDirectoryName(p)!, StringComparer.OrdinalIgnoreCase))
        {
            var found = new Dictionary<string, (long, long)>(StringComparer.OrdinalIgnoreCase);
            var info = new DirectoryInfo(folder.Key);
            if (info.Exists)
                foreach (var f in info.EnumerateFiles()) found[f.Name] = (f.Length, Math.Max(f.LastWriteTimeUtc.Ticks, f.CreationTimeUtc.Ticks));
            foreach (var path in folder) result[path] = found.TryGetValue(Path.GetFileName(path), out var s) ? s : (-1L, 0L);
        }
        return result;
    }

    /// <summary>Size and time first, the hash when they differ.</summary>
    public bool IsUnchanged(Project project)
    {
        var looked = DateTime.UtcNow;
        var known = _db.Rows("select path, flow from project where key=?", project.Key);
        // Another scheme or registry file means every ticket is read again.
        if (known.Count == 0 || (string)known[0][0]! != project.Root || (string)known[0][1]! != Flows.Of(project).Key) return false;
        var stored = _db.Rows("select path, size, mtime, sha from stamp where project=?", project.Key)
            .ToDictionary(r => (string)r[0]!, r => new Stamp((long)r[1]!, (long)r[2]!, (string)r[3]!), StringComparer.OrdinalIgnoreCase);
        // A profile that now names another ledger is a change even when no file moved.
        if (project.Ledgers.Any(l => !stored.ContainsKey(project.Full(l.Relative)))) return false;
        var now = Stat(stored.Keys);
        foreach (var (path, old) in stored)
        {
            var (size, time) = now[path];
            if (size == old.Size && time == old.Time) continue;
            if (size != old.Size || size < 0) return false;
            byte[]? data;
            try { data = Portfolio.Read(path); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
            if (data == null || Sha(data) != old.Sha) return false;
            _db.Rows("update stamp set mtime=? where project=? and path=?", Stamp.Kept(time, looked), project.Key, path);
        }
        return true;
    }

    private sealed class Ticket
    {
        public required string Ledger;
        public required int Pos;
        public required Line Line;
        public readonly object?[] Core = new object?[Columns.Core.Length];
        public readonly List<Attr> Attrs = new();
        public readonly List<string> Former = new();
        public string? KeyOrder, Id, FileSha, FilePath, Origin, Kind;
        public long? FileSize, Grade;
        public bool BodyLost, Unread;
        public List<Link> Links = new();
    }

    private static Ticket ParseRow(string ledger, int pos, Line line)
    {
        var ticket = new Ticket { Ledger = ledger, Pos = pos, Line = line };
        JsonDocument doc;
        try { doc = JsonDocument.Parse(line.Body); }
        catch (JsonException) { return ticket; }
        using (doc)
        {
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return ticket;
            var keys = new List<string>();
            foreach (var property in doc.RootElement.EnumerateObject())
            {
                var index = keys.Count;
                var name = property.Name;
                var value = property.Value;
                var raw = value.GetRawText();
                keys.Add(Columns.Quote(name));
                var column = Array.IndexOf(Columns.Core, name);
                if (column < 0) ticket.Attrs.Add(new Attr(index, name, raw, "ledger"));
                else
                {
                    object? typed = value.ValueKind switch
                    {
                        JsonValueKind.String => value.GetString(),
                        JsonValueKind.Number when value.TryGetInt64(out var n) => n,
                        _ => null,
                    };
                    ticket.Core[column] = typed;
                    // A value another writer spelled differently keeps its spelling beside the column.
                    if (Columns.Encode(typed) != raw) ticket.Attrs.Add(new Attr(index, name, raw, "spelling"));
                }
                if (name == "formerIds" && value.ValueKind == JsonValueKind.Array)
                    ticket.Former.AddRange(value.EnumerateArray().Where(v => v.ValueKind == JsonValueKind.String).Select(v => v.GetString()!));
                if (value.ValueKind == JsonValueKind.String && name == "origin") ticket.Origin = value.GetString();
                if (value.ValueKind == JsonValueKind.String && name == "kind") ticket.Kind = value.GetString();
            }
            ticket.KeyOrder = "[" + string.Join(",", keys) + "]";
            ticket.Id = ticket.Core[0]?.ToString();
        }
        return ticket;
    }

    private void ReadTicketFile(Project project, Ticket ticket)
    {
        var relative = ticket.Core[Array.IndexOf(Columns.Core, "file")] as string;
        var text = "";
        if (ticket.Ledger != "burned" && !string.IsNullOrWhiteSpace(relative))
        {
            ticket.FilePath = project.Full(relative);
            byte[]? data = null;
            // A file another program holds closed is one ticket's matter, not the project's.
            try { data = Portfolio.Read(ticket.FilePath); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                ticket.Unread = true;
                Console.Error.WriteLine($"{project.Key}: {relative} is not read ({e.Message})");
            }
            if (data == null) ticket.BodyLost = !ticket.Unread;
            else
            {
                ticket.FileSha = Sha(data);
                ticket.FileSize = data.Length;
                text = Portfolio.Text(data);
            }
        }
        var index = 0;
        using (var reader = new StringReader(text))
        {
            string? line;
            for (var n = 0; (line = reader.ReadLine()) != null; n++)
            {
                // Below the header only the fields the registry reads anywhere count.
                if (n >= HeaderLines && (_flow.Anywhere.Count == 0 || !line.Contains("**", StringComparison.Ordinal))) continue;
                var m = HeaderLine.Match(line);
                if (!m.Success) continue;
                var label = m.Groups[1].Value.Trim();
                if (n >= HeaderLines && !_flow.Anywhere.Contains(label)) continue;
                var name = _flow.HeaderFields.GetValueOrDefault(label, label);
                ticket.Attrs.Add(new Attr(index++, name, m.Groups[2].Value, "header"));
                if (name == "grade" && ticket.Grade == null)
                {
                    var g = Regex.Match(m.Groups[2].Value, @"^(\d{1,3})\b");
                    if (g.Success) ticket.Grade = Math.Min(long.Parse(g.Groups[1].Value), 100);
                }
            }
        }
        ReadLinks(project, ticket, text);
    }

    private IEnumerable<(string Project, string Id)> Refs(string text, string home)
    {
        foreach (Match m in _ref.Matches(text))
        {
            var id = m.Groups[2].Value;
            var dash = id.IndexOf('-');
            var key = m.Groups[1].Success ? m.Groups[1].Value : dash > 0 ? _prefixes.GetValueOrDefault(id[..dash], home) : home;
            yield return (key, id);
        }
    }

    private void ReadLinks(Project project, Ticket ticket, string text)
    {
        if (ticket.Id == null || ticket.Ledger == "burned") return;
        var home = project.Key;
        var seen = new HashSet<(string, bool, string, string)>();
        var linked = new HashSet<(string, string)>();

        void Add(string type, bool reverse, string refs, string source, string? was = null, string? since = null, string? released = null)
        {
            foreach (var (p, id) in Refs(refs, home)) One(type, reverse, p, id, source, was, since, released);
        }

        void One(string type, bool reverse, string p, string id, string source, string? was = null, string? since = null, string? released = null)
        {
            if (p == home && (id == ticket.Id || ticket.Former.Contains(id))) return;
            if (!seen.Add((type, reverse, p, id))) return;
            linked.Add((p, id));
            ticket.Links.Add(reverse
                ? new Link(p, id, type, home, ticket.Id!, was, since, released, source)
                : new Link(home, ticket.Id!, type, p, id, was, since, released, source));
        }

        // A project the portfolio does not know stays as written: such a blocker never releases.
        void Blockers(string part, string source, bool local)
        {
            foreach (var (key, written) in PickSpec.Tokens(part))
            {
                if (!WholeId.IsMatch(written)) continue;
                var id = written.ToUpperInvariant();
                if (key.Length > 0) One("blocked-by", false, key.ToLowerInvariant(), id, source);
                // A bare id with the prefix of another project is no blocker of this one.
                else if (local && (id.IndexOf('-') is var dash && (dash < 0 || _prefixes.GetValueOrDefault(id[..dash], home) == home)))
                    One("blocked-by", false, home, id, source);
            }
        }

        var note = ticket.Core[Array.IndexOf(Columns.Core, "statusNote")] as string ?? "";
        Blockers(note, "statusNote", local: true);
        // A token without a project counts in section 10 and the note only; one with a project anywhere (rules 9, 52).
        if (text.Contains("blocker", StringComparison.OrdinalIgnoreCase) || text.Contains("\u0431\u043b\u043e\u043a\u0435\u0440", StringComparison.OrdinalIgnoreCase))
        {
            if (PickSpec.Section10.Match(text) is { Success: true } section) Blockers(section.Groups[1].Value, "spec", local: true);
            Blockers(text, "spec", local: false);
        }
        // The line as the harness reads it, wrapped lines and the list under it included.
        if (PickSpec.Depends(text) is { } needed) Add("depends-on", false, needed, "spec");
        foreach (var (type, reverse, pattern) in _flow.Patterns)
        {
            // Blockers have the harness's grammar, not a registry pattern: see above.
            if (type == "blocked-by" && !reverse) continue;
            foreach (Match m in pattern.Matches(text))
            {
                var value = m.Groups[1].Value.TrimEnd('\r');
                if (!reverse) { Add(type, false, value, "spec"); continue; }
                string? Part(Regex r) => r.Match(value) is { Success: true } hit ? hit.Groups[1].Value : null;
                Add(type, true, value.Split('|')[0], "spec:back", Part(Was), Part(Since), Part(Released));
            }
            if (note.Length > 0)
                foreach (Match m in pattern.Matches(note)) Add(type, reverse, m.Groups[1].Value, "statusNote");
        }
        if (NoteClosure.Match(note) is { Success: true } closed)
            Add(closed.Groups[1].Value == "duplicate of" ? "duplicate-of" : "done-in", false, closed.Groups[2].Value, "statusNote");
        if (ticket.Origin != null) Add(ticket.Kind == "split" ? "split-of" : "spawned-from", false, ticket.Origin, "ledger:origin");
        // The record of the tracking form (CANONR-1555): its table counts in a ticket of any name.
        if (Checklist.Match(text) is { Success: true } table) Add("tracks", false, table.Value, "checklist");
        var name = ticket.Core[Array.IndexOf(Columns.Core, "name")] as string ?? "";
        if (name.Contains("campaign", StringComparison.OrdinalIgnoreCase) || name.Contains("checklist", StringComparison.OrdinalIgnoreCase))
            foreach (var row in text.Split('\n').Where(l => l.StartsWith('|'))) Add("tracks", false, row, "table");
        foreach (var (p, id) in Refs(text, home).Distinct())
            if (!linked.Contains((p, id))) Add("mentions", false, p + ":" + id, "text");
    }

    public void Remove(string project)
    {
        foreach (var table in new[] { "attr", "link", "alias", "event", "section", "attachment" })
            _db.Rows($"delete from {table} where ticket in (select key from ticket where project=?)", project);
        foreach (var table in new[] { "ticket", "source", "stamp" }) _db.Rows($"delete from {table} where project=?", project);
        _db.Rows("delete from project where key=?", project);
    }

    private static readonly string[] TicketTables = { "attr", "link", "alias", "event", "section", "attachment", "ticket" };

    // The names of the tickets the last load wrote or removed; all of them when the project was built anew.
    private readonly HashSet<string> _due = new(StringComparer.Ordinal);
    private bool _allDue;

    /// <summary>Whether the last load left sibling links to make.</summary>
    public bool SiblingsDue => _allDue || _due.Count > 0;

    /// <summary>A row whose bytes and file stamp did not change keeps its records; force reads every file again.</summary>
    public LoadResult Load(Project project, bool force = false)
    {
        _due.Clear();
        _allDue = false;
        Flows.Adopt(project);
        _flow = Flows.Of(project);
        if (!force && IsUnchanged(project))
        {
            var c = _db.Rows("select count(*), coalesce(sum(body_lost),0), coalesce(sum(key_order is null),0) from ticket where project=?", project.Key)[0];
            return new LoadResult(false, (int)(long)c[0]!, (int)(long)c[1]!, (int)(long)c[2]!);
        }

        // Stamps are taken before the content is read, so a write in between shows at the next load.
        var looked = DateTime.UtcNow;
        var ledgerStat = Stat(project.Ledgers.Select(l => project.Full(l.Relative)));
        var stamps = new Dictionary<string, Stamp>(StringComparer.OrdinalIgnoreCase);
        var sources = new List<(Ledger Ledger, LedgerText Text)>();
        var tickets = new List<Ticket>();
        foreach (var ledger in project.Ledgers)
        {
            var path = project.Full(ledger.Relative);
            var data = Portfolio.Read(path);
            stamps[path] = Stamp.Of(data, ledgerStat[path], looked);
            var text = LedgerText.Split(data ?? Array.Empty<byte>());
            sources.Add((ledger, text));
            tickets.AddRange(text.Lines.Select((line, pos) => ParseRow(ledger.Kind, pos, line)));
        }
        var profile = project.Full(Project.ProfileName);
        var profileData = Portfolio.Read(profile);
        stamps[profile] = Stamp.Of(profileData, Stat(new[] { profile })[profile], looked);

        var same = !force && _db.Rows("select 1 from project where key=? and path=? and flow=?", project.Key, project.Root, _flow.Key).Count > 0;
        var old = new Dictionary<string, Queue<(long Key, string? Name)>>(StringComparer.Ordinal);
        var oldStamps = new Dictionary<string, Stamp>(StringComparer.OrdinalIgnoreCase);
        if (same)
        {
            foreach (var r in _db.Rows("select key, ledger, row, name from ticket where project=? order by pos", project.Key))
            {
                var id = RowKey((string)r[1]!, r[2] as byte[] ?? Array.Empty<byte>());
                if (!old.TryGetValue(id, out var queue)) old[id] = queue = new();
                queue.Enqueue(((long)r[0]!, r[3]?.ToString()));
            }
            foreach (var r in _db.Rows("select path, size, mtime, sha from stamp where project=?", project.Key))
                oldStamps[(string)r[0]!] = new Stamp((long)r[1]!, (long)r[2]!, (string)r[3]!);
        }
        var files = tickets.Where(t => t.Ledger != "burned" && t.Core[^1] is string f && !string.IsNullOrWhiteSpace(f))
            .Select(t => project.Full((string)t.Core[^1]!)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var fileStat = Stat(files);
        var kept = new List<(long Key, Ticket Ticket)>();
        var fresh = new List<Ticket>();
        foreach (var t in tickets)
        {
            var path = t.Ledger != "burned" && t.Core[^1] is string f && !string.IsNullOrWhiteSpace(f) ? project.Full(f) : null;
            Stamp? was = null;
            var unchanged = path == null || (oldStamps.TryGetValue(path, out was) && fileStat[path] == (was.Size, was.Time));
            if (unchanged && old.TryGetValue(RowKey(t.Ledger, t.Line.Body), out var queue) && queue.Count > 0)
            {
                kept.Add((queue.Dequeue().Key, t));
                if (path != null) stamps[path] = was!;
            }
            else fresh.Add(t);
        }
        Parallel.ForEach(fresh, t => ReadTicketFile(project, t));
        foreach (var t in fresh.Where(t => t.FilePath != null))
            stamps[t.FilePath!] = Stamp.Of(t.FileSha, fileStat[t.FilePath!], looked);
        var unread = fresh.Where(t => t.Unread).ToList();
        // A row that did not change keeps the record made from its file as it was, until the file opens again.
        foreach (var t in unread)
            if (old.TryGetValue(RowKey(t.Ledger, t.Line.Body), out var queue) && queue.Count > 0)
            {
                kept.Add((queue.Dequeue().Key, t));
                fresh.Remove(t);
            }
        // A rewritten ticket lost its own links with its record, whatever its name is.
        _allDue = !same;
        foreach (var name in fresh.Select(t => t.Core[1]?.ToString()).Concat(old.Values.SelectMany(q => q).Select(r => r.Name)))
            if (!string.IsNullOrEmpty(name)) _due.Add(name);

        _db.Rows("begin immediate");
        try
        {
            if (!same)
            {
                Remove(project.Key);
                _db.Rows("insert into project values(?,?,?)", project.Key, project.Root, _flow.Key);
            }
            else
            {
                foreach (var gone in old.Values.SelectMany(q => q))
                    foreach (var table in TicketTables) _db.Rows($"delete from {table} where {(table == "ticket" ? "key" : "ticket")}=?", gone.Key);
                foreach (var (key, t) in kept)
                    _db.Rows("update ticket set pos=?, lead=?, eol=? where key=?", t.Pos, t.Line.Lead, t.Line.Eol, key);
                _db.Rows("delete from source where project=?", project.Key);
                _db.Rows("delete from stamp where project=?", project.Key);
            }
            foreach (var (ledger, text) in sources) _db.Rows("insert into source values(?,?,?,?,?)", project.Key, ledger.Kind, ledger.Relative, text.Bom ? 1 : 0, text.Tail);
            foreach (var (path, s) in stamps) _db.Rows("insert into stamp values(?,?,?,?,?)", project.Key, path, s.Size, s.Time, s.Sha);
            foreach (var t in fresh) Insert(project.Key, t);
            _db.Rows("commit");
        }
        catch
        {
            _db.Rows("rollback");
            throw;
        }
        var lost = (long)_db.Rows("select coalesce(sum(body_lost),0) from ticket where project=?", project.Key)[0][0]!;
        return new LoadResult(true, tickets.Count, (int)lost, tickets.Count(t => t.KeyOrder == null), unread.Count);
    }

    private static string RowKey(string ledger, byte[] row) => ledger + "\n" + Encoding.Latin1.GetString(row);

    private void Insert(string project, Ticket t)
    {
        var c = t.Core;
        _db.Rows("insert into ticket(project,ledger,pos,id,name,title,status,priority,source,created,updated,status_note,file,grade,key_order,row,lead,eol,file_sha,file_size,body_lost)"
            + " values(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            project, t.Ledger, t.Pos, c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], t.Grade, t.KeyOrder, t.Line.Body, t.Line.Lead, t.Line.Eol, t.FileSha, t.FileSize, t.BodyLost ? 1 : 0);
        var key = _db.LastId;
        foreach (var a in t.Attrs)
        {
            _db.Rows("insert into attr values(?,?,?,?,?)", key, a.Index, a.Name, a.Value, a.Kind);
            var known = a.Kind == "header" ? _flow.HeaderFields.ContainsKey(a.Name) || _flow.HeaderFields.ContainsValue(a.Name) : _flow.LedgerFields.Contains(a.Name);
            if (!known) Report((a.Kind == "header" ? "header:" : "ledger:") + a.Name);
        }
        foreach (var l in t.Links)
            _db.Rows("insert into link values(?,?,?,?,?,?,?,?,?,?)", key, l.AProject, l.AId, l.Type, l.BProject, l.BId, l.Was, l.Since, l.Released, l.Source);
        if (t.Id != null) _db.Rows("insert or ignore into alias values(?,?,?,?)", project, t.Id, key, t.Ledger == "burned" ? "spent" : "display");
        foreach (var old in t.Former) _db.Rows("insert or ignore into alias values(?,?,?,'former')", project, old, key);
    }

    private readonly HashSet<string> _reported = new();

    private void Report(string name)
    {
        if (!_reported.Add(name) || _db.Rows("select 1 from reported where name=?", name).Count > 0) return;
        _db.Rows("insert into reported values(?)", name);
        Unknown.Add(name);
    }

    // The parts of one record: the same name filed the same day in several projects. The + keeps the join on the name index.
    private const string SiblingInsert = "insert into link(ticket,a_project,a_id,type,b_project,b_id,source) select a.key,a.project,a.id,'sibling',b.project,b.id,'campaign'"
        + " from ticket a join ticket b on b.name=a.name and +b.project>a.project and substr(b.created,1,10)=substr(a.created,1,10)"
        + " where a.name<>'' and length(a.created)>=10 and a.ledger<>'burned' and b.ledger<>'burned' and a.id is not null and b.id is not null";

    /// <summary>Makes the sibling links of every ticket.</summary>
    public void LinkSiblings()
    {
        _db.Rows("begin immediate");
        _db.Rows("delete from link where type='sibling'");
        _db.Rows(SiblingInsert);
        _db.Rows("commit");
    }

    /// <summary>Makes the sibling links the last load left due: of the names it touched, not of the whole store.</summary>
    public void LinkDueSiblings()
    {
        if (_allDue)
        {
            LinkSiblings();
            return;
        }
        _db.Rows("begin immediate");
        foreach (var name in _due)
        {
            _db.Rows("delete from link where ticket in (select key from ticket where name=?) and type='sibling'", name);
            _db.Rows(SiblingInsert + " and a.name=?", name);
        }
        _db.Rows("commit");
    }
}
