// The text of the store: the full-text index and the sources the ledgers do not hold (companion files, ticket files
// outside every ledger, pass records, shipments, dated audits). Everything here is keyed by project and ticket id,
// so a reloaded row keeps its text, and a source read twice adds nothing.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

internal static class TextIndex
{
    private const int MaxText = 512 * 1024;
    private const int Batch = 200;
    /// <summary>Part of every document stamp: a change in how a text is read makes every document read again.</summary>
    private const string Reading = "4";

    /// <summary>The file types whose text is indexed; the watcher marks a project for each of them.</summary>
    public static readonly HashSet<string> TextTypes = new(StringComparer.OrdinalIgnoreCase)
        { ".md", ".txt", ".log", ".json", ".jsonl", ".ps1", ".py", ".cs", ".kt", ".java", ".csv", ".xml", ".yml", ".yaml", ".html", ".go", ".vb", ".ts", ".js",
          ".sh", ".patch", ".diff", ".mjs", ".cjs", ".tsv" };

    // A folder with one of these is a copy of a source tree: its documents are not ticket notes.
    private static readonly string[] SourceMarks = { ".git", "go.mod", "package.json", "settings.gradle", "settings.gradle.kts", "*.sln", "*.slnx" };
    private static readonly Regex NumberedFolder = new(@"^(\d{2,4})(?:_.*)?$", RegexOptions.Compiled);

