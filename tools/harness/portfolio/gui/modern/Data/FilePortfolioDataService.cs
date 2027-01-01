using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;

namespace PQShell.Modern.Data
{
    /// <summary>
    /// File/CLI-backed <see cref="IPortfolioDataService"/> reading existing portfolio artifacts with
    /// shared read access and delegating steering mutations to unchanged <c>pq.ps1</c>/<c>spec-draft.ps1</c>.
    /// </summary>
    public sealed class FilePortfolioDataService : IPortfolioDataService
    {
        private const string FallbackPortfolioDir = @"P:\WEB\sza-unified-rules\tools\harness\portfolio";

        private static readonly Regex AnsiEscapeRegex = new Regex(
            @"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\^_])",
            RegexOptions.Compiled);

        private static readonly Regex RowPattern = new Regex(
            @"^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex HeaderPattern = new Regex(
            @"^ticket\s+changed\s+status$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StatusPattern = new Regex(
            @"^(?:(?:\d{4}|\d{2})-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?\s+)?(?<status>In Progress|[A-Za-z]+)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TargetStopPattern = new Regex(
            @"^STOP-(worker|repo|agent)__(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TicketStopPattern = new Regex(
            @"^STOP-ticket__(.+?)__(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex WorkerFilePattern = new Regex(
            @"^worker-(\d+)\.json$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly HashSet<string> ValidStopLevels = new HashSet<string>(
            new[] { "drain", "pass", "halt", "kill" },
            StringComparer.Ordinal);

        private readonly string? _portfolioRootOverride;
        private readonly string? _pqScriptPathOverride;
        private readonly string? _specDraftScriptPathOverride;
        private readonly string? _updateScriptPathOverride;
        private readonly string? _pwshExePathOverride;
        private readonly bool _hasCustomScriptRunner;
        private readonly Func<string, IReadOnlyList<string>, CancellationToken, Task<PortfolioCliResult>> _scriptRunner;

        public FilePortfolioDataService(
            string? portfolioRootOverride = null,
            string? pqScriptPathOverride = null,
            string? specDraftScriptPathOverride = null,
            string? pwshExePathOverride = null,
            Func<string, IReadOnlyList<string>, CancellationToken, Task<PortfolioCliResult>>? scriptRunner = null)
            : this(portfolioRootOverride, pqScriptPathOverride, specDraftScriptPathOverride, pwshExePathOverride, scriptRunner, updateScriptPathOverride: null)
        {
        }

        public FilePortfolioDataService(
            string? portfolioRootOverride,
            string? pqScriptPathOverride,
            string? specDraftScriptPathOverride,
            string? pwshExePathOverride,
            Func<string, IReadOnlyList<string>, CancellationToken, Task<PortfolioCliResult>>? scriptRunner,
            string? updateScriptPathOverride)
        {
            _portfolioRootOverride = string.IsNullOrWhiteSpace(portfolioRootOverride)
                ? null
                : Path.GetFullPath(portfolioRootOverride);
            _pqScriptPathOverride = string.IsNullOrWhiteSpace(pqScriptPathOverride)
                ? null
                : pqScriptPathOverride;
            _specDraftScriptPathOverride = string.IsNullOrWhiteSpace(specDraftScriptPathOverride)
                ? null
                : specDraftScriptPathOverride;
            _updateScriptPathOverride = string.IsNullOrWhiteSpace(updateScriptPathOverride)
                ? null
                : updateScriptPathOverride;
            _pwshExePathOverride = string.IsNullOrWhiteSpace(pwshExePathOverride)
                ? null
                : pwshExePathOverride;
            _hasCustomScriptRunner = scriptRunner != null;
            _scriptRunner = scriptRunner ?? RunScriptSilentDefaultAsync;
        }

        public string PortfolioRoot => _portfolioRootOverride ?? ModernUiStateStore.ResolvePortfolioRoot();

        public string DataSourceName => "file+cli";

        public string PqScriptPath => ResolvePqScriptPath();

        /// <summary>Set by a shell with a desktop: "Run now" then opens a visible agent window.</summary>
        public Func<string, PortfolioCliResult>? TicketWindowLauncher { get; set; }

        public string SpecDraftScriptPath => ResolveSpecDraftScriptPath();

        public string UpdateScriptPath => ResolveUpdateScriptPath();

        public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            ParsedRegistry registry = ReadRegistryInternal();
            PortfolioQueueSnapshot queue = ReadQueueInternal(registry);
            List<PortfolioRepoItem> repos = BuildRepos(registry, queue);
            List<PortfolioWorkerItem> workers = ReadWorkersInternal();
            List<PortfolioPassItem> passes = ReadRecentPassesInternal(Math.Max(1, recentPassLimit));
            PortfolioStopState stopState = ReadStopStateInternal();
            List<PortfolioProviderItem> providers = BuildProviders(registry, workers, stopState);

            var snapshot = new PortfolioSnapshot
            {
                PortfolioRoot = PortfolioRoot,
                DataSourceName = DataSourceName,
                CapturedAtUtc = DateTimeOffset.UtcNow,
                QueueOrder = registry.QueueOrder,
                Repositories = repos,
                Queue = queue,
                Workers = workers,
                RecentPasses = passes,
                Providers = providers,
                StopState = stopState
            };
            return Task.FromResult(snapshot);
        }

