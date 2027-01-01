#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;

namespace PQShell.Modern.Workbench
{
    public enum TicketWorkbenchTabHostState
    {
        Docked = 0,
        TornOff = 1
    }

    public enum TicketWorkbenchUnsavedCloseChoice
    {
        Cancel = 0,
        SaveAndClose = 1,
        DiscardAndClose = 2
    }

    public sealed class TicketWorkbenchClosePromptRequest
    {
        public string TabKey { get; init; } = string.Empty;
        public string TicketTarget { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public bool HasConflict { get; init; }
        public bool HasStatusEditBlock { get; init; }
        public string Message { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
    }

    /// <summary>
    /// Abstraction for prompting before closing a tab with unsaved changes so the tab manager
    /// stays headless and testable.
    /// </summary>
    public interface ITicketWorkbenchClosePrompt
    {
        Task<TicketWorkbenchUnsavedCloseChoice> ConfirmUnsavedCloseAsync(
            TicketWorkbenchClosePromptRequest request,
            CancellationToken ct = default);
    }

    public sealed class TicketWorkbenchCloseResult
    {
        public bool Closed { get; init; }
        public bool RequiredPrompt { get; init; }
        public TicketWorkbenchUnsavedCloseChoice Choice { get; init; } = TicketWorkbenchUnsavedCloseChoice.Cancel;
        public TicketSaveResult? SaveResult { get; init; }
        public string Message { get; init; } = string.Empty;
    }

    public sealed class TicketWorkbenchOpenResult
    {
        public TicketWorkbenchTabEntry Entry { get; init; } = null!;
        public bool WasAlreadyOpen { get; init; }
        public bool WasTornOff { get; init; }
    }

    public sealed class TicketWorkbenchTabEventArgs : EventArgs
    {
        public TicketWorkbenchTabEventArgs(TicketWorkbenchTabEntry entry)
        {
            Entry = entry ?? throw new ArgumentNullException(nameof(entry));
        }

        public TicketWorkbenchTabEntry Entry { get; }
    }

    /// <summary>
    /// Non-color badge label paired with semantic <c>Sza.UiKit</c> palette roles (WCAG AA).
    /// </summary>
    public sealed class TicketWorkbenchStatusBadge
    {
        public string Label { get; init; } = "[UNKNOWN]";
        public string ToneRole { get; init; } = "TextPrimary";
        public string FillRole { get; init; } = "SurfaceSunken";
        public string ToneName { get; init; } = "Neutral";

        public static TicketWorkbenchStatusBadge FromStatus(string? status, bool isArchived)
        {
            if (isArchived)
            {
                return new TicketWorkbenchStatusBadge
                {
                    Label = "[ARCHIVED]",
                    ToneRole = "TextPrimary",
                    FillRole = "LockTint",
                    ToneName = "Neutral"
                };
            }

            string normalized = (status ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(normalized))
            {
                return new TicketWorkbenchStatusBadge
                {
                    Label = "[UNKNOWN]",
                    ToneRole = "TextMuted",
                    FillRole = "SurfaceSunken",
                    ToneName = "Neutral"
                };
            }

            string upper = normalized.ToUpperInvariant();
            switch (upper)
            {
                case "VERIFIED":
                case "IMPLEMENTED":
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = "[" + upper + "]",
                        ToneRole = "SuccessInk",
                        FillRole = "SuccessTint",
                        ToneName = "Ok"
                    };
                case "APPROVED":
                case "TACTICAL":
                case "IN PROGRESS":
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = "[" + upper + "]",
                        ToneRole = "InfoInk",
                        FillRole = "InfoTint",
                        ToneName = "Info"
                    };
                case "PARTIAL":
                case "BLOCKBYOTHERTASK":
                case "BLOCKNEEDUSERTEST":
                case "BLOCKQUESTIONS":
                case "BLOCKEXTERNAL":
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = upper.StartsWith("BLOCK", StringComparison.Ordinal)
                            ? "[BLOCKED - " + upper.Substring(5) + "]"
                            : "[" + upper + "]",
                        ToneRole = "WarningInk",
                        FillRole = "WarningTint",
                        ToneName = "Warning"
                    };
                case "BROKEN":
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = "[BROKEN]",
                        ToneRole = "DangerInk",
                        FillRole = "DangerTint",
                        ToneName = "Danger"
                    };
                case "ARCHIVED":
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = "[ARCHIVED]",
                        ToneRole = "TextPrimary",
                        FillRole = "LockTint",
                        ToneName = "Neutral"
                    };
                default:
                    return new TicketWorkbenchStatusBadge
                    {
                        Label = "[" + upper + "]",
                        ToneRole = "TextPrimary",
                        FillRole = "SurfaceSunken",
                        ToneName = "Neutral"
                    };
            }
        }
    }

    /// <summary>
    /// Non-locking resolver that locates a ticket specification file by <c>(repoKey, ticketId)</c>
    /// using <c>repos.json</c>/<c>registry.json</c>, <c>.sza-profile.json</c>, and
    /// <c>spec-catalog.jsonl</c> (including <c>formerIds</c>).
    /// </summary>
    public static class TicketWorkbenchSpecResolver
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: false);

        public static bool TryResolveSpecPath(
            string? portfolioRoot,
            string? repoKey,
            string? ticketId,
            out string specPath,
            out string repoRoot)
        {
            specPath = string.Empty;
            repoRoot = string.Empty;

            if (string.IsNullOrWhiteSpace(portfolioRoot) || string.IsNullOrWhiteSpace(repoKey) || string.IsNullOrWhiteSpace(ticketId))
            {
                return false;
            }

            string trimmedRoot = Path.GetFullPath(portfolioRoot);
            string trimmedRepo = repoKey.Trim();
            string trimmedId = ticketId.Trim();

            if (!TryFindRepoRoot(trimmedRoot, trimmedRepo, out repoRoot))
            {
                return false;
            }

            return TryResolveInRepoRoot(repoRoot, trimmedId, out specPath);
        }

        public static IReadOnlyList<(string Key, string Path, bool Enabled)> ReadRegisteredRepos(string? portfolioRoot)
        {
            var results = new List<(string Key, string Path, bool Enabled)>();
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return results;
            }

            string trimmedRoot;
            try
            {
                trimmedRoot = Path.GetFullPath(portfolioRoot);
            }
            catch
            {
                return results;
            }

            string[] candidates =
            {
                Path.Combine(trimmedRoot, "repos.json"),
                Path.Combine(trimmedRoot, "registry.json")
            };

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string file in candidates)
            {
                if (!File.Exists(file))
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(ReadSharedText(file));
                    JsonElement listElement = doc.RootElement;
                    if (listElement.ValueKind == JsonValueKind.Object)
                    {
                        if (listElement.TryGetProperty("repos", out JsonElement reposEl) && reposEl.ValueKind == JsonValueKind.Array)
                        {
                            listElement = reposEl;
                        }
                        else if (listElement.TryGetProperty("projects", out JsonElement projEl) && projEl.ValueKind == JsonValueKind.Array)
                        {
                            listElement = projEl;
                        }
                        else
                        {
                            continue;
                        }
                    }

                    if (listElement.ValueKind != JsonValueKind.Array)
                    {
                        continue;
                    }

                    foreach (JsonElement item in listElement.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string key = ReadStringProperty(item, "key");
                        if (string.IsNullOrEmpty(key))
                        {
                            key = ReadStringProperty(item, "name");
                        }
                        string path = ReadStringProperty(item, "path");
                        if (string.IsNullOrEmpty(path))
                        {
                            path = ReadStringProperty(item, "root");
                        }
                        if (string.IsNullOrWhiteSpace(key) || string.IsNullOrWhiteSpace(path))
                        {
                            continue;
                        }

                        bool enabled = true;
                        if (item.TryGetProperty("enabled", out JsonElement enEl)
                            && (enEl.ValueKind == JsonValueKind.True || enEl.ValueKind == JsonValueKind.False))
                        {
                            enabled = enEl.GetBoolean();
                        }

                        if (!seen.Add(key))
                        {
                            continue;
                        }

                        try
                        {
                            results.Add((key, Path.GetFullPath(path), enabled));
                        }
                        catch
                        {
                            // Skip malformed repository path.
                        }
                    }

                    if (results.Count > 0)
                    {
                        return results;
                    }
                }
                catch
                {
                    // Try next registry file candidate.
                }
            }

            return results;
        }

        public static bool TryResolveInRepoRoot(string? repoRoot, string? ticketId, out string specPath)
        {
            return TryResolveInRepoRoot(repoRoot, ticketId, out specPath, out _);
        }

        public static bool TryResolveInRepoRoot(string? repoRoot, string? ticketId, out string specPath, out string canonicalTicketId)
        {
            specPath = string.Empty;
            canonicalTicketId = string.Empty;
            if (string.IsNullOrWhiteSpace(repoRoot) || string.IsNullOrWhiteSpace(ticketId))
            {
                return false;
            }

            string trimmedRoot;
            try
            {
                trimmedRoot = Path.GetFullPath(repoRoot);
            }
            catch
            {
                return false;
            }

            string trimmedId = ticketId.Trim();
            (string specsDir, string archiveDir, string journalPath) = ReadProfilePaths(trimmedRoot);
            string resolvedJournal = ResolveUnderRepo(trimmedRoot, journalPath);

            if (File.Exists(resolvedJournal) && TryFindInLedger(trimmedRoot, resolvedJournal, trimmedId, out specPath, out canonicalTicketId))
            {
                return true;
            }

            if (TryFindByFileName(ResolveUnderRepo(trimmedRoot, specsDir), trimmedId, out specPath))
            {
                canonicalTicketId = trimmedId;
                return true;
            }

            if (TryFindByFileName(ResolveUnderRepo(trimmedRoot, archiveDir), trimmedId, out specPath))
            {
                canonicalTicketId = trimmedId;
                return true;
            }

            return false;
        }

        public static bool TryResolveAcrossPortfolio(
            string? portfolioRoot,
            string? rawTicketId,
            string? preferredRepoKey,
            string? workingDirectory,
            string? repositoryRoot,
            out string resolvedRepoKey,
            out string resolvedTicketId,
            out string specPath,
            out string repoRoot)
        {
            resolvedRepoKey = string.Empty;
            resolvedTicketId = string.Empty;
            specPath = string.Empty;
            repoRoot = string.Empty;

            if (string.IsNullOrWhiteSpace(rawTicketId))
            {
                return false;
            }

            string trimmed = rawTicketId.Trim();
            if (trimmed.IndexOfAny(new[] { '/', '\\', '*', '?', '\0' }) >= 0 || trimmed.Contains("..", StringComparison.Ordinal))
            {
                return false;
            }

            string explicitRepo = string.Empty;
            string bareId = trimmed;
            int colonIdx = trimmed.IndexOf(':');
            if (colonIdx >= 0)
            {
                if (trimmed.IndexOf(':', colonIdx + 1) >= 0)
                {
                    return false;
                }
                explicitRepo = trimmed.Substring(0, colonIdx).Trim();
                bareId = trimmed.Substring(colonIdx + 1).Trim();
                if (explicitRepo.Length == 0 || bareId.Length == 0)
                {
                    return false;
                }
            }

            IReadOnlyList<(string Key, string Path, bool Enabled)> registered = ReadRegisteredRepos(portfolioRoot);

            if (explicitRepo.Length > 0 && !string.IsNullOrWhiteSpace(portfolioRoot) && TryFindRepoRoot(Path.GetFullPath(portfolioRoot), explicitRepo, out repoRoot) && TryResolveInRepoRoot(repoRoot, bareId, out specPath, out string explicitCanonical))
            {
                resolvedRepoKey = MatchRegisteredRepoKey(registered, repoRoot, explicitRepo);
                resolvedTicketId = string.IsNullOrWhiteSpace(explicitCanonical) ? bareId : explicitCanonical;
                return true;
            }

            string preferred = (preferredRepoKey ?? string.Empty).Trim();
            if (preferred.Length > 0 && !string.IsNullOrWhiteSpace(portfolioRoot) && TryFindRepoRoot(Path.GetFullPath(portfolioRoot), preferred, out repoRoot) && TryResolveInRepoRoot(repoRoot, bareId, out specPath, out string prefCanonical))
            {
                resolvedRepoKey = MatchRegisteredRepoKey(registered, repoRoot, preferred);
                resolvedTicketId = string.IsNullOrWhiteSpace(prefCanonical) ? bareId : prefCanonical;
                return true;
            }

            var checkedRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string start in new[] { repositoryRoot ?? string.Empty, workingDirectory ?? string.Empty })
            {
                if (string.IsNullOrWhiteSpace(start))
                {
                    continue;
                }

                string? current;
                try
                {
                    current = Path.GetFullPath(start);
                }
                catch
                {
                    continue;
                }

                for (int depth = 0; depth <= 8 && !string.IsNullOrEmpty(current); depth++)
                {
                    if (!checkedRoots.Add(current))
                    {
                        break;
                    }

                    string? matchedKey = FindRegisteredKeyByPath(registered, current);
                    if (matchedKey != null && TryResolveInRepoRoot(current, bareId, out specPath, out string dirCanonical))
                    {
                        resolvedRepoKey = matchedKey;
                        resolvedTicketId = string.IsNullOrWhiteSpace(dirCanonical) ? bareId : dirCanonical;
                        repoRoot = current;
                        return true;
                    }

                    bool hasProfile = File.Exists(Path.Combine(current, ".sza-profile.json"));
                    bool hasPlanDir = Directory.Exists(Path.Combine(current, "PLAN"));
                    if ((hasProfile || hasPlanDir) && TryResolveInRepoRoot(current, bareId, out specPath, out string localCanonical))
                    {
                        resolvedRepoKey = matchedKey ?? Path.GetFileName(current.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
                        if (string.IsNullOrWhiteSpace(resolvedRepoKey))
                        {
                            resolvedRepoKey = "local";
                        }
                        resolvedTicketId = string.IsNullOrWhiteSpace(localCanonical) ? bareId : localCanonical;
                        repoRoot = current;
                        return true;
                    }

                    DirectoryInfo? parent = Directory.GetParent(current);
                    current = parent?.FullName;
                }
            }

            foreach (bool wantEnabled in new[] { true, false })
            {
                for (int i = 0; i < registered.Count; i++)
                {
                    (string key, string path, bool enabled) = registered[i];
                    if (enabled != wantEnabled || string.IsNullOrWhiteSpace(path))
                    {
                        continue;
                    }

                    if (TryResolveInRepoRoot(path, bareId, out specPath, out string regCanonical))
                    {
                        resolvedRepoKey = key;
                        resolvedTicketId = string.IsNullOrWhiteSpace(regCanonical) ? bareId : regCanonical;
                        repoRoot = path;
                        return true;
                    }
                }
            }

            return false;
        }

        private static string MatchRegisteredRepoKey(
            IReadOnlyList<(string Key, string Path, bool Enabled)> registered,
            string repoRoot,
            string fallbackKey)
        {
            return FindRegisteredKeyByPath(registered, repoRoot) ?? fallbackKey;
        }

        private static string? FindRegisteredKeyByPath(
            IReadOnlyList<(string Key, string Path, bool Enabled)> registered,
            string candidatePath)
        {
            string normalized = candidatePath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            for (int i = 0; i < registered.Count; i++)
            {
                string regPath = registered[i].Path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                if (string.Equals(regPath, normalized, StringComparison.OrdinalIgnoreCase))
                {
                    return registered[i].Key;
                }
            }
            return null;
        }

        private static bool TryFindRepoRoot(string portfolioRoot, string repoKey, out string repoRoot)
        {
            repoRoot = string.Empty;
            string[] candidates =
            {
                Path.Combine(portfolioRoot, "repos.json"),
                Path.Combine(portfolioRoot, "registry.json")
            };

            foreach (string file in candidates)
            {
                if (!File.Exists(file))
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(ReadSharedText(file));
                    if (TryExtractRepoPath(doc.RootElement, repoKey, out repoRoot))
                    {
                        return true;
                    }
                }
                catch
                {
                    // Try next registry file candidate.
                }
            }

            return false;
        }

        private static bool TryExtractRepoPath(JsonElement root, string repoKey, out string repoRoot)
        {
            repoRoot = string.Empty;
            JsonElement listElement = root;
            if (root.ValueKind == JsonValueKind.Object)
            {
                if (root.TryGetProperty("repos", out JsonElement reposEl) && reposEl.ValueKind == JsonValueKind.Array)
                {
                    listElement = reposEl;
                }
                else if (root.TryGetProperty("projects", out JsonElement projEl) && projEl.ValueKind == JsonValueKind.Array)
                {
                    listElement = projEl;
                }
                else
                {
                    return false;
                }
            }

            if (listElement.ValueKind != JsonValueKind.Array)
            {
                return false;
            }

            foreach (JsonElement item in listElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                string key = ReadStringProperty(item, "key");
                if (string.IsNullOrEmpty(key))
                {
                    key = ReadStringProperty(item, "name");
                }
                if (!string.Equals(key, repoKey, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                string path = ReadStringProperty(item, "path");
                if (string.IsNullOrEmpty(path))
                {
                    path = ReadStringProperty(item, "root");
                }
                if (!string.IsNullOrWhiteSpace(path))
                {
                    repoRoot = Path.GetFullPath(path);
                    return true;
                }
            }

            return false;
        }

        private static (string SpecsDir, string ArchiveDir, string JournalPath) ReadProfilePaths(string repoRoot)
        {
            string specsDir = "PLAN";
            string archiveDir = "PLAN/DONE";
            string journal = "PLAN/spec-catalog.jsonl";

            string profilePath = Path.Combine(repoRoot, ".sza-profile.json");
            if (!File.Exists(profilePath))
            {
                return (specsDir, archiveDir, journal);
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(profilePath));
                if (doc.RootElement.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    string sd = ReadStringProperty(pathsEl, "specsDir");
                    string ad = ReadStringProperty(pathsEl, "specArchiveDir");
                    string j = ReadStringProperty(pathsEl, "journal");
                    if (!string.IsNullOrWhiteSpace(sd)) specsDir = sd;
                    if (!string.IsNullOrWhiteSpace(ad)) archiveDir = ad;
                    if (!string.IsNullOrWhiteSpace(j)) journal = j;
                }
            }
            catch
            {
                // Keep canon default paths if profile is unreadable.
            }

            return (specsDir, archiveDir, journal);
        }

        private static bool TryFindInLedger(string repoRoot, string journalPath, string ticketId, out string specPath, out string canonicalTicketId)
        {
            specPath = string.Empty;
            canonicalTicketId = string.Empty;
            try
            {
                string content = PQShell.Modern.Data.TicketLedgerSource.ReadText(journalPath);
                string[] lines = content.Split('\n');
                for (int i = lines.Length - 1; i >= 0; i--)
                {
                    string line = lines[i].Trim();
                    if (line.Length == 0 || line[0] != '{')
                    {
                        continue;
                    }

                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        JsonElement row = doc.RootElement;
                        if (row.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string id = ReadStringProperty(row, "id");
                        bool matches = string.Equals(id, ticketId, StringComparison.OrdinalIgnoreCase);
                        if (!matches && row.TryGetProperty("formerIds", out JsonElement formerEl) && formerEl.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement f in formerEl.EnumerateArray())
                            {
                                if (f.ValueKind == JsonValueKind.String
                                    && string.Equals(f.GetString(), ticketId, StringComparison.OrdinalIgnoreCase))
                                {
                                    matches = true;
                                    break;
                                }
                            }
                        }

                        if (!matches)
                        {
                            continue;
                        }

                        string relFile = ReadStringProperty(row, "file");
                        if (!string.IsNullOrWhiteSpace(relFile))
                        {
                            string full = ResolveUnderRepo(repoRoot, relFile);
                            if (File.Exists(full))
                            {
                                specPath = full;
                                canonicalTicketId = string.IsNullOrWhiteSpace(id) ? ticketId : id;
                                return true;
                            }
                        }
                    }
                    catch
                    {
                        // Skip malformed ledger line.
                    }
                }
            }
            catch
            {
                // Fall back to directory filename search.
            }

            return false;
        }

        private static bool TryFindByFileName(string directory, string ticketId, out string specPath)
        {
            specPath = string.Empty;
            if (!Directory.Exists(directory))
            {
                return false;
            }

            try
            {
                string exact = Path.Combine(directory, ticketId + ".md");
                if (File.Exists(exact))
                {
                    specPath = Path.GetFullPath(exact);
                    return true;
                }

                string[] matches = PqFileEngineBridge.ListFiles(directory, ticketId + "_*.md", SearchOption.TopDirectoryOnly);
                if (matches.Length > 0)
                {
                    Array.Sort(matches, StringComparer.OrdinalIgnoreCase);
                    specPath = Path.GetFullPath(matches[0]);
                    return true;
                }
            }
            catch
            {
                // Directory unreadable.
            }

            return false;
        }

        private static string ResolveUnderRepo(string repoRoot, string path)
        {
            if (Path.IsPathRooted(path))
            {
                return Path.GetFullPath(path);
            }
            return Path.GetFullPath(Path.Combine(repoRoot, path.Replace('/', Path.DirectorySeparatorChar)));
        }

        private static string ReadStringProperty(JsonElement obj, string name)
        {
            if (!obj.TryGetProperty(name, out JsonElement el) || el.ValueKind != JsonValueKind.String)
            {
                return string.Empty;
            }
            return (el.GetString() ?? string.Empty).Trim();
        }

        private static string ReadSharedText(string path)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using StreamReader reader = new StreamReader(stream, Utf8NoBom, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }

    /// <summary>
    /// Represents one open ticket tab inside the reusable Ticket Workbench (or its torn-off floating window).
    /// Owns the <see cref="TicketEditorController"/> so unsaved edits, undo/redo history, find query,
    /// and conflict state transfer seamlessly between docked and torn-off hosts.
    /// </summary>
    public sealed class TicketWorkbenchTabEntry
    {
        public TicketWorkbenchTabEntry(string tabKey, string repoKey, string ticketId, string filePath, TicketEditorController editor)
        {
            TabKey = tabKey ?? throw new ArgumentNullException(nameof(tabKey));
            RepoKey = repoKey ?? string.Empty;
            TicketId = ticketId ?? string.Empty;
            FilePath = filePath ?? string.Empty;
            Editor = editor ?? throw new ArgumentNullException(nameof(editor));
            OpenedAtUtc = DateTimeOffset.UtcNow;
            LastFocusedAtUtc = OpenedAtUtc;

            Editor.StateChanged += (_, _) => Changed?.Invoke(this, EventArgs.Empty);
        }

        public event EventHandler? Changed;

        public string TabKey { get; }
        public string RepoKey { get; }
        public string TicketId { get; }
        public string FilePath { get; internal set; }
        public TicketEditorController Editor { get; }
        public TicketWorkbenchDocument? Document => Editor.Document;

        public TicketWorkbenchTabHostState HostState { get; internal set; } = TicketWorkbenchTabHostState.Docked;
        public PlacementRecord? TearOffBounds { get; internal set; }
        public DateTimeOffset OpenedAtUtc { get; }
        public DateTimeOffset LastFocusedAtUtc { get; internal set; }

        public bool IsDirty => Editor.IsDirty;
        public bool HasConflict => Editor.ActiveConflict != null;
        public bool HasStatusEditBlock => Editor.StatusEditCheck.StatusWasEdited;
        public bool IsArchived => Document?.Metadata.IsArchived ?? false;
        public bool IsReadOnly => Editor.IsReadOnly;

        public string BadgeText
        {
            get
            {
                if (HasConflict) return "[CONFLICT]";
                if (HasStatusEditBlock) return "[STATUS LOCK]";
                if (IsDirty) return "[MODIFIED]";
                if (IsArchived) return "[ARCHIVED]";
                return string.Empty;
            }
        }

        public string DisplayTitle
        {
            get
            {
                string id = string.IsNullOrWhiteSpace(TicketId) ? Path.GetFileNameWithoutExtension(FilePath) : TicketId;
                return string.IsNullOrWhiteSpace(RepoKey) ? id : RepoKey + ":" + id;
            }
        }

        public string AccessibleLabel
        {
            get
            {
                string badge = BadgeText;
                string title = Document?.Metadata.Title ?? string.Empty;
                string hostSuffix = HostState == TicketWorkbenchTabHostState.TornOff ? " (floating)" : string.Empty;
                return (badge.Length > 0 ? badge + " " : string.Empty)
                    + DisplayTitle
                    + (title.Length > 0 ? " - " + title : string.Empty)
                    + hostSuffix;
            }
        }

        internal void NotifyChanged() => Changed?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Tracks open ticket tabs keyed by <c>repo:id</c>, deduplicates repeated opens, enforces
    /// fail-closed dirty-close guards, preserves full editor state across Tear Off / Re-dock,
    /// and persists workbench layout preferences.
    /// </summary>
    public sealed class TicketWorkbenchTabManager
    {
        public const string EmptyStateMessage =
            "Double-click any ticket in Projects, Queue, Workers, Passes, or Dependency Graph to inspect it here.";

        public const string ArchivedReadOnlyBadge = "[ARCHIVED - READ ONLY]";

        private readonly List<TicketWorkbenchTabEntry> _tabs = new List<TicketWorkbenchTabEntry>();
        private readonly Dictionary<string, TicketWorkbenchTabEntry> _byKey =
            new Dictionary<string, TicketWorkbenchTabEntry>(StringComparer.OrdinalIgnoreCase);
        private readonly TicketFilePersistenceService _persistenceService;
        private readonly Action<WorkbenchPreferencesRecord>? _persistPreferences;
        private WorkbenchPreferencesRecord _preferences;

        public TicketWorkbenchTabManager(
            TicketFilePersistenceService? persistenceService = null,
            WorkbenchPreferencesRecord? initialPreferences = null,
            Action<WorkbenchPreferencesRecord>? persistPreferences = null)
        {
            _persistenceService = persistenceService ?? new TicketFilePersistenceService();
            _persistPreferences = persistPreferences;
            _preferences = ModernUiStateStore.NormalizeWorkbench(ClonePreferences(initialPreferences));
        }

        public event EventHandler? StateChanged;
        public event EventHandler<TicketWorkbenchTabEventArgs>? TabOpened;
        public event EventHandler<TicketWorkbenchTabEventArgs>? TabFocused;
        public event EventHandler<TicketWorkbenchTabEventArgs>? TabClosed;
        public event EventHandler<TicketWorkbenchTabEventArgs>? TabTornOff;
        public event EventHandler<TicketWorkbenchTabEventArgs>? TabRedocked;

        public TicketFilePersistenceService PersistenceService => _persistenceService;
        public IReadOnlyList<TicketWorkbenchTabEntry> Tabs => _tabs;
        public IReadOnlyList<TicketWorkbenchTabEntry> DockedTabs =>
            _tabs.Where(t => t.HostState == TicketWorkbenchTabHostState.Docked).ToArray();
        public IReadOnlyList<TicketWorkbenchTabEntry> TornOffTabs =>
            _tabs.Where(t => t.HostState == TicketWorkbenchTabHostState.TornOff).ToArray();

        public string? ActiveTabKey { get; private set; }
        public TicketWorkbenchTabEntry? ActiveTab => FindTab(ActiveTabKey);
        public bool HasOpenTabs => _tabs.Count > 0;
        public bool HasDockedTabs => _tabs.Any(t => t.HostState == TicketWorkbenchTabHostState.Docked);
        public bool HasUnsavedTabs => _tabs.Any(t => t.IsDirty);

        public WorkbenchPreferencesRecord Preferences => ClonePreferences(_preferences);
        public TicketWorkbenchViewMode DefaultViewMode => ParseViewMode(_preferences.DefaultViewMode);
        public bool TimelineVisible => _preferences.TimelineVisible;
        public int TimelineWidth => _preferences.TimelineWidth;
        public bool GalleryVisible => _preferences.GalleryVisible;
        public int GalleryHeight => _preferences.GalleryHeight;

        public static string NormalizeTabKey(string? repoKey, string? ticketId)
        {
            string repo = (repoKey ?? string.Empty).Trim().ToLowerInvariant();
            string id = (ticketId ?? string.Empty).Trim().ToUpperInvariant();
            if (string.IsNullOrEmpty(repo))
            {
                return id;
            }
            if (string.IsNullOrEmpty(id))
            {
                return repo;
            }
            return repo + ":" + id;
        }

        public static TicketWorkbenchViewMode ParseViewMode(string? raw)
        {
            if (string.Equals(raw, ModernUiStateStore.WorkbenchViewPreview, StringComparison.OrdinalIgnoreCase))
            {
                return TicketWorkbenchViewMode.Preview;
            }
            if (string.Equals(raw, ModernUiStateStore.WorkbenchViewEdit, StringComparison.OrdinalIgnoreCase))
            {
                return TicketWorkbenchViewMode.Edit;
            }
            return TicketWorkbenchViewMode.Split;
        }

        public static string FormatViewMode(TicketWorkbenchViewMode mode)
        {
            return mode switch
            {
                TicketWorkbenchViewMode.Preview => ModernUiStateStore.WorkbenchViewPreview,
                TicketWorkbenchViewMode.Edit => ModernUiStateStore.WorkbenchViewEdit,
                _ => ModernUiStateStore.WorkbenchViewSplit
            };
        }

        public TicketWorkbenchTabEntry? FindTab(string? tabKey)
        {
            if (string.IsNullOrWhiteSpace(tabKey))
            {
                return null;
            }
            return _byKey.TryGetValue(tabKey.Trim(), out TicketWorkbenchTabEntry? entry) ? entry : null;
        }

        public TicketWorkbenchOpenResult OpenOrFocus(TicketWorkbenchDocument document)
        {
            if (document == null)
            {
                throw new ArgumentNullException(nameof(document));
            }

            string repoKey = (document.Metadata.RepoKey ?? string.Empty).Trim();
            string ticketId = (document.Metadata.TicketId ?? string.Empty).Trim();
            string tabKey = ResolveTabKey(repoKey, ticketId, document.FilePath);

            if (_byKey.TryGetValue(tabKey, out TicketWorkbenchTabEntry? existing))
            {
                existing.LastFocusedAtUtc = DateTimeOffset.UtcNow;
                bool isTornOff = existing.HostState == TicketWorkbenchTabHostState.TornOff;
                if (!isTornOff)
                {
                    ActiveTabKey = existing.TabKey;
                }
                TabFocused?.Invoke(this, new TicketWorkbenchTabEventArgs(existing));
                StateChanged?.Invoke(this, EventArgs.Empty);
                return new TicketWorkbenchOpenResult
                {
                    Entry = existing,
                    WasAlreadyOpen = true,
                    WasTornOff = isTornOff
                };
            }

            var editor = new TicketEditorController();
            TicketWorkbenchViewMode initialMode = document.Metadata.IsReadOnly
                ? TicketWorkbenchViewMode.Preview
                : DefaultViewMode;
            editor.LoadDocument(document, initialMode);

            var entry = new TicketWorkbenchTabEntry(tabKey, repoKey, ticketId, document.FilePath, editor)
            {
                TearOffBounds = ResolveSavedTearOffBounds(tabKey)
            };
            entry.Changed += (_, _) => StateChanged?.Invoke(this, EventArgs.Empty);

            _tabs.Add(entry);
            _byKey[tabKey] = entry;
            ActiveTabKey = entry.TabKey;

            TabOpened?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            TabFocused?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            StateChanged?.Invoke(this, EventArgs.Empty);

            return new TicketWorkbenchOpenResult
            {
                Entry = entry,
                WasAlreadyOpen = false,
                WasTornOff = false
            };
        }

        public TicketWorkbenchOpenResult OpenOrFocusFromPath(
            string specFilePath,
            string? repoKey = null,
            string? repoRoot = null,
            string? ticketId = null,
            DateOnly? referenceDate = null)
        {
            if (string.IsNullOrWhiteSpace(specFilePath))
            {
                throw new ArgumentException("Spec file path is required.", nameof(specFilePath));
            }

            if (!string.IsNullOrWhiteSpace(repoKey) && !string.IsNullOrWhiteSpace(ticketId))
            {
                string key = NormalizeTabKey(repoKey, ticketId);
                if (_byKey.TryGetValue(key, out TicketWorkbenchTabEntry? existing))
                {
                    existing.LastFocusedAtUtc = DateTimeOffset.UtcNow;
                    bool isTornOff = existing.HostState == TicketWorkbenchTabHostState.TornOff;
                    if (!isTornOff)
                    {
                        ActiveTabKey = existing.TabKey;
                    }
                    TabFocused?.Invoke(this, new TicketWorkbenchTabEventArgs(existing));
                    StateChanged?.Invoke(this, EventArgs.Empty);
                    return new TicketWorkbenchOpenResult
                    {
                        Entry = existing,
                        WasAlreadyOpen = true,
                        WasTornOff = isTornOff
                    };
                }
            }

            TicketWorkbenchDocument doc = TicketWorkbenchDocumentReader.Load(specFilePath, repoKey, repoRoot, ticketId, referenceDate);
            return OpenOrFocus(doc);
        }

        public bool FocusTab(string tabKey)
        {
            TicketWorkbenchTabEntry? entry = FindTab(tabKey);
            if (entry == null)
            {
                return false;
            }

            entry.LastFocusedAtUtc = DateTimeOffset.UtcNow;
            if (entry.HostState == TicketWorkbenchTabHostState.Docked)
            {
                ActiveTabKey = entry.TabKey;
            }

            TabFocused?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool ReloadTab(string tabKey, string? updatedSpecPath = null, DateOnly? referenceDate = null)
        {
            TicketWorkbenchTabEntry? entry = FindTab(tabKey);
            if (entry == null)
            {
                return false;
            }

            string pathToLoad = string.IsNullOrWhiteSpace(updatedSpecPath) ? entry.FilePath : Path.GetFullPath(updatedSpecPath);
            if (!File.Exists(pathToLoad))
            {
                return false;
            }

            TicketWorkbenchDocument reloaded = TicketWorkbenchDocumentReader.Load(
                pathToLoad,
                entry.RepoKey,
                entry.Document?.RepoRoot,
                entry.TicketId,
                referenceDate);

            entry.FilePath = reloaded.FilePath;
            TicketWorkbenchViewMode mode = reloaded.Metadata.IsReadOnly
                ? TicketWorkbenchViewMode.Preview
                : entry.Editor.ViewMode;
            entry.Editor.LoadDocument(reloaded, mode);
            entry.NotifyChanged();
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public async Task<TicketWorkbenchCloseResult> CloseTabAsync(
            string tabKey,
            ITicketWorkbenchClosePrompt? prompt = null,
            CancellationToken ct = default)
        {
            TicketWorkbenchTabEntry? entry = FindTab(tabKey);
            if (entry == null)
            {
                return new TicketWorkbenchCloseResult
                {
                    Closed = false,
                    Message = "Tab is not open."
                };
            }

            if (!entry.IsDirty)
            {
                RemoveTab(entry);
                return new TicketWorkbenchCloseResult
                {
                    Closed = true,
                    RequiredPrompt = false,
                    Choice = TicketWorkbenchUnsavedCloseChoice.DiscardAndClose,
                    Message = "Closed " + entry.DisplayTitle + "."
                };
            }

            if (prompt == null)
            {
                return new TicketWorkbenchCloseResult
                {
                    Closed = false,
                    RequiredPrompt = true,
                    Choice = TicketWorkbenchUnsavedCloseChoice.Cancel,
                    Message = "Unsaved changes prevent closing " + entry.DisplayTitle + " without confirmation."
                };
            }

            var request = new TicketWorkbenchClosePromptRequest
            {
                TabKey = entry.TabKey,
                TicketTarget = entry.DisplayTitle,
                Title = entry.Document?.Metadata.Title ?? entry.DisplayTitle,
                HasConflict = entry.HasConflict,
                HasStatusEditBlock = entry.HasStatusEditBlock,
                Message = $"Save changes to {entry.DisplayTitle} before closing?",
                Detail = BuildClosePromptDetail(entry)
            };

            TicketWorkbenchUnsavedCloseChoice choice = await prompt.ConfirmUnsavedCloseAsync(request, ct).ConfigureAwait(false);
            if (choice == TicketWorkbenchUnsavedCloseChoice.Cancel)
            {
                return new TicketWorkbenchCloseResult
                {
                    Closed = false,
                    RequiredPrompt = true,
                    Choice = TicketWorkbenchUnsavedCloseChoice.Cancel,
                    Message = "Kept " + entry.DisplayTitle + " open."
                };
            }

            if (choice == TicketWorkbenchUnsavedCloseChoice.SaveAndClose)
            {
                TicketSaveResult saveResult = entry.Editor.Save(_persistenceService);
                if (!saveResult.Success)
                {
                    return new TicketWorkbenchCloseResult
                    {
                        Closed = false,
                        RequiredPrompt = true,
                        Choice = TicketWorkbenchUnsavedCloseChoice.SaveAndClose,
                        SaveResult = saveResult,
                        Message = saveResult.Message
                    };
                }

                RemoveTab(entry);
                return new TicketWorkbenchCloseResult
                {
                    Closed = true,
                    RequiredPrompt = true,
                    Choice = TicketWorkbenchUnsavedCloseChoice.SaveAndClose,
                    SaveResult = saveResult,
                    Message = "Saved and closed " + entry.DisplayTitle + "."
                };
            }

            RemoveTab(entry);
            return new TicketWorkbenchCloseResult
            {
                Closed = true,
                RequiredPrompt = true,
                Choice = TicketWorkbenchUnsavedCloseChoice.DiscardAndClose,
                Message = "Discarded changes and closed " + entry.DisplayTitle + "."
            };
        }

        public bool TearOffTab(string tabKey, PlacementRecord? initialBounds = null)
        {
            TicketWorkbenchTabEntry? entry = FindTab(tabKey);
            if (entry == null || entry.HostState == TicketWorkbenchTabHostState.TornOff)
            {
                return false;
            }

            int oldIndex = _tabs.IndexOf(entry);
            entry.HostState = TicketWorkbenchTabHostState.TornOff;
            PlacementRecord? bounds = ModernUiStateStore.NormalizeWorkbenchPlacement(initialBounds)
                ?? entry.TearOffBounds
                ?? ResolveSavedTearOffBounds(entry.TabKey);
            if (bounds != null)
            {
                entry.TearOffBounds = bounds;
            }

            if (string.Equals(ActiveTabKey, entry.TabKey, StringComparison.OrdinalIgnoreCase))
            {
                ActiveTabKey = SelectNearestDockedTabKey(oldIndex);
            }

            entry.NotifyChanged();
            TabTornOff?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool RedockTab(string tabKey, PlacementRecord? lastBounds = null)
        {
            TicketWorkbenchTabEntry? entry = FindTab(tabKey);
            if (entry == null || entry.HostState == TicketWorkbenchTabHostState.Docked)
            {
                return false;
            }

            PlacementRecord? normalizedBounds = ModernUiStateStore.NormalizeWorkbenchPlacement(lastBounds);
            if (normalizedBounds != null)
            {
                entry.TearOffBounds = normalizedBounds;
                RecordTearOffBounds(entry.TabKey, normalizedBounds);
            }

            entry.HostState = TicketWorkbenchTabHostState.Docked;
            entry.LastFocusedAtUtc = DateTimeOffset.UtcNow;
            ActiveTabKey = entry.TabKey;

            entry.NotifyChanged();
            TabRedocked?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            TabFocused?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public void SetDefaultViewMode(TicketWorkbenchViewMode mode)
        {
            string formatted = FormatViewMode(mode);
            if (string.Equals(_preferences.DefaultViewMode, formatted, StringComparison.Ordinal))
            {
                return;
            }
            _preferences.DefaultViewMode = formatted;
            PersistAndRaise();
        }

        public void SetTimelineVisible(bool visible)
        {
            if (_preferences.TimelineVisible == visible)
            {
                return;
            }
            _preferences.TimelineVisible = visible;
            PersistAndRaise();
        }

        public void SetTimelineWidth(int width)
        {
            int normalized = ModernUiStateStore.NormalizeWorkbenchTimelineWidth(width);
            if (_preferences.TimelineWidth == normalized)
            {
                return;
            }
            _preferences.TimelineWidth = normalized;
            PersistAndRaise();
        }

        public void SetGalleryVisible(bool visible)
        {
            if (_preferences.GalleryVisible == visible)
            {
                return;
            }
            _preferences.GalleryVisible = visible;
            PersistAndRaise();
        }

        public void SetGalleryHeight(int height)
        {
            int normalized = ModernUiStateStore.NormalizeWorkbenchGalleryHeight(height);
            if (_preferences.GalleryHeight == normalized)
            {
                return;
            }
            _preferences.GalleryHeight = normalized;
            PersistAndRaise();
        }

        public void RecordTearOffBounds(string tabKey, PlacementRecord? bounds)
        {
            PlacementRecord? normalized = ModernUiStateStore.NormalizeWorkbenchPlacement(bounds);
            if (normalized == null)
            {
                return;
            }

            _preferences.TearOffBounds = normalized;
            if (!string.IsNullOrWhiteSpace(tabKey))
            {
                _preferences.TicketTearOffBounds ??= new Dictionary<string, PlacementRecord>(StringComparer.OrdinalIgnoreCase);
                _preferences.TicketTearOffBounds[tabKey.Trim()] = normalized;
                TicketWorkbenchTabEntry? entry = FindTab(tabKey);
                if (entry != null)
                {
                    entry.TearOffBounds = normalized;
                }
            }
            PersistAndRaise();
        }

        public PlacementRecord? ResolveSavedTearOffBounds(string tabKey)
        {
            if (!string.IsNullOrWhiteSpace(tabKey)
                && _preferences.TicketTearOffBounds != null
                && _preferences.TicketTearOffBounds.TryGetValue(tabKey.Trim(), out PlacementRecord? perTab))
            {
                return ModernUiStateStore.NormalizeWorkbenchPlacement(perTab);
            }
            return ModernUiStateStore.NormalizeWorkbenchPlacement(_preferences.TearOffBounds);
        }

        public void ApplyPreferences(WorkbenchPreferencesRecord? preferences)
        {
            _preferences = ModernUiStateStore.NormalizeWorkbench(ClonePreferences(preferences));
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private void RemoveTab(TicketWorkbenchTabEntry entry)
        {
            int oldIndex = _tabs.IndexOf(entry);
            _tabs.Remove(entry);
            _byKey.Remove(entry.TabKey);

            if (string.Equals(ActiveTabKey, entry.TabKey, StringComparison.OrdinalIgnoreCase))
            {
                ActiveTabKey = SelectNearestDockedTabKey(oldIndex);
            }

            TabClosed?.Invoke(this, new TicketWorkbenchTabEventArgs(entry));
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private string? SelectNearestDockedTabKey(int removedIndex)
        {
            if (_tabs.Count == 0)
            {
                return null;
            }

            for (int i = Math.Min(removedIndex, _tabs.Count - 1); i >= 0; i--)
            {
                if (_tabs[i].HostState == TicketWorkbenchTabHostState.Docked)
                {
                    return _tabs[i].TabKey;
                }
            }

            for (int i = Math.Max(0, removedIndex); i < _tabs.Count; i++)
            {
                if (_tabs[i].HostState == TicketWorkbenchTabHostState.Docked)
                {
                    return _tabs[i].TabKey;
                }
            }

            return null;
        }

        private void PersistAndRaise()
        {
            _preferences = ModernUiStateStore.NormalizeWorkbench(_preferences);
            _persistPreferences?.Invoke(ClonePreferences(_preferences));
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private static string ResolveTabKey(string repoKey, string ticketId, string filePath)
        {
            if (!string.IsNullOrEmpty(ticketId))
            {
                return NormalizeTabKey(repoKey, ticketId);
            }
            return "file:" + Path.GetFullPath(filePath).ToLowerInvariant();
        }

        private static string BuildClosePromptDetail(TicketWorkbenchTabEntry entry)
        {
            var parts = new List<string>();
            if (entry.HasConflict)
            {
                parts.Add("Disk file changed externally while you were editing. Saving directly will be refused until the conflict is resolved.");
            }
            if (entry.HasStatusEditBlock)
            {
                parts.Add("Header **Status:** line was edited directly. Revert it or use the catalog Status action before saving.");
            }
            parts.Add("File: " + entry.FilePath);
            return string.Join(" ", parts);
        }

        private static WorkbenchPreferencesRecord ClonePreferences(WorkbenchPreferencesRecord? source)
        {
            if (source == null)
            {
                return new WorkbenchPreferencesRecord();
            }

            var copy = new WorkbenchPreferencesRecord
            {
                DefaultViewMode = source.DefaultViewMode,
                TimelineVisible = source.TimelineVisible,
                TimelineWidth = source.TimelineWidth,
                GalleryVisible = source.GalleryVisible,
                GalleryHeight = source.GalleryHeight,
                TearOffBounds = ClonePlacement(source.TearOffBounds),
                TicketTearOffBounds = new Dictionary<string, PlacementRecord>(StringComparer.OrdinalIgnoreCase)
            };

            if (source.TicketTearOffBounds != null)
            {
                foreach (KeyValuePair<string, PlacementRecord> pair in source.TicketTearOffBounds)
                {
                    PlacementRecord? cloned = ClonePlacement(pair.Value);
                    if (cloned != null && !string.IsNullOrWhiteSpace(pair.Key))
                    {
                        copy.TicketTearOffBounds[pair.Key.Trim()] = cloned;
                    }
                }
            }

            return copy;
        }

        private static PlacementRecord? ClonePlacement(PlacementRecord? p)
        {
            if (p == null)
            {
                return null;
            }
            return new PlacementRecord
            {
                Left = p.Left,
                Top = p.Top,
                Width = p.Width,
                Height = p.Height,
                Maximized = p.Maximized
            };
        }
    }
}
