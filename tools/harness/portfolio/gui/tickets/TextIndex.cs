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

    private static readonly HashSet<string> TextTypes = new(StringComparer.OrdinalIgnoreCase)
        { ".md", ".txt", ".log", ".json", ".jsonl", ".ps1", ".py", ".cs", ".kt", ".java", ".csv", ".xml", ".yml", ".yaml", ".html", ".go", ".vb", ".ts", ".js" };

    private static readonly Regex TicketFile = new(@"^([A-Z][A-Z0-9]{5}-\d{4}|SP-\d{4}|TASK-\d{4}|[SLET]\d{4})(?:[ _-].*)?$", RegexOptions.Compiled);
    private static readonly Regex PlainFile = new(@"^\d{2,3}_.+$", RegexOptions.Compiled);
    private static readonly Regex Date = new(@"\b(?:20)?\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?", RegexOptions.Compiled);
    private static readonly Regex Verdict = new(@"(?:Verdict|Outcome):\**[ \t]*\**([A-Za-z][A-Za-z ]{2,30}?)\**(?=[.,;|\r\n]|$)", RegexOptions.Compiled | RegexOptions.Multiline);

    public static string Fold(string text) => text.Replace('\u0451', '\u0435').Replace('\u0401', '\u0415');

    /// <summary>The "## Last Audit" section, or null.</summary>
    public static string? AuditSection(string body)
    {
        var at = body.LastIndexOf("\n## Last Audit", StringComparison.Ordinal);
        if (at < 0) return null;
        var end = body.IndexOf("\n## ", at + 4, StringComparison.Ordinal);
        return end < 0 ? body[at..] : body[at..end];
    }

    public static (string? Date, string? Verdict) LastAudit(string body)
    {
        if (AuditSection(body) is not { } section) return (null, null);
        var date = Date.Match(section);
        var verdict = Verdict.Matches(section).LastOrDefault();
        return (date.Success ? date.Value : null, verdict?.Groups[1].Value.Trim());
    }

    public static void Remove(Sqlite db, string project)
    {
        db.Rows("delete from fts where rowid in (select id from doc where project=?)", project);
        foreach (var table in new[] { "doc", "shipment", "audit", "pass" }) db.Rows($"delete from {table} where project=?", project);
    }

    private sealed record Doc(string Kind, string Tid, string Path, string Stamp, string Title, string Note);

    public static void Refresh(Sqlite db, Project project)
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
            var stamp = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(title + "\n" + note + "\n" + r[5] + "\n" + path)))[..24];
            wanted.TryAdd(("t", tid, ""), new Doc("t", tid, path, stamp, title, note));
        }

        var ledgers = project.Ledgers.Select(l => project.Full(l.Relative)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var folders = ledgers.Select(l => Path.GetDirectoryName(l)!).Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(f => !string.Equals(f.TrimEnd('\\'), project.Root.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)).ToList();
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };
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
                if (owner == null)
                {
                    if (!file.Extension.Equals(".md", StringComparison.OrdinalIgnoreCase)) continue;
                    var shaped = TicketFile.Match(stem);
                    if (!shaped.Success && !PlainFile.IsMatch(stem)) continue;
                    kind = "n";
                    owner = shaped.Success ? shaped.Groups[1].Value : stem;
                }
                wanted.TryAdd((kind, owner, file.FullName), new Doc(kind, owner, file.FullName, file.Length + ":" + file.LastWriteTimeUtc.Ticks, stem, ""));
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
        foreach (var chunk in fresh.Chunk(Batch))
        {
            var read = chunk.AsParallel().AsOrdered().Select(w => (w.Key, w.Value, Body: ReadText(w.Value))).ToList();
            Write(db, () =>
            {
                foreach (var (key, doc, body) in read)
                {
                    if (known.TryGetValue(key, out var old)) Delete(db, old.Id);
                    db.Rows("insert into doc(project,tid,kind,path,stamp) values(?,?,?,?,?)", project.Key, doc.Tid, doc.Kind, doc.Path, doc.Stamp);
                    db.Rows("insert into fts(rowid,title,note,body) values(?,?,?,?)", db.LastId, Fold(doc.Title), Fold(doc.Note), Fold(body));
                    if (doc.Kind != "t") continue;
                    db.Rows("delete from audit where project=? and tid=?", project.Key, doc.Tid);
                    var (date, verdict) = LastAudit(body);
                    if (date != null) db.Rows("insert into audit values(?,?,?,?)", project.Key, doc.Tid, date, verdict);
                }
            });
        }
    }

    private static string ReadText(Doc doc)
    {
        if (doc.Path.Length == 0 || (doc.Kind != "t" && !TextTypes.Contains(Path.GetExtension(doc.Path)))) return "";
        try
        {
            if (doc.Kind == "a" && new FileInfo(doc.Path).Length > MaxText) return "";
            var data = Portfolio.Read(doc.Path);
            return data == null ? "" : Encoding.UTF8.GetString(data).TrimStart('\uFEFF');
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; }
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
