// Registry, project profiles and read-only file access.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

internal sealed record Ledger(string Kind, string Relative);

internal sealed record Project(string Key, string Root, string Prefix, Ledger[] Ledgers)
{
    public const string ProfileName = ".sza-profile.json";

    public string Full(string relative) => Path.GetFullPath(Path.Combine(Root, relative));
}

internal static class Portfolio
{
    public static string Root()
    {
        var value = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
        if (string.IsNullOrWhiteSpace(value))
            value = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sza", "portfolio");
        return Path.GetFullPath(value);
    }

    public static string StorePath() => Path.Combine(Root(), "tickets", "store.db");

    /// <summary>Every file of a project is opened so that no writer is ever held up. Null: no such file.</summary>
    public static byte[]? Read(string path, int max = int.MaxValue)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            // Of a file over the limit only its start is read.
            if (stream.Length > max)
            {
                var start = new byte[max];
                stream.ReadExactly(start);
                return start;
            }
            using var buffer = new MemoryStream();
            stream.CopyTo(buffer);
            return buffer.ToArray();
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    /// <summary>The text of a file: UTF-16 when its byte order mark says so, else UTF-8; the mark is dropped.</summary>
    public static string Text(byte[] data) => (data is [0xFF, 0xFE, ..] ? Encoding.Unicode.GetString(data)
        : data is [0xFE, 0xFF, ..] ? Encoding.BigEndianUnicode.GetString(data)
        : Encoding.UTF8.GetString(data)).TrimStart('\uFEFF');

    /// <summary>Whether the size and time of a file tell every later write apart from the content read at `looked` or after.
    /// The system clock moves in steps of up to 16 ms: a second write of the same size within one step changes neither, so
    /// what was written a moment ago is compared by its content at the next look (CANONR-1525).</summary>
    public static bool Settled(long time, DateTime looked) => looked.Ticks - time > 100 * TimeSpan.TicksPerMillisecond;

    public static List<Project> Projects()
    {
        var registry = Path.Combine(Root(), "repos.json");
        var bytes = Read(registry) ?? throw new InvalidOperationException("no project registry: " + registry);
        using var doc = Parse(bytes);
        var projects = new List<Project>();
        foreach (var repo in doc.RootElement.GetProperty("repos").EnumerateArray())
        {
            var key = Text(repo, "key");
            var path = Text(repo, "path");
            if (key != null && path != null) projects.Add(Describe(key, Path.GetFullPath(path), Text(repo, "prefix")));
        }
        // Folders with tickets and no ledger, which the registry does not list: tickets/extra.json, optional. A folder the
        // registry took in later keeps its registry key only: two keys would make each of its tickets a part of itself.
        if (Read(Path.Combine(Root(), "tickets", "extra.json")) is { } extra)
        {
            using var more = Parse(extra);
            foreach (var repo in more.RootElement.EnumerateArray())
                if (Text(repo, "key") is { } key && Text(repo, "path") is { } path && Directory.Exists(path)
                    && !projects.Any(p => string.Equals(Folder(p.Root), Folder(path), StringComparison.OrdinalIgnoreCase)))
                    projects.Add(Describe(key, Path.GetFullPath(path)));
        }
        return projects;
    }

    /// <summary>A file of the harness: of SZA_HARNESS_ROOT, or of the registered project that holds the harness.</summary>
    public static string HarnessFile(IEnumerable<Project> projects, string relative)
    {
        var roots = new[] { Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT") }.Concat(projects.Select(p => p.Full("tools/harness")));
        return roots.Where(r => !string.IsNullOrWhiteSpace(r)).Select(r => Path.GetFullPath(Path.Combine(r!, relative))).FirstOrDefault(File.Exists)
            ?? throw new InvalidOperationException($"no {relative} in SZA_HARNESS_ROOT or a registered project");
    }

    private static string Folder(string path) => Path.GetFullPath(path).TrimEnd('\\', '/');

    // The same defaults the harness uses (HARNESS-PROFILE rule 15): the ledger files follow the specs folder.
    // TASK-FLOW 0.104 section 79: without a profile the prefix is the one of the registry record.
    private static Project Describe(string key, string root, string? rowPrefix = null)
    {
        string specs = "PLAN", prefix = "";
        string? journal = null, archive = null, burned = null;
        var bytes = Read(Path.Combine(root, Project.ProfileName));
        if (bytes != null)
        {
            try
            {
                using var doc = Parse(bytes);
                if (doc.RootElement.TryGetProperty("paths", out var paths))
                {
                    specs = Text(paths, "specsDir")?.Replace('\\', '/').TrimEnd('/') ?? specs;
                    journal = Text(paths, "journal");
                    archive = Text(paths, "journalArchive");
                    burned = Text(paths, "burnedIds");
                }
                if (doc.RootElement.TryGetProperty("grammar", out var grammar))
                {
                    var match = Regex.Match(Text(grammar, "ticketIdPattern") ?? "", @"^\^?([A-Z][A-Z0-9]{5})-");
                    if (match.Success) prefix = match.Groups[1].Value;
                }
            }
            catch (JsonException e)
            {
                Console.Error.WriteLine($"{key}: the profile is not readable JSON, defaults used ({e.Message})");
            }
        }
        else if (rowPrefix != null && Regex.IsMatch(rowPrefix, "^[A-Z][A-Z0-9]{5}$")) prefix = rowPrefix;
        return new Project(key, root, prefix, new[]
        {
            new Ledger("active", journal ?? specs + "/spec-catalog.jsonl"),
            new Ledger("archive", archive ?? specs + "/spec-catalog-archive.jsonl"),
            new Ledger("burned", burned ?? specs + "/spec-catalog-burned-ids.jsonl"),
        });
    }

    private static JsonDocument Parse(byte[] bytes)
    {
        ReadOnlyMemory<byte> memory = bytes;
        if (bytes is [0xEF, 0xBB, 0xBF, ..]) memory = memory[3..];
        return JsonDocument.Parse(memory, new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
    }

    private static string? Text(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
}
