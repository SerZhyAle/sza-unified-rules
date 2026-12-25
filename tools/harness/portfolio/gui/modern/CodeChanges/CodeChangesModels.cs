#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.CodeChanges
{
    public enum RepoWorkingTreeState
    {
        Clean = 0,
        Dirty = 1,
        NotGit = 2,
        Unreadable = 3
    }

    public enum FileChangeKind
    {
        Modified = 0,
        Added = 1,
        Deleted = 2,
        Renamed = 3,
        Untracked = 4
    }

    public enum RepoScanScope
    {
        ActiveAndSelected = 0,
        AllOnDemand = 1
    }

    public sealed class ChangedFileEntry
    {
        private static readonly string[] GeneratedSuffixes =
        {
            ".min.js",
            ".min.css",
            ".js.map",
            ".css.map",
            ".map",
            ".g.cs",
            ".g.i.cs",
            ".designer.cs",
            ".pb.cs",
            ".pb.go"
        };

        private static readonly HashSet<string> GeneratedFileNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "package-lock.json",
            "yarn.lock",
            "pnpm-lock.yaml",
            "composer.lock",
            "cargo.lock",
            "poetry.lock"
        };

        private static readonly string[] GeneratedSegments =
        {
            "/obj/",
            "/bin/",
            "/dist/",
            "/node_modules/"
        };

        public string RelativePath { get; }
        public string? OriginalPath { get; }
        public FileChangeKind Kind { get; }
        public string Badge { get; }
        public bool IsStaged { get; }
        public bool IsUnstaged { get; }
        public long SizeBytes { get; }
        public bool IsBinary { get; }
        public bool IsGenerated { get; }
        public bool ExceedsSizeCap { get; }
        public char IndexCode { get; }
        public char WorkTreeCode { get; }

        public ChangedFileEntry(
            string relativePath,
            FileChangeKind kind,
            bool isStaged,
            bool isUnstaged,
            long sizeBytes = 0,
            bool isBinary = false,
            bool isGenerated = false,
            bool exceedsSizeCap = false,
            string? originalPath = null,
            char indexCode = ' ',
            char workTreeCode = ' ')
        {
            RelativePath = NormalizeRelativePath(relativePath);
            OriginalPath = string.IsNullOrWhiteSpace(originalPath) ? null : NormalizeRelativePath(originalPath);
            Kind = kind;
            Badge = BadgeFor(kind);
            IsStaged = isStaged;
            IsUnstaged = isUnstaged;
            SizeBytes = Math.Max(0, sizeBytes);
            IsBinary = isBinary;
            IsGenerated = isGenerated || IsLikelyGeneratedPath(RelativePath);
            ExceedsSizeCap = exceedsSizeCap;
            IndexCode = indexCode;
            WorkTreeCode = workTreeCode;
        }

        public static string BadgeFor(FileChangeKind kind)
        {
            return kind switch
            {
                FileChangeKind.Modified => "M",
                FileChangeKind.Added => "A",
                FileChangeKind.Deleted => "D",
                FileChangeKind.Renamed => "R",
                FileChangeKind.Untracked => "?",
                _ => "?"
            };
        }

        public static string KindLabel(FileChangeKind kind)
        {
            return kind switch
            {
                FileChangeKind.Modified => "Modified",
                FileChangeKind.Added => "Added",
                FileChangeKind.Deleted => "Deleted",
                FileChangeKind.Renamed => "Renamed",
                FileChangeKind.Untracked => "Untracked",
                _ => "Changed"
            };
        }

        public static bool IsLikelyGeneratedPath(string? relativePath)
        {
            if (string.IsNullOrWhiteSpace(relativePath))
            {
                return false;
            }

            string normalized = NormalizeRelativePath(relativePath);
            string padded = "/" + normalized + "/";
            for (int i = 0; i < GeneratedSegments.Length; i++)
            {
                if (padded.IndexOf(GeneratedSegments[i], StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return true;
                }
            }

            string fileName = Path.GetFileName(normalized);
            if (GeneratedFileNames.Contains(fileName))
            {
                return true;
            }

            if (normalized.IndexOf(".generated.", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return true;
            }

            for (int i = 0; i < GeneratedSuffixes.Length; i++)
            {
                if (normalized.EndsWith(GeneratedSuffixes[i], StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            return false;
        }

        internal static string NormalizeRelativePath(string? path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return string.Empty;
            }

            return path.Trim().Replace('\\', '/');
        }
    }

    public sealed class RepoChangeSummary
    {
        public string RepoKey { get; }
        public string RepoPath { get; }
        public RepoWorkingTreeState State { get; }
        public IReadOnlyList<ChangedFileEntry> Files { get; }
        public int TotalCount { get; }
        public int ModifiedCount { get; }
        public int AddedCount { get; }
        public int DeletedCount { get; }
        public int RenamedCount { get; }
        public int UntrackedCount { get; }
        public string StatusText { get; }
        public string ErrorDetail { get; }
        public DateTimeOffset ScannedAt { get; }
        public RepoScanScope LastScanScope { get; }
        public bool IsActiveOrSelected { get; }
        public bool TimedOut { get; }

        public RepoChangeSummary(
            string repoKey,
            string repoPath,
            RepoWorkingTreeState state,
            IReadOnlyList<ChangedFileEntry>? files,
            string statusText,
            string errorDetail,
            DateTimeOffset scannedAt,
            RepoScanScope lastScanScope,
            bool isActiveOrSelected,
            bool timedOut = false)
        {
            RepoKey = repoKey ?? string.Empty;
            RepoPath = repoPath ?? string.Empty;
            State = state;
            Files = files != null ? Array.AsReadOnly(files.ToArray()) : Array.Empty<ChangedFileEntry>();
            TotalCount = Files.Count;
            ModifiedCount = Files.Count(f => f.Kind == FileChangeKind.Modified);
            AddedCount = Files.Count(f => f.Kind == FileChangeKind.Added);
            DeletedCount = Files.Count(f => f.Kind == FileChangeKind.Deleted);
            RenamedCount = Files.Count(f => f.Kind == FileChangeKind.Renamed);
            UntrackedCount = Files.Count(f => f.Kind == FileChangeKind.Untracked);
            StatusText = statusText ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            ScannedAt = scannedAt;
            LastScanScope = lastScanScope;
            IsActiveOrSelected = isActiveOrSelected;
            TimedOut = timedOut;
        }

        public static RepoChangeSummary CreateClean(
            string repoKey,
            string repoPath,
            DateTimeOffset scannedAt,
            RepoScanScope scope = RepoScanScope.ActiveAndSelected,
            bool isActiveOrSelected = false)
        {
            return new RepoChangeSummary(
                repoKey,
                repoPath,
                RepoWorkingTreeState.Clean,
                Array.Empty<ChangedFileEntry>(),
                "Clean",
                string.Empty,
                scannedAt,
                scope,
                isActiveOrSelected,
                timedOut: false);
        }

        public static RepoChangeSummary CreateDirty(
            string repoKey,
            string repoPath,
            IReadOnlyList<ChangedFileEntry> files,
            DateTimeOffset scannedAt,
            RepoScanScope scope = RepoScanScope.ActiveAndSelected,
            bool isActiveOrSelected = false)
        {
            IReadOnlyList<ChangedFileEntry> list = files ?? Array.Empty<ChangedFileEntry>();
            if (list.Count == 0)
            {
                return CreateClean(repoKey, repoPath, scannedAt, scope, isActiveOrSelected);
            }

            string text = list.Count == 1
                ? "1 changed file"
                : string.Format(CultureInfo.InvariantCulture, "{0} changed files", list.Count);
            return new RepoChangeSummary(
                repoKey,
                repoPath,
                RepoWorkingTreeState.Dirty,
                list,
                text,
                string.Empty,
                scannedAt,
                scope,
                isActiveOrSelected,
                timedOut: false);
        }

        public static RepoChangeSummary CreateNotGit(
            string repoKey,
            string repoPath,
            DateTimeOffset scannedAt,
            RepoScanScope scope = RepoScanScope.ActiveAndSelected,
            bool isActiveOrSelected = false,
            string? detail = null)
        {
            return new RepoChangeSummary(
                repoKey,
                repoPath,
                RepoWorkingTreeState.NotGit,
                Array.Empty<ChangedFileEntry>(),
                "Not a git repository",
                detail ?? string.Empty,
                scannedAt,
                scope,
                isActiveOrSelected,
                timedOut: false);
        }

        public static RepoChangeSummary CreateUnreadable(
            string repoKey,
            string repoPath,
            string statusText,
            string errorDetail,
            DateTimeOffset scannedAt,
            RepoScanScope scope = RepoScanScope.ActiveAndSelected,
            bool isActiveOrSelected = false,
            bool timedOut = false)
        {
            string calmStatus = string.IsNullOrWhiteSpace(statusText) ? "Unreadable folder" : statusText.Trim();
            return new RepoChangeSummary(
                repoKey,
                repoPath,
                RepoWorkingTreeState.Unreadable,
                Array.Empty<ChangedFileEntry>(),
                calmStatus,
                errorDetail ?? string.Empty,
                scannedAt,
                scope,
                isActiveOrSelected,
                timedOut);
        }

        public RepoChangeSummary WithSelection(bool isActiveOrSelected)
        {
            if (IsActiveOrSelected == isActiveOrSelected)
            {
                return this;
            }

            return new RepoChangeSummary(
                RepoKey,
                RepoPath,
                State,
                Files,
                StatusText,
                ErrorDetail,
                ScannedAt,
                LastScanScope,
                isActiveOrSelected,
                TimedOut);
        }
    }

    public sealed class PassChangeContext
    {
        public string PassId { get; }
        public string RunId { get; }
        public string RepoKey { get; }
        public string TicketId { get; }
        public string FinishedAt { get; }
        public DateTimeOffset? FinishedAtUtc { get; }
        public string Agent { get; }
        public string Model { get; }
        public string Outcome { get; }
        public string StatusBefore { get; }
        public string StatusAfter { get; }
        public bool Moved { get; }
        public string StatusMoveSummary { get; }
        public string BannerSummary { get; }

        public PassChangeContext(
            string passId,
            string runId,
            string repoKey,
            string ticketId,
            string finishedAt,
            DateTimeOffset? finishedAtUtc,
            string agent,
            string model,
            string outcome,
            string statusBefore,
            string statusAfter,
            bool moved)
        {
            PassId = passId ?? string.Empty;
            RunId = runId ?? string.Empty;
            RepoKey = repoKey ?? string.Empty;
            TicketId = ticketId ?? string.Empty;
            FinishedAt = finishedAt ?? string.Empty;
            FinishedAtUtc = finishedAtUtc;
            Agent = agent ?? string.Empty;
            Model = model ?? string.Empty;
            Outcome = outcome ?? string.Empty;
            StatusBefore = statusBefore ?? string.Empty;
            StatusAfter = statusAfter ?? string.Empty;
            Moved = moved;
            StatusMoveSummary = BuildStatusMoveSummary(StatusBefore, StatusAfter);
            BannerSummary = BuildBannerSummary();
        }

        public static PassChangeContext FromPortfolioPass(PortfolioPassItem pass)
        {
            if (pass == null)
            {
                throw new ArgumentNullException(nameof(pass));
            }

            DateTimeOffset? parsedUtc = null;
            if (!string.IsNullOrWhiteSpace(pass.FinishedAt) &&
                DateTimeOffset.TryParse(
                    pass.FinishedAt,
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                    out DateTimeOffset dto))
            {
                parsedUtc = dto;
            }

            return new PassChangeContext(
                pass.Pass,
                pass.Run,
                pass.Repo,
                pass.Id,
                pass.FinishedAt,
                parsedUtc,
                pass.Agent,
                pass.Model,
                pass.Outcome,
                pass.StatusBefore,
                pass.StatusAfter,
                pass.Moved);
        }

        private static string BuildStatusMoveSummary(string before, string after)
        {
            bool hasBefore = !string.IsNullOrWhiteSpace(before);
            bool hasAfter = !string.IsNullOrWhiteSpace(after);
            if (hasBefore && hasAfter)
            {
                return string.Equals(before, after, StringComparison.Ordinal)
                    ? after
                    : $"{before} -> {after}";
            }

            if (hasAfter)
            {
                return after;
            }

            return hasBefore ? before : string.Empty;
        }

        private string BuildBannerSummary()
        {
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(RepoKey) && !string.IsNullOrWhiteSpace(TicketId))
            {
                parts.Add($"{RepoKey}:{TicketId}");
            }
            else if (!string.IsNullOrWhiteSpace(TicketId))
            {
                parts.Add(TicketId);
            }
            else if (!string.IsNullOrWhiteSpace(RepoKey))
            {
                parts.Add(RepoKey);
            }

            if (!string.IsNullOrWhiteSpace(StatusMoveSummary))
            {
                parts.Add(StatusMoveSummary);
            }

            if (!string.IsNullOrWhiteSpace(Outcome))
            {
                parts.Add(Outcome);
            }

            if (!string.IsNullOrWhiteSpace(FinishedAt))
            {
                parts.Add(FinishedAt);
            }

            if (!string.IsNullOrWhiteSpace(Agent) || !string.IsNullOrWhiteSpace(Model))
            {
                string actor = !string.IsNullOrWhiteSpace(Agent) && !string.IsNullOrWhiteSpace(Model)
                    ? $"{Agent}/{Model}"
                    : (!string.IsNullOrWhiteSpace(Agent) ? Agent : Model);
                parts.Add(actor);
            }

            return parts.Count == 0 ? "Pass context" : string.Join(" | ", parts);
        }
    }

    public sealed class FileDiffPayload
    {
        private static readonly Dictionary<string, string> ExtensionLanguageMap =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                [".cs"] = "cs",
                [".ps1"] = "ps1",
                [".psm1"] = "ps1",
                [".psd1"] = "ps1",
                [".py"] = "py",
                [".js"] = "js",
                [".mjs"] = "js",
                [".cjs"] = "js",
                [".ts"] = "ts",
                [".tsx"] = "ts",
                [".json"] = "json",
                [".vb"] = "vb",
                [".sh"] = "sh",
                [".bash"] = "sh",
                [".c"] = "cpp",
                [".cc"] = "cpp",
                [".cpp"] = "cpp",
                [".h"] = "cpp",
                [".hpp"] = "cpp",
                [".md"] = "md"
            };

        public string RepoKey { get; }
        public string RelativePath { get; }
        public FileChangeKind Kind { get; }
        public string UnifiedDiff { get; }
        public string LanguageHint { get; }
        public bool IgnoreWhitespace { get; }
        public bool IsBinary { get; }
        public bool IsGenerated { get; }
        public bool IsTruncated { get; }
        public long OriginalByteCount { get; }
        public int OriginalLineCount { get; }
        public int RenderedLineCount { get; }
        public string GuardNotice { get; }
        public string ErrorDetail { get; }
        public DateTimeOffset LoadedAt { get; }

        public FileDiffPayload(
            string repoKey,
            string relativePath,
            FileChangeKind kind,
            string unifiedDiff,
            string? languageHint = null,
            bool ignoreWhitespace = false,
            bool isBinary = false,
            bool isGenerated = false,
            bool isTruncated = false,
            long originalByteCount = 0,
            int originalLineCount = 0,
            int renderedLineCount = 0,
            string? guardNotice = null,
            string? errorDetail = null,
            DateTimeOffset? loadedAt = null)
        {
            RepoKey = repoKey ?? string.Empty;
            RelativePath = ChangedFileEntry.NormalizeRelativePath(relativePath);
            Kind = kind;
            UnifiedDiff = unifiedDiff ?? string.Empty;
            LanguageHint = languageHint ?? InferLanguageHint(RelativePath);
            IgnoreWhitespace = ignoreWhitespace;
            IsBinary = isBinary;
            IsGenerated = isGenerated || ChangedFileEntry.IsLikelyGeneratedPath(RelativePath);
            IsTruncated = isTruncated;
            OriginalByteCount = Math.Max(0, originalByteCount);
            OriginalLineCount = Math.Max(0, originalLineCount);
            RenderedLineCount = Math.Max(0, renderedLineCount);
            GuardNotice = guardNotice ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            LoadedAt = loadedAt ?? DateTimeOffset.UtcNow;
        }

        public static string InferLanguageHint(string? relativePath)
        {
            if (string.IsNullOrWhiteSpace(relativePath))
            {
                return string.Empty;
            }

            string ext = Path.GetExtension(ChangedFileEntry.NormalizeRelativePath(relativePath));
            if (string.IsNullOrEmpty(ext))
            {
                return string.Empty;
            }

            return ExtensionLanguageMap.TryGetValue(ext, out string? lang) ? lang : string.Empty;
        }
    }

    public sealed class CodeChangesSnapshot
    {
        public long Sequence { get; }
        public DateTimeOffset UpdatedAt { get; }
        public RepoScanScope LastScope { get; }
        public string? SelectedRepoKey { get; }
        public PassChangeContext? ActivePassContext { get; }
        public IReadOnlyList<RepoChangeSummary> Repositories { get; }
        public int DirtyRepoCount { get; }
        public int CleanRepoCount { get; }
        public int UnreadableRepoCount { get; }
        public int TotalChangedFileCount { get; }
        public string LastChangeReason { get; }

        public CodeChangesSnapshot(
            long sequence,
            DateTimeOffset updatedAt,
            RepoScanScope lastScope,
            string? selectedRepoKey,
            PassChangeContext? activePassContext,
            IReadOnlyList<RepoChangeSummary>? repositories,
            string lastChangeReason)
        {
            Sequence = sequence;
            UpdatedAt = updatedAt;
            LastScope = lastScope;
            SelectedRepoKey = string.IsNullOrWhiteSpace(selectedRepoKey) ? null : selectedRepoKey.Trim();
            ActivePassContext = activePassContext;
            Repositories = repositories != null ? Array.AsReadOnly(repositories.ToArray()) : Array.Empty<RepoChangeSummary>();
            DirtyRepoCount = Repositories.Count(r => r.State == RepoWorkingTreeState.Dirty);
            CleanRepoCount = Repositories.Count(r => r.State == RepoWorkingTreeState.Clean);
            UnreadableRepoCount = Repositories.Count(r => r.State == RepoWorkingTreeState.Unreadable || r.State == RepoWorkingTreeState.NotGit);
            TotalChangedFileCount = Repositories.Sum(r => r.TotalCount);
            LastChangeReason = lastChangeReason ?? string.Empty;
        }

        public static CodeChangesSnapshot CreateEmpty(DateTimeOffset updatedAt)
        {
            return new CodeChangesSnapshot(
                0,
                updatedAt,
                RepoScanScope.ActiveAndSelected,
                null,
                null,
                Array.Empty<RepoChangeSummary>(),
                "uninitialized");
        }
    }

    public sealed class CodeChangesSnapshotChangedEventArgs : EventArgs
    {
        public CodeChangesSnapshot Snapshot { get; }
        public string Reason { get; }

        public CodeChangesSnapshotChangedEventArgs(CodeChangesSnapshot snapshot, string reason)
        {
            Snapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
            Reason = reason ?? string.Empty;
        }
    }

    /// <summary>
    /// Strictly read-only in-process feed seam exposing per-repo working-tree change summaries,
    /// pass-scoped context, file filtering, and bounded file diff loading.
    /// </summary>
    public interface ICodeChangesFeed
    {
        CodeChangesSnapshot CurrentSnapshot { get; }
        IReadOnlyList<RepoChangeSummary> Repositories { get; }
        PassChangeContext? ActivePassContext { get; }

        RepoChangeSummary? GetRepoSummary(string repoKey);
        IReadOnlyList<ChangedFileEntry> GetFilteredFiles(
            string repoKey,
            string? pathFilter = null,
            FileChangeKind? kindFilter = null);
        Task<FileDiffPayload> LoadFileDiffAsync(
            string repoKey,
            string relativePath,
            bool ignoreWhitespace = false,
            CancellationToken ct = default);

        event EventHandler<CodeChangesSnapshotChangedEventArgs>? SnapshotChanged;
    }
}