        public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            ParsedRegistry registry = ReadRegistryInternal();
            PortfolioQueueSnapshot queue = ReadQueueInternal(registry);
            IReadOnlyList<PortfolioRepoItem> result = BuildRepos(registry, queue);
            return Task.FromResult(result);
        }

        public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            ParsedRegistry registry = ReadRegistryInternal();
            return Task.FromResult(ReadQueueInternal(registry));
        }

        public Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            IReadOnlyList<PortfolioWorkerItem> result = ReadWorkersInternal();
            return Task.FromResult(result);
        }

        public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            IReadOnlyList<PortfolioPassItem> result = ReadRecentPassesInternal(Math.Max(1, count));
            return Task.FromResult(result);
        }

        public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            ParsedRegistry registry = ReadRegistryInternal();
            List<PortfolioWorkerItem> workers = ReadWorkersInternal();
            PortfolioStopState stopState = ReadStopStateInternal();
            IReadOnlyList<PortfolioProviderItem> result = BuildProviders(registry, workers, stopState);
            return Task.FromResult(result);
        }

        public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            return Task.FromResult(ReadStopStateInternal());
        }

        public async Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default)
        {
            string[] args = probe ? new[] { "releases", "-Probe", "-Json" } : new[] { "releases", "-Json" };
            PortfolioCliResult res = await RunPqCommandAsync(args, ct).ConfigureAwait(false);
            if (!res.Success)
            {
                return new PortfolioReleasesSnapshot
                {
                    Ok = false,
                    Probed = probe,
                    ErrorText = $"pq {string.Join(" ", args)} failed (exit {res.ExitCode}): {res.Message}"
                };
            }

            ParsedRegistry registry = ReadRegistryInternal();
            var currentReleases = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (RawRepoEntry repo in registry.Repos)
            {
                string marker = ReadCurrentNextRelease(repo.Path);
                if (!string.IsNullOrEmpty(marker))
                {
                    currentReleases[repo.Key] = marker;
                }
            }

            return ParseReleasesJson(res.Output, probed: probe, currentReleaseByKey: currentReleases);
        }

        public async Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default)
        {
            PortfolioCliResult res = await RunPqCommandAsync(new[] { "dry-run", "-All", "-Json" }, ct).ConfigureAwait(false);
            if (!res.Success)
            {
                return new PortfolioDryRunSnapshot
                {
                    Ok = false,
                    ErrorText = $"pq dry-run -All -Json failed (exit {res.ExitCode}): {res.Message}",
                    RawText = res.Output
                };
            }

            return ParseDryRunJson(res.Output);
        }

        public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default)
        {
            return RunPqCommandAsync(new[] { "pause" }, ct);
        }

        public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default)
        {
            return RunPqCommandAsync(new[] { "resume" }, ct);
        }

        public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default)
        {
            var args = new List<string> { "stop" };
            if (!string.IsNullOrWhiteSpace(level))
            {
                string normalizedLevel = level.Trim().ToLowerInvariant();
                if (!ValidStopLevels.Contains(normalizedLevel))
                {
                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = 2,
                        ErrorOutput = $"Invalid stop level: {level}"
                    });
                }
                args.Add("-Level");
                args.Add(normalizedLevel);
            }

            if (!string.IsNullOrWhiteSpace(targetKind) && !string.IsNullOrWhiteSpace(target))
            {
                string switchName = targetKind.Trim().ToLowerInvariant() switch
                {
                    "worker" => "-Worker",
                    "repo" => "-Repo",
                    "agent" => "-Agent",
                    "ticket" => "-Ticket",
                    _ => string.Empty
                };
                if (string.IsNullOrEmpty(switchName))
                {
                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = 2,
                        ErrorOutput = $"Invalid stop target kind: {targetKind}"
                    });
                }
                args.Add(switchName);
                args.Add(target.Trim());
            }

            return RunPqCommandAsync(args, ct);
        }

        public Task<PortfolioCliResult> CancelStopAsync(string? targetKind = null, string? target = null, CancellationToken ct = default)
        {
            var args = new List<string> { "stop", "-Cancel" };
            if (!string.IsNullOrWhiteSpace(targetKind) && !string.IsNullOrWhiteSpace(target))
            {
                string switchName = targetKind.Trim().ToLowerInvariant() switch
                {
                    "worker" => "-Worker",
                    "repo" => "-Repo",
                    "agent" => "-Agent",
                    "ticket" => "-Ticket",
                    _ => string.Empty
                };
                if (string.IsNullOrEmpty(switchName))
                {
                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = 2,
                        ErrorOutput = $"Invalid stop target kind: {targetKind}"
                    });
                }
                args.Add(switchName);
                args.Add(target.Trim());
            }

            return RunPqCommandAsync(args, ct);
        }

        public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Repository key is required."
                });
            }
            string verb = hold ? "hold" : "release";
            return RunPqCommandAsync(new[] { verb, repoKey.Trim() }, ct);
        }

        public async Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(target))
            {
                return new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Target is required."
                };
            }

            string clean = target.Trim();
            string verb = hold ? "hold" : "release";
            PortfolioCliResult res = await RunPqCommandAsync(new[] { verb, clean }, ct).ConfigureAwait(false);
            if (!hold
                && !clean.Contains(':')
                && res.Success
                && res.Output.IndexOf("is not held", StringComparison.OrdinalIgnoreCase) < 0
                && res.Output.IndexOf("no change", StringComparison.OrdinalIgnoreCase) < 0)
            {
                PortfolioCliResult syncRes = await SyncQueueAsync(ct).ConfigureAwait(false);
                if (!syncRes.Success)
                {
                    res.Output = string.Concat(
                        (res.Output ?? string.Empty).Trim(),
                        $"{Environment.NewLine}Released hold on '{clean}', but queue sync failed (exit {syncRes.ExitCode}): {syncRes.Message}");
                }
            }
            return res;
        }

        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default)
        {
            return RunPqCommandAsync(new[] { "arrange" }, ct);
        }

        public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default)
        {
            if (orderedRepoKeys == null || orderedRepoKeys.Count == 0)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "At least one repository key is required."
                });
            }
            string[] clean = orderedRepoKeys
                .Where(k => !string.IsNullOrWhiteSpace(k))
                .Select(k => k.Trim())
                .ToArray();
            if (clean.Length == 0)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "At least one repository key is required."
                });
            }
            return RunPqCommandAsync(new[] { "rank", "-Order", string.Join(",", clean) }, ct);
        }

        public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(target) || !target.Contains(':'))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "A ticket target ('repo:id') is required."
                });
            }
            string clean = target.Trim();
            // The charset check keeps the target safe inside the window's PowerShell command line.
            if (TicketWindowLauncher != null && Regex.IsMatch(clean, @"^[\w.-]+:[\w.-]+$"))
            {
                return Task.FromResult(TicketWindowLauncher(clean));
            }
            return RunPqCommandAsync(new[] { "start", "-Ticket", clean }, ct);
        }

        public Task<PortfolioCliResult> ClearTicketNotBeforeAsync(string repoKey, string ticketId, CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(repoKey) || string.IsNullOrWhiteSpace(ticketId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Repository key and ticket id are required."
                });
            }
            string? specPath = FindTicketSpecPath(repoKey, ticketId);
            if (string.IsNullOrWhiteSpace(specPath) || !File.Exists(specPath))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Spec file for '{repoKey.Trim()}:{ticketId.Trim()}' was not found."
                });
            }
            try
            {
                string raw = File.ReadAllText(specPath, Encoding.UTF8);
                string eol = raw.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
                bool trailingNewline = raw.EndsWith("\n", StringComparison.Ordinal);
                string[] lines = raw.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
                if (trailingNewline && lines.Length > 0 && lines[lines.Length - 1].Length == 0)
                {
                    Array.Resize(ref lines, lines.Length - 1);
                }
                var kept = new List<string>(lines.Length);
                int removed = 0;
                var notBeforeRx = new Regex(@"^\s*(?:\*\*)?Not\s+before\s*:(?:\*\*)?", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
                foreach (string line in lines)
                {
                    if (notBeforeRx.IsMatch(line))
                    {
                        removed++;
                        continue;
                    }
                    kept.Add(line);
                }
                if (removed > 0)
                {
                    string updated = string.Join(eol, kept) + (trailingNewline ? eol : string.Empty);
                    File.WriteAllText(specPath, updated, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
                }
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 0,
                    Output = removed > 0
                        ? $"Cleared Not before from {repoKey.Trim()}:{ticketId.Trim()}."
                        : $"No Not before line found in {repoKey.Trim()}:{ticketId.Trim()}."
                });
            }
            catch (Exception ex)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = ex.Message
                });
            }
        }

        public Task<PortfolioCliResult> ReleaseStaleLeaseAsync(string repoKey, string ticketId, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Repository key is required."
                });
            }
            if (string.IsNullOrWhiteSpace(ticketId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Ticket id is required."
                });
            }
            ParsedRegistry registry = ReadRegistryInternal();
            RawRepoEntry? repo = registry.Repos.FirstOrDefault(r => string.Equals(r.Key, repoKey.Trim(), StringComparison.Ordinal));
            string? projectRoot = repo != null && !string.IsNullOrWhiteSpace(repo.Path) ? repo.Path : null;
            if (!_hasCustomScriptRunner && string.IsNullOrWhiteSpace(projectRoot))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Repository '{repoKey.Trim()}' was not found in the portfolio registry or has no path."
                });
            }
            var args = new List<string> { "-Verb", "Release", "-Id", ticketId.Trim() };
            string leaseScript = ResolveTicketLeaseScriptPath();
            if (_hasCustomScriptRunner)
            {
                return _scriptRunner(leaseScript, args, ct);
            }
            return RunScriptSilentInProjectAsync(leaseScript, projectRoot!, args, ct);
        }

        public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default)
        {
            return RunPqCommandAsync(new[] { "sync" }, ct);
        }

        public string? FindTicketSpecPath(string repoKey, string ticketId)
        {
            if (string.IsNullOrWhiteSpace(repoKey) || string.IsNullOrWhiteSpace(ticketId))
            {
                return null;
            }
            ParsedRegistry registry = ReadRegistryInternal();
            RawRepoEntry? repo = registry.Repos.FirstOrDefault(r => string.Equals(r.Key, repoKey.Trim(), StringComparison.Ordinal));
            if (repo == null || string.IsNullOrWhiteSpace(repo.Path))
            {
                return null;
            }

            string id = ticketId.Trim();
            string planDir = Path.Combine(repo.Path, "PLAN");
            string catalogPath = Path.Combine(planDir, "spec-catalog.jsonl");
            if (File.Exists(catalogPath))
            {
                try
                {
                    foreach (string line in TicketLedgerSource.ReadText(catalogPath).Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        JsonElement el = doc.RootElement;
                        if (string.Equals(GetString(el, "id"), id, StringComparison.OrdinalIgnoreCase))
                        {
                            string specRel = GetString(el, "file");
                            if (!string.IsNullOrWhiteSpace(specRel))
                            {
                                string full = Path.IsPathFullyQualified(specRel)
                                    ? specRel
                                    : Path.Combine(repo.Path, specRel.Replace('/', Path.DirectorySeparatorChar));
                                if (File.Exists(full))
                                {
                                    return full;
                                }
                            }
                        }
                    }
                }
                catch
                {
                    // Fall through to folder scan.
                }
            }

            foreach (string folder in new[] { planDir, Path.Combine(planDir, "DONE") })
            {
                if (!Directory.Exists(folder))
                {
                    continue;
                }
                try
                {
                    string[] hits = PqFileEngineBridge.ListFiles(folder, $"{id}_*.md");
                    if (hits.Length > 0)
                    {
                        return hits[0];
                    }
                }
                catch
                {
                    // Ignore unreadable folder.
                }
            }
            return null;
        }

        public string GetPortfolioQueuePath()
        {
            return GetQueueFilePath(ReadRegistryInternal());
        }

        public Task<PortfolioCliResult> OpenPortfolioQueueAsync(bool init = false, CancellationToken ct = default)
        {
            return RunPqCommandAsync(init ? new[] { "queue", "-Init" } : new[] { "queue" }, ct);
        }

        public string? GetProjectTicketQueuePath(string repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return null;
            }
            ParsedRegistry registry = ReadRegistryInternal();
            RawRepoEntry? repo = registry.Repos.FirstOrDefault(r => string.Equals(r.Key, repoKey.Trim(), StringComparison.Ordinal));
            if (repo == null || string.IsNullOrWhiteSpace(repo.Path))
            {
                return null;
            }
            return Path.Combine(repo.Path, "PLAN", "RELEASE_QUEUE.md");
        }

        public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo)
        {
            if (releaseRepo == null || !releaseRepo.HasLedger || string.IsNullOrWhiteSpace(releaseRepo.Path) || string.IsNullOrWhiteSpace(releaseRepo.Dir))
            {
                return null;
            }
            return Path.Combine(releaseRepo.Path, releaseRepo.Dir.Replace('/', Path.DirectorySeparatorChar), "RELEASES.md");
        }

        public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoKey) || string.IsNullOrWhiteSpace(ticketId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Repository key and ticket id are required."
                });
            }
            string verb = pin ? "pin" : "unpin";
            string target = string.Concat(repoKey.Trim(), ":", ticketId.Trim());
            return RunPqCommandAsync(new[] { verb, target }, ct);
        }

        public Task<PortfolioCliResult> MoveQueueRowAsync(
            string target,
            string mode,
            string? anchorTarget = null,
            CancellationToken ct = default)
        {
            if (!TryNormalizeQueueTicketTarget(target, out string cleanTarget))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Invalid move target '{target ?? string.Empty}'. Expected '<repo>:<id>' with no whitespace or '#'."
                });
            }

            string modeSwitch = (mode ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "up" => "-Up",
                "down" => "-Down",
                "top" => "-Top",
                "bottom" => "-Bottom",
                "before" => "-Before",
                "after" => "-After",
                _ => string.Empty
            };
            if (modeSwitch.Length == 0)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Invalid move mode '{mode ?? string.Empty}'. Expected Up, Down, Top, Bottom, Before, or After."
                });
            }

            bool needsAnchor = string.Equals(modeSwitch, "-Before", StringComparison.Ordinal)
                || string.Equals(modeSwitch, "-After", StringComparison.Ordinal);

            if (needsAnchor)
            {
                if (!TryNormalizeQueueTicketTarget(anchorTarget, out string cleanAnchor))
                {
                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = 2,
                        ErrorOutput = $"Move mode '{mode}' requires a valid anchor target ('<repo>:<id>')."
                    });
                }
                if (string.Equals(cleanTarget, cleanAnchor, StringComparison.OrdinalIgnoreCase))
                {
                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = 2,
                        ErrorOutput = $"Anchor target '{cleanAnchor}' cannot be the same as move target '{cleanTarget}'."
                    });
                }
                return RunPqCommandAsync(new[] { "move", cleanTarget, modeSwitch, cleanAnchor }, ct);
            }

            if (!string.IsNullOrWhiteSpace(anchorTarget))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Anchor target is only valid for Before and After modes."
                });
            }

            return RunPqCommandAsync(new[] { "move", cleanTarget, modeSwitch }, ct);
        }

        private static bool TryNormalizeQueueTicketTarget(string? raw, out string normalized)
        {
            normalized = string.Empty;
            if (string.IsNullOrWhiteSpace(raw))
            {
                return false;
            }
            string clean = raw.Trim();
            if (clean.IndexOf('#') >= 0)
            {
                return false;
            }
            for (int i = 0; i < clean.Length; i++)
            {
                if (char.IsWhiteSpace(clean[i]))
                {
                    return false;
                }
            }
            int colon = clean.IndexOf(':');
            if (colon <= 0 || colon >= clean.Length - 1 || clean.IndexOf(':', colon + 1) >= 0)
            {
                return false;
            }
            string idPart = clean.Substring(colon + 1);
            if (string.Equals(idPart, "*", StringComparison.Ordinal))
            {
                return false;
            }
            normalized = clean;
            return true;
        }

        public async Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default)
        {
            if (request == null)
            {
                return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "Draft request is required." };
            }
            if (string.IsNullOrWhiteSpace(request.ProjectKey))
            {
                return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "ProjectKey is required." };
            }

            string trimmedSlug = (request.Slug ?? string.Empty).Trim();
            string tempFile = Path.Combine(Path.GetTempPath(), $"pq_spec_{Guid.NewGuid():N}.txt");
            var utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
            File.WriteAllText(tempFile, request.TextContent ?? string.Empty, utf8NoBom);

            var args = new List<string>
            {
                "-Project", request.ProjectKey.Trim()
            };
            if (!string.IsNullOrWhiteSpace(trimmedSlug))
            {
                args.Add("-Slug");
                args.Add(trimmedSlug);
            }
            args.Add("-TextFile");
            args.Add(tempFile);

            if (!string.IsNullOrWhiteSpace(request.Complexity))
            {
                args.Add("-Complexity");
                args.Add(request.Complexity.Trim());
            }

            if (request.Pin)
            {
                args.Add("-Pin");
            }
            else if (trimmedSlug.StartsWith("hotfix-", StringComparison.OrdinalIgnoreCase))
            {
                args.Add("-NoPin");
            }

            if (request.AllowClosedDuplicate)
            {
                args.Add("-AllowClosedDuplicate");
            }

            if (request.Attachments != null && request.Attachments.Count > 0)
            {
                string[] clean = request.Attachments
                    .Where(a => !string.IsNullOrWhiteSpace(a))
                    .Select(a => a.Trim())
                    .ToArray();
                if (clean.Length > 0)
                {
                    args.Add("-Attach");
                    args.Add(string.Join(";", clean));
                }
            }

            try
            {
                return await _scriptRunner(ResolveSpecDraftScriptPath(), args, ct).ConfigureAwait(false);
            }
            finally
            {
                try
                {
                    if (File.Exists(tempFile))
                    {
                        File.Delete(tempFile);
                    }
                }
                catch
                {
                    // Best-effort cleanup of temp payload file.
                }
            }
        }

        public Task<PortfolioCliResult> UpdateTicketStatusAsync(
            string repoKey,
            string ticketId,
            string newStatus,
            string? statusNote = null,
            string? expectedStatus = null,
            CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Repository key is required."
                });
            }
            if (string.IsNullOrWhiteSpace(ticketId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Ticket id is required."
                });
            }
            if (string.IsNullOrWhiteSpace(newStatus))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "New status is required."
                });
            }

            ParsedRegistry registry = ReadRegistryInternal();
            RawRepoEntry? repo = registry.Repos.FirstOrDefault(r => string.Equals(r.Key, repoKey.Trim(), StringComparison.Ordinal));
            string? projectRoot = repo != null && !string.IsNullOrWhiteSpace(repo.Path) ? repo.Path : null;

            if (!_hasCustomScriptRunner && string.IsNullOrWhiteSpace(projectRoot))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Repository '{repoKey.Trim()}' was not found in the portfolio registry or has no path."
                });
            }

            var args = new List<string>
            {
                "-Id", ticketId.Trim(),
                "-Status", newStatus.Trim()
            };
            if (statusNote != null)
            {
                args.Add("-StatusNote");
                args.Add(statusNote);
            }
            if (!string.IsNullOrWhiteSpace(expectedStatus))
            {
                args.Add("-ExpectedStatus");
                args.Add(expectedStatus.Trim());
            }

            string updateScript = ResolveUpdateScriptPath();
            if (_hasCustomScriptRunner)
            {
                return _scriptRunner(updateScript, args, ct);
            }

            return RunScriptSilentInProjectAsync(updateScript, projectRoot!, args, ct);
        }

        public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default)
        {
            IReadOnlyList<string> args = arguments ?? Array.Empty<string>();
            return _scriptRunner(ResolvePqScriptPath(), args, ct);
        }

        public static string StripAnsi(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return text ?? string.Empty;
            }
            if (text.IndexOf('\x1B') < 0)
            {
                return text;
            }
            return AnsiEscapeRegex.Replace(text, string.Empty);
        }

        public static string BuildEncodedCommand(string scriptPath, IReadOnlyList<string> arguments)
        {
            var sb = new StringBuilder();
            sb.Append("[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); ");
            sb.Append("if (Get-Variable -Name PSStyle -ErrorAction Ignore) { $PSStyle.OutputRendering = 'PlainText' }; & ");
            sb.Append(QuotePsLiteral(scriptPath));
            if (arguments != null)
            {
                foreach (string arg in arguments)
                {
                    sb.Append(' ');
                    sb.Append(Regex.IsMatch(arg, @"^-[A-Za-z]+$") ? arg : QuotePsLiteral(arg));
                }
            }
            sb.Append("; exit $LASTEXITCODE");
            return Convert.ToBase64String(Encoding.Unicode.GetBytes(sb.ToString()));
        }

        public static PortfolioReleasesSnapshot ParseReleasesJson(
            string? json,
            bool probed = false,
            IReadOnlyDictionary<string, string>? currentReleaseByKey = null)
        {
            if (string.IsNullOrWhiteSpace(json))
            {
                return new PortfolioReleasesSnapshot
                {
                    Ok = false,
                    Probed = probed,
                    ErrorText = "pq releases -Json returned empty output."
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object
                    || !root.TryGetProperty("repos", out JsonElement reposEl)
                    || reposEl.ValueKind != JsonValueKind.Array)
                {
                    return new PortfolioReleasesSnapshot
                    {
                        Ok = false,
                        Probed = probed,
                        ErrorText = "pq releases -Json gave no 'repos' array."
                    };
                }

                var knownKinds = new HashSet<string>(
                    PortfolioReleasesSnapshot.ChannelColumns.Select(c => c.Kind),
                    StringComparer.Ordinal);
                var snap = new PortfolioReleasesSnapshot
                {
                    Ok = true,
                    Probed = probed,
                    ReadAtUtc = DateTimeOffset.UtcNow
                };

                foreach (JsonElement e in reposEl.EnumerateArray())
                {
                    if (e.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string key = GetString(e, "key");
                    string curRel = string.Empty;
                    if (currentReleaseByKey != null && currentReleaseByKey.TryGetValue(key, out string? mapped))
                    {
                        curRel = mapped;
                    }

                    var item = new PortfolioReleaseRepoItem
                    {
                        Key = key,
                        Path = GetString(e, "path"),
                        Dir = GetString(e, "dir"),
                        CurrentRelease = curRel,
                        HasLedger = GetBool(e, "hasLedger", false),
                        ErrorText = GetString(e, "error")
                    };

                    if (e.TryGetProperty("lastBuild", out JsonElement lb) && lb.ValueKind == JsonValueKind.Object)
                    {
                        item.LastBuild = $"{GetString(lb, "version")} {GetString(lb, "kind")}".Trim();
                        item.LastBuildAt = DayPrefix(GetString(lb, "builtAt"));
                    }

                    var buildsTip = new StringBuilder();
                    if (e.TryGetProperty("builds", out JsonElement buildsEl) && buildsEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement b in buildsEl.EnumerateArray())
                        {
                            if (buildsTip.Length > 0)
                            {
                                buildsTip.AppendLine();
                            }
                            buildsTip.Append($"{GetString(b, "package")}/{GetString(b, "flavor")} {GetString(b, "kind")} {GetString(b, "version")}  {GetString(b, "builtAt").Replace("T", " ")}");
                        }
                    }
                    item.BuildsTip = buildsTip.ToString();

                    if (e.TryGetProperty("unpublished", out JsonElement unpubEl) && unpubEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement u in unpubEl.EnumerateArray())
                        {
                            item.Unpublished.Add($"{GetString(u, "package")}/{GetString(u, "flavor")} {GetString(u, "version")} built {DayPrefix(GetString(u, "builtAt"))}");
                        }
                    }

                    if (e.TryGetProperty("warnings", out JsonElement warnEl) && warnEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement w in warnEl.EnumerateArray())
                        {
                            if (w.ValueKind == JsonValueKind.String)
                            {
                                string text = w.GetString() ?? string.Empty;
                                if (!string.IsNullOrEmpty(text))
                                {
                                    item.Warnings.Add(text);
                                }
                            }
                        }
                    }

                    var byColumn = new Dictionary<string, List<JsonElement>>(StringComparer.Ordinal);
                    if (e.TryGetProperty("channels", out JsonElement channelsEl) && channelsEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement c in channelsEl.EnumerateArray())
                        {
                            string kind = GetString(c, "kind");
                            string col = knownKinds.Contains(kind) && kind != "other" ? kind : "other";
                            if (!byColumn.TryGetValue(col, out List<JsonElement>? list))
                            {
                                list = new List<JsonElement>();
                                byColumn[col] = list;
                            }
                            list.Add(c);
                        }
                    }

                    foreach (KeyValuePair<string, List<JsonElement>> kv in byColumn)
                    {
                        var texts = new List<string>();
                        var tips = new List<string>();
                        int severity = 0;

                        foreach (JsonElement c in kv.Value)
                        {
                            string label = kv.Value.Count > 1 ? GetString(c, "key") + " " : string.Empty;
                            string liveVer = string.Empty;
                            string liveAt = string.Empty;
                            if (c.TryGetProperty("live", out JsonElement liveEl) && liveEl.ValueKind == JsonValueKind.Object)
                            {
                                liveVer = GetString(liveEl, "version");
                                liveAt = DayPrefix(GetString(liveEl, "at"));
                            }

                            var flight = new List<string>();
                            if (c.TryGetProperty("inFlight", out JsonElement flightEl) && flightEl.ValueKind == JsonValueKind.Array)
                            {
                                foreach (JsonElement f in flightEl.EnumerateArray())
                                {
                                    flight.Add($"{GetString(f, "version")} {GetString(f, "state")}".Trim());
                                }
                            }

                            string piece = label + (string.IsNullOrEmpty(liveVer) ? "-" : liveVer);
                            if (flight.Count > 0)
                            {
                                piece += " -> " + string.Join(", ", flight);
                            }
                            texts.Add(piece);

                            string status = GetString(c, "status");
                            string tip = $"{GetString(c, "key")} ({GetString(c, "package")}): {status}";
                            if (!string.IsNullOrEmpty(liveVer))
                            {
                                tip += $"; live {liveVer} since {liveAt}";
                            }
                            if (flight.Count > 0)
                            {
                                tip += "; in flight " + string.Join(", ", flight);
                            }
                            tips.Add(tip);
                            severity = Math.Max(severity, ReleaseSeverityOf(status));
                        }

                        item.Channels[kv.Key] = new PortfolioReleaseChannelCell
                        {
                            Kind = kv.Key,
                            Text = string.Join("; ", texts),
                            Tip = string.Join(Environment.NewLine, tips),
                            Severity = severity,
                            StatusBadge = PortfolioReleaseChannelCell.BadgeForSeverity(severity)
                        };
                    }

                    snap.Repos.Add(item);
                }

                return snap;
            }
            catch (JsonException ex)
            {
                return new PortfolioReleasesSnapshot
                {
                    Ok = false,
                    Probed = probed,
                    ErrorText = $"pq releases -Json gave unreadable JSON ({ex.Message})"
                };
            }
        }

        public static PortfolioDryRunSnapshot ParseDryRunJson(string? json)
        {
            if (string.IsNullOrWhiteSpace(json))
            {
                return new PortfolioDryRunSnapshot
                {
                    Ok = false,
                    ErrorText = "pq dry-run -All -Json returned empty output."
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return new PortfolioDryRunSnapshot
                    {
                        Ok = false,
                        ErrorText = "pq dry-run -All -Json did not return a JSON object.",
                        RawText = json
                    };
                }

                string order = GetString(root, "order");
                var snap = new PortfolioDryRunSnapshot
                {
                    Ok = true,
                    Order = string.IsNullOrEmpty(order) ? "rank" : order,
                    RawText = json,
                    CapturedAtUtc = DateTimeOffset.UtcNow
                };

                if (root.TryGetProperty("rows", out JsonElement rowsEl) && rowsEl.ValueKind == JsonValueKind.Array)
                {
                    int seq = 0;
                    foreach (JsonElement r in rowsEl.EnumerateArray())
                    {
                        if (r.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        seq++;
                        int n = (int)GetDouble(r, "n", seq);
                        string state = GetString(r, "state");
                        string reason = GetString(r, "reason");
                        string stateText = GetString(r, "stateText");
                        if (string.IsNullOrEmpty(stateText))
                        {
                            stateText = string.IsNullOrEmpty(reason) ? state : $"{state} ({reason})";
                        }
                        bool held = GetBool(r, "held", false)
                            || state.IndexOf("held", StringComparison.OrdinalIgnoreCase) >= 0
                            || reason.IndexOf("hold", StringComparison.OrdinalIgnoreCase) >= 0;
                        bool pinned = GetBool(r, "pinned", false)
                            || state.IndexOf("pin", StringComparison.OrdinalIgnoreCase) >= 0
                            || reason.IndexOf("pin", StringComparison.OrdinalIgnoreCase) >= 0;
                        bool muted = GetBool(r, "muted", false)
                            || held
                            || string.Equals(state, "blocked", StringComparison.OrdinalIgnoreCase)
                            || string.Equals(state, "skip", StringComparison.OrdinalIgnoreCase)
                            || string.Equals(state, "idle", StringComparison.OrdinalIgnoreCase);

                        snap.Rows.Add(new PortfolioWalkRow
                        {
                            N = n > 0 ? n : seq,
                            Repo = GetString(r, "repo"),
                            Id = GetString(r, "id"),
                            Title = GetString(r, "title"),
                            Status = GetString(r, "status"),
                            Kind = GetString(r, "kind"),
                            State = state,
                            StateText = stateText,
                            Frees = (int)GetDouble(r, "frees", 0),
                            Muted = muted,
                            Held = held,
                            Pinned = pinned
                        });
                    }
                }

                return snap;
            }
            catch (JsonException ex)
            {
                return new PortfolioDryRunSnapshot
                {
                    Ok = false,
                    ErrorText = $"pq dry-run -All -Json gave unreadable JSON ({ex.Message})",
                    RawText = json
                };
            }
        }

        private static int ReleaseSeverityOf(string status)
        {
            return (status ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "live" => 1,
                "pending" or "submitted" => 2,
                "withdrawn" => 3,
                "blocked" or "rejected" => 4,
                _ => 0
            };
        }

        private static string DayPrefix(string iso)
        {
            if (string.IsNullOrEmpty(iso))
            {
                return string.Empty;
            }
            return iso.Length >= 10 ? iso.Substring(0, 10) : iso;
        }

        private static string ReadCurrentNextRelease(string repoPath)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return string.Empty;
            }
            string path = Path.Combine(repoPath, "PLAN", "RELEASE_QUEUE.md");
            if (!File.Exists(path))
            {
                return string.Empty;
            }
            try
            {
                foreach (string line in ReadSharedText(path).Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
                {
                    Match m = Regex.Match(line, @"current-next-release\s*:\s*(\d+)", RegexOptions.IgnoreCase);
                    if (m.Success)
                    {
                        return m.Groups[1].Value;
                    }
                }
            }
            catch
            {
                // Fail-soft on unreadable queue marker.
            }
            return string.Empty;
        }

        private static string QuotePsLiteral(string value)
        {
            return string.Concat("'", (value ?? string.Empty).Replace("'", "''"), "'");
        }

        private string ResolvePqScriptPath()
        {
            if (!string.IsNullOrWhiteSpace(_pqScriptPathOverride))
            {
                return _pqScriptPathOverride;
            }
            string? envScript = Environment.GetEnvironmentVariable("SZA_PQ_SCRIPT");
            if (!string.IsNullOrWhiteSpace(envScript) && File.Exists(envScript))
            {
                return Path.GetFullPath(envScript);
            }

            DirectoryInfo? dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                string direct = Path.Combine(dir.FullName, "pq.ps1");
                if (File.Exists(direct))
                {
                    return direct;
                }
                string nested = Path.Combine(dir.FullName, "tools", "harness", "portfolio", "pq.ps1");
                if (File.Exists(nested))
                {
                    return nested;
                }
                dir = dir.Parent;
            }

            return Path.Combine(FallbackPortfolioDir, "pq.ps1");
        }

        private string ResolveSpecDraftScriptPath()
        {
            if (!string.IsNullOrWhiteSpace(_specDraftScriptPathOverride))
            {
                return _specDraftScriptPathOverride;
            }
            string pqPath = ResolvePqScriptPath();
            string? dir = Path.GetDirectoryName(pqPath);
            if (string.IsNullOrEmpty(dir))
            {
                dir = FallbackPortfolioDir;
            }
            return Path.Combine(dir, "spec-draft.ps1");
        }

        private string ResolveUpdateScriptPath()
        {
            if (!string.IsNullOrWhiteSpace(_updateScriptPathOverride))
            {
                return _updateScriptPathOverride;
            }
            string pqPath = ResolvePqScriptPath();
            string? dir = Path.GetDirectoryName(pqPath);
            if (string.IsNullOrEmpty(dir))
            {
                dir = FallbackPortfolioDir;
            }
            return Path.GetFullPath(Path.Combine(dir, "..", "spec_catalog", "update.ps1"));
        }

        private string ResolveTicketLeaseScriptPath()
        {
            string pqPath = ResolvePqScriptPath();
            string? dir = Path.GetDirectoryName(pqPath);
            if (string.IsNullOrEmpty(dir))
            {
                dir = FallbackPortfolioDir;
            }
            return Path.GetFullPath(Path.Combine(dir, "..", "locks", "ticket-lease.ps1"));
        }

        private string ResolvePwshExe()
        {
            if (!string.IsNullOrWhiteSpace(_pwshExePathOverride))
            {
                return _pwshExePathOverride;
            }
            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string[] candidates =
            {
                Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"),
                Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe")
            };
            foreach (string candidate in candidates)
            {
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
            return "pwsh.exe";
        }

        private Task<PortfolioCliResult> RunScriptSilentDefaultAsync(
            string scriptPath,
            IReadOnlyList<string> arguments,
            CancellationToken ct)
        {
            return RunScriptSilentCoreAsync(scriptPath, workingDirectory: null, projectRootEnv: null, arguments, ct);
        }

        private Task<PortfolioCliResult> RunScriptSilentInProjectAsync(
            string scriptPath,
            string projectRoot,
            IReadOnlyList<string> arguments,
            CancellationToken ct)
        {
            return RunScriptSilentCoreAsync(scriptPath, workingDirectory: projectRoot, projectRootEnv: projectRoot, arguments, ct);
        }

        private async Task<PortfolioCliResult> RunScriptSilentCoreAsync(
            string scriptPath,
            string? workingDirectory,
            string? projectRootEnv,
            IReadOnlyList<string> arguments,
            CancellationToken ct)
        {
            string preview = string.Concat(Path.GetFileName(scriptPath), " ", string.Join(" ", arguments));
            var result = new PortfolioCliResult { CommandPreview = preview.Trim() };
            if (!File.Exists(scriptPath))
            {
                result.ExitCode = -1;
                result.ErrorOutput = $"script not found: {scriptPath}";
                return result;
            }

            var psi = new ProcessStartInfo
            {
                FileName = ResolvePwshExe(),
                WorkingDirectory = !string.IsNullOrWhiteSpace(workingDirectory)
                    ? workingDirectory
                    : (Path.GetDirectoryName(scriptPath) ?? PortfolioRoot),
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = new UTF8Encoding(false),
                StandardErrorEncoding = new UTF8Encoding(false)
            };
            psi.Environment["NO_COLOR"] = "1";
            if (!string.IsNullOrWhiteSpace(PortfolioRoot))
            {
                psi.Environment["SZA_PORTFOLIO_ROOT"] = PortfolioRoot;
            }
            if (!string.IsNullOrWhiteSpace(projectRootEnv))
            {
                psi.Environment["SZA_PROJECT_ROOT"] = projectRootEnv;
            }
            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-OutputFormat");
            psi.ArgumentList.Add("Text");
            psi.ArgumentList.Add("-EncodedCommand");
            psi.ArgumentList.Add(BuildEncodedCommand(scriptPath, arguments));

            try
            {
                using Process? proc = Process.Start(psi);
                if (proc == null)
                {
                    result.ExitCode = -1;
                    result.ErrorOutput = "Failed to start process.";
                    return result;
                }

                proc.StandardInput.Close();
                Task<string> outTask = proc.StandardOutput.ReadToEndAsync(ct);
                Task<string> errTask = proc.StandardError.ReadToEndAsync(ct);
                await proc.WaitForExitAsync(ct).ConfigureAwait(false);

                result.ExitCode = proc.ExitCode;
                result.Output = StripAnsi(await outTask.ConfigureAwait(false));
                result.ErrorOutput = StripAnsi(await errTask.ConfigureAwait(false));
            }
            catch (Exception ex)
            {
                result.ExitCode = -1;
                result.ErrorOutput = ex.Message;
            }

            return result;
        }

        private ParsedRegistry ReadRegistryInternal()
        {
            var registry = new ParsedRegistry();
            string root = PortfolioRoot;
            string reposPath = Path.Combine(root, "repos.json");
            string legacyRegistryPath = Path.Combine(root, "registry.json");
            string? path = File.Exists(reposPath)
                ? reposPath
                : (File.Exists(legacyRegistryPath) ? legacyRegistryPath : null);

            if (path == null)
            {
                registry.AgentOrder.Add("claude");
                return registry;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(path));
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    registry.AgentOrder.Add("claude");
                    return registry;
                }

                JsonElement el = doc.RootElement;
                registry.DefaultPermissionMode = GetString(el, "permissionMode");
                string qo = GetString(el, "queueOrder");
                registry.QueueOrder = string.Equals(qo, "list", StringComparison.Ordinal) ? "list" : "rank";

                if (el.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    registry.PortfolioQueueOverride = GetString(pathsEl, "portfolioQueue");
                }

                if (el.TryGetProperty("repos", out JsonElement reposEl) && reposEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in reposEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        registry.Repos.Add(new RawRepoEntry
                        {
                            Key = GetString(item, "key"),
                            Path = GetString(item, "path"),
                            Enabled = GetBool(item, "enabled", false),
                            Role = string.IsNullOrEmpty(GetString(item, "role")) ? "product" : GetString(item, "role"),
                            PermissionMode = GetString(item, "permissionMode"),
                            MaxWorkers = Math.Max(1, (int)GetDouble(item, "maxWorkers", 1)),
                            Concurrent = GetBool(item, "concurrent", false),
                            RegistryHold = GetBool(item, "hold", false),
                            Rank = (long)GetDouble(item, "rank", 100),
                            Index = registry.Repos.Count
                        });
                    }
                }

                if (el.TryGetProperty("agentOrder", out JsonElement orderEl) && orderEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement nameEl in orderEl.EnumerateArray())
                    {
                        if (nameEl.ValueKind == JsonValueKind.String)
                        {
                            string name = nameEl.GetString() ?? string.Empty;
                            if (!string.IsNullOrWhiteSpace(name))
                            {
                                registry.AgentOrder.Add(name);
                            }
                        }
                    }
                }

                if (el.TryGetProperty("agents", out JsonElement agentsEl) && agentsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement agentEl in agentsEl.EnumerateArray())
                    {
                        ParseRawAgent(agentEl, registry.Agents);
                    }
                }
            }
            catch
            {
                // Return best-effort empty registry on malformed JSON.
            }

            if (registry.AgentOrder.Count == 0)
            {
                registry.AgentOrder.Add("claude");
            }
            return registry;
        }

        private static void ParseRawAgent(JsonElement agentEl, List<RawAgentEntry> target)
        {
            if (agentEl.ValueKind != JsonValueKind.Object)
            {
                return;
            }
            string name = GetString(agentEl, "name");
            if (string.IsNullOrWhiteSpace(name))
            {
                name = GetString(agentEl, "agent");
            }
            if (string.IsNullOrWhiteSpace(name))
            {
                return;
            }

            int poll = (int)GetDouble(agentEl, "limitPollMinutes", 30);
            int maxParallel = (int)GetDouble(agentEl, "maxParallel", 1);
            bool noOpus = string.Equals(name, "claude", StringComparison.Ordinal) && GetBool(agentEl, "noOpus", false);
            int reserve = (int)Math.Max(0, Math.Min(95, GetDouble(agentEl, "weeklyReservePercent", 0)));
            int ceiling = ComputeAgentCeiling(agentEl, noOpus);

            target.Add(new RawAgentEntry
            {
                Name = name,
                ProviderId = GetString(agentEl, "providerId"),
                ProviderLabel = GetString(agentEl, "label"),
                CostTier = GetString(agentEl, "costTier"),
                MaxParallel = maxParallel >= 0 ? maxParallel : 1,
                LimitPollMinutes = poll > 0 ? poll : 30,
                ReservePercent = reserve,
                NoOpus = noOpus,
                Ceiling = ceiling
            });
        }

        private static int ComputeAgentCeiling(JsonElement agentEl, bool noOpus)
        {
            if (!agentEl.TryGetProperty("routes", out JsonElement routesEl) || routesEl.ValueKind != JsonValueKind.Array)
            {
                return 100;
            }
            int total = 0;
            bool hasKept = false;
            int lastMax = 100;
            foreach (JsonElement row in routesEl.EnumerateArray())
            {
                total++;
                string model = GetString(row, "model");
                if (noOpus && model.IndexOf("opus", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    continue;
                }
                hasKept = true;
                lastMax = (int)GetDouble(row, "max", 100);
            }
            if (total == 0)
            {
                return 100;
            }
            return hasKept ? lastMax : -1;
        }

        private string GetQueueFilePath(ParsedRegistry registry)
        {
            if (!string.IsNullOrWhiteSpace(registry.PortfolioQueueOverride))
            {
                string over = registry.PortfolioQueueOverride;
                return Path.IsPathFullyQualified(over)
                    ? over
                    : Path.GetFullPath(Path.Combine(PortfolioRoot, over));
            }
            return Path.Combine(PortfolioRoot, "PORTFOLIO_QUEUE.md");
        }

        private PortfolioQueueSnapshot ReadQueueInternal(ParsedRegistry registry)
        {
            string queuePath = GetQueueFilePath(registry);
            var snapshot = new PortfolioQueueSnapshot { Stamp = GetFileStamp(queuePath) };
            if (!File.Exists(queuePath))
            {
                return snapshot;
            }

            snapshot.Present = true;
            string text;
            try
            {
                text = ReadSharedText(queuePath);
            }
            catch
            {
                return snapshot;
            }

            long package = -1;
            bool inHold = false;
            int lineNo = 0;
            var seenActive = new HashSet<string>(StringComparer.Ordinal);
            var seenHeld = new HashSet<string>(StringComparer.Ordinal);

            foreach (string rawLine in text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None))
            {
                lineNo++;
                int hashAt = rawLine.IndexOf('#');
                string comment = hashAt >= 0 ? rawLine.Substring(hashAt + 1) : string.Empty;
                string body = (hashAt >= 0 ? rawLine.Substring(0, hashAt) : rawLine).Trim();
                bool isPinned = !string.IsNullOrEmpty(comment) && Regex.IsMatch(comment, @"\bpin\b", RegexOptions.IgnoreCase);
                if (body.Length == 0)
                {
                    continue;
                }

                if (Regex.IsMatch(body, @"^\d+$"))
                {
                    if (!long.TryParse(body, NumberStyles.None, CultureInfo.InvariantCulture, out package)
                        || package >= PortfolioQueueRow.Unscheduled)
                    {
                        package = PortfolioQueueRow.Unscheduled - 1;
                    }
                    inHold = false;
                    continue;
                }

                if (string.Equals(body, "--", StringComparison.Ordinal))
                {
                    package = PortfolioQueueRow.Unscheduled;
                    inHold = false;
                    continue;
                }

                if (string.Equals(body, "hold", StringComparison.OrdinalIgnoreCase))
                {
                    inHold = true;
                    continue;
                }

                if (HeaderPattern.IsMatch(body))
                {
                    continue;
                }

                string[] parts = Regex.Split(body, @"\s+");
                Match m = RowPattern.Match(parts[0]);
                if (!m.Success)
                {
                    continue;
                }

                Group idGroup = m.Groups["id"];
                var row = new PortfolioQueueRow
                {
                    Package = package,
                    Repo = m.Groups["repo"].Value,
                    Id = idGroup.Success && idGroup.Value != "*" ? idGroup.Value : null,
                    Line = lineNo,
                    IsHeld = inHold,
                    IsPinned = isPinned
                };

                if (parts.Length > 1)
                {
                    Match sm = StatusPattern.Match(string.Join(" ", parts.Skip(1)));
                    if (sm.Success)
                    {
                        row.Status = sm.Groups["status"].Value;
                    }
                }

                HashSet<string> seen = inHold ? seenHeld : seenActive;
                if (!seen.Add(row.Target))
                {
                    continue;
                }
                if (inHold)
                {
                    snapshot.Held.Add(row);
                }
                else
                {
                    snapshot.Rows.Add(row);
                }
            }

            snapshot.Rows = snapshot.Rows.OrderBy(r => r.Package).ThenBy(r => r.Line).ToList();
            return snapshot;
        }

        private static List<PortfolioRepoItem> BuildRepos(ParsedRegistry registry, PortfolioQueueSnapshot queue)
        {
            var heldRepos = new HashSet<string>(
                queue.Held.Where(r => r.Id == null).Select(r => r.Repo),
                StringComparer.Ordinal);
            var heldTickets = new HashSet<string>(
                queue.Held.Where(r => r.Id != null).Select(r => r.Target),
                StringComparer.Ordinal);

            var counts = queue.Rows
                .Concat(queue.Held.Where(r => r.Id != null))
                .GroupBy(r => r.Repo, StringComparer.Ordinal)
                .ToDictionary(g => g.Key, g => g.Count(), StringComparer.Ordinal);

            var runnableCounts = queue.Rows
                .Where(r => r.IsRunnable && !heldTickets.Contains(r.Target))
                .GroupBy(r => r.Repo, StringComparer.Ordinal)
                .ToDictionary(g => g.Key, g => g.Count(), StringComparer.Ordinal);

            var result = new List<PortfolioRepoItem>(registry.Repos.Count);
            foreach (RawRepoEntry raw in registry.Repos)
            {
                string mode = raw.PermissionMode;
                if (string.IsNullOrWhiteSpace(mode) && !string.IsNullOrWhiteSpace(registry.DefaultPermissionMode))
                {
                    mode = $"{registry.DefaultPermissionMode} (registry)";
                }

                counts.TryGetValue(raw.Key, out int queued);
                runnableCounts.TryGetValue(raw.Key, out int runnable);

                result.Add(new PortfolioRepoItem
                {
                    Key = raw.Key,
                    Path = raw.Path,
                    Enabled = raw.Enabled,
                    Role = raw.Role,
                    PermissionMode = mode,
                    MaxWorkers = raw.MaxWorkers,
                    Concurrent = raw.Concurrent,
                    RegistryHold = raw.RegistryHold,
                    QueueHold = heldRepos.Contains(raw.Key),
                    Rank = raw.Rank,
                    Index = raw.Index,
                    QueuedRows = queued,
                    RunnableRows = runnable
                });
            }

            return result.OrderBy(r => r.Rank).ThenBy(r => r.Index).ToList();
        }

        private List<PortfolioWorkerItem> ReadWorkersInternal()
        {
            var list = new List<PortfolioWorkerItem>();
            var files = new List<string>();
            string runDir = Path.Combine(PortfolioRoot, "run");
            if (Directory.Exists(runDir))
            {
                files.AddRange(PqFileEngineBridge.ListFiles(runDir, "worker-*.json"));
            }
            if (files.Count == 0 && Directory.Exists(PortfolioRoot))
            {
                files.AddRange(PqFileEngineBridge.ListFiles(PortfolioRoot, "worker-*.json"));
            }

            foreach (string file in files)
            {
                Match match = WorkerFilePattern.Match(Path.GetFileName(file));
                if (!match.Success)
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(ReadSharedText(file));
                    if (doc.RootElement.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }
                    JsonElement el = doc.RootElement;
                    string agent = GetString(el, "agent");
                    if (string.IsNullOrEmpty(agent))
                    {
                        agent = GetString(el, "carryAgent");
                    }

                    var worker = new PortfolioWorkerItem
                    {
                        Slot = int.Parse(match.Groups[1].Value, CultureInfo.InvariantCulture),
                        Pid = (int)GetDouble(el, "pid", 0),
                        StartedAt = GetString(el, "startedAt"),
                        Repository = GetString(el, "repository"),
                        Ticket = GetString(el, "ticket"),
                        Title = GetString(el, "title"),
                        Agent = agent,
                        Model = GetString(el, "model"),
                        DrainCarry = GetString(el, "drainCarry"),
                        PinnedRepo = GetString(el, "pinnedRepo"),
                        StrictRepo = GetBool(el, "strictRepo", false),
                        WorkMode = GetString(el, "workMode"),
                        Since = GetString(el, "since"),
                        Seen = GetString(el, "seen"),
                        Phase = GetString(el, "phase"),
                        StepLine = GetString(el, "stepLine"),
                        AlertLevel = GetString(el, "alertLevel"),
                        AlertReason = GetString(el, "alertReason")
                    };
                    worker.Alive = IsStateOwnerAlive(worker.Pid, worker.StartedAt);

                    if (DateTimeOffset.TryParse(worker.Since, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out DateTimeOffset since))
                    {
                        TimeSpan elapsed = DateTimeOffset.UtcNow - since;
                        if (elapsed.Ticks >= 0)
                        {
                            worker.Elapsed = $"{Math.Floor(elapsed.TotalMinutes):00}m {elapsed.Seconds:00}s";
                        }
                    }

                    string seenRaw = !string.IsNullOrEmpty(worker.Seen) ? worker.Seen : worker.Since;
                    if (DateTimeOffset.TryParse(seenRaw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out DateTimeOffset seenDt))
                    {
                        worker.SeenMinutes = Math.Max(0, (int)Math.Floor((DateTimeOffset.UtcNow - seenDt).TotalMinutes));
                    }

                    list.Add(worker);
                }
                catch
                {
                    // Skip unreadable or half-written worker state file.
                }
            }

            list.Sort((a, b) => a.Slot.CompareTo(b.Slot));
            return list;
        }

        private List<PortfolioPassItem> ReadRecentPassesInternal(int count)
        {
            var files = new List<string>();
            if (!Directory.Exists(PortfolioRoot))
            {
                return new List<PortfolioPassItem>();
            }

            string mainRuns = Path.Combine(PortfolioRoot, "runs.jsonl");
            if (File.Exists(mainRuns))
            {
                files.Add(mainRuns);
            }
            string[] rotated = PqFileEngineBridge.ListFiles(PortfolioRoot, "runs-*.jsonl");
            Array.Sort(rotated, StringComparer.OrdinalIgnoreCase);
            files.AddRange(rotated);

            var items = new List<PortfolioPassItem>();
            for (int f = files.Count - 1; f >= 0 && items.Count < count; f--)
            {
                string[] lines;
                try
                {
                    int tailBytes = count <= 50 ? 64 * 1024 : 256 * 1024;
                    lines = ReadTailLines(files[f], tailBytes);
                }
                catch
                {
                    continue;
                }

                for (int i = lines.Length - 1; i >= 0 && items.Count < count; i--)
                {
                    string line = lines[i].Trim();
                    if (line.Length == 0)
                    {
                        continue;
                    }
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        if (doc.RootElement.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        JsonElement el = doc.RootElement;
                        double? cost = null;
                        if (el.TryGetProperty("costUsd", out JsonElement costEl)
                            && costEl.ValueKind == JsonValueKind.Number
                            && costEl.TryGetDouble(out double costVal)
                            && costVal >= 0)
                        {
                            cost = costVal;
                        }

                        items.Add(new PortfolioPassItem
                        {
                            Run = GetString(el, "run"),
                            Pass = GetString(el, "pass"),
                            Repo = GetString(el, "repo"),
                            Id = GetString(el, "id"),
                            Agent = GetString(el, "agent"),
                            Model = GetString(el, "model"),
                            Complexity = GetString(el, "complexity"),
                            StatusBefore = GetString(el, "statusBefore"),
                            StatusAfter = GetString(el, "statusAfter"),
                            Moved = GetBool(el, "moved", false),
                            Progressed = GetBool(el, "progressed", false),
                            Outcome = GetString(el, "outcome"),
                            ExitCode = (int)GetDouble(el, "exitCode", -1),
                            Seconds = GetDouble(el, "seconds", 0),
                            CostUsd = cost,
                            FinishedAt = GetString(el, "finishedAt")
                        });
                    }
                    catch
                    {
                        // Ignore half-written or malformed JSONL line.
                    }
                }
            }

            return items;
        }

        private List<RawAgentEntry> ReadProvidersJsonOverlay()
        {
            var result = new List<RawAgentEntry>();
            string path = Path.Combine(PortfolioRoot, "providers.json");
            if (!File.Exists(path))
            {
                return result;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(path));
                JsonElement root = doc.RootElement;
                if (root.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in root.EnumerateArray())
                    {
                        ParseRawAgent(item, result);
                    }
                }
                else if (root.ValueKind == JsonValueKind.Object)
                {
                    if (root.TryGetProperty("providers", out JsonElement provEl) && provEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in provEl.EnumerateArray())
                        {
                            ParseRawAgent(item, result);
                        }
                    }
                    if (root.TryGetProperty("agents", out JsonElement agEl) && agEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in agEl.EnumerateArray())
                        {
                            ParseRawAgent(item, result);
                        }
                    }
                }
            }
            catch
            {
                // Ignore unreadable providers.json overlay.
            }
            return result;
        }

        private List<PortfolioProviderItem> BuildProviders(
            ParsedRegistry registry,
            IReadOnlyList<PortfolioWorkerItem> workers,
            PortfolioStopState stopState)
        {
            var nowUtc = DateTimeOffset.UtcNow;
            var overlay = ReadProvidersJsonOverlay();
            var rawByName = new Dictionary<string, RawAgentEntry>(StringComparer.Ordinal);
            foreach (RawAgentEntry entry in registry.Agents)
            {
                rawByName[entry.Name] = entry;
            }
            foreach (RawAgentEntry entry in overlay)
            {
                rawByName[entry.Name] = entry;
            }

            var liveByAgent = new Dictionary<string, int>(StringComparer.Ordinal);
            foreach (PortfolioWorkerItem w in workers)
            {
                if (!w.Alive || string.IsNullOrWhiteSpace(w.Agent))
                {
                    continue;
                }
                liveByAgent.TryGetValue(w.Agent, out int existing);
                liveByAgent[w.Agent] = existing + 1;
            }

            var stopByAgent = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (PortfolioTargetStop ts in stopState.TargetStops)
            {
                if (string.Equals(ts.Kind, "agent", StringComparison.Ordinal))
                {
                    stopByAgent[ts.Target] = ts.Level;
                }
            }

            var orderedNames = new List<string>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (string name in registry.AgentOrder)
            {
                if (seen.Add(name))
                {
                    orderedNames.Add(name);
                }
            }
            foreach (string name in rawByName.Keys)
            {
                if (seen.Add(name))
                {
                    orderedNames.Add(name);
                }
            }

            var list = new List<PortfolioProviderItem>(orderedNames.Count);
            foreach (string name in orderedNames)
            {
                bool hasRecord = rawByName.TryGetValue(name, out RawAgentEntry? raw);
                (string defaultId, string defaultLabel) = GetDefaultProviderMeta(name);
                int orderPos = registry.AgentOrder.IndexOf(name) + 1;
                liveByAgent.TryGetValue(name, out int liveCount);
                bool stopped = stopByAgent.TryGetValue(name, out string? stopLevel);

                var item = new PortfolioProviderItem
                {
                    ProviderId = hasRecord && !string.IsNullOrEmpty(raw!.ProviderId) ? raw.ProviderId : defaultId,
                    ProviderLabel = hasRecord && !string.IsNullOrEmpty(raw!.ProviderLabel) ? raw.ProviderLabel : defaultLabel,
                    Agent = name,
                    OrderPosition = orderPos,
                    HasRecord = hasRecord,
                    CostTier = hasRecord ? raw!.CostTier : string.Empty,
                    MaxParallel = hasRecord ? raw!.MaxParallel : 1,
                    LiveWorkers = liveCount,
                    LimitPollMinutes = hasRecord ? raw!.LimitPollMinutes : 30,
                    Ceiling = hasRecord ? raw!.Ceiling : 100,
                    NoOpus = hasRecord && raw!.NoOpus,
                    ReservePercent = hasRecord ? raw!.ReservePercent : 0,
                    Stopped = stopped,
                    StopLevel = stopped ? (stopLevel ?? "pass") : string.Empty
                };

                ApplyAgentHold(item, nowUtc);
                list.Add(item);
            }

            list.Sort((a, b) =>
            {
                int ao = a.OrderPosition > 0 ? a.OrderPosition : int.MaxValue;
                int bo = b.OrderPosition > 0 ? b.OrderPosition : int.MaxValue;
                int cmp = ao.CompareTo(bo);
                return cmp != 0 ? cmp : string.Compare(a.Agent, b.Agent, StringComparison.OrdinalIgnoreCase);
            });
            return list;
        }

        private void ApplyAgentHold(PortfolioProviderItem item, DateTimeOffset nowUtc)
        {
            string holdFile = Path.Combine(PortfolioRoot, "holds", item.Agent + ".json");
            if (!File.Exists(holdFile))
            {
                return;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(holdFile));
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return;
                }
                JsonElement el = doc.RootElement;
                DateTimeOffset? untilDt = ParseOptionalIso(GetString(el, "until"));
                DateTimeOffset? writtenDt = ParseOptionalIso(GetString(el, "writtenAt"));
                string resetSrc = GetString(el, "resetSource");
                if (resetSrc != "log" && resetSrc != "guessed")
                {
                    resetSrc = untilDt.HasValue ? "log" : "guessed";
                }

                if (untilDt.HasValue && untilDt.Value > nowUtc)
                {
                    item.Held = true;
                    item.HoldUntil = untilDt;
                    item.HoldKind = "resets";
                    item.ResetSource = resetSrc;
                    item.HoldPass = GetString(el, "pass");
                }
                else if (!untilDt.HasValue && writtenDt.HasValue)
                {
                    DateTimeOffset probeAt = writtenDt.Value.AddMinutes(item.LimitPollMinutes);
                    if (probeAt > nowUtc || item.LiveWorkers > 0)
                    {
                        item.Held = true;
                        item.HoldUntil = probeAt;
                        item.HoldKind = "probe";
                        item.ResetSource = resetSrc;
                        item.HoldPass = GetString(el, "pass");
                    }
                }
            }
            catch
            {
                // Ignore unreadable hold file.
            }
        }

        private PortfolioStopState ReadStopStateInternal()
        {
            var state = new PortfolioStopState();
            if (!Directory.Exists(PortfolioRoot))
            {
                return state;
            }

            state.Paused = File.Exists(Path.Combine(PortfolioRoot, "PAUSE"));
            foreach (string file in PqFileEngineBridge.ListFiles(PortfolioRoot, "STOP*"))
            {
                string name = Path.GetFileName(file);
                if (string.Equals(name, "STOP", StringComparison.Ordinal))
                {
                    state.GlobalStopPresent = true;
                    state.GlobalStopLevel = ReadStopFile(file).Level;
                    continue;
                }

                Match mTarget = TargetStopPattern.Match(name);
                if (mTarget.Success)
                {
                    (string level, string by, string at, string reason) = ReadStopFile(file);
                    state.TargetStops.Add(new PortfolioTargetStop
                    {
                        Kind = mTarget.Groups[1].Value,
                        Target = mTarget.Groups[2].Value,
                        Level = level,
                        By = by,
                        At = at,
                        Reason = reason
                    });
                    continue;
                }

                Match mTicket = TicketStopPattern.Match(name);
                if (mTicket.Success)
                {
                    (string level, string by, string at, string reason) = ReadStopFile(file);
                    state.TargetStops.Add(new PortfolioTargetStop
                    {
                        Kind = "ticket",
                        Target = $"{mTicket.Groups[1].Value}:{mTicket.Groups[2].Value}",
                        Level = level,
                        By = by,
                        At = at,
                        Reason = reason
                    });
                }
            }

            state.TargetStops.Sort((a, b) =>
            {
                int cmp = string.Compare(a.Kind, b.Kind, StringComparison.Ordinal);
                return cmp != 0 ? cmp : string.Compare(a.Target, b.Target, StringComparison.OrdinalIgnoreCase);
            });
            return state;
        }

        private static (string Level, string By, string At, string Reason) ReadStopFile(string filePath)
        {
            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(filePath));
                if (doc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    JsonElement el = doc.RootElement;
                    string level = GetString(el, "level");
                    if (!ValidStopLevels.Contains(level))
                    {
                        level = "pass";
                    }
                    return (level, GetString(el, "by"), GetString(el, "at"), GetString(el, "reason"));
                }
            }
            catch
            {
                // Fall back to default stop level on unreadable STOP file.
            }
            return ("pass", string.Empty, string.Empty, string.Empty);
        }

        private static (string ProviderId, string ProviderLabel) GetDefaultProviderMeta(string agentName)
        {
            return (agentName ?? string.Empty).Trim() switch
            {
                "codex" => ("openai", "OpenAI (Codex)"),
                "claude" => ("anthropic", "Anthropic (Claude)"),
                "claude-api" => ("anthropic-api", "Anthropic API credits (Claude)"),
                "gemini" => ("gemini", "Google (Gemini)"),
                "gemini-claude" => ("gemini", "Google (Gemini)"),
                "zai" => ("zai", "z.ai (GLM)"),
                "mistral" => ("mistral", "Mistral (Vibe, GLM)"),
                "muse" => ("meta", "Meta (Muse Code)"),
                _ => ((agentName ?? string.Empty).Trim(), (agentName ?? string.Empty).Trim())
            };
        }

        private static bool IsStateOwnerAlive(int pid, string startedAt)
        {
            if (pid <= 0)
            {
                return false;
            }
            try
            {
                using Process proc = Process.GetProcessById(pid);
                if (proc.HasExited)
                {
                    return false;
                }
                if (string.IsNullOrWhiteSpace(startedAt))
                {
                    return true;
                }
                string actual = proc.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture);
                return string.Equals(actual, startedAt, StringComparison.Ordinal);
            }
            catch
            {
                return false;
            }
        }

        private static DateTimeOffset? ParseOptionalIso(string text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return null;
            }
            if (DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out DateTimeOffset parsed))
            {
                return parsed;
            }
            return null;
        }

        private static string GetFileStamp(string filePath)
        {
            try
            {
                var info = new FileInfo(filePath);
                if (!info.Exists)
                {
                    return "missing|" + filePath;
                }
                return string.Concat(
                    filePath, "|",
                    info.Length.ToString(CultureInfo.InvariantCulture), ":",
                    info.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture));
            }
            catch
            {
                return "err|" + filePath;
            }
        }

        private static string ReadSharedText(string path)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using StreamReader reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }

        private static string[] ReadTailLines(string path, int maxBytes)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            long start = Math.Max(0L, stream.Length - maxBytes);
            stream.Seek(start, SeekOrigin.Begin);
            using StreamReader reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: start == 0);
            string[] lines = reader.ReadToEnd().Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            if (start > 0 && lines.Length > 0)
            {
                return lines.Skip(1).ToArray();
            }
            return lines;
        }

        private static string GetString(JsonElement obj, string name)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return string.Empty;
            }
            return val.ValueKind switch
            {
                JsonValueKind.String => val.GetString() ?? string.Empty,
                JsonValueKind.Null or JsonValueKind.Undefined => string.Empty,
                _ => val.GetRawText()
            };
        }

        private static bool GetBool(JsonElement obj, string name, bool defaultValue)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return defaultValue;
            }
            if (val.ValueKind == JsonValueKind.True)
            {
                return true;
            }
            if (val.ValueKind == JsonValueKind.False)
            {
                return false;
            }
            return defaultValue;
        }

        private static double GetDouble(JsonElement obj, string name, double defaultValue)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return defaultValue;
            }
            if (val.ValueKind == JsonValueKind.Number && val.TryGetDouble(out double d))
            {
                return d;
            }
            return defaultValue;
        }

        private sealed class RawRepoEntry
        {
            public string Key { get; set; } = string.Empty;
            public string Path { get; set; } = string.Empty;
            public bool Enabled { get; set; }
            public string Role { get; set; } = "product";
            public string PermissionMode { get; set; } = string.Empty;
            public int MaxWorkers { get; set; } = 1;
            public bool Concurrent { get; set; }
            public bool RegistryHold { get; set; }
            public long Rank { get; set; } = 100;
            public int Index { get; set; }
        }

        private sealed class RawAgentEntry
        {
            public string Name { get; set; } = string.Empty;
            public string ProviderId { get; set; } = string.Empty;
            public string ProviderLabel { get; set; } = string.Empty;
            public string CostTier { get; set; } = string.Empty;
            public int MaxParallel { get; set; } = 1;
            public int LimitPollMinutes { get; set; } = 30;
            public int ReservePercent { get; set; }
            public bool NoOpus { get; set; }
            public int Ceiling { get; set; } = 100;
        }

        private sealed class ParsedRegistry
        {
            public string DefaultPermissionMode { get; set; } = string.Empty;
            public string QueueOrder { get; set; } = "rank";
            public string PortfolioQueueOverride { get; set; } = string.Empty;
            public List<RawRepoEntry> Repos { get; } = new List<RawRepoEntry>();
            public List<string> AgentOrder { get; } = new List<string>();
            public List<RawAgentEntry> Agents { get; } = new List<RawAgentEntry>();
        }
    }
}
