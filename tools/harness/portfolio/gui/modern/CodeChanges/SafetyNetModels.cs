#nullable enable
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Linq;

namespace PQShell.Modern.CodeChanges
{
    public enum FreshnessSeverity
    {
        Fresh = 0,
        Amber = 1,
        Red = 2,
        Unreadable = 3,
        NotConfigured = 4
    }

    public sealed class SafetyNetConfig
    {
        public const double DefaultMaxAgeDays = 2.0;
        public const int DefaultKeepDays = 7;

        private readonly HashSet<string> _noBackupSet;

        public string ConfigPath { get; }
        public string BackupDir { get; }
        public double MaxAgeDays { get; }
        public int KeepDays { get; }
        public IReadOnlyList<string> NoBackup { get; }
        public IReadOnlyDictionary<string, IReadOnlyList<string>> ForceInclude { get; }
        public IReadOnlyDictionary<string, string> ExtraRepos { get; }
        public string? ConfigError { get; }
        public bool BackupDirConfigured { get; }
        public bool BackupDirExists { get; }

        public SafetyNetConfig(
            string configPath,
            string backupDir,
            double maxAgeDays = DefaultMaxAgeDays,
            int keepDays = DefaultKeepDays,
            IReadOnlyList<string>? noBackup = null,
            IReadOnlyDictionary<string, IReadOnlyList<string>>? forceInclude = null,
            IReadOnlyDictionary<string, string>? extraRepos = null,
            string? configError = null,
            bool backupDirExists = false)
        {
            ConfigPath = configPath ?? string.Empty;
            BackupDir = (backupDir ?? string.Empty).Trim();
            MaxAgeDays = double.IsFinite(maxAgeDays) && maxAgeDays > 0 ? maxAgeDays : DefaultMaxAgeDays;
            KeepDays = keepDays > 0 ? keepDays : DefaultKeepDays;

            string[] noBackupCopy = noBackup != null
                ? noBackup.Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => s.Trim()).ToArray()
                : Array.Empty<string>();
            NoBackup = Array.AsReadOnly(noBackupCopy);
            _noBackupSet = new HashSet<string>(noBackupCopy, StringComparer.Ordinal);

            var forceCopy = new Dictionary<string, IReadOnlyList<string>>(StringComparer.Ordinal);
            if (forceInclude != null)
            {
                foreach (KeyValuePair<string, IReadOnlyList<string>> kv in forceInclude)
                {
                    if (string.IsNullOrWhiteSpace(kv.Key))
                    {
                        continue;
                    }

                    string[] vals = kv.Value != null
                        ? kv.Value.Where(v => !string.IsNullOrWhiteSpace(v)).Select(v => v.Trim()).ToArray()
                        : Array.Empty<string>();
                    forceCopy[kv.Key.Trim()] = Array.AsReadOnly(vals);
                }
            }
            ForceInclude = new ReadOnlyDictionary<string, IReadOnlyList<string>>(forceCopy);

            var extraCopy = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (extraRepos != null)
            {
                foreach (KeyValuePair<string, string> kv in extraRepos)
                {
                    if (!string.IsNullOrWhiteSpace(kv.Key) && !string.IsNullOrWhiteSpace(kv.Value))
                    {
                        extraCopy[kv.Key.Trim()] = kv.Value.Trim();
                    }
                }
            }
            ExtraRepos = new ReadOnlyDictionary<string, string>(extraCopy);

            ConfigError = string.IsNullOrWhiteSpace(configError) ? null : configError.Trim();
            BackupDirConfigured = BackupDir.Length > 0;
            BackupDirExists = BackupDirConfigured && backupDirExists;
        }

        public bool IsNoBackup(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return false;
            }