    private static readonly Regex TicketFile = new(@"^([A-Z][A-Z0-9]{5}-\d{4}|SP-\d{4}|TASK-\d{4}|[SLET]\d{4})(?:[ _-].*)?$", RegexOptions.Compiled);
    private static readonly Regex PlainFile = new(@"^\d{2,3}_.+$", RegexOptions.Compiled);
    private static readonly Regex Date = new(@"\b(?:20)?\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?", RegexOptions.Compiled);
    private static readonly Regex DateLabel = new(@"\bDate\b[^:\r\n|]{0,20}:\**[ \t]*((?:20)?\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    // The status ends at punctuation, a bracket, a spaced dash or the line.
    private const string Said = @"(?:Verdict|Outcome):\**[ \t]*\**(?<v>[A-Za-z][A-Za-z ]{2,30}?)\**(?=[ \t]*(?:[.,;:|(\r\n]|[-\u2013\u2014\u00b7][ \t]|$))";
    private static readonly Regex Verdict = new(Said, RegexOptions.Compiled | RegexOptions.Multiline | RegexOptions.IgnoreCase);
    // A verdict that heads its line or stands in the header row, not one quoted in the middle of a sentence.
    private static readonly Regex Labelled = new(@"(?:^[ \t]*(?:(?:[-*>]|\d+\.)[ \t]+)?|[|\u00b7][ \t]*)\**" + Said, RegexOptions.Compiled | RegexOptions.Multiline | RegexOptions.IgnoreCase);
    // Where another run starts inside the section, and the words of a heading that says it is an old one.
    private static readonly Regex RunHead = new(@"^(?:#{3,}[ \t]|\**Previous audit\b)[^\r\n]*", RegexOptions.Compiled | RegexOptions.Multiline | RegexOptions.IgnoreCase);
    private static readonly Regex OldRun = new(@"earlier|previous|prior|history|\u043f\u0440\u0435\u0434\u044b\u0434\u0443\u0449|\u0440\u0430\u043d\u0435\u0435", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    public static string Fold(string text) => text.Replace('\u0451', '\u0435').Replace('\u0401', '\u0415');

    /// <summary>The "## Last Audit" section, or null.</summary>
    public static string? AuditSection(string body)
    {
        var at = body.LastIndexOf("\n## Last Audit", StringComparison.Ordinal);
        if (at < 0) return null;
        var end = body.IndexOf("\n## ", at + 4, StringComparison.Ordinal);
        return end < 0 ? body[at..] : body[at..end];
    }

    /// <summary>The date and verdict of the newest run in the section, both from that one run. A run is the top of the
    /// section or a sub-heading with a date or a verdict of its own; one that calls itself earlier is not asked.</summary>
    public static (string? Date, string? Verdict) LastAudit(string body)
    {
        if (AuditSection(body) is not { } section) return (null, null);
        var heads = RunHead.Matches(section).ToList();
        var runs = new List<(string? Date, string? Verdict, bool Old)>();
        for (var i = -1; i < heads.Count; i++)
        {
            var from = i < 0 ? 0 : heads[i].Index;
            var text = section[from..(i + 1 < heads.Count ? heads[i + 1].Index : section.Length)];
            var head = i < 0 ? "" : heads[i].Value;
            var (label, line) = (DateLabel.Match(text), Labelled.Match(text));
            // A date in a sub-heading alone makes a note, not a run.
            var run = i < 0 || label.Success || line.Success;
            var date = label.Success ? label.Groups[1].Value : run && Date.Match(i < 0 ? text : head) is { Success: true } found ? found.Value : null;
            var verdict = !run ? Match.Empty : line.Success ? line : Verdict.Match(text);
            runs.Add((date, verdict.Success ? verdict.Groups["v"].Value.Trim() : null, OldRun.IsMatch(head)));
        }

        static string When(string? date) => date == null ? "" : date[2] == '-' ? "20" + date : date;
        var best = 0;
        for (var i = 1; i < runs.Count; i++)
        {
            if (runs[i].Old || (runs[i].Date == null && runs[i].Verdict == null)) continue;
            // The top of the section is the newest unless another run is dated later, as appended runs are. Of two
            // runs of one day the one that says how it ended counts.
            var later = string.CompareOrdinal(When(runs[i].Date), When(runs[best].Date));
            if ((runs[best].Date == null && runs[best].Verdict == null) || (runs[best].Date != null && (later > 0 || (later == 0 && runs[best].Verdict == null)))) best = i;
        }
        var said = runs[best].Verdict;
        // The verdict may stand under an undated sub-heading of the same run.
        for (var i = best + 1; said == null && i < runs.Count && !runs[i].Old && runs[i].Date == null; i++) said = runs[i].Verdict;
        return (runs[best].Date, said);
    }

    public static void Remove(Sqlite db, string project)
    {
        db.Rows("delete from fts where rowid in (select id from doc where project=?)", project);
        foreach (var table in new[] { "doc", "shipment", "audit", "pass" }) db.Rows($"delete from {table} where project=?", project);
    }

    private sealed record Doc(string Kind, string Tid, string Path, string Stamp, string Title, string Note);

    /// <summary>False: a file could not be read now; it keeps its old document, or none, and is tried again.</summary>
    public static bool Refresh(Sqlite db, Project project)
    {
        var wanted = new Dictionary<(string Kind, string Tid, string Path), Doc>();
        var shipments = new List<(string Tid, string Version, string Date)>();
        var versions = new Dictionary<long, string>();
        foreach (var r in db.Rows("select t.key, t.id, a.value from attr a join ticket t on t.key=a.ticket where t.project=? and a.name='shipments' and a.kind='ledger'", project.Key))
        {
            try
            {
                using var json = JsonDocument.Parse((string)r[2]!);
                if (json.RootElement.ValueKind != JsonValueKind.Array) continue;
                foreach (var s in json.RootElement.EnumerateArray())
                {
                    if (s.ValueKind != JsonValueKind.Object || !s.TryGetProperty("version", out var v) || v.ValueKind != JsonValueKind.String) continue;
                    var date = s.TryGetProperty("date", out var d) && d.ValueKind == JsonValueKind.String ? d.GetString()! : "";
                    shipments.Add((r[1]?.ToString() ?? "", v.GetString()!, date));
                    versions[(long)r[0]!] = versions.GetValueOrDefault((long)r[0]!, "shipped in") + " " + v.GetString();
                }
            }
            catch (JsonException) { }
        }

        var stems = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var named = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var r in db.Rows("select key, id, coalesce(title, name), status_note, file, file_sha, ledger from ticket where project=? and id is not null order by ledger='burned'", project.Key))
        {
            var tid = r[1]!.ToString()!;
            var path = (string)r[6]! != "burned" && r[4] is string f && !string.IsNullOrWhiteSpace(f) ? project.Full(f) : "";
            if (path.Length > 0)
            {
                named.Add(path);
                stems.TryAdd(Path.GetFileNameWithoutExtension(path), tid);
            }
            var title = r[2]?.ToString() ?? "";
            var note = (r[3]?.ToString() ?? "") + " " + versions.GetValueOrDefault((long)r[0]!, "");
            var stamp = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Reading + "\n" + title + "\n" + note + "\n" + r[5] + "\n" + path)))[..24];
            wanted.TryAdd(("t", tid, ""), new Doc("t", tid, path, stamp, title, note));
        }

        var ledgers = project.Ledgers.Select(l => project.Full(l.Relative)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var folders = ledgers.Select(l => Path.GetDirectoryName(l)!).Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(f => !string.Equals(f.TrimEnd('\\'), project.Root.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)).ToList();
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };
        var numbers = Numbers(db, project.Key);
        var copies = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        bool SourceCopy(DirectoryInfo dir, string top)
        {
            if (dir.FullName.Length <= top.Length) return false;
            if (copies.TryGetValue(dir.FullName, out var known)) return known;
            var one = new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = true };
            return copies[dir.FullName] = dir.Name == "node_modules" || SourceMarks.Any(m => dir.EnumerateFileSystemInfos(m, one).Any())
                || (dir.Parent is { } parent && SourceCopy(parent, top));
        }
        foreach (var folder in folders)
        {
            var info = new DirectoryInfo(folder);
            if (!info.Exists) continue;
            foreach (var file in info.EnumerateFiles("*", options))
            {
                if (named.Contains(file.FullName) || ledgers.Contains(file.FullName)) continue;
                string? owner = null;
                for (var dir = file.Directory; dir != null && dir.FullName.Length > folder.Length; dir = dir.Parent)
                {
                    if (stems.TryGetValue(dir.Name, out owner)) break;
                    if (TicketFile.Match(dir.Name) is { Success: true } hit) { owner = hit.Groups[1].Value; break; }
                }
                var stem = Path.GetFileNameWithoutExtension(file.Name);
                var kind = "a";
                var relative = Path.GetRelativePath(folder, file.FullName).Replace('\\', '/');
                // A folder kept under the number the ticket had before: PLAN/<n>_.. or PLAN/DONE/<n>.
                if (owner == null && relative.Split('/') is var parts && parts.Length > 1)
                {
                    var at = parts[0].Equals("DONE", StringComparison.OrdinalIgnoreCase) && parts.Length > 2 ? 1 : 0;
                    if (NumberedFolder.Match(parts[at]) is { Success: true } numbered) numbers.TryGetValue(int.Parse(numbered.Groups[1].Value), out owner);
                }
                if (owner == null)
                {
                    if (!file.Extension.Equals(".md", StringComparison.OrdinalIgnoreCase)) continue;
                    var shaped = TicketFile.Match(stem);
                    kind = "n";
                    if (shaped.Success) owner = shaped.Groups[1].Value;
                    else if (PlainFile.IsMatch(stem)) owner = stem;
                    // Any other document of a folder below the ledger; the ledger folder's own pages are not ticket text.
                    else if (relative.Contains('/') && !SourceCopy(file.Directory!, folder)) owner = relative[..^3];
                    else continue;
                }
                wanted.TryAdd((kind, owner, file.FullName), new Doc(kind, owner, file.FullName, Reading + ":" + file.Length + ":" + file.LastWriteTimeUtc.Ticks, stem, ""));
            }
        }

        var known = new Dictionary<(string, string, string), (long Id, string Stamp)>();
        foreach (var r in db.Rows("select id, kind, tid, path, stamp from doc where project=?", project.Key))
        {
            var kind = (string)r[1]!;
            known[(kind, (string)r[2]!, kind == "t" ? "" : (string)r[3]!)] = ((long)r[0]!, (string)r[4]!);
        }
        var fresh = wanted.Where(w => !known.TryGetValue(w.Key, out var old) || old.Stamp != w.Value.Stamp).ToList();
        var gone = known.Where(k => !wanted.ContainsKey(k.Key)).Select(k => k.Value.Id).ToList();

        Write(db, () =>
        {
            foreach (var id in gone) Delete(db, id);
            db.Rows("delete from shipment where project=?", project.Key);
            foreach (var s in shipments) db.Rows("insert into shipment values(?,?,?,?)", project.Key, s.Tid, s.Version, s.Date);
        });
        var whole = true;
        foreach (var chunk in fresh.Chunk(Batch))
        {
            var read = chunk.AsParallel().AsOrdered().Select(w => (w.Key, w.Value, Body: ReadText(w.Value))).ToList();
            Write(db, () =>
            {
                foreach (var (key, doc, body) in read)
                {
                    // Not read: no stamp is written, so it is read at a later look.
                    if (body == null)
                    {
                        whole = false;
                        continue;
                    }
                    if (known.TryGetValue(key, out var old)) Delete(db, old.Id);
                    db.Rows("insert into doc(project,tid,kind,path,stamp) values(?,?,?,?,?)", project.Key, doc.Tid, doc.Kind, doc.Path, doc.Stamp);
                    db.Rows("insert into fts(rowid,title,note,body) values(?,?,?,?)", db.LastId, Fold(doc.Title), Fold(doc.Note), Fold(body));
                    if (doc.Kind != "t") continue;
                    db.Rows("delete from audit where project=? and tid=?", project.Key, doc.Tid);
                    if (AuditSection(body) == null) continue;
                    var (date, verdict) = LastAudit(body);
                    db.Rows("insert into audit values(?,?,?,?)", project.Key, doc.Tid, date ?? "", verdict);
                }
            });
        }
        return whole;
    }

    /// <summary>The number of a folder to the ticket that had it: an old one-letter id first, else the present number.
    /// A number two tickets have names neither.</summary>
    private static Dictionary<int, string> Numbers(Sqlite db, string project)
    {
        var old = new Dictionary<int, HashSet<string>>();
        var present = new Dictionary<int, HashSet<string>>();
        foreach (var r in db.Rows("select a.id, a.kind, t.id from alias a join ticket t on t.key=a.ticket where a.project=? and t.id is not null and a.kind<>'spent'", project))
        {
            var id = (string)r[0]!;
            var into = (string)r[1]! == "former" && id.Length == 5 ? old : (string)r[1]! == "display" ? present : null;
            if (into == null || id.Length < 4 || !int.TryParse(id[^4..], out var number)) continue;
            if (!into.TryGetValue(number, out var tickets)) into[number] = tickets = new HashSet<string>(StringComparer.Ordinal);
            tickets.Add(r[2]!.ToString()!);
        }
        var result = present.Where(p => p.Value.Count == 1).ToDictionary(p => p.Key, p => p.Value.First());
        foreach (var (number, tickets) in old)
            if (tickets.Count == 1) result[number] = tickets.First();
            else result.Remove(number);
        return result;
    }

    private static string? ReadText(Doc doc)
    {
        if (doc.Path.Length == 0 || (doc.Kind != "t" && !TextTypes.Contains(Path.GetExtension(doc.Path)))) return "";
        try
        {
            // A ticket file is read whole, any other document by its start.
            var data = Portfolio.Read(doc.Path, doc.Kind == "t" ? int.MaxValue : MaxText);
            return data == null ? "" : Portfolio.Text(data);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private static void Delete(Sqlite db, long id)
    {
        db.Rows("delete from fts where rowid=?", id);
        db.Rows("delete from doc where id=?", id);
    }

    private static void Write(Sqlite db, Action action)
    {
        db.Rows("begin immediate");
        try
        {
            action();
            db.Rows("commit");
        }
        catch
        {
            db.Rows("rollback");
            throw;
        }
    }

    /// <summary>Pass records of runs.jsonl as events: only whole lines after the offset already read.</summary>
    public static void LoadPasses(Sqlite db)
    {
        var path = Path.Combine(Portfolio.Root(), "runs.jsonl");
        var info = new FileInfo(path);
        if (!info.Exists) return;
        var saved = db.Rows("select value from meta where key='passOffset'");
        var offset = saved.Count == 1 ? long.Parse((string)saved[0][0]!) : 0;
        if (info.Length == offset) return;
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var restart = stream.Length < offset;
        if (restart) offset = 0;
        stream.Position = offset;
        var data = new byte[stream.Length - offset];
        stream.ReadExactly(data);
        var whole = Array.LastIndexOf(data, (byte)'\n') + 1;
        if (whole == 0) return;
        Write(db, () =>
        {
            if (restart) db.Rows("delete from pass");
            foreach (var line in Encoding.UTF8.GetString(data, 0, whole).Split('\n'))
            {
                try
                {
                    using var json = JsonDocument.Parse(line.Trim().TrimStart('\uFEFF'));
                    var row = json.RootElement;
                    string Text(string name) => row.TryGetProperty(name, out var v) ? v.ValueKind == JsonValueKind.String ? v.GetString()! : v.GetRawText() : "";
                    var project = Text("repo");
                    var found = db.Rows("select t.id from alias a join ticket t on t.key=a.ticket where a.project=? and a.id=? limit 1", project, Text("id"));
                    if (found.Count == 0) continue;
                    db.Rows("insert into pass values(?,?,?,?,?,?,?,?)", project, found[0][0]!.ToString(),
                        Text("finishedAt"), Text("statusBefore"), Text("statusAfter"), Text("agent") + "/" + Text("model"), Text("outcome"), Text("minutes"));
                }
                catch (JsonException) { }
            }
            db.Rows("insert or replace into meta values('passOffset', ?)", (offset + whole).ToString());
        });
    }
}
