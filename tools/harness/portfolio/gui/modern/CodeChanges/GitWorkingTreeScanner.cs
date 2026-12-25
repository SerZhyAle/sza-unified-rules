#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.CodeChanges
{
    public sealed class GitScannerOptions
    {
        public int MaxDiffBytes { get; set; } = GitWorkingTreeScanner.DefaultMaxDiffBytes;
        public int MaxDiffLines { get; set; } = GitWorkingTreeScanner.DefaultMaxDiffLines;
        public int BinaryProbeBytes { get; set; } = GitWorkingTreeScanner.DefaultBinaryProbeBytes;
        public TimeSpan CommandTimeout { get; set; } = GitWorkingTreeScanner.DefaultCommandTimeout;
        public string GitExecutable { get; set; } = "git";
    }

    public sealed class GitWorkingTreeScanner
    {
        public const int DefaultMaxDiffBytes = 512 * 1024;
        public const int DefaultMaxDiffLines = 4000;
        public const int DefaultBinaryProbeBytes = 8192;
        public static readonly TimeSpan DefaultCommandTimeout = TimeSpan.FromSeconds(10);

        private readonly GitScannerOptions _options;
        private readonly Func<DateTimeOffset> _clock;

        public GitWorkingTreeScanner(GitScannerOptions? options = null, Func<DateTimeOffset>? clock = null)
        {
            _options = options ?? new GitScannerOptions();
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public GitScannerOptions Options => _options;

        public async Task<RepoChangeSummary> ScanRepositoryAsync(
            string repoKey,
            string repoPath,
            RepoScanScope scope = RepoScanScope.ActiveAndSelected,
            bool isActiveOrSelected = false,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    string.Empty,
                    "Folder path missing",
                    "No repository path is configured.",
                    now,
                    scope,
                    isActiveOrSelected);
            }

            string normalizedRoot;
            try
            {
                normalizedRoot = Path.GetFullPath(repoPath);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is PathTooLongException || ex is NotSupportedException)
            {
                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    repoPath,
                    "Invalid folder path",
                    ex.Message,
                    now,
                    scope,
                    isActiveOrSelected);
            }

            try
            {
                if (!Directory.Exists(normalizedRoot))
                {
                    return RepoChangeSummary.CreateUnreadable(
                        repoKey,
                        normalizedRoot,
                        "Folder not found",
                        "Directory does not exist on disk.",
                        now,
                        scope,
                        isActiveOrSelected);
                }
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    normalizedRoot,
                    "Folder unreadable",
                    ex.Message,
                    now,
                    scope,
                    isActiveOrSelected);
            }

            int statusCap = Math.Max(256 * 1024, _options.MaxDiffBytes);
            GitCommandResult result = await RunGitAsync(
                normalizedRoot,
                new[] { "status", "--porcelain=v1" },
                statusCap,
                ct).ConfigureAwait(false);

            if (result.TimedOut)
            {
                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    normalizedRoot,
                    "Scan timed out",
                    string.Format(
                        CultureInfo.InvariantCulture,
                        "Git status exceeded {0:0.#} s timeout.",
                        _options.CommandTimeout.TotalSeconds),
                    now,
                    scope,
                    isActiveOrSelected,
                    timedOut: true);
            }

            if (result.StartFailed)
            {
                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    normalizedRoot,
                    "Git unavailable",
                    result.StdErr,
                    now,
                    scope,
                    isActiveOrSelected);
            }

            if (result.ExitCode != 0)
            {
                string err = result.StdErr.Trim();
                if (result.ExitCode == 128 &&
                    err.IndexOf("not a git repository", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return RepoChangeSummary.CreateNotGit(repoKey, normalizedRoot, now, scope, isActiveOrSelected, err);
                }

                return RepoChangeSummary.CreateUnreadable(
                    repoKey,
                    normalizedRoot,
                    "Unreadable repository",
                    string.IsNullOrEmpty(err)
                        ? string.Format(CultureInfo.InvariantCulture, "Git status exited {0}.", result.ExitCode)
                        : err,
                    now,
                    scope,
                    isActiveOrSelected);
            }

            IReadOnlyList<ChangedFileEntry> entries = ParsePorcelainStatus(result.StdOut, normalizedRoot, _options);
            return entries.Count == 0
                ? RepoChangeSummary.CreateClean(repoKey, normalizedRoot, now, scope, isActiveOrSelected)
                : RepoChangeSummary.CreateDirty(repoKey, normalizedRoot, entries, now, scope, isActiveOrSelected);
        }

        public Task<FileDiffPayload> GetFileDiffAsync(
            string repoKey,
            string repoPath,
            ChangedFileEntry entry,
            bool ignoreWhitespace = false,
            CancellationToken ct = default)
        {
            if (entry == null)
            {
                throw new ArgumentNullException(nameof(entry));
            }

            return GetFileDiffAsync(
                repoKey,
                repoPath,
                entry.RelativePath,
                entry.Kind,
                ignoreWhitespace,
                entry.OriginalPath,
                ct);
        }

        public async Task<FileDiffPayload> GetFileDiffAsync(
            string repoKey,
            string repoPath,
            string relativePath,
            FileChangeKind kind = FileChangeKind.Modified,
            bool ignoreWhitespace = false,
            string? originalPath = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            string cleanRel = ChangedFileEntry.NormalizeRelativePath(relativePath);
            string langHint = FileDiffPayload.InferLanguageHint(cleanRel);
            bool isGenerated = ChangedFileEntry.IsLikelyGeneratedPath(cleanRel);

            if (!TryResolveContainedPath(repoPath, cleanRel, out string fullPath))
            {
                return new FileDiffPayload(
                    repoKey,
                    cleanRel,
                    kind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    guardNotice: "File path is outside the repository folder and was refused.",
                    errorDetail: "Path containment check failed.",
                    loadedAt: now);
            }

            string? cleanOriginal = null;
            if (!string.IsNullOrWhiteSpace(originalPath))
            {
                cleanOriginal = ChangedFileEntry.NormalizeRelativePath(originalPath);
                if (!TryResolveContainedPath(repoPath, cleanOriginal, out _))
                {
                    cleanOriginal = null;
                }
            }

            if (kind == FileChangeKind.Untracked)
            {
                return await BuildUntrackedDiffPayloadAsync(
                    repoKey,
                    cleanRel,
                    fullPath,
                    langHint,
                    ignoreWhitespace,
                    isGenerated,
                    now,
                    ct).ConfigureAwait(false);
            }

            long diskSize = TryGetFileSize(fullPath);
            bool diskExists = diskSize >= 0;
            if (diskExists && IsBinaryFile(fullPath, _options.BinaryProbeBytes))
            {
                return new FileDiffPayload(
                    repoKey,
                    cleanRel,
                    kind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isBinary: true,
                    isGenerated: isGenerated,
                    originalByteCount: diskSize,
                    guardNotice: "Binary file detected - diff preview skipped.",
                    loadedAt: now);
            }

            int outputCap = Math.Max(65536, _options.MaxDiffBytes + 65536);
            List<string> headArgs = BuildDiffArgs(useCached: false, useHead: true, ignoreWhitespace, cleanRel, cleanOriginal);
            GitCommandResult result = await RunGitAsync(repoPath, headArgs, outputCap, ct).ConfigureAwait(false);

            if (!result.TimedOut && !result.StartFailed && result.ExitCode == 128 && IsUnbornHeadError(result.StdErr))
            {
                List<string> cachedArgs = BuildDiffArgs(useCached: true, useHead: false, ignoreWhitespace, cleanRel, cleanOriginal);
                result = await RunGitAsync(repoPath, cachedArgs, outputCap, ct).ConfigureAwait(false);
                if (!result.TimedOut && !result.StartFailed && result.ExitCode == 0 && string.IsNullOrEmpty(result.StdOut) && diskExists)
                {
                    return await BuildUntrackedDiffPayloadAsync(
                        repoKey,
                        cleanRel,
                        fullPath,
                        langHint,
                        ignoreWhitespace,
                        isGenerated,
                        now,
                        ct,
                        kindOverride: kind).ConfigureAwait(false);
                }
            }

            if (result.TimedOut)
            {
                return new FileDiffPayload(
                    repoKey,
                    cleanRel,
                    kind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    isTruncated: true,
                    originalByteCount: diskExists ? diskSize : 0,
                    guardNotice: string.Format(
                        CultureInfo.InvariantCulture,
                        "Diff timed out after {0:0.#} s.",
                        _options.CommandTimeout.TotalSeconds),
                    errorDetail: "Git diff exceeded timeout.",
                    loadedAt: now);
            }

            if (result.StartFailed || result.ExitCode != 0)
            {
                return new FileDiffPayload(
                    repoKey,
                    cleanRel,
                    kind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    originalByteCount: diskExists ? diskSize : 0,
                    guardNotice: "Could not read diff for this file.",
                    errorDetail: string.IsNullOrWhiteSpace(result.StdErr)
                        ? string.Format(CultureInfo.InvariantCulture, "Git diff exited {0}.", result.ExitCode)
                        : result.StdErr.Trim(),
                    loadedAt: now);
            }

            string rawDiff = result.StdOut;
            if (IsGitBinaryDiffMarker(rawDiff))
            {
                return new FileDiffPayload(
                    repoKey,
                    cleanRel,
                    kind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isBinary: true,
                    isGenerated: isGenerated,
                    originalByteCount: diskExists ? diskSize : Encoding.UTF8.GetByteCount(rawDiff),
                    guardNotice: "Binary file detected - diff preview skipped.",
                    loadedAt: now);
            }

            int rawByteCount = Math.Max(diskExists ? (int)Math.Min(diskSize, int.MaxValue) : 0, Encoding.UTF8.GetByteCount(rawDiff));
            (string cappedText, bool cappedByHelper, int origLines, int renderedLines, string notice) =
                ApplyDiffCaps(rawDiff, _options.MaxDiffBytes, _options.MaxDiffLines);

            bool isTruncated = cappedByHelper || result.OutputCapped;
            if (result.OutputCapped && string.IsNullOrEmpty(notice))
            {
                notice = FormatTruncationNotice(_options.MaxDiffBytes, _options.MaxDiffLines, origLines);
            }
            else if (string.IsNullOrEmpty(notice) && ignoreWhitespace && string.IsNullOrWhiteSpace(cappedText))
            {
                notice = "Only whitespace changes in this file (hidden by Ignore whitespace).";
            }

            return new FileDiffPayload(
                repoKey,
                cleanRel,
                kind,
                cappedText,
                langHint,
                ignoreWhitespace,
                isBinary: false,
                isGenerated: isGenerated,
                isTruncated: isTruncated,
                originalByteCount: rawByteCount,
                originalLineCount: origLines,
                renderedLineCount: renderedLines,
                guardNotice: notice,
                loadedAt: now);
        }

        public static IReadOnlyList<ChangedFileEntry> ParsePorcelainStatus(
            string? output,
            string? repoPath = null,
            GitScannerOptions? options = null)
        {
            if (string.IsNullOrEmpty(output))
            {
                return Array.Empty<ChangedFileEntry>();
            }

            GitScannerOptions effectiveOptions = options ?? new GitScannerOptions();
            string normalized = output.Replace("\r\n", "\n").Replace('\r', '\n');
            string[] lines = normalized.Split('\n');
            var entries = new List<ChangedFileEntry>(lines.Length);

            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i];
                if (line.Length < 4 || line[2] != ' ')
                {
                    continue;
                }

                char x = line[0];
                char y = line[1];
                if (x == '!' && y == '!')
                {
                    continue;
                }

                string rawPathPart = line.Substring(3);
                string? originalPath = null;
                string relPath;

                if (x == 'R' || x == 'C' || y == 'R' || y == 'C')
                {
                    int arrow = FindRenameSeparator(rawPathPart);
                    if (arrow >= 0)
                    {
                        originalPath = UnquoteGitPath(rawPathPart.Substring(0, arrow));
                        relPath = UnquoteGitPath(rawPathPart.Substring(arrow + 4));
                    }
                    else
                    {
                        relPath = UnquoteGitPath(rawPathPart);
                    }
                }
                else
                {
                    relPath = UnquoteGitPath(rawPathPart);
                }

                if (string.IsNullOrWhiteSpace(relPath))
                {
                    continue;
                }

                FileChangeKind kind = ResolveChangeKind(x, y);
                bool isUntracked = kind == FileChangeKind.Untracked;
                bool isStaged = !isUntracked && x != ' ' && x != '?';
                bool isUnstaged = isUntracked || (y != ' ' && y != '?');

                long sizeBytes = 0;
                bool isBinary = false;
                bool exceedsSizeCap = false;

                if (!string.IsNullOrWhiteSpace(repoPath) &&
                    kind != FileChangeKind.Deleted &&
                    TryResolveContainedPath(repoPath, relPath, out string fullPath))
                {
                    long foundSize = TryGetFileSize(fullPath);
                    if (foundSize >= 0)
                    {
                        sizeBytes = foundSize;
                        exceedsSizeCap = sizeBytes > effectiveOptions.MaxDiffBytes;
                        isBinary = IsBinaryFile(fullPath, effectiveOptions.BinaryProbeBytes);
                    }
                }

                entries.Add(new ChangedFileEntry(
                    relPath,
                    kind,
                    isStaged,
                    isUnstaged,
                    sizeBytes,
                    isBinary,
                    ChangedFileEntry.IsLikelyGeneratedPath(relPath),
                    exceedsSizeCap,
                    originalPath,
                    x,
                    y));
            }

            return entries;
        }

        public static bool ContainsNulByte(ReadOnlySpan<byte> bytes)
        {
            for (int i = 0; i < bytes.Length; i++)
            {
                if (bytes[i] == 0)
                {
                    return true;
                }
            }

            return false;
        }

        public static bool IsBinaryFile(string filePath, int probeBytes = DefaultBinaryProbeBytes)
        {
            if (string.IsNullOrWhiteSpace(filePath) || probeBytes <= 0)
            {
                return false;
            }

            try
            {
                if (!File.Exists(filePath))
                {
                    return false;
                }

                using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                int toRead = (int)Math.Min(probeBytes, fs.Length);
                if (toRead <= 0)
                {
                    return false;
                }

                byte[] buffer = new byte[toRead];
                int totalRead = 0;
                while (totalRead < toRead)
                {
                    int read = fs.Read(buffer, totalRead, toRead - totalRead);
                    if (read <= 0)
                    {
                        break;
                    }

                    totalRead += read;
                }

                return ContainsNulByte(buffer.AsSpan(0, totalRead));
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
            {
                return false;
            }
        }

        public static (string Text, bool Truncated, int OriginalLines, int RenderedLines, string Notice)
            ApplyDiffCaps(string? rawDiff, int maxBytes = DefaultMaxDiffBytes, int maxLines = DefaultMaxDiffLines)
        {
            if (string.IsNullOrEmpty(rawDiff))
            {
                return (string.Empty, false, 0, 0, string.Empty);
            }

            int byteLimit = Math.Max(1, maxBytes);
            int lineLimit = Math.Max(1, maxLines);
            string normalized = rawDiff.Replace("\r\n", "\n").Replace('\r', '\n');
            if (normalized.EndsWith('\n'))
            {
                normalized = normalized.Substring(0, normalized.Length - 1);
            }

            string[] lines = normalized.Split('\n');
            int originalLineCount = lines.Length;
            int totalBytes = 0;
            var sb = new StringBuilder(Math.Min(normalized.Length, byteLimit));
            int rendered = 0;
            bool truncated = false;

            for (int i = 0; i < lines.Length; i++)
            {
                if (rendered >= lineLimit)
                {
                    truncated = true;
                    break;
                }

                string line = lines[i];
                int lineBytes = Encoding.UTF8.GetByteCount(line) + (rendered > 0 ? 1 : 0);
                if (totalBytes + lineBytes > byteLimit)
                {
                    if (rendered == 0)
                    {
                        string clipped = ClipUtf8(line, byteLimit);
                        sb.Append(clipped);
                        rendered = 1;
                    }

                    truncated = true;
                    break;
                }

                if (rendered > 0)
                {
                    sb.Append('\n');
                }

                sb.Append(line);
                totalBytes += lineBytes;
                rendered++;
            }

            string notice = truncated ? FormatTruncationNotice(byteLimit, lineLimit, originalLineCount) : string.Empty;
            return (sb.ToString(), truncated, originalLineCount, rendered, notice);
        }

        public static bool TryResolveContainedPath(string repoPath, string relativePath, out string fullPath)
        {
            fullPath = string.Empty;
            if (string.IsNullOrWhiteSpace(repoPath) || string.IsNullOrWhiteSpace(relativePath))
            {
                return false;
            }

            string cleanRel = relativePath.Trim().Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar);
            if (Path.IsPathRooted(cleanRel))
            {
                return false;
            }

            string[] segments = cleanRel.Split(Path.DirectorySeparatorChar);
            for (int i = 0; i < segments.Length; i++)
            {
                if (segments[i] == "..")
                {
                    return false;
                }
            }

            try
            {
                string rootFull = Path.GetFullPath(repoPath).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                string rootPrefix = rootFull + Path.DirectorySeparatorChar;
                string candidate = Path.GetFullPath(Path.Combine(rootFull, cleanRel));
                if (!candidate.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                fullPath = candidate;
                return true;
            }
            catch (Exception ex) when (ex is ArgumentException || ex is PathTooLongException || ex is NotSupportedException)
            {
                return false;
            }
        }

        private async Task<FileDiffPayload> BuildUntrackedDiffPayloadAsync(
            string repoKey,
            string relativePath,
            string fullPath,
            string langHint,
            bool ignoreWhitespace,
            bool isGenerated,
            DateTimeOffset now,
            CancellationToken ct,
            FileChangeKind? kindOverride = null)
        {
            FileChangeKind effectiveKind = kindOverride ?? FileChangeKind.Untracked;
            if (!File.Exists(fullPath))
            {
                return new FileDiffPayload(
                    repoKey,
                    relativePath,
                    effectiveKind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    guardNotice: "File is no longer present on disk.",
                    loadedAt: now);
            }

            long fileSize = TryGetFileSize(fullPath);
            if (fileSize < 0)
            {
                return new FileDiffPayload(
                    repoKey,
                    relativePath,
                    effectiveKind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    guardNotice: "Could not read untracked file.",
                    errorDetail: "File size could not be read.",
                    loadedAt: now);
            }

            if (IsBinaryFile(fullPath, _options.BinaryProbeBytes))
            {
                return new FileDiffPayload(
                    repoKey,
                    relativePath,
                    effectiveKind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isBinary: true,
                    isGenerated: isGenerated,
                    originalByteCount: fileSize,
                    guardNotice: "Binary file detected - diff preview skipped.",
                    loadedAt: now);
            }

            var contentLines = new List<string>();
            int contentBytes = 0;
            bool truncated = fileSize > _options.MaxDiffBytes;
            int byteBudget = Math.Max(1, _options.MaxDiffBytes);
            int lineBudget = Math.Max(1, _options.MaxDiffLines);
            int totalSeenLines = 0;

            try
            {
                using var fs = new FileStream(fullPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var reader = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                string? line;
                while ((line = await reader.ReadLineAsync(ct).ConfigureAwait(false)) != null)
                {
                    totalSeenLines++;
                    if (contentLines.Count >= lineBudget)
                    {
                        truncated = true;
                        break;
                    }

                    int lineBytes = Encoding.UTF8.GetByteCount(line) + 2;
                    if (contentBytes + lineBytes > byteBudget)
                    {
                        if (contentLines.Count == 0)
                        {
                            contentLines.Add(ClipUtf8(line, Math.Max(1, byteBudget - 2)));
                        }

                        truncated = true;
                        break;
                    }

                    contentLines.Add(line);
                    contentBytes += lineBytes;
                }
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return new FileDiffPayload(
                    repoKey,
                    relativePath,
                    effectiveKind,
                    string.Empty,
                    langHint,
                    ignoreWhitespace,
                    isGenerated: isGenerated,
                    originalByteCount: fileSize,
                    guardNotice: "Could not read untracked file.",
                    errorDetail: ex.Message,
                    loadedAt: now);
            }

            var sb = new StringBuilder();
            sb.Append("diff --git a/").Append(relativePath).Append(" b/").Append(relativePath).Append('\n');
            sb.Append("new file mode 100644\n");
            sb.Append("--- /dev/null\n");
            sb.Append("+++ b/").Append(relativePath).Append('\n');
            sb.Append("@@ -0,0 +1,").Append(contentLines.Count.ToString(CultureInfo.InvariantCulture)).Append(" @@");
            for (int i = 0; i < contentLines.Count; i++)
            {
                sb.Append('\n').Append('+').Append(contentLines[i]);
            }

            string rawUnified = sb.ToString();
            (string cappedText, bool cappedExtra, int origLines, int renderedLines, string capNotice) =
                ApplyDiffCaps(rawUnified, _options.MaxDiffBytes, _options.MaxDiffLines);

            bool finalTruncated = truncated || cappedExtra;
            string notice = finalTruncated
                ? (string.IsNullOrEmpty(capNotice)
                    ? FormatTruncationNotice(_options.MaxDiffBytes, _options.MaxDiffLines, Math.Max(totalSeenLines, origLines))
                    : capNotice)
                : string.Empty;

            return new FileDiffPayload(
                repoKey,
                relativePath,
                effectiveKind,
                cappedText,
                langHint,
                ignoreWhitespace,
                isBinary: false,
                isGenerated: isGenerated,
                isTruncated: finalTruncated,
                originalByteCount: fileSize,
                originalLineCount: Math.Max(totalSeenLines, origLines),
                renderedLineCount: renderedLines,
                guardNotice: notice,
                loadedAt: now);
        }

        private async Task<GitCommandResult> RunGitAsync(
            string repoPath,
            IReadOnlyList<string> subcommandArgs,
            int maxOutputBytes,
            CancellationToken ct)
        {
            var psi = new ProcessStartInfo
            {
                FileName = string.IsNullOrWhiteSpace(_options.GitExecutable) ? "git" : _options.GitExecutable,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };

            psi.ArgumentList.Add("--no-optional-locks");
            psi.ArgumentList.Add("-C");
            psi.ArgumentList.Add(repoPath);
            psi.ArgumentList.Add("-c");
            psi.ArgumentList.Add("core.quotepath=false");
            for (int i = 0; i < subcommandArgs.Count; i++)
            {
                psi.ArgumentList.Add(subcommandArgs[i]);
            }

            using var process = new Process { StartInfo = psi };
            try
            {
                if (!process.Start())
                {
                    return new GitCommandResult(-1, string.Empty, "Git process failed to start.", timedOut: false, outputCapped: false, startFailed: true);
                }
            }
            catch (Exception ex)
            {
                return new GitCommandResult(-1, string.Empty, ex.Message, timedOut: false, outputCapped: false, startFailed: true);
            }

            TimeSpan timeout = _options.CommandTimeout > TimeSpan.Zero ? _options.CommandTimeout : DefaultCommandTimeout;
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(timeout);

            bool outputCapped = false;
            Task<(string Text, bool Capped)> stdOutTask = ReadStreamCappedAsync(process.StandardOutput.BaseStream, maxOutputBytes, timeoutCts.Token, () =>
            {
                outputCapped = true;
                TryKillProcess(process);
            });
            Task<(string Text, bool Capped)> stdErrTask = ReadStreamCappedAsync(process.StandardError.BaseStream, 64 * 1024, timeoutCts.Token, null);

            bool timedOut = false;
            try
            {
                await process.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                TryKillProcess(process);
                if (ct.IsCancellationRequested)
                {
                    throw;
                }

                timedOut = !outputCapped;
            }

            string stdOut = string.Empty;
            string stdErr = string.Empty;
            try
            {
                (string outText, bool outCap) = await stdOutTask.ConfigureAwait(false);
                stdOut = outText;
                if (outCap)
                {
                    outputCapped = true;
                }
            }
            catch
            {
                // Ignore truncated read errors after kill/timeout.
            }

            try
            {
                (string errText, _) = await stdErrTask.ConfigureAwait(false);
                stdErr = errText;
            }
            catch
            {
                // Ignore truncated read errors after kill/timeout.
            }

            int exitCode = -1;
            try
            {
                if (process.HasExited)
                {
                    exitCode = process.ExitCode;
                }
            }
            catch
            {
                exitCode = -1;
            }

            if (outputCapped && exitCode != 0 && !timedOut)
            {
                exitCode = 0;
            }

            return new GitCommandResult(exitCode, stdOut, stdErr, timedOut, outputCapped, startFailed: false);
        }

        private static async Task<(string Text, bool Capped)> ReadStreamCappedAsync(
            Stream stream,
            int maxBytes,
            CancellationToken ct,
            Action? onCapReached)
        {
            int cap = Math.Max(1024, maxBytes);
            using var ms = new MemoryStream(Math.Min(cap, 32 * 1024));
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
                // Return bytes collected before timeout/cancellation.
            }
            catch (IOException)
            {
                // Return bytes collected if process closed pipe on kill.
            }

            return (Encoding.UTF8.GetString(ms.GetBuffer(), 0, (int)ms.Length), capped);
        }

        private static void TryKillProcess(Process process)
        {
            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch
            {
                // Best effort termination for bounded read-only git calls.
            }
        }

        private static List<string> BuildDiffArgs(
            bool useCached,
            bool useHead,
            bool ignoreWhitespace,
            string relativePath,
            string? originalPath)
        {
            var args = new List<string> { "diff", "--no-ext-diff" };
            if (useCached)
            {
                args.Add("--cached");
            }

            if (ignoreWhitespace)
            {
                args.Add("-w");
            }

            if (useHead)
            {
                args.Add("HEAD");
            }

            args.Add("--");
            if (!string.IsNullOrWhiteSpace(originalPath))
            {
                args.Add(originalPath);
            }

            args.Add(relativePath);
            return args;
        }

        private static FileChangeKind ResolveChangeKind(char x, char y)
        {
            if (x == '?' && y == '?')
            {
                return FileChangeKind.Untracked;
            }

            if (x == 'R' || y == 'R')
            {
                return FileChangeKind.Renamed;
            }

            if (x == 'A' || y == 'A' || x == 'C' || y == 'C')
            {
                return FileChangeKind.Added;
            }

            if (x == 'D' || y == 'D')
            {
                return FileChangeKind.Deleted;
            }

            return FileChangeKind.Modified;
        }

        private static int FindRenameSeparator(string rawPathPart)
        {
            bool inQuotes = false;
            bool escaped = false;
            for (int i = 0; i <= rawPathPart.Length - 4; i++)
            {
                char c = rawPathPart[i];
                if (escaped)
                {
                    escaped = false;
                    continue;
                }

                if (c == '\\' && inQuotes)
                {
                    escaped = true;
                    continue;
                }

                if (c == '"')
                {
                    inQuotes = !inQuotes;
                    continue;
                }

                if (!inQuotes &&
                    c == ' ' &&
                    rawPathPart[i + 1] == '-' &&
                    rawPathPart[i + 2] == '>' &&
                    rawPathPart[i + 3] == ' ')
                {
                    return i;
                }
            }

            return -1;
        }

        private static string UnquoteGitPath(string raw)
        {
            string trimmed = raw.Trim();
            if (trimmed.Length >= 2 && trimmed[0] == '"' && trimmed[trimmed.Length - 1] == '"')
            {
                var bytes = new List<byte>(trimmed.Length);
                for (int i = 1; i < trimmed.Length - 1; i++)
                {
                    char c = trimmed[i];
                    if (c == '\\' && i + 1 < trimmed.Length - 1)
                    {
                        char next = trimmed[++i];
                        switch (next)
                        {
                            case 'n': bytes.Add((byte)'\n'); break;
                            case 'r': bytes.Add((byte)'\r'); break;
                            case 't': bytes.Add((byte)'\t'); break;
                            case '\\': bytes.Add((byte)'\\'); break;
                            case '"': bytes.Add((byte)'"'); break;
                            default:
                                if (IsOctalDigit(next) && i + 2 < trimmed.Length - 1 &&
                                    IsOctalDigit(trimmed[i + 1]) && IsOctalDigit(trimmed[i + 2]))
                                {
                                    int value = ((next - '0') << 6) | ((trimmed[i + 1] - '0') << 3) | (trimmed[i + 2] - '0');
                                    bytes.Add((byte)value);
                                    i += 2;
                                }
                                else
                                {
                                    bytes.Add((byte)next);
                                }
                                break;
                        }
                    }
                    else
                    {
                        bytes.AddRange(Encoding.UTF8.GetBytes(new[] { c }));
                    }
                }

                return ChangedFileEntry.NormalizeRelativePath(Encoding.UTF8.GetString(bytes.ToArray()));
            }

            return ChangedFileEntry.NormalizeRelativePath(trimmed);
        }

        private static bool IsOctalDigit(char c) => c >= '0' && c <= '7';

        private static bool IsUnbornHeadError(string stdErr)
        {
            if (string.IsNullOrWhiteSpace(stdErr))
            {
                return false;
            }

            return stdErr.IndexOf("ambiguous argument 'HEAD'", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   stdErr.IndexOf("bad revision 'HEAD'", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static bool IsGitBinaryDiffMarker(string diffText)
        {
            if (string.IsNullOrEmpty(diffText))
            {
                return false;
            }

            return diffText.IndexOf("\nBinary files ", StringComparison.Ordinal) >= 0 ||
                   diffText.StartsWith("Binary files ", StringComparison.Ordinal) ||
                   diffText.IndexOf("\nGIT binary patch", StringComparison.Ordinal) >= 0 ||
                   diffText.StartsWith("GIT binary patch", StringComparison.Ordinal);
        }

        private static long TryGetFileSize(string fullPath)
        {
            try
            {
                var info = new FileInfo(fullPath);
                return info.Exists ? info.Length : -1;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
            {
                return -1;
            }
        }

        private static string ClipUtf8(string text, int maxBytes)
        {
            if (Encoding.UTF8.GetByteCount(text) <= maxBytes)
            {
                return text;
            }

            var sb = new StringBuilder();
            int used = 0;
            for (int i = 0; i < text.Length; i++)
            {
                int charLen = char.IsHighSurrogate(text[i]) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]) ? 2 : 1;
                string piece = text.Substring(i, charLen);
                int pieceBytes = Encoding.UTF8.GetByteCount(piece);
                if (used + pieceBytes > maxBytes)
                {
                    break;
                }

                sb.Append(piece);
                used += pieceBytes;
                if (charLen == 2)
                {
                    i++;
                }
            }

            return sb.ToString();
        }

        private static string FormatTruncationNotice(int maxBytes, int maxLines, int originalLines)
        {
            int kb = Math.Max(1, maxBytes / 1024);
            return string.Format(
                CultureInfo.InvariantCulture,
                "Diff truncated at {0} KB / {1:N0} lines (file diff had {2:N0} lines) to keep PQShell responsive.",
                kb,
                maxLines,
                originalLines);
        }

        private readonly struct GitCommandResult
        {
            public readonly int ExitCode;
            public readonly string StdOut;
            public readonly string StdErr;
            public readonly bool TimedOut;
            public readonly bool OutputCapped;
            public readonly bool StartFailed;

            public GitCommandResult(int exitCode, string stdOut, string stdErr, bool timedOut, bool outputCapped, bool startFailed)
            {
                ExitCode = exitCode;
                StdOut = stdOut;
                StdErr = stdErr;
                TimedOut = timedOut;
                OutputCapped = outputCapped;
                StartFailed = startFailed;
            }
        }
    }
}
