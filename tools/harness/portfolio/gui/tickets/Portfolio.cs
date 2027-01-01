// Registry, project profiles and read-only file access.
using System;
using System.Collections.Generic;
using System.IO;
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
    public static byte[]? Read(string path)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var buffer = new MemoryStream();
            stream.CopyTo(buffer);
            return buffer.ToArray();
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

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
        // Folders with tickets and no ledger, which the registry does not list: tickets/extra.json, optional.
        if (Read(Path.Combine(Root(), "tickets", "extra.json")) is { } extra)
        {
            using var more = Parse(extra);
            foreach (var repo in more.RootElement.EnumerateArray())
                if (Text(repo, "key") is { } key && Text(repo, "path") is { } path && Directory.Exists(path))
                    projects.Add(Describe(key, Path.GetFullPath(path)));
        }
        return projects;
    }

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
