// Rebuilds every row from the columns and holds it against the file on disk.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal sealed record Difference(string Id, string What, string Path);

internal sealed class Comparison
{
    public required string Project { get; init; }
    public int Rows { get; set; }
    public int Files { get; set; }
    public int BodyLost { get; set; }
    /// <summary>The store lagged behind a file, so the project was read again before counting.</summary>
    public bool Reloaded { get; set; }
    public List<Difference> Differences { get; } = new();
}

internal static class Comparer
{
    public static Comparison Run(Sqlite db, Loader loader, Project project)
    {
        var result = Once(db, project);
        // A file that changed since it was loaded is read once more before it counts.
        if (result.Differences.Count > 0 && !loader.IsUnchanged(project))
        {
            // Only what changed is read first: reading every file of a large project takes seconds, and with robots
            // at work some file has nearly always changed. Everything is read only when a difference stays.
            loader.Load(project);
            if (loader.SiblingsDue) loader.LinkDueSiblings();
            result = Once(db, project);
            if (result.Differences.Count > 0)
            {
                loader.Load(project, force: true);
                loader.LinkSiblings();
                result = Once(db, project);
            }
            result.Reloaded = true;
        }
        return result;
    }

    private static Comparison Once(Sqlite db, Project project)
    {
        var result = new Comparison { Project = project.Key };
        if (db.Rows("select 1 from project where key=?", project.Key).Count == 0)
        {
            result.Differences.Add(new Difference("-", "project is not loaded", project.Root));
            return result;
        }
        foreach (var ledger in project.Ledgers) CompareLedger(db, project, ledger, result);
        CompareFiles(db, project, result);
        return result;
    }

    private static void CompareLedger(Sqlite db, Project project, Ledger ledger, Comparison result)
    {
        var disk = Portfolio.Read(project.Full(ledger.Relative)) ?? Array.Empty<byte>();
        var (file, rows) = Columns.Rebuild(db, project.Key, ledger.Kind);
        var lines = LedgerText.Split(disk).Lines;
        result.Rows += lines.Count;
        var before = result.Differences.Count;
        if (lines.Count != rows.Count) result.Differences.Add(new Difference("-", $"{lines.Count} rows in the file, {rows.Count} in the store", ledger.Relative));
        for (var i = 0; i < Math.Min(lines.Count, rows.Count); i++)
        {
            if (lines[i].Body.AsSpan().SequenceEqual(rows[i].Body)) continue;
            result.Differences.Add(new Difference(rows[i].Id ?? $"row {i + 1}", SameValue(lines[i].Body, rows[i].Body) ? "row differs in bytes" : "row differs in value", ledger.Relative));
        }
        if (before == result.Differences.Count && !SHA256.HashData(disk).AsSpan().SequenceEqual(SHA256.HashData(file)))
            result.Differences.Add(new Difference("-", "file hash differs", ledger.Relative));
    }

    private static bool SameValue(byte[] a, byte[] b)
    {
        try { return JsonNode.DeepEquals(JsonNode.Parse(a), JsonNode.Parse(b)); }
        catch (Exception e) when (e is System.Text.Json.JsonException or ArgumentException) { return false; }
    }

    private static void CompareFiles(Sqlite db, Project project, Comparison result)
    {
        var rows = db.Rows("select id, file, file_sha from ticket where project=? and ledger<>'burned' and file is not null", project.Key)
            .Where(r => r[1] is string f && !string.IsNullOrWhiteSpace(f)).ToList();
        var found = new Difference?[rows.Count];
        Parallel.For(0, rows.Count, i =>
        {
            var relative = (string)rows[i][1]!;
            byte[]? data;
            // A file another program holds closed cannot be compared now; it is not a difference.
            try { data = Portfolio.Read(project.Full(relative)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
            var disk = data == null ? null : Convert.ToHexString(SHA256.HashData(data));
            if (disk != rows[i][2] as string) found[i] = new Difference(rows[i][0]?.ToString() ?? "-", disk == null ? "ticket file is gone" : "ticket file hash differs", relative);
        });
        result.Files += rows.Count(r => r[2] != null);
        result.BodyLost += rows.Count(r => r[2] == null);
        result.Differences.AddRange(found.OfType<Difference>());
    }
}
