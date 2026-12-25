#nullable enable
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.CodeChanges
{
    /// <summary>
    /// Strictly opt-in manual release commit helper (Invariants 9 and 13).
    /// Stages and commits only explicitly inspected file paths on the checked-out branch.
    /// Silent/background commits, pushes, forced updates, hook bypasses, and amendments are forbidden.
    /// </summary>
    public sealed class GuardedCommitService
    {
        public static readonly TimeSpan DefaultCommandTimeout = TimeSpan.FromSeconds(15);

        private readonly string _gitExecutable;
        private readonly Func<DateTimeOffset> _clock;
        private readonly TimeSpan _commandTimeout;
        private readonly ConcurrentDictionary<string, SemaphoreSlim> _repoLocks =
            new ConcurrentDictionary<string, SemaphoreSlim>(StringComparer.OrdinalIgnoreCase);

        public GuardedCommitService(
            string? gitExecutable = null,
            Func<DateTimeOffset>? clock = null,
            TimeSpan? commandTimeout = null)
        {
            _gitExecutable = string.IsNullOrWhiteSpace(gitExecutable) ? "git" : gitExecutable.Trim();
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _commandTimeout = commandTimeout.HasValue && commandTimeout.Value > TimeSpan.Zero
                ? commandTimeout.Value
                : DefaultCommandTimeout;
        }

        public static (bool IsValid, string Error, IReadOnlyList<string> NormalizedPaths) ValidateRequest(GuardedCommitRequest? request)
        {
            if (request == null)
            {
                return (false, "Commit request is required.", Array.Empty<string>());
            }

            if (!request.ExplicitUserOptIn)
            {
                return (false, "Explicit user opt-in is required; background or silent commits are forbidden.", Array.Empty<string>());
            }

            if (string.IsNullOrWhiteSpace(request.CommitMessage))
            {
                return (false, "Commit message cannot be empty.", Array.Empty<string>());
            }

            if (request.CommitMessage.IndexOf('\0') >= 0)
            {
                return (false, "Commit message contains invalid characters.", Array.Empty<string>());
            }

            if (string.IsNullOrWhiteSpace(request.RepoPath))
            {
                return (false, "Repository path is required.", Array.Empty<string>());
            }

            string repoFull;
            try
            {
                repoFull = Path.GetFullPath(request.RepoPath);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is PathTooLongException || ex is NotSupportedException)
            {
                return (false, $"Invalid repository path: {ex.Message}", Array.Empty<string>());
            }

            if (!Directory.Exists(repoFull))
            {
                return (false, "Repository folder does not exist.", Array.Empty<string>());
            }

            if (request.RelativePaths == null || request.RelativePaths.Count == 0)
            {
                return (false, "At least one inspected file path must be explicitly selected.", Array.Empty<string>());
            }

            var normalized = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < request.RelativePaths.Count; i++)
            {
                string? raw = request.RelativePaths[i];
                if (!SnapshotRestoreService.ValidateRelativePath(raw, out string rel, out string relErr))
                {
                    return (false, $"Invalid file path '{raw}': {relErr}", Array.Empty<string>());
                }

                if (!GitWorkingTreeScanner.TryResolveContainedPath(repoFull, rel, out _))
                {
                    return (false, $"File path '{rel}' escapes the repository folder.", Array.Empty<string>());
                }

                if (seen.Add(rel))
                {
                    normalized.Add(rel);
                }
            }

            if (normalized.Count == 0)
            {
                return (false, "At least one inspected file path must be explicitly selected.", Array.Empty<string>());
            }

            return (true, string.Empty, Array.AsReadOnly(normalized.ToArray()));
        }

        public async Task<GuardedCommitResult> CommitInspectedFilesAsync(
            GuardedCommitRequest request,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            (bool isValid, string validationError, IReadOnlyList<string> normalizedPaths) = ValidateRequest(request);
            if (!isValid)
            {
                return new GuardedCommitResult(
                    succeeded: false,
                    request?.RepoKey ?? string.Empty,
                    request?.RepoPath ?? string.Empty,
                    branchName: string.Empty,
                    commitHash: string.Empty,
                    normalizedPaths,
                    exitCode: -1,
                    output: string.Empty,
                    validationError,
                    now);
            }

            string repoFull = Path.GetFullPath(request.RepoPath);
            string message = request.CommitMessage.Trim();
            SemaphoreSlim repoGate = _repoLocks.GetOrAdd(repoFull, _ => new SemaphoreSlim(1, 1));
            await repoGate.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                (int branchExit, string branchOut, string branchErr) = await RunGitAsync(
                    repoFull,
                    new[] { "symbolic-ref", "--short", "HEAD" },
                    ct).ConfigureAwait(false);
                if (branchExit != 0 || string.IsNullOrWhiteSpace(branchOut))
                {
                    string detail = branchErr.IndexOf("not a symbolic ref", StringComparison.OrdinalIgnoreCase) >= 0 || branchExit == 128
                        ? "Repository is in detached HEAD state; check out a branch before committing."
                        : (string.IsNullOrEmpty(branchErr) ? "Could not determine checked-out branch." : branchErr);
                    return new GuardedCommitResult(
                        succeeded: false,
                        request.RepoKey,
                        repoFull,
                        branchName: string.Empty,
                        commitHash: string.Empty,
                        normalizedPaths,
                        branchExit,
                        branchOut,
                        detail,
                        _clock());
                }

                string branchName = branchOut.Trim();

                var addArgs = new List<string>(normalizedPaths.Count + 2) { "add", "--" };
                addArgs.AddRange(normalizedPaths);
                (int addExit, string addOut, string addErr) = await RunGitAsync(repoFull, addArgs, ct).ConfigureAwait(false);
                if (addExit != 0)
                {
                    return new GuardedCommitResult(
                        succeeded: false,
                        request.RepoKey,
                        repoFull,
                        branchName,
                        commitHash: string.Empty,
                        normalizedPaths,
                        addExit,
                        addOut,
                        string.IsNullOrEmpty(addErr) ? $"Staging files failed (exit {addExit})." : addErr,
                        _clock());
                }

                var commitArgs = new List<string>(normalizedPaths.Count + 4) { "commit", "-m", message, "--" };
                commitArgs.AddRange(normalizedPaths);
                (int commitExit, string commitOut, string commitErr) = await RunGitAsync(repoFull, commitArgs, ct).ConfigureAwait(false);
                if (commitExit != 0)
                {
                    return new GuardedCommitResult(
                        succeeded: false,
                        request.RepoKey,
                        repoFull,
                        branchName,
                        commitHash: string.Empty,
                        normalizedPaths,
                        commitExit,
                        commitOut,
                        string.IsNullOrEmpty(commitErr)
                            ? (string.IsNullOrEmpty(commitOut) ? $"Git commit exited {commitExit}." : commitOut)
                            : commitErr,
                        _clock());
                }

                (int revExit, string revOut, _) = await RunGitAsync(
                    repoFull,
                    new[] { "rev-parse", "--short", "HEAD" },
                    ct).ConfigureAwait(false);
                string shortHash = revExit == 0 ? revOut.Trim() : string.Empty;

                return new GuardedCommitResult(
                    succeeded: true,
                    request.RepoKey,
                    repoFull,
                    branchName,
                    shortHash,
                    normalizedPaths,
                    exitCode: 0,
                    commitOut,
                    errorDetail: string.Empty,
                    _clock());
            }
            finally
            {
                repoGate.Release();
            }
        }

        private async Task<(int ExitCode, string StdOut, string StdErr)> RunGitAsync(
            string repoPath,
            IReadOnlyList<string> args,
            CancellationToken ct)
        {
            var psi = new ProcessStartInfo
            {
                FileName = _gitExecutable,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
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
                    return (-1, string.Empty, "Git process failed to start.");
                }
            }
            catch (Exception ex)
            {
                return (-1, string.Empty, ex.Message);
            }

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(_commandTimeout);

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

                return (-1, string.Empty, $"Git command timed out after {_commandTimeout.TotalSeconds:0.#} s.");
            }

            string stdOut = (await outTask.ConfigureAwait(false)).Trim();
            string stdErr = (await errTask.ConfigureAwait(false)).Trim();
            return (proc.ExitCode, stdOut, stdErr);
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
                // Best effort termination on timeout.
            }
        }
    }
}
