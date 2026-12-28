#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.CodeChanges
{
    /// <summary>
    /// Snapshot delegation, read-only snapshot comparison, and strictly non-destructive copy-based
    /// recovery service. Leaves working tree, index, HEAD, and branches untouched; never runs
    /// destructive git operations.
    /// </summary>
    public sealed class SnapshotRestoreService
    {
        public const string SnapshotRefsRoot = "refs/backup/autosnap";
        public const string SnapshotRefPrefix = "refs/backup/autosnap/";
        public const int DefaultMaxDiffBytes = GitWorkingTreeScanner.DefaultMaxDiffBytes;
        public const int DefaultMaxDiffLines = GitWorkingTreeScanner.DefaultMaxDiffLines;
        public const int DefaultMaxRestoreBytes = 64 * 1024 * 1024;
        public static readonly TimeSpan DefaultGitTimeout = TimeSpan.FromSeconds(15);
        public static readonly TimeSpan DefaultScriptTimeout = TimeSpan.FromSeconds(300);

        private static readonly Regex AllowedRefSuffixRegex = new Regex(
            @"^[A-Za-z0-9._/\-]+$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex SnapshotStampRegex = new Regex(
            @"^(\d{8}-\d{6})(?:-(.+))?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex SnapshotOutputLineRegex = new Regex(
            @"^(?<key>\S+)\s+(?<state>created|unchanged|skipped|failed)\s+(?<secs>\d+(?:\.\d+)?)s(?:\s+(?<rest>.*))?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly SafetyNetHealthService _healthService;
        private readonly string? _snapshotScriptPathOverride;
        private readonly string _pwshExecutable;
        private readonly string _gitExecutable;
        private readonly Func<DateTimeOffset> _clock;
        private readonly Func<string, IReadOnlyList<string>, CancellationToken, Task<(int ExitCode, string StdOut, string StdErr)>> _scriptRunner;
        private readonly TimeSpan _gitTimeout;
        private readonly TimeSpan _scriptTimeout;

        private readonly object _singleFlightGate = new object();
        private readonly Dictionary<string, Task<TakeSnapshotResult>> _inFlightSnapshots =
            new Dictionary<string, Task<TakeSnapshotResult>>(StringComparer.OrdinalIgnoreCase);

        public event EventHandler<SafetyNetRepoHealth>? RepoHealthRefreshed;

        public SnapshotRestoreService(
            SafetyNetHealthService? healthService = null,
            string? snapshotScriptPath = null,
            string? pwshExecutable = null,
            string? gitExecutable = null,
            Func<DateTimeOffset>? clock = null,
            Func<string, IReadOnlyList<string>, CancellationToken, Task<(int ExitCode, string StdOut, string StdErr)>>? scriptRunner = null,
            TimeSpan? gitTimeout = null,
            TimeSpan? scriptTimeout = null)
        {
            _healthService = healthService ?? new SafetyNetHealthService(clock: clock, gitExecutable: gitExecutable);
            _snapshotScriptPathOverride = string.IsNullOrWhiteSpace(snapshotScriptPath)
                ? null
                : Path.GetFullPath(snapshotScriptPath);
            _pwshExecutable = string.IsNullOrWhiteSpace(pwshExecutable) ? "pwsh" : pwshExecutable.Trim();
            _gitExecutable = string.IsNullOrWhiteSpace(gitExecutable) ? "git" : gitExecutable.Trim();
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _gitTimeout = gitTimeout.HasValue && gitTimeout.Value > TimeSpan.Zero ? gitTimeout.Value : DefaultGitTimeout;
            _scriptTimeout = scriptTimeout.HasValue && scriptTimeout.Value > TimeSpan.Zero ? scriptTimeout.Value : DefaultScriptTimeout;
            _scriptRunner = scriptRunner ?? RunSnapshotScriptDefaultAsync;
        }

        public static bool ValidateSnapshotRef(string? snapshotRef, out string normalizedRef, out string error)
        {
            normalizedRef = string.Empty;
            error = string.Empty;

            if (string.IsNullOrWhiteSpace(snapshotRef))
            {
                error = "Snapshot ref is required.";
                return false;
            }

            string candidate = snapshotRef.Trim();
            if (!candidate.StartsWith(SnapshotRefPrefix, StringComparison.Ordinal))
            {
                error = $"Snapshot ref must start with '{SnapshotRefPrefix}'.";
                return false;
            }

            string suffix = candidate.Substring(SnapshotRefPrefix.Length);
            if (suffix.Length == 0)
            {
                error = "Snapshot ref suffix cannot be empty.";
                return false;
            }

            if (suffix.StartsWith("-", StringComparison.Ordinal) ||
                suffix.StartsWith("/", StringComparison.Ordinal) ||
                suffix.StartsWith(".", StringComparison.Ordinal) ||
                suffix.EndsWith("/", StringComparison.Ordinal) ||
                suffix.EndsWith(".", StringComparison.Ordinal) ||
                suffix.Contains("..", StringComparison.Ordinal) ||
                suffix.Contains("//", StringComparison.Ordinal) ||
                suffix.Contains(".lock", StringComparison.OrdinalIgnoreCase) ||
                suffix.Contains("@{", StringComparison.Ordinal) ||
                !AllowedRefSuffixRegex.IsMatch(suffix))
            {
                error = $"Snapshot ref '{candidate}' is not a valid autosnap ref.";
                return false;
            }

            normalizedRef = candidate;
            return true;
        }

        public static bool ValidateRelativePath(string? relativePath, out string normalizedPath, out string error)
        {
            normalizedPath = string.Empty;
            error = string.Empty;

            if (string.IsNullOrWhiteSpace(relativePath))
            {
                error = "Relative file path is required.";
                return false;
            }

            if (relativePath.IndexOf('\0') >= 0)
            {
                error = "Relative file path contains invalid characters.";
                return false;
            }

            string replaced = relativePath.Trim().Replace('\\', '/');
            if (Path.IsPathRooted(replaced) || replaced.StartsWith("/", StringComparison.Ordinal) ||
                (replaced.Length >= 2 && replaced[1] == ':'))
            {
                error = "File path must be relative to the repository folder.";
                return false;
            }

            string[] segments = replaced.Split('/');
            var cleanSegments = new List<string>(segments.Length);
            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i];
                if (seg.Length == 0)
                {
                    continue;
                }

                if (seg == ".." || seg == ".")
                {
                    error = "File path cannot contain '.' or '..' traversal segments.";
                    return false;
                }

                cleanSegments.Add(seg);
            }

            if (cleanSegments.Count == 0)
            {
                error = "Relative file path is required.";
                return false;
            }

            normalizedPath = string.Join("/", cleanSegments);
            return true;
        }

        public Task<TakeSnapshotResult> TakeSnapshotNowAsync(string repoKey, CancellationToken ct = default)
        {
            string key = (repoKey ?? string.Empty).Trim();
            if (key.Length == 0)
            {
                return Task.FromResult(new TakeSnapshotResult(
                    string.Empty,
                    succeeded: false,
                    state: "failed",
                    snapshotRef: null,
                    exitCode: -1,
                    output: string.Empty,
                    errorDetail: "Repository key is required.",
                    updatedHealth: null,
                    completedAt: _clock()));
            }

            lock (_singleFlightGate)
            {
                if (_inFlightSnapshots.TryGetValue(key, out Task<TakeSnapshotResult>? existing))
                {
                    return existing;
                }

                Task<TakeSnapshotResult> created = RunSingleFlightSnapshotAsync(key, ct);
                _inFlightSnapshots[key] = created;
                return created;
            }
        }

        public async Task<IReadOnlyList<SnapshotEntry>> ListSnapshotsAsync(
            string repoPath,
            string repoKey = "",
            int maxCount = 50,
            CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoPath) || !Directory.Exists(repoPath))
            {
                return Array.Empty<SnapshotEntry>();
            }

            int count = Math.Clamp(maxCount, 1, 500);
            var args = new[]
            {
                "for-each-ref",
                "--sort=-refname",
                $"--count={count}",
                "--format=%(committerdate:unix)%09%(objectname)%09%(tree)%09%(refname)",
                SnapshotRefsRoot
            };

            GitTextResult result = await RunGitTextAsync(repoPath, args, 256 * 1024, ct).ConfigureAwait(false);
            if (!result.Ok || string.IsNullOrWhiteSpace(result.StdOut))
            {
                return Array.Empty<SnapshotEntry>();
            }

            DateTimeOffset now = _clock();
            string normalized = result.StdOut.Replace("\r\n", "\n").Replace('\r', '\n');
            string[] lines = normalized.Split('\n', StringSplitOptions.RemoveEmptyEntries);
            var entries = new List<SnapshotEntry>(lines.Length);

            for (int i = 0; i < lines.Length; i++)
            {
                string[] cols = lines[i].Split('\t');
                if (cols.Length < 4)
                {
                    continue;
                }

                if (!long.TryParse(cols[0].Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long unixSeconds))
                {
                    continue;
                }

                string commitHash = cols[1].Trim();
                string treeHash = cols[2].Trim();
                string refName = cols[3].Trim();
                if (!refName.StartsWith(SnapshotRefPrefix, StringComparison.Ordinal))
                {
                    continue;
                }

                string shortName = refName.Substring(SnapshotRefPrefix.Length);
                string label = string.Empty;
                Match m = SnapshotStampRegex.Match(shortName);
                if (m.Success && m.Groups[2].Success)
                {
                    label = m.Groups[2].Value;
                }

                DateTimeOffset createdAt = DateTimeOffset.FromUnixTimeSeconds(unixSeconds).ToLocalTime();
                entries.Add(new SnapshotEntry(
                    repoKey,
                    refName,
                    shortName,
                    label,
                    commitHash,
                    treeHash,
                    createdAt,
                    now - createdAt));
            }

            return entries;
        }

        public async Task<IReadOnlyList<string>> ListSnapshotFilesAsync(
            string repoPath,
            string snapshotRef,
            CancellationToken ct = default)
        {
            if (!ValidateSnapshotRef(snapshotRef, out string normalizedRef, out string refErr))
            {
                throw new ArgumentException(refErr, nameof(snapshotRef));
            }

            if (string.IsNullOrWhiteSpace(repoPath) || !Directory.Exists(repoPath))
            {
                return Array.Empty<string>();
            }

            GitTextResult result = await RunGitTextAsync(
                repoPath,
                new[] { "-c", "core.quotepath=false", "ls-tree", "-r", "--name-only", normalizedRef },
                4 * 1024 * 1024,
                ct).ConfigureAwait(false);

            if (!result.Ok || string.IsNullOrWhiteSpace(result.StdOut))
            {
                return Array.Empty<string>();
            }

            string normalized = result.StdOut.Replace("\r\n", "\n").Replace('\r', '\n');
            return normalized
                .Split('\n', StringSplitOptions.RemoveEmptyEntries)
                .Select(ChangedFileEntry.NormalizeRelativePath)
                .Where(s => s.Length > 0)
                .ToArray();
        }

        public Task<SnapshotFileDiffResult> CompareFileWithSnapshotAsync(
            string repoPath,
            string snapshotRef,
            string relativePath,
            bool ignoreWhitespace = false,
            CancellationToken ct = default)
        {
            return CompareFileWithSnapshotAsync(
                string.Empty,
                repoPath,
                snapshotRef,
                relativePath,
                ignoreWhitespace,
                ct);
        }

        public async Task<SnapshotFileDiffResult> CompareFileWithSnapshotAsync(
            string repoKey,
            string repoPath,
            string snapshotRef,
            string relativePath,
            bool ignoreWhitespace = false,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            string cleanRel = ChangedFileEntry.NormalizeRelativePath(relativePath);
            string langHint = FileDiffPayload.InferLanguageHint(cleanRel);

            if (!ValidateSnapshotRef(snapshotRef, out string normalizedRef, out string refErr))
            {
                return new SnapshotFileDiffResult(
                    repoKey, snapshotRef ?? string.Empty, cleanRel,
                    succeeded: false, existsInSnapshot: false, existsOnDisk: false,
                    isBinary: false, isTruncated: false, hasDifferences: false,
                    langHint, string.Empty, string.Empty, string.Empty,
                    "Snapshot reference was refused.", refErr, 0, 0, now);
            }

            if (!ValidateRelativePath(relativePath, out string validatedRel, out string pathErr) ||
                !GitWorkingTreeScanner.TryResolveContainedPath(repoPath, validatedRel, out string currentFullPath))
            {
                string detail = string.IsNullOrEmpty(pathErr) ? "Path escapes repository folder." : pathErr;
                return new SnapshotFileDiffResult(
                    repoKey, normalizedRef, cleanRel,
                    succeeded: false, existsInSnapshot: false, existsOnDisk: false,
                    isBinary: false, isTruncated: false, hasDifferences: false,
                    langHint, string.Empty, string.Empty, string.Empty,
                    "File path was refused.", detail, 0, 0, now);
            }

            GitBytesResult snapResult = await ReadSnapshotBlobBytesAsync(
                repoPath,
                normalizedRef,
                validatedRel,
                DefaultMaxDiffBytes + 65536,
                ct).ConfigureAwait(false);

            bool existsInSnapshot = snapResult.Ok;
            bool snapCapped = snapResult.OutputCapped;
            if (!snapResult.Ok && snapResult.TimedOut)
            {
                return new SnapshotFileDiffResult(
                    repoKey, normalizedRef, validatedRel,
                    succeeded: false, existsInSnapshot: false, existsOnDisk: File.Exists(currentFullPath),
                    isBinary: false, isTruncated: true, hasDifferences: false,
                    langHint, string.Empty, string.Empty, string.Empty,
                    "Reading snapshot file timed out.", snapResult.Error, 0, 0, now);
            }

            bool existsOnDisk = File.Exists(currentFullPath);
            if (!existsInSnapshot && !existsOnDisk)
            {
                return new SnapshotFileDiffResult(
                    repoKey, normalizedRef, validatedRel,
                    succeeded: false, existsInSnapshot: false, existsOnDisk: false,
                    isBinary: false, isTruncated: false, hasDifferences: false,
                    langHint, string.Empty, string.Empty, string.Empty,
                    "File was not found in the snapshot or on disk.", snapResult.Error, 0, 0, now);
            }

            byte[] currentBytes = Array.Empty<byte>();
            long currentTotalSize = 0;
            bool currentCapped = false;
            if (existsOnDisk)
            {
                (currentBytes, currentTotalSize, currentCapped) = ReadSharedFilePrefix(currentFullPath, DefaultMaxDiffBytes + 65536);
            }

            byte[] snapBytes = existsInSnapshot ? snapResult.Bytes : Array.Empty<byte>();
            long snapTotalSize = snapBytes.Length;

            bool snapBinary = snapBytes.Length > 0 && GitWorkingTreeScanner.ContainsNulByte(
                snapBytes.AsSpan(0, Math.Min(snapBytes.Length, GitWorkingTreeScanner.DefaultBinaryProbeBytes)));
            bool currBinary = currentBytes.Length > 0 && GitWorkingTreeScanner.ContainsNulByte(
                currentBytes.AsSpan(0, Math.Min(currentBytes.Length, GitWorkingTreeScanner.DefaultBinaryProbeBytes)));

            if (snapBinary || currBinary)
            {
                bool differs = !existsInSnapshot || !existsOnDisk || snapCapped != currentCapped || !snapBytes.AsSpan().SequenceEqual(currentBytes);
                return new SnapshotFileDiffResult(
                    repoKey, normalizedRef, validatedRel,
                    succeeded: true, existsInSnapshot, existsOnDisk,
                    isBinary: true, isTruncated: snapCapped || currentCapped, hasDifferences: differs,
                    langHint, string.Empty, string.Empty, string.Empty,
                    "Binary file detected - text diff preview skipped.", string.Empty,
                    snapTotalSize, currentTotalSize, now);
            }

            string snapText = existsInSnapshot ? DecodeUtf8NoBom(snapBytes) : string.Empty;
            string currentText = existsOnDisk ? DecodeUtf8NoBom(currentBytes) : string.Empty;

            (IReadOnlyList<UnifiedDiffLine> unifiedLines, _, _) = CodeDiffParser.BuildFromTexts(
                snapText,
                currentText,
                oldLabel: $"snapshot:{validatedRel}",
                newLabel: $"current:{validatedRel}",
                languageHint: langHint,
                ignoreWhitespace: ignoreWhitespace);

            bool hasDiff = !existsInSnapshot || !existsOnDisk || unifiedLines.Any(l =>
                l.Kind == DiffLineKind.Added || l.Kind == DiffLineKind.Removed);

            var sb = new StringBuilder();
            for (int i = 0; i < unifiedLines.Count; i++)
            {
                UnifiedDiffLine line = unifiedLines[i];
                if (i > 0)
                {
                    sb.Append('\n');
                }

                if (line.Kind == DiffLineKind.Added)
                {
                    sb.Append('+').Append(line.Text);
                }
                else if (line.Kind == DiffLineKind.Removed)
                {
                    sb.Append('-').Append(line.Text);
                }
                else if (line.Kind == DiffLineKind.Context)
                {
                    sb.Append(' ').Append(line.Text);
                }
                else
                {
                    sb.Append(line.Text);
                }
            }

            (string cappedDiff, bool cappedByHelper, _, _, string capNotice) =
                GitWorkingTreeScanner.ApplyDiffCaps(sb.ToString(), DefaultMaxDiffBytes, DefaultMaxDiffLines);

            bool isTruncated = snapCapped || currentCapped || cappedByHelper || CodeDiffParser.IsGuardedTruncation(unifiedLines);
            string guardNotice = string.Empty;
            if (!string.IsNullOrEmpty(capNotice))
            {
                guardNotice = capNotice;
            }
            else if (isTruncated)
            {
                guardNotice = "Snapshot diff was capped to keep PQShell responsive.";
            }
            else if (!hasDiff)
            {
                guardNotice = ignoreWhitespace
                    ? "No non-whitespace differences between snapshot and current file."
                    : "Current file matches the snapshot.";
            }

            return new SnapshotFileDiffResult(
                repoKey,
                normalizedRef,
                validatedRel,
                succeeded: true,
                existsInSnapshot,
                existsOnDisk,
                isBinary: false,
                isTruncated,
                hasDiff,
                langHint,
                snapText,
                currentText,
                cappedDiff,
                guardNotice,
                string.Empty,
                snapTotalSize,
                currentTotalSize,
                now);
        }

        public static string BuildDefaultRestoreCopyPath(string repoPath, string relativePath, string snapshotRef)
        {
            string normalizedRel = relativePath.Trim().Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar);
            string originalFull = Path.GetFullPath(Path.Combine(repoPath, normalizedRel));
            string directory = Path.GetDirectoryName(originalFull) ?? Path.GetFullPath(repoPath);
            string stem = Path.GetFileNameWithoutExtension(originalFull);
            string ext = Path.GetExtension(originalFull);

            string rawStamp = snapshotRef.StartsWith(SnapshotRefPrefix, StringComparison.Ordinal)
                ? snapshotRef.Substring(SnapshotRefPrefix.Length)
                : snapshotRef;
            string safeStamp = Regex.Replace(rawStamp, @"[^A-Za-z0-9\-_]+", "-").Trim('-');
            if (safeStamp.Length > 24)
            {
                safeStamp = safeStamp.Substring(0, 24).TrimEnd('-');
            }

            if (safeStamp.Length == 0)
            {
                safeStamp = "copy";
            }

            string candidate = Path.Combine(directory, $"{stem}.snapshot-{safeStamp}{ext}");
            if (!File.Exists(candidate) && !Directory.Exists(candidate))
            {
                return candidate;
            }

            for (int n = 2; n < 10000; n++)
            {
                string numbered = Path.Combine(directory, $"{stem}.snapshot-{safeStamp}-{n}{ext}");
                if (!File.Exists(numbered) && !Directory.Exists(numbered))
                {
                    return numbered;
                }
            }

            return Path.Combine(directory, $"{stem}.snapshot-{safeStamp}-{Guid.NewGuid():N}{ext}");
        }

        public async Task<SafeRestoreResult> RestoreFileCopyAsync(SafeRestoreRequest request, CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            if (request == null)
            {
                return new SafeRestoreResult(
                    false, string.Empty, string.Empty, string.Empty, string.Empty, 0,
                    string.Empty, "Copy request is required.", now);
            }

            string repoKey = (request.RepoKey ?? string.Empty).Trim();
            string repoPath = (request.RepoPath ?? string.Empty).Trim();
            if (repoPath.Length == 0 || !Directory.Exists(repoPath))
            {
                return new SafeRestoreResult(
                    false, repoKey, request.SnapshotRef ?? string.Empty, request.RelativePath ?? string.Empty,
                    string.Empty, 0, string.Empty, "Repository folder does not exist.", now);
            }

            if (!ValidateSnapshotRef(request.SnapshotRef, out string normalizedRef, out string refErr))
            {
                return new SafeRestoreResult(
                    false, repoKey, request.SnapshotRef ?? string.Empty, request.RelativePath ?? string.Empty,
                    string.Empty, 0, string.Empty, refErr, now);
            }

            if (!ValidateRelativePath(request.RelativePath, out string validatedRel, out string pathErr) ||
                !GitWorkingTreeScanner.TryResolveContainedPath(repoPath, validatedRel, out _))
            {
                string detail = string.IsNullOrEmpty(pathErr) ? "File path escapes the repository folder." : pathErr;
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, request.RelativePath ?? string.Empty,
                    string.Empty, 0, string.Empty, detail, now);
            }

            string destFull;
            bool explicitDestination = !string.IsNullOrWhiteSpace(request.DestinationPath);
            try
            {
                destFull = explicitDestination
                    ? Path.GetFullPath(request.DestinationPath!.Trim())
                    : BuildDefaultRestoreCopyPath(repoPath, validatedRel, normalizedRef);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is PathTooLongException || ex is NotSupportedException)
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, string.Empty, 0,
                    string.Empty, $"Invalid destination path: {ex.Message}", now);
            }

            if (File.Exists(destFull) || Directory.Exists(destFull))
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, destFull, 0,
                    string.Empty, $"Destination already exists and will not be overwritten: {destFull}", now);
            }

            GitBytesResult blob = await ReadSnapshotBlobBytesAsync(
                repoPath,
                normalizedRef,
                validatedRel,
                DefaultMaxRestoreBytes,
                ct).ConfigureAwait(false);

            if (!blob.Ok)
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, destFull, 0,
                    string.Empty, string.IsNullOrEmpty(blob.Error) ? "Snapshot file could not be read." : blob.Error, now);
            }

            if (blob.OutputCapped)
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, destFull, 0,
                    string.Empty, $"Snapshot file exceeds the {DefaultMaxRestoreBytes / (1024 * 1024)} MB safe copy limit.", now);
            }

            try
            {
                string? destDir = Path.GetDirectoryName(destFull);
                if (!string.IsNullOrEmpty(destDir) && !Directory.Exists(destDir))
                {
                    Directory.CreateDirectory(destDir);
                }

                using var fs = new FileStream(destFull, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                await fs.WriteAsync(blob.Bytes, 0, blob.Bytes.Length, ct).ConfigureAwait(false);
                await fs.FlushAsync(ct).ConfigureAwait(false);

                return new SafeRestoreResult(
                    true,
                    repoKey,
                    normalizedRef,
                    validatedRel,
                    destFull,
                    blob.Bytes.Length,
                    $"Saved snapshot copy ({blob.Bytes.Length} bytes) to {destFull}",
                    string.Empty,
                    _clock());
            }
            catch (IOException ex) when (File.Exists(destFull))
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, destFull, 0,
                    string.Empty, $"Destination already exists and will not be overwritten: {ex.Message}", _clock());
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return new SafeRestoreResult(
                    false, repoKey, normalizedRef, validatedRel, destFull, 0,
                    string.Empty, $"Could not write copy file: {ex.Message}", _clock());
            }
        }

        private async Task<TakeSnapshotResult> RunSingleFlightSnapshotAsync(string repoKey, CancellationToken ct)
        {
            try
            {
                string scriptPath = ResolveSnapshotScriptPath();
                if (!File.Exists(scriptPath))
                {
                    return new TakeSnapshotResult(
                        repoKey,
                        succeeded: false,
                        state: "failed",
                        snapshotRef: null,
                        exitCode: -1,
                        output: string.Empty,
                        errorDetail: $"Snapshot script not found: {scriptPath}",
                        updatedHealth: null,
                        completedAt: _clock());
                }

                var args = new[] { "-Key", repoKey };
                (int exitCode, string stdOut, string stdErr) = await _scriptRunner(scriptPath, args, ct).ConfigureAwait(false);
                (string state, string? snapshotRef, string parsedError) = ParseSnapshotOutput(repoKey, stdOut);

                bool succeeded = exitCode == 0 && !string.Equals(state, "failed", StringComparison.OrdinalIgnoreCase);
                string errorDetail = succeeded
                    ? string.Empty
                    : (!string.IsNullOrWhiteSpace(stdErr)
                        ? stdErr.Trim()
                        : (!string.IsNullOrWhiteSpace(parsedError) ? parsedError : $"snapshot-repos.ps1 exited {exitCode}."));

                SafetyNetRepoHealth? refreshed = null;
                try
                {
                    (bool found, string repoPath, bool isExtra) = await _healthService.ResolveRepoTargetAsync(repoKey, ct: ct).ConfigureAwait(false);
                    if (found)
                    {
                        refreshed = await _healthService.InspectRepoAsync(repoKey, repoPath, isExtra, ct: ct).ConfigureAwait(false);
                        RepoHealthRefreshed?.Invoke(this, refreshed);
                    }
                }
                catch
                {
                    // Health refresh failure must not mask snapshot script outcome.
                }

                return new TakeSnapshotResult(
                    repoKey,
                    succeeded,
                    state,
                    snapshotRef,
                    exitCode,
                    stdOut,
                    errorDetail,
                    refreshed,
                    _clock());
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                return new TakeSnapshotResult(
                    repoKey,
                    succeeded: false,
                    state: "failed",
                    snapshotRef: null,
                    exitCode: -1,
                    output: string.Empty,
                    errorDetail: ex.Message,
                    updatedHealth: null,
                    completedAt: _clock());
            }
            finally
            {
                lock (_singleFlightGate)
                {
                    _inFlightSnapshots.Remove(repoKey);
                }
            }
        }

        private string ResolveSnapshotScriptPath()
        {
            if (!string.IsNullOrEmpty(_snapshotScriptPathOverride))
            {
                return _snapshotScriptPathOverride;
            }

            string? harnessRoot = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            if (!string.IsNullOrWhiteSpace(harnessRoot))
            {
                string candidate = Path.Combine(harnessRoot, "portfolio", "snapshot-repos.ps1");
                if (File.Exists(candidate))
                {
                    return Path.GetFullPath(candidate);
                }
            }

            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            for (int depth = 0; depth < 10 && dir != null; depth++, dir = dir.Parent)
            {
                string direct = Path.Combine(dir.FullName, "snapshot-repos.ps1");
                if (File.Exists(direct))
                {
                    return direct;
                }

                string fromRepo = Path.Combine(dir.FullName, "tools", "harness", "portfolio", "snapshot-repos.ps1");
                if (File.Exists(fromRepo))
                {
                    return fromRepo;
                }
            }

            return PQShell.Modern.Data.PqCheckout.Find("portfolio", "snapshot-repos.ps1")
                ?? Path.Combine(AppContext.BaseDirectory, "snapshot-repos.ps1");
        }

        private async Task<(int ExitCode, string StdOut, string StdErr)> RunSnapshotScriptDefaultAsync(
            string scriptPath,
            IReadOnlyList<string> args,
            CancellationToken ct)
        {
            var psi = new ProcessStartInfo
            {
                FileName = _pwshExecutable,
                WorkingDirectory = Path.GetDirectoryName(scriptPath) ?? Environment.CurrentDirectory,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            psi.Environment["NO_COLOR"] = "1";
            string portfolioRoot = _healthService.PortfolioRoot;
            if (!string.IsNullOrWhiteSpace(portfolioRoot))
            {
                psi.Environment["SZA_PORTFOLIO_ROOT"] = portfolioRoot;
            }

            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-OutputFormat");
            psi.ArgumentList.Add("Text");
            psi.ArgumentList.Add("-File");
            psi.ArgumentList.Add(scriptPath);
            for (int i = 0; i < args.Count; i++)
            {
                psi.ArgumentList.Add(args[i]);
            }

            using var proc = new Process { StartInfo = psi };
            try
            {
                if (!proc.Start())
                {
                    return (-1, string.Empty, "Failed to start PowerShell snapshot process.");
                }
            }
            catch (Exception ex)
            {
                return (-1, string.Empty, ex.Message);
            }

            proc.StandardInput.Close();
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(_scriptTimeout);

            Task<string> outTask = proc.StandardOutput.ReadToEndAsync(timeoutCts.Token);
            Task<string> errTask = proc.StandardError.ReadToEndAsync(timeoutCts.Token);
            try
            {
                await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                TryKill(proc);
                if (ct.IsCancellationRequested)
                {
                    throw;
                }

                return (-1, string.Empty, $"Snapshot script timed out after {_scriptTimeout.TotalSeconds:0.#} s.");
            }

            string stdOut = (await outTask.ConfigureAwait(false)).Trim();
            string stdErr = (await errTask.ConfigureAwait(false)).Trim();
            return (proc.ExitCode, stdOut, stdErr);
        }

        private static (string State, string? SnapshotRef, string Message) ParseSnapshotOutput(string repoKey, string? stdOut)
        {
            if (string.IsNullOrWhiteSpace(stdOut))
            {
                return ("unknown", null, string.Empty);
            }

            string[] lines = stdOut.Replace("\r\n", "\n").Replace('\r', '\n')
                .Split('\n', StringSplitOptions.RemoveEmptyEntries);
            for (int i = lines.Length - 1; i >= 0; i--)
            {
                Match m = SnapshotOutputLineRegex.Match(lines[i].Trim());
                if (!m.Success)
                {
                    continue;
                }

                if (!string.Equals(m.Groups["key"].Value, repoKey, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                string state = m.Groups["state"].Value;
                string rest = m.Groups["rest"].Value.Trim();
                if (rest.StartsWith(SnapshotRefPrefix, StringComparison.Ordinal))
                {
                    return (state, rest.Split(' ')[0], string.Empty);
                }

                return (state, null, rest);
            }

            return ("unknown", null, string.Empty);
        }

        private async Task<GitTextResult> RunGitTextAsync(
            string repoPath,
            IReadOnlyList<string> args,
            int maxOutputBytes,
            CancellationToken ct)
        {
            GitBytesResult bytes = await RunGitBytesAsync(repoPath, args, maxOutputBytes, ct).ConfigureAwait(false);
            return new GitTextResult(
                bytes.Ok,
                bytes.TimedOut,
                bytes.OutputCapped,
                bytes.Ok ? Encoding.UTF8.GetString(bytes.Bytes) : string.Empty,
                bytes.Error);
        }

        private Task<GitBytesResult> ReadSnapshotBlobBytesAsync(
            string repoPath,
            string snapshotRef,
            string relativePath,
            int maxBytes,
            CancellationToken ct)
        {
            return RunGitBytesAsync(
                repoPath,
                new[] { "show", $"{snapshotRef}:{relativePath}" },
                maxBytes,
                ct);
        }

        private async Task<GitBytesResult> RunGitBytesAsync(
            string repoPath,
            IReadOnlyList<string> args,
            int maxOutputBytes,
            CancellationToken ct)
        {
            var psi = new ProcessStartInfo
            {
                FileName = _gitExecutable,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardErrorEncoding = Encoding.UTF8
            };
            psi.ArgumentList.Add("--no-optional-locks");
            psi.ArgumentList.Add("-C");
            psi.ArgumentList.Add(repoPath);
            for (int i = 0; i < args.Count; i++)
            {
                psi.ArgumentList.Add(args[i]);
            }

            using var proc = new Process { StartInfo = psi };
            try
            {
                if (!proc.Start())
                {
                    return new GitBytesResult(false, false, false, Array.Empty<byte>(), "Git process failed to start.");
                }
            }
            catch (Exception ex)
            {
                return new GitBytesResult(false, false, false, Array.Empty<byte>(), ex.Message);
            }

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(_gitTimeout);

            bool capped = false;
            Task<(byte[] Data, bool Capped)> outTask = ReadBytesCappedAsync(proc.StandardOutput.BaseStream, maxOutputBytes, timeoutCts.Token, () =>
            {
                capped = true;
                TryKill(proc);
            });
            Task<string> errTask = proc.StandardError.ReadToEndAsync(timeoutCts.Token);

            bool timedOut = false;
            try
            {
                await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                TryKill(proc);
                if (ct.IsCancellationRequested)
                {
                    throw;
                }

                timedOut = !capped;
            }

            byte[] data = Array.Empty<byte>();
            try
            {
                (byte[] readData, bool readCapped) = await outTask.ConfigureAwait(false);
                data = readData;
                if (readCapped)
                {
                    capped = true;
                }
            }
            catch
            {
                // Ignore read failure after kill/timeout.
            }

            string errText = string.Empty;
            try
            {
                errText = (await errTask.ConfigureAwait(false)).Trim();
            }
            catch
            {
                // Ignore stderr read failure after kill/timeout.
            }

            if (timedOut)
            {
                return new GitBytesResult(false, true, capped, data, $"Git command timed out after {_gitTimeout.TotalSeconds:0.#} s.");
            }

            bool ok = (proc.HasExited && proc.ExitCode == 0) || capped;
            return new GitBytesResult(ok, false, capped, data, ok ? string.Empty : errText);
        }

        private static async Task<(byte[] Data, bool Capped)> ReadBytesCappedAsync(
            Stream stream,
            int maxBytes,
            CancellationToken ct,
            Action? onCapReached)
        {
            int cap = Math.Max(1024, maxBytes);
            using var ms = new MemoryStream(Math.Min(cap, 64 * 1024));
            byte[] buffer = new byte[8192];
            int total = 0;
            bool capped = false;

            try
            {
                while (true)
                {
                    int read = await stream.ReadAsync(buffer, 0, buffer.Length, ct).ConfigureAwait(false);
                    if (read <= 0)
                    {
                        break;
                    }

                    int remaining = cap - total;
                    if (read > remaining)
                    {
                        if (remaining > 0)
                        {
                            ms.Write(buffer, 0, remaining);
                            total += remaining;
                        }

                        capped = true;
                        onCapReached?.Invoke();
                        break;
                    }

                    ms.Write(buffer, 0, read);
                    total += read;
                }
            }
            catch (OperationCanceledException)
            {
                // Return bytes collected so far.
            }
            catch (IOException)
            {
                // Return bytes collected if pipe closed on kill.
            }

            return (ms.ToArray(), capped);
        }

        private static (byte[] Bytes, long TotalSize, bool Capped) ReadSharedFilePrefix(string path, int maxBytes)
        {
            try
            {
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                long length = fs.Length;
                int toRead = (int)Math.Min(length, Math.Max(1, maxBytes));
                byte[] buffer = new byte[toRead];
                int total = 0;
                while (total < toRead)
                {
                    int read = fs.Read(buffer, total, toRead - total);
                    if (read <= 0)
                    {
                        break;
                    }

                    total += read;
                }

                if (total != buffer.Length)
                {
                    Array.Resize(ref buffer, total);
                }

                return (buffer, length, length > maxBytes);
            }
            catch
            {
                return (Array.Empty<byte>(), 0, false);
            }
        }

        private static string DecodeUtf8NoBom(byte[] bytes)
        {
            if (bytes.Length == 0)
            {
                return string.Empty;
            }

            int offset = 0;
            if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
            {
                offset = 3;
            }

            return Encoding.UTF8.GetString(bytes, offset, bytes.Length - offset);
        }

        private static void TryKill(Process proc)
        {
            try
            {
                if (!proc.HasExited)
                {
                    proc.Kill(entireProcessTree: true);
                }
            }
            catch
            {
                // Best effort process cleanup on timeout/cap.
            }
        }

        private readonly struct GitBytesResult
        {
            public readonly bool Ok;
            public readonly bool TimedOut;
            public readonly bool OutputCapped;
            public readonly byte[] Bytes;
            public readonly string Error;

            public GitBytesResult(bool ok, bool timedOut, bool outputCapped, byte[] bytes, string error)
            {
                Ok = ok;
                TimedOut = timedOut;
                OutputCapped = outputCapped;
                Bytes = bytes;
                Error = error;
            }
        }

        private readonly struct GitTextResult
        {
            public readonly bool Ok;
            public readonly bool TimedOut;
            public readonly bool OutputCapped;
            public readonly string StdOut;
            public readonly string Error;

            public GitTextResult(bool ok, bool timedOut, bool outputCapped, string stdOut, string error)
            {
                Ok = ok;
                TimedOut = timedOut;
                OutputCapped = outputCapped;
                StdOut = stdOut;
                Error = error;
            }
        }
    }
}
