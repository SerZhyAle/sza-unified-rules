// What changed between two looks at a project, and the ticked plan steps of a ticket.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

internal sealed record TicketState(string? Status, string Row, string? FileSha, string Surfaces, int? Steps);

internal sealed record Change(long Seq, string Project, string Id, string[] Kinds, string? Status);

internal sealed class Steps
{
    // The two tick shapes of spec_catalog/plan-tick.ps1, as Get-TicketStepMarkCount reads them.
    private static readonly Regex Tick = new(@"^\*\*Status:\*\*\s*`\[x\]`|^\s*-\s*\[x\]\s*\*{0,2}Step\s+\d", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private readonly Dictionary<string, (long Size, long Time, int Done)> _files = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The spec file and the *.md files of its tactical folder. Null count: no surface at all.</summary>
    public (int? Done, string Stamp) Count(string specFile)
    {
        lock (_files)
        {
            var surfaces = new List<FileInfo>();
            var folder = new DirectoryInfo(specFile.EndsWith(".md", StringComparison.OrdinalIgnoreCase) ? specFile[..^3] : specFile);
            var stamp = new StringBuilder();
            try
            {
                if (folder.Exists) surfaces.AddRange(folder.EnumerateFiles("*.md"));
                foreach (var f in surfaces) stamp.Append(f.Name).Append(':').Append(f.Length).Append(':').Append(f.LastWriteTimeUtc.Ticks).Append(';');
                var spec = new FileInfo(specFile);
                if (spec.Exists) surfaces.Add(spec);
            }
            catch (IOException) { }
            if (surfaces.Count == 0) return (null, "");
            var done = 0;
            foreach (var file in surfaces) done += Done(file);
            return (done, stamp.ToString());
        }
    }

    private int Done(FileInfo file)
    {
        try
        {
            var looked = DateTime.UtcNow;
            var size = file.Length;
            var time = file.LastWriteTimeUtc.Ticks;
            if (_files.TryGetValue(file.FullName, out var known) && known.Size == size && known.Time == time) return known.Done;
            var data = Portfolio.Read(file.FullName);
            var done = 0;
            if (data != null)
            {
                using var reader = new StringReader(Encoding.UTF8.GetString(data).TrimStart('\uFEFF'));
                while (reader.ReadLine() is { } line)
                    if (Tick.IsMatch(line)) done++;
            }
            _files[file.FullName] = (size, Portfolio.Settled(time, looked) ? time : 0, done);
            return done;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return 0; }
    }

    public Dictionary<string, TicketState> Snapshot(Sqlite db, Project project)
    {
        var result = new Dictionary<string, TicketState>(StringComparer.Ordinal);
        foreach (var r in db.Rows("select ledger, id, status, file, file_sha, row from ticket where project=? and ledger<>'burned' and id is not null order by ledger, pos", project.Key))
        {
            var id = r[1]!.ToString()!;
            if (result.ContainsKey(id)) continue;
            int? steps = null;
            var surfaces = "";
            if ((string)r[0]! == "active" && r[3] is string file && !string.IsNullOrWhiteSpace(file)) (steps, surfaces) = Count(project.Full(file));
            var row = r[5] is byte[] bytes ? Convert.ToHexString(SHA256.HashData(bytes)) : "";
            result[id] = new TicketState(r[2]?.ToString(), row, r[4] as string, surfaces, steps);
        }
        return result;
    }

    public static IEnumerable<(string Id, string[] Kinds, string? Status)> Diff(Dictionary<string, TicketState> before, Dictionary<string, TicketState> after)
    {
        foreach (var (id, now) in after)
        {
            if (!before.TryGetValue(id, out var was))
            {
                yield return (id, new[] { "status", "steps", "content", "row" }, now.Status);
                continue;
            }
            var kinds = new List<string>(4);
            if (was.Status != now.Status) kinds.Add("status");
            if (was.Steps != now.Steps) kinds.Add("steps");
            if (was.FileSha != now.FileSha || was.Surfaces != now.Surfaces) kinds.Add("content");
            if (was.Row != now.Row) kinds.Add("row");
            if (kinds.Count > 0) yield return (id, kinds.ToArray(), now.Status);
        }
        foreach (var id in before.Keys.Where(k => !after.ContainsKey(k))) yield return (id, new[] { "row" }, null);
    }
}