            return _noBackupSet.Contains(repoKey.Trim());
        }

        public IReadOnlyList<string> GetForceIncludeFor(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return Array.Empty<string>();
            }

            return ForceInclude.TryGetValue(repoKey.Trim(), out IReadOnlyList<string>? list)
                ? list
                : Array.Empty<string>();
        }
    }

    public sealed class SafetyNetRepoHealth
    {
        public string RepoKey { get; }
        public string RepoPath { get; }
        public bool IsExtraRepo { get; }
        public bool IsGitRepository { get; }
        public bool FolderExists { get; }
        public bool NoBackup { get; }
        public bool BackupConfigured { get; }

        public string? NewestSnapshotRef { get; }
        public DateTimeOffset? NewestSnapshotTime { get; }
        public DateTimeOffset? SeenCoveredTime { get; }
        public DateTimeOffset? EffectiveCoveredTime { get; }
        public TimeSpan? SnapshotAge { get; }
        public FreshnessSeverity SnapshotSeverity { get; }

        public string? NewestWholeBackupFile { get; }
        public string? NewestWholeBackupPath { get; }
        public DateTimeOffset? NewestWholeBackupTime { get; }
        public TimeSpan? WholeBackupAge { get; }
        public string? UnfinishedBackupFile { get; }
        public DateTimeOffset? UnfinishedBackupTime { get; }
        public bool HasNewerUnfinishedBackup { get; }
        public bool HasOlderUnfinishedBackup { get; }
        public FreshnessSeverity BackupSeverity { get; }

        public FreshnessSeverity Severity { get; }
        public string SeverityBadge { get; }
        public string WarningText { get; }
        public IReadOnlyList<string> Warnings { get; }
        public string ErrorDetail { get; }
        public DateTimeOffset CheckedAt { get; }

        public SafetyNetRepoHealth(
            string repoKey,
            string repoPath,
            bool isExtraRepo,
            bool isGitRepository,
            bool folderExists,
            bool noBackup,
            bool backupConfigured,
            string? newestSnapshotRef,
            DateTimeOffset? newestSnapshotTime,
            DateTimeOffset? seenCoveredTime,
            DateTimeOffset? effectiveCoveredTime,
            TimeSpan? snapshotAge,
            FreshnessSeverity snapshotSeverity,
            string? newestWholeBackupFile,
            string? newestWholeBackupPath,
            DateTimeOffset? newestWholeBackupTime,
            TimeSpan? wholeBackupAge,
            string? unfinishedBackupFile,
            DateTimeOffset? unfinishedBackupTime,
            bool hasNewerUnfinishedBackup,
            bool hasOlderUnfinishedBackup,
            FreshnessSeverity backupSeverity,
            FreshnessSeverity severity,
            IReadOnlyList<string>? warnings,
            string? errorDetail,
            DateTimeOffset checkedAt)
        {
            RepoKey = repoKey ?? string.Empty;
            RepoPath = repoPath ?? string.Empty;
            IsExtraRepo = isExtraRepo;
            IsGitRepository = isGitRepository;
            FolderExists = folderExists;
            NoBackup = noBackup;
            BackupConfigured = backupConfigured;

            NewestSnapshotRef = string.IsNullOrWhiteSpace(newestSnapshotRef) ? null : newestSnapshotRef.Trim();
            NewestSnapshotTime = newestSnapshotTime;
            SeenCoveredTime = seenCoveredTime;
            EffectiveCoveredTime = effectiveCoveredTime;
            SnapshotAge = snapshotAge;
            SnapshotSeverity = snapshotSeverity;

            NewestWholeBackupFile = string.IsNullOrWhiteSpace(newestWholeBackupFile) ? null : newestWholeBackupFile.Trim();
            NewestWholeBackupPath = string.IsNullOrWhiteSpace(newestWholeBackupPath) ? null : newestWholeBackupPath.Trim();
            NewestWholeBackupTime = newestWholeBackupTime;
            WholeBackupAge = wholeBackupAge;
            UnfinishedBackupFile = string.IsNullOrWhiteSpace(unfinishedBackupFile) ? null : unfinishedBackupFile.Trim();
            UnfinishedBackupTime = unfinishedBackupTime;
            HasNewerUnfinishedBackup = hasNewerUnfinishedBackup;
            HasOlderUnfinishedBackup = hasOlderUnfinishedBackup;
            BackupSeverity = backupSeverity;

            Severity = severity;
            SeverityBadge = BadgeFor(severity);
            string[] warningCopy = warnings != null
                ? warnings.Where(w => !string.IsNullOrWhiteSpace(w)).Select(w => w.Trim()).ToArray()
                : Array.Empty<string>();
            Warnings = Array.AsReadOnly(warningCopy);
            WarningText = warningCopy.Length == 0 ? string.Empty : string.Join("; ", warningCopy);
            ErrorDetail = errorDetail ?? string.Empty;
            CheckedAt = checkedAt;
        }

        public static string BadgeFor(FreshnessSeverity severity)
        {
            return severity switch
            {
                FreshnessSeverity.Fresh => "Fresh",
                FreshnessSeverity.Amber => "Warning",
                FreshnessSeverity.Red => "Overdue",
                FreshnessSeverity.Unreadable => "Unreadable",
                FreshnessSeverity.NotConfigured => "Not configured",
                _ => "Unreadable"
            };
        }

        public static string FormatAge(TimeSpan? age)
        {
            if (!age.HasValue)
            {
                return "none";
            }

            TimeSpan span = age.Value;
            if (span < TimeSpan.Zero)
            {
                span = TimeSpan.Zero;
            }

            if (span.TotalMinutes < 1.0)
            {
                return "just now";
            }

            if (span.TotalHours < 1.0)
            {
                return string.Format(CultureInfo.InvariantCulture, "{0}m ago", (int)Math.Round(span.TotalMinutes));
            }

            if (span.TotalDays < 1.0)
            {
                return string.Format(CultureInfo.InvariantCulture, "{0:0.#}h ago", span.TotalHours);
            }

            return string.Format(CultureInfo.InvariantCulture, "{0:0.0}d ago", span.TotalDays);
        }
    }

    public sealed class SafetyNetBoardSnapshot
    {
        public DateTimeOffset CheckedAt { get; }
        public SafetyNetConfig Config { get; }
        public IReadOnlyList<SafetyNetRepoHealth> Repositories { get; }
        public int FreshCount { get; }
        public int AmberCount { get; }
        public int RedCount { get; }
        public int UnreadableCount { get; }
        public int NotConfiguredCount { get; }
        public string GlobalWarning { get; }

        public SafetyNetBoardSnapshot(
            DateTimeOffset checkedAt,
            SafetyNetConfig config,
            IReadOnlyList<SafetyNetRepoHealth>? repositories,
            string? globalWarning = null)
        {
            CheckedAt = checkedAt;
            Config = config ?? throw new ArgumentNullException(nameof(config));
            Repositories = repositories != null
                ? Array.AsReadOnly(repositories.ToArray())
                : Array.Empty<SafetyNetRepoHealth>();
            FreshCount = Repositories.Count(r => r.Severity == FreshnessSeverity.Fresh);
            AmberCount = Repositories.Count(r => r.Severity == FreshnessSeverity.Amber);
            RedCount = Repositories.Count(r => r.Severity == FreshnessSeverity.Red);
            UnreadableCount = Repositories.Count(r => r.Severity == FreshnessSeverity.Unreadable);
            NotConfiguredCount = Repositories.Count(r => r.Severity == FreshnessSeverity.NotConfigured);
            GlobalWarning = globalWarning ?? string.Empty;
        }
    }

    public sealed class SnapshotEntry
    {
        public string RepoKey { get; }
        public string RefName { get; }
        public string ShortName { get; }
        public string Label { get; }
        public string CommitHash { get; }
        public string TreeHash { get; }
        public DateTimeOffset CreatedAt { get; }
        public TimeSpan Age { get; }
        public string DisplaySummary { get; }

        public SnapshotEntry(
            string repoKey,
            string refName,
            string shortName,
            string label,
            string commitHash,
            string treeHash,
            DateTimeOffset createdAt,
            TimeSpan age)
        {
            RepoKey = repoKey ?? string.Empty;
            RefName = refName ?? string.Empty;
            ShortName = shortName ?? string.Empty;
            Label = label ?? string.Empty;
            CommitHash = commitHash ?? string.Empty;
            TreeHash = treeHash ?? string.Empty;
            CreatedAt = createdAt;
            Age = age < TimeSpan.Zero ? TimeSpan.Zero : age;

            string stamp = CreatedAt.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
            string ageText = SafetyNetRepoHealth.FormatAge(Age);
            DisplaySummary = string.IsNullOrEmpty(Label)
                ? $"{stamp} ({ageText})"
                : $"{stamp} - {Label} ({ageText})";
        }
    }

    public sealed class TakeSnapshotResult
    {
        public string RepoKey { get; }
        public bool Succeeded { get; }
        public string State { get; }
        public string? SnapshotRef { get; }
        public int ExitCode { get; }
        public string Output { get; }
        public string ErrorDetail { get; }
        public SafetyNetRepoHealth? UpdatedHealth { get; }
        public DateTimeOffset CompletedAt { get; }

        public TakeSnapshotResult(
            string repoKey,
            bool succeeded,
            string state,
            string? snapshotRef,
            int exitCode,
            string output,
            string errorDetail,
            SafetyNetRepoHealth? updatedHealth,
            DateTimeOffset completedAt)
        {
            RepoKey = repoKey ?? string.Empty;
            Succeeded = succeeded;
            State = state ?? string.Empty;
            SnapshotRef = string.IsNullOrWhiteSpace(snapshotRef) ? null : snapshotRef.Trim();
            ExitCode = exitCode;
            Output = output ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            UpdatedHealth = updatedHealth;
            CompletedAt = completedAt;
        }
    }

    public sealed class SnapshotFileDiffResult
    {
        public string RepoKey { get; }
        public string SnapshotRef { get; }
        public string RelativePath { get; }
        public bool Succeeded { get; }
        public bool ExistsInSnapshot { get; }
        public bool ExistsOnDisk { get; }
        public bool IsBinary { get; }
        public bool IsTruncated { get; }
        public bool HasDifferences { get; }
        public string LanguageHint { get; }
        public string SnapshotText { get; }
        public string CurrentText { get; }
        public string UnifiedDiff { get; }
        public string GuardNotice { get; }
        public string ErrorDetail { get; }
        public long SnapshotByteCount { get; }
        public long CurrentByteCount { get; }
        public DateTimeOffset ComparedAt { get; }

        public SnapshotFileDiffResult(
            string repoKey,
            string snapshotRef,
            string relativePath,
            bool succeeded,
            bool existsInSnapshot,
            bool existsOnDisk,
            bool isBinary,
            bool isTruncated,
            bool hasDifferences,
            string languageHint,
            string snapshotText,
            string currentText,
            string unifiedDiff,
            string guardNotice,
            string errorDetail,
            long snapshotByteCount,
            long currentByteCount,
            DateTimeOffset comparedAt)
        {
            RepoKey = repoKey ?? string.Empty;
            SnapshotRef = snapshotRef ?? string.Empty;
            RelativePath = ChangedFileEntry.NormalizeRelativePath(relativePath);
            Succeeded = succeeded;
            ExistsInSnapshot = existsInSnapshot;
            ExistsOnDisk = existsOnDisk;
            IsBinary = isBinary;
            IsTruncated = isTruncated;
            HasDifferences = hasDifferences;
            LanguageHint = languageHint ?? string.Empty;
            SnapshotText = snapshotText ?? string.Empty;
            CurrentText = currentText ?? string.Empty;
            UnifiedDiff = unifiedDiff ?? string.Empty;
            GuardNotice = guardNotice ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            SnapshotByteCount = Math.Max(0, snapshotByteCount);
            CurrentByteCount = Math.Max(0, currentByteCount);
            ComparedAt = comparedAt;
        }
    }

    public sealed class SafeRestoreRequest
    {
        public string RepoKey { get; set; } = string.Empty;
        public string RepoPath { get; set; } = string.Empty;
        public string SnapshotRef { get; set; } = string.Empty;
        public string RelativePath { get; set; } = string.Empty;
        public string? DestinationPath { get; set; }
    }

    public sealed class SafeRestoreResult
    {
        public bool Succeeded { get; }
        public string RepoKey { get; }
        public string SnapshotRef { get; }
        public string RelativePath { get; }
        public string DestinationPath { get; }
        public long BytesWritten { get; }
        public string Message { get; }
        public string ErrorDetail { get; }
        public DateTimeOffset RestoredAt { get; }

        public SafeRestoreResult(
            bool succeeded,
            string repoKey,
            string snapshotRef,
            string relativePath,
            string destinationPath,
            long bytesWritten,
            string message,
            string errorDetail,
            DateTimeOffset restoredAt)
        {
            Succeeded = succeeded;
            RepoKey = repoKey ?? string.Empty;
            SnapshotRef = snapshotRef ?? string.Empty;
            RelativePath = ChangedFileEntry.NormalizeRelativePath(relativePath);
            DestinationPath = destinationPath ?? string.Empty;
            BytesWritten = Math.Max(0, bytesWritten);
            Message = message ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            RestoredAt = restoredAt;
        }
    }

    public sealed class GuardedCommitRequest
    {
        public string RepoKey { get; set; } = string.Empty;
        public string RepoPath { get; set; } = string.Empty;
        public string CommitMessage { get; set; } = string.Empty;
        public IReadOnlyList<string> RelativePaths { get; set; } = Array.Empty<string>();
        public bool ExplicitUserOptIn { get; set; }
    }

    public sealed class GuardedCommitResult
    {
        public bool Succeeded { get; }
        public string RepoKey { get; }
        public string RepoPath { get; }
        public string BranchName { get; }
        public string CommitHash { get; }
        public IReadOnlyList<string> CommittedPaths { get; }
        public int ExitCode { get; }
        public string Output { get; }
        public string ErrorDetail { get; }
        public DateTimeOffset CompletedAt { get; }

        public GuardedCommitResult(
            bool succeeded,
            string repoKey,
            string repoPath,
            string branchName,
            string commitHash,
            IReadOnlyList<string>? committedPaths,
            int exitCode,
            string output,
            string errorDetail,
            DateTimeOffset completedAt)
        {
            Succeeded = succeeded;
            RepoKey = repoKey ?? string.Empty;
            RepoPath = repoPath ?? string.Empty;
            BranchName = branchName ?? string.Empty;
            CommitHash = commitHash ?? string.Empty;
            CommittedPaths = committedPaths != null
                ? Array.AsReadOnly(committedPaths.ToArray())
                : Array.Empty<string>();
            ExitCode = exitCode;
            Output = output ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            CompletedAt = completedAt;
        }
    }
}
