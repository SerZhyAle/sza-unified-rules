#nullable enable
// CANONR-1084 (child 2/5 of CANONR-0938): read-only live channel probe service and safe
// store staging service delegating through an injectable IReleaseCliRunner seam.
// Enforces RELEASE-LEDGER rule 12 (Play probes never auto-confirm track states),
// Invariant 1 (frozen anchors), Invariant 4 (zero uploads/tags/pushes), Invariant 5 (never
// fabricate PASS preflight verdicts), and Invariant 11 (zero listening network ports).
// Pure .NET: zero WPF, zero network/sockets, zero file writes, zero subprocess launches, zero timers.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    public sealed class ReleaseProbeAndStagingService
    {
        public const string FrozenStorePublisher = "CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD";
        public const string FrozenStorePublisherDisplayName = "SZA";

        private static readonly Regex ProbeLinePattern = new Regex(
            @"^(would record|recorded|unverified|seen|same|ignored|reading)\s+(\S+)\s*(.*)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex ScopeSuffixPattern = new Regex(
            @";\s*scoped to this track.*$",
            RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly Regex PqProbeHeaderPattern = new Regex(
            @"^([A-Za-z0-9_.\-]+)\s+probe(?:\s+\(dry run\))?\s*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex PqProbeChannelLinePattern = new Regex(
            @"^\s{2,}(\S+)\s+(changed:\s*(.*)|unverified:\s*(.*)|unchanged|reading:\s*(.*))\s*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex PqProbeFailedLinePattern = new Regex(
            @"^\s{2,}probe failed \(exit\s+(\d+)\):\s*(.*)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex PqManualConfirmPattern = new Regex(
            @"manual confirm needed[^:]*:\s*(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly Regex StoreVersionPattern = new Regex(
            @"^\d+\.\d+\.\d+\.0$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex Sha256HexPattern = new Regex(
            @"^[0-9a-fA-F]{64}$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StoreIdentityRowPattern = new Regex(
            @"^\|\s*`?(?:Package/)?(?<field>(?:Identity/Name|Identity/Publisher|Properties/PublisherDisplayName))`?\s*\|\s*`(?<v>[^`|]+)`",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex PathTraversalKeyPattern = new Regex(
            @"(\.\.|[\\/])",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly string[] ListingCandidatePaths =
        {
            "msix/listing",
            "msix/store-listings.md",
            "msix/store-listing.md",
            "msix/build-store-listing-csv.ps1",
            "msix/merge-listing-export.ps1",
            "publishing/store/listingData.csv",
            "tools/store/listingData.csv",
            "tools/store/build-store-listing-csv.ps1",
        };

        private static readonly string[] PreflightCandidatePaths =
        {
            "docs/releases/preflight.json",
            "PLAN/release-preflight.json",
            "temp/release-preflight.json",
        };

        private readonly string harnessRoot;
        private readonly string portfolioRoot;
        private readonly string? defaultDeliveryRoot;
        private readonly IReleaseCliRunner cliRunner;
        private readonly ReleaseLedgerAndPrepReader reader;

        public ReleaseProbeAndStagingService(
            string harnessRoot,
            string portfolioRoot,
            IReleaseCliRunner? cliRunner = null,
            ReleaseLedgerAndPrepReader? reader = null,
            string? deliveryRoot = null)
        {
            this.harnessRoot = harnessRoot ?? string.Empty;
            this.portfolioRoot = portfolioRoot ?? string.Empty;
            this.defaultDeliveryRoot = string.IsNullOrWhiteSpace(deliveryRoot) ? null : deliveryRoot;
            this.cliRunner = cliRunner ?? new ProcessReleaseCliRunner();
            this.reader = reader ?? new ReleaseLedgerAndPrepReader();
        }

        public string ReleaseLedgerScriptPath => Path.Combine(harnessRoot, "releases", "release-ledger.ps1");
        public string PqScriptPath => Path.Combine(harnessRoot, "portfolio", "pq.ps1");
        public string StageStoreScriptPath => Path.Combine(harnessRoot, "portfolio", "stage-store-publish.ps1");

        /// <summary>Builds the exact manual confirmation command required by RELEASE-LEDGER rule 12 for Play channels.</summary>
        public static string BuildPlayManualConfirmCommand(
            string ledgerScriptPath,
            string repoPath,
            string channelKey,
            string? version = null)
        {
            string ver = string.IsNullOrWhiteSpace(version) ? "<version>" : version.Trim();
            string script = string.IsNullOrWhiteSpace(ledgerScriptPath) ? "release-ledger.ps1" : ledgerScriptPath;
            string repo = repoPath ?? string.Empty;
            string key = channelKey ?? string.Empty;
            return $"pwsh -NoProfile -File \"{script}\" confirm -RepoRoot \"{repo}\" -Key {key} -Version {ver} -State live";
        }

        public Task<ReleaseProbeRunResult> ProbeProjectAsync(
            string projectKey,
            bool dryRun = false,
            CancellationToken ct = default)
        {
            return ProbeProjectAsync(projectKey, dryRun, repoPathOverride: null, ct);
        }

        /// <summary>
        /// Runs a read-only single-project probe via release-ledger.ps1 probe -RepoRoot &lt;path&gt; [-DryRun].
        /// Enforces RELEASE-LEDGER rule 12: Play channels never auto-confirm and always surface a manual confirm command.
        /// </summary>
        public async Task<ReleaseProbeRunResult> ProbeProjectAsync(
            string projectKey,
            bool dryRun,
            string? repoPathOverride,
            CancellationToken ct = default)
        {
            DateTimeOffset now = DateTimeOffset.UtcNow;
            if (!IsSafeKeySegment(projectKey))
            {
                return BuildRefusedProbeResult("project", projectKey ?? string.Empty, dryRun, now, "Invalid project key.");
            }

            string trimmedKey = projectKey.Trim();
            ReleaseProjectMatrixRow? row = ResolveRepoRow(trimmedKey, repoPathOverride);
            if (row == null)
            {
                return BuildRefusedProbeResult("project", trimmedKey, dryRun, now, $"Project '{trimmedKey}' is not registered or its path does not exist.");
            }

            if (!row.HasLedger)
            {
                return new ReleaseProbeRunResult
                {
                    Ok = true,
                    Outcome = ReleaseActionOutcome.Skipped,
                    Scope = "project",
                    ProjectKey = trimmedKey,
                    DryRun = dryRun,
                    ExitCode = 0,
                    Summary = $"{trimmedKey}: no release ledger, not probed",
                    Message = $"Project '{trimmedKey}' has no release ledger.",
                    ExecutedAtUtc = now,
                };
            }

            List<ReleaseChannelEntry> declaredChannels = FlattenChannels(row);
            if (declaredChannels.Count == 0)
            {
                return new ReleaseProbeRunResult
                {
                    Ok = true,
                    Outcome = ReleaseActionOutcome.Skipped,
                    Scope = "project",
                    ProjectKey = trimmedKey,
                    DryRun = dryRun,
                    ExitCode = 0,
                    Summary = $"{trimmedKey}: no channels declared, not probed",
                    Message = $"Project '{trimmedKey}' has no declared release channels.",
                    ExecutedAtUtc = now,
                };
            }

            var args = new List<string> { "probe", "-RepoRoot", row.Path };
            if (dryRun)
            {
                args.Add("-DryRun");
            }

            string preview = ProcessReleaseCliRunner.BuildCommandPreview(ReleaseLedgerScriptPath, args);
            var request = new ReleaseCliRequest
            {
                ScriptPath = ReleaseLedgerScriptPath,
                ScriptName = "release-ledger.ps1",
                WorkingDirectory = Directory.Exists(row.Path) ? row.Path : harnessRoot,
                PortfolioRoot = portfolioRoot,
                DeliveryRoot = defaultDeliveryRoot ?? string.Empty,
                Arguments = args,
                Timeout = TimeSpan.FromMinutes(3),
            };

            ReleaseCliResponse response = await cliRunner.RunAsync(request, ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(response.CommandPreview) ? preview : response.CommandPreview;

            if (response.Cancelled)
            {
                return new ReleaseProbeRunResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Cancelled,
                    Scope = "project",
                    ProjectKey = trimmedKey,
                    DryRun = dryRun,
                    ExitCode = response.ExitCode,
                    Message = "Channel probe was cancelled.",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            if (response.TimedOut || response.ExitCode != 0)
            {
                string detail = FirstNonEmptyLine(response.StandardError, response.StandardOutput,
                    response.TimedOut ? "probe timed out" : $"exit code {response.ExitCode}");
                var failedOutcome = new ReleaseProbeChannelOutcome
                {
                    RepoKey = trimmedKey,
                    ChannelKey = string.Empty,
                    Kind = string.Empty,
                    Status = ReleaseProbeChannelStatus.Failed,
                    Result = "failed",
                    Detail = detail,
                };
                return new ReleaseProbeRunResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    Scope = "project",
                    ProjectKey = trimmedKey,
                    DryRun = dryRun,
                    ExitCode = response.ExitCode,
                    FailedCount = 1,
                    Outcomes = new[] { failedOutcome },
                    Summary = $"{trimmedKey}: probe failed ({detail})",
                    Message = $"Probe failed for '{trimmedKey}': {detail}",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            var warnings = new List<string>();
            IReadOnlyList<ReleaseProbeChannelOutcome> outcomes = ParseSingleProjectProbeOutput(
                trimmedKey,
                row.Path,
                ReleaseLedgerScriptPath,
                SplitLines(response.StandardOutput),
                declaredChannels,
                warnings);

            ReleaseCenterSnapshot? refreshed = null;
            if (!dryRun && !string.IsNullOrWhiteSpace(portfolioRoot) && Directory.Exists(portfolioRoot))
            {
                refreshed = reader.ReadFromPortfolio(portfolioRoot, defaultDeliveryRoot);
            }

            return BuildAggregateProbeResult(
                scope: "project",
                projectKey: trimmedKey,
                dryRun: dryRun,
                exitCode: 0,
                outcomes: outcomes,
                warnings: warnings,
                rawOutput: response.StandardOutput,
                errorOutput: response.StandardError,
                commandPreview: commandPreview,
                refreshedSnapshot: refreshed,
                executedAtUtc: DateTimeOffset.UtcNow);
        }

        /// <summary>
        /// Runs a read-only probe across all (or one filtered) registered projects via
        /// pq.ps1 releases -Probe -Json [-Repo &lt;key&gt;] [-DryRun].
        /// </summary>
        public async Task<ReleaseProbeRunResult> ProbeAllChannelsAsync(
            string? repoFilterKey = null,
            bool dryRun = false,
            CancellationToken ct = default)
        {
            DateTimeOffset now = DateTimeOffset.UtcNow;
            string filter = repoFilterKey?.Trim() ?? string.Empty;
            if (filter.Length > 0 && !IsSafeKeySegment(filter))
            {
                return BuildRefusedProbeResult("all", filter, dryRun, now, "Invalid repository filter key.");
            }

            var args = new List<string> { "releases", "-Probe", "-Json" };
            if (filter.Length > 0)
            {
                args.Add("-Repo");
                args.Add(filter);
            }

            if (dryRun)
            {
                args.Add("-DryRun");
            }

            string preview = ProcessReleaseCliRunner.BuildCommandPreview(PqScriptPath, args);
            var request = new ReleaseCliRequest
            {
                ScriptPath = PqScriptPath,
                ScriptName = "pq.ps1",
                WorkingDirectory = Directory.Exists(harnessRoot) ? harnessRoot : Environment.CurrentDirectory,
                PortfolioRoot = portfolioRoot,
                DeliveryRoot = defaultDeliveryRoot ?? string.Empty,
                Arguments = args,
                Timeout = TimeSpan.FromMinutes(10),
            };

            ReleaseCliResponse response = await cliRunner.RunAsync(request, ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(response.CommandPreview) ? preview : response.CommandPreview;

            if (response.Cancelled)
            {
                return new ReleaseProbeRunResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Cancelled,
                    Scope = "all",
                    ProjectKey = filter,
                    DryRun = dryRun,
                    ExitCode = response.ExitCode,
                    Message = "All-channel probe was cancelled.",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            var warnings = new List<string>();
            ReleaseCenterSnapshot? refreshed = null;
            List<ReleaseProbeChannelOutcome> outcomes = ParseAllChannelProbeOutput(
                response.StandardOutput,
                ReleaseLedgerScriptPath,
                portfolioRoot,
                defaultDeliveryRoot,
                reader,
                dryRun,
                warnings,
                out refreshed);

            if (response.TimedOut || (response.ExitCode != 0 && outcomes.Count == 0))
            {
                string detail = FirstNonEmptyLine(response.StandardError, response.StandardOutput,
                    response.TimedOut ? "probe timed out" : $"exit code {response.ExitCode}");
                outcomes.Add(new ReleaseProbeChannelOutcome
                {
                    RepoKey = filter,
                    Status = ReleaseProbeChannelStatus.Failed,
                    Result = "failed",
                    Detail = detail,
                });
                return BuildAggregateProbeResult(
                    scope: "all",
                    projectKey: filter,
                    dryRun: dryRun,
                    exitCode: response.ExitCode,
                    outcomes: outcomes,
                    warnings: warnings,
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    refreshedSnapshot: refreshed,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFailed: true);
            }

            bool forceFailed = response.ExitCode != 0;
            if (forceFailed && !outcomes.Any(o => o.Status == ReleaseProbeChannelStatus.Failed))
            {
                string detail = FirstNonEmptyLine(response.StandardError, null, $"exit code {response.ExitCode}");
                warnings.Add($"pq releases -Probe exited {response.ExitCode}: {detail}");
            }

            return BuildAggregateProbeResult(
                scope: "all",
                projectKey: filter,
                dryRun: dryRun,
                exitCode: response.ExitCode,
                outcomes: outcomes,
                warnings: warnings,
                rawOutput: response.StandardOutput,
                errorOutput: response.StandardError,
                commandPreview: commandPreview,
                refreshedSnapshot: refreshed,
                executedAtUtc: DateTimeOffset.UtcNow,
                forceFailed: forceFailed);
        }

        public Task<StoreStagingChecklistResult> StageStoreAsync(
            string projectKey,
            string? version = null,
            string? outDir = null,
            CancellationToken ct = default)
        {
            return StageStoreAsync(projectKey, version, outDir, repoPathOverride: null, ct);
        }

        /// <summary>
        /// Performs read-only prerequisite checks and delegates local MSIX staging to
        /// stage-store-publish.ps1 -Project &lt;key&gt; -Json. Never uploads, commits, tags, or pushes.
        /// </summary>
        public async Task<StoreStagingChecklistResult> StageStoreAsync(
            string projectKey,
            string? version,
            string? outDir,
            string? repoPathOverride,
            CancellationToken ct = default)
        {
            DateTimeOffset now = DateTimeOffset.UtcNow;
            if (!IsSafeKeySegment(projectKey))
            {
                return BuildRefusedStagingResult(projectKey ?? string.Empty, version ?? string.Empty, now, "Invalid project key.");
            }

            string trimmedKey = projectKey.Trim();
            string trimmedVersion = version?.Trim() ?? string.Empty;
            if (trimmedVersion.Length > 0 && !StoreVersionPattern.IsMatch(trimmedVersion))
            {
                return BuildRefusedStagingResult(
                    trimmedKey,
                    trimmedVersion,
                    now,
                    $"Version '{trimmedVersion}' is not Major.Minor.Build.0 (the Store reserves the revision).");
            }

            string repoPath = ResolveRepoPath(trimmedKey, repoPathOverride);
            var steps = new List<StoreStagingStepItem>();
            string identityName = string.Empty;
            string publisher = string.Empty;
            string publisherDisplayName = string.Empty;
            bool frozenAnchorValid = false;
            string preflightVerdict = "MISSING";
            var listingSources = new List<string>();
            string listingMergeNextStep = string.Empty;

            if (!string.IsNullOrWhiteSpace(repoPath) && Directory.Exists(repoPath))
            {
                InspectStorePrerequisites(
                    repoPath,
                    steps,
                    out identityName,
                    out publisher,
                    out publisherDisplayName,
                    out frozenAnchorValid,
                    out preflightVerdict,
                    listingSources,
                    out listingMergeNextStep);
            }
            else
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "preflight",
                    Status = StoreStagingStepStatus.Manual,
                    Verdict = "MANUAL",
                    Detail = "Preflight verdict not found; run preflight before any public release (Invariant 5).",
                    NextAction = "Run the repository preflight check before submitting to a public store.",
                });
            }

            var args = new List<string> { "-Project", trimmedKey };
            if (trimmedVersion.Length > 0)
            {
                args.Add("-Version");
                args.Add(trimmedVersion);
            }

            if (!string.IsNullOrWhiteSpace(outDir))
            {
                args.Add("-OutDir");
                args.Add(outDir.Trim());
            }

            args.Add("-Json");

            string preview = ProcessReleaseCliRunner.BuildCommandPreview(StageStoreScriptPath, args);
            var request = new ReleaseCliRequest
            {
                ScriptPath = StageStoreScriptPath,
                ScriptName = "stage-store-publish.ps1",
                WorkingDirectory = Directory.Exists(harnessRoot) ? harnessRoot : Environment.CurrentDirectory,
                PortfolioRoot = portfolioRoot,
                DeliveryRoot = defaultDeliveryRoot ?? string.Empty,
                Arguments = args,
                Timeout = TimeSpan.FromMinutes(30),
            };

            ReleaseCliResponse response = await cliRunner.RunAsync(request, ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(response.CommandPreview) ? preview : response.CommandPreview;

            if (response.Cancelled)
            {
                return BuildStagingResult(
                    trimmedKey,
                    trimmedVersion,
                    ReleaseActionOutcome.Cancelled,
                    response.ExitCode,
                    identityName,
                    publisher,
                    publisherDisplayName,
                    frozenAnchorValid,
                    preflightVerdict,
                    wackVerdict: string.Empty,
                    wackCommand: string.Empty,
                    outDir: outDir?.Trim() ?? string.Empty,
                    reportPath: string.Empty,
                    sha256: string.Empty,
                    stagedFiles: Array.Empty<string>(),
                    listingSources: listingSources,
                    listingMergeNextStep: listingMergeNextStep,
                    steps: steps,
                    message: "Store staging was cancelled.",
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFail: true);
            }

            if (response.TimedOut || response.ExitCode != 0)
            {
                string errText = ExtractJsonOrLineError(response.StandardError, response.StandardOutput,
                    response.TimedOut ? "store staging timed out" : $"exit code {response.ExitCode}");
                steps.Add(new StoreStagingStepItem
                {
                    Step = "stage-store-publish",
                    Status = StoreStagingStepStatus.Fail,
                    Verdict = "FAIL",
                    Detail = errText,
                    NextAction = "Fix the staging error above and re-run Stage Store Package.",
                });
                return BuildStagingResult(
                    trimmedKey,
                    trimmedVersion,
                    ReleaseActionOutcome.Failed,
                    response.ExitCode,
                    identityName,
                    publisher,
                    publisherDisplayName,
                    frozenAnchorValid,
                    preflightVerdict,
                    wackVerdict: string.Empty,
                    wackCommand: string.Empty,
                    outDir: outDir?.Trim() ?? string.Empty,
                    reportPath: string.Empty,
                    sha256: string.Empty,
                    stagedFiles: Array.Empty<string>(),
                    listingSources: listingSources,
                    listingMergeNextStep: listingMergeNextStep,
                    steps: steps,
                    message: $"Store staging failed for '{trimmedKey}': {errText}",
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFail: true);
            }

            if (string.IsNullOrWhiteSpace(response.StandardOutput))
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "stage-store-publish",
                    Status = StoreStagingStepStatus.Fail,
                    Verdict = "FAIL",
                    Detail = "stage-store-publish.ps1 exited 0 but returned empty JSON output.",
                    NextAction = "Check stage-store-publish.ps1 output and re-run staging.",
                });
                return BuildStagingResult(
                    trimmedKey,
                    trimmedVersion,
                    ReleaseActionOutcome.Failed,
                    response.ExitCode,
                    identityName,
                    publisher,
                    publisherDisplayName,
                    frozenAnchorValid,
                    preflightVerdict,
                    wackVerdict: string.Empty,
                    wackCommand: string.Empty,
                    outDir: outDir?.Trim() ?? string.Empty,
                    reportPath: string.Empty,
                    sha256: string.Empty,
                    stagedFiles: Array.Empty<string>(),
                    listingSources: listingSources,
                    listingMergeNextStep: listingMergeNextStep,
                    steps: steps,
                    message: "Store staging returned empty JSON output.",
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFail: true);
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(response.StandardOutput);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    throw new JsonException("Root JSON value is not an object.");
                }

                string parsedVersion = ReleaseCenterFileIo.GetString(root, "version");
                if (string.IsNullOrWhiteSpace(parsedVersion))
                {
                    parsedVersion = trimmedVersion;
                }

                string parsedIdentity = ReleaseCenterFileIo.GetString(root, "identityName");
                if (!string.IsNullOrWhiteSpace(parsedIdentity))
                {
                    identityName = parsedIdentity;
                }

                string parsedPublisher = ReleaseCenterFileIo.GetString(root, "publisher");
                if (!string.IsNullOrWhiteSpace(parsedPublisher))
                {
                    publisher = parsedPublisher;
                }

                string sha256 = ReleaseCenterFileIo.GetString(root, "sha256");
                string wackVerdict = ReleaseCenterFileIo.GetString(root, "wack");
                string resolvedOutDir = ReleaseCenterFileIo.GetString(root, "outDir");
                if (string.IsNullOrWhiteSpace(resolvedOutDir))
                {
                    resolvedOutDir = outDir?.Trim() ?? string.Empty;
                }

                string reportPath = ReleaseCenterFileIo.GetString(root, "report");
                bool reportedUploaded = ReleaseCenterFileIo.GetBool(root, "uploaded", false);

                var stagedFiles = new List<string>();
                if (ReleaseCenterFileIo.TryGetProperty(root, "staged", out JsonElement stagedEl) &&
                    stagedEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in stagedEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String)
                        {
                            string pathText = item.GetString() ?? string.Empty;
                            if (!string.IsNullOrWhiteSpace(pathText))
                            {
                                stagedFiles.Add(pathText);
                            }
                        }
                    }
                }

                if (ReleaseCenterFileIo.TryGetProperty(root, "steps", out JsonElement stepsEl) &&
                    stepsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement stepEl in stepsEl.EnumerateArray())
                    {
                        if (stepEl.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string stepName = ReleaseCenterFileIo.GetString(stepEl, "step");
                        string rawOutcome = ReleaseCenterFileIo.GetString(stepEl, "outcome").Trim().ToLowerInvariant();
                        string why = ReleaseCenterFileIo.GetString(stepEl, "why");
                        StoreStagingStepStatus status = rawOutcome switch
                        {
                            "ok" => StoreStagingStepStatus.Pass,
                            "pass" => StoreStagingStepStatus.Pass,
                            "failed" => StoreStagingStepStatus.Fail,
                            "fail" => StoreStagingStepStatus.Fail,
                            _ => StoreStagingStepStatus.Manual,
                        };
                        string verdict = ToVerdictWord(status);
                        string nextAction = status switch
                        {
                            StoreStagingStepStatus.Manual when string.Equals(stepName, "wack", StringComparison.OrdinalIgnoreCase) =>
                                "Run WACK elevated, save WACKReport.xml into the staging folder, and re-run staging.",
                            StoreStagingStepStatus.Manual when string.Equals(stepName, "listing", StringComparison.OrdinalIgnoreCase) =>
                                string.IsNullOrWhiteSpace(listingMergeNextStep) ? why : listingMergeNextStep,
                            StoreStagingStepStatus.Fail =>
                                "Resolve the failed check above before any submission.",
                            _ => string.Empty,
                        };
                        if (string.Equals(stepName, "listing", StringComparison.OrdinalIgnoreCase) &&
                            string.IsNullOrWhiteSpace(listingMergeNextStep) &&
                            !string.IsNullOrWhiteSpace(why))
                        {
                            listingMergeNextStep = why;
                        }

                        steps.Add(new StoreStagingStepItem
                        {
                            Step = stepName,
                            Status = status,
                            Verdict = verdict,
                            Detail = why,
                            NextAction = nextAction,
                        });
                    }
                }

                if (reportedUploaded)
                {
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "upload-forbidden",
                        Status = StoreStagingStepStatus.Fail,
                        Verdict = "FAIL",
                        Detail = "Staging output unexpectedly reported uploaded=true; safe staging never uploads (Invariant 4).",
                        NextAction = "Inspect the store staging script and stop immediately.",
                    });
                }

                bool publisherMatches = string.Equals(publisher, FrozenStorePublisher, StringComparison.Ordinal);
                if (!publisherMatches)
                {
                    frozenAnchorValid = false;
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "frozen-anchor-verify",
                        Status = StoreStagingStepStatus.Fail,
                        Verdict = "FAIL",
                        Detail = $"Publisher '{publisher}' does not match frozen anchor '{FrozenStorePublisher}'.",
                        NextAction = "Restore the frozen Publisher anchor before staging.",
                    });
                }
                else
                {
                    frozenAnchorValid = !string.IsNullOrWhiteSpace(identityName);
                    if (!steps.Any(s => string.Equals(s.Step, "identity-readback", StringComparison.OrdinalIgnoreCase)))
                    {
                        steps.Add(new StoreStagingStepItem
                        {
                            Step = "frozen-anchor-verify",
                            Status = frozenAnchorValid ? StoreStagingStepStatus.Pass : StoreStagingStepStatus.Fail,
                            Verdict = frozenAnchorValid ? "PASS" : "FAIL",
                            Detail = frozenAnchorValid
                                ? $"Publisher matches frozen anchor; IdentityName='{identityName}'."
                                : "IdentityName is missing from staging result.",
                            NextAction = frozenAnchorValid ? string.Empty : "Declare IdentityName in STORE_PUBLISHING.md.",
                        });
                    }
                }

                bool validSha = Sha256HexPattern.IsMatch(sha256);
                steps.Add(new StoreStagingStepItem
                {
                    Step = "package-sha256",
                    Status = validSha ? StoreStagingStepStatus.Pass : StoreStagingStepStatus.Fail,
                    Verdict = validSha ? "PASS" : "FAIL",
                    Detail = validSha ? $"SHA-256 recorded: {sha256}" : "Staged package SHA-256 sidecar is missing or invalid.",
                    NextAction = validSha ? string.Empty : "Re-run staging to produce the package .sha256 sidecar.",
                });

                string wackCommand = ReadWackCommandPassive(resolvedOutDir);
                bool anyFail = steps.Any(s => s.Status == StoreStagingStepStatus.Fail);

                return BuildStagingResult(
                    trimmedKey,
                    parsedVersion,
                    anyFail ? ReleaseActionOutcome.Failed : ReleaseActionOutcome.Succeeded,
                    response.ExitCode,
                    identityName,
                    publisher,
                    string.IsNullOrWhiteSpace(publisherDisplayName) ? FrozenStorePublisherDisplayName : publisherDisplayName,
                    frozenAnchorValid,
                    preflightVerdict,
                    wackVerdict,
                    wackCommand,
                    resolvedOutDir,
                    reportPath,
                    sha256,
                    stagedFiles,
                    listingSources,
                    listingMergeNextStep,
                    steps,
                    message: anyFail
                        ? $"Store staging completed with FAIL item(s) for '{trimmedKey}' {parsedVersion}."
                        : $"Store package staged safely for '{trimmedKey}' {parsedVersion} (not uploaded).",
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFail: anyFail);
            }
            catch (JsonException ex)
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "stage-store-publish",
                    Status = StoreStagingStepStatus.Fail,
                    Verdict = "FAIL",
                    Detail = $"Could not parse staging JSON output: {ex.Message}",
                    NextAction = "Inspect stage-store-publish.ps1 output and re-run staging.",
                });
                return BuildStagingResult(
                    trimmedKey,
                    trimmedVersion,
                    ReleaseActionOutcome.Failed,
                    response.ExitCode,
                    identityName,
                    publisher,
                    publisherDisplayName,
                    frozenAnchorValid,
                    preflightVerdict,
                    wackVerdict: string.Empty,
                    wackCommand: string.Empty,
                    outDir: outDir?.Trim() ?? string.Empty,
                    reportPath: string.Empty,
                    sha256: string.Empty,
                    stagedFiles: Array.Empty<string>(),
                    listingSources: listingSources,
                    listingMergeNextStep: listingMergeNextStep,
                    steps: steps,
                    message: $"Store staging returned unreadable JSON: {ex.Message}",
                    rawOutput: response.StandardOutput,
                    errorOutput: response.StandardError,
                    commandPreview: commandPreview,
                    executedAtUtc: DateTimeOffset.UtcNow,
                    forceFail: true);
            }
        }

        /// <summary>Parses release-ledger.ps1 probe stdout lines into per-channel outcomes with Play rule 12 enforced.</summary>
        public static IReadOnlyList<ReleaseProbeChannelOutcome> ParseSingleProjectProbeOutput(
            string repoKey,
            string repoPath,
            string ledgerScriptPath,
            IReadOnlyList<string> lines,
            IReadOnlyList<ReleaseChannelEntry> declaredChannels,
            IList<string>? warnings = null)
        {
            var byKey = new Dictionary<string, MutableProbeChannel>(StringComparer.Ordinal);
            foreach (ReleaseChannelEntry ch in declaredChannels)
            {
                if (string.IsNullOrWhiteSpace(ch.Key) || byKey.ContainsKey(ch.Key))
                {
                    continue;
                }

                byKey[ch.Key] = new MutableProbeChannel
                {
                    ChannelKey = ch.Key,
                    Kind = string.IsNullOrWhiteSpace(ch.Kind) ? ch.Channel : ch.Kind,
                    Existing = ch,
                };
            }

            foreach (string rawLine in lines)
            {
                string line = (rawLine ?? string.Empty).TrimEnd();
                Match m = ProbeLinePattern.Match(line);
                if (!m.Success)
                {
                    continue;
                }

                string word = m.Groups[1].Value;
                string key = m.Groups[2].Value;
                string rest = m.Groups[3].Value.Trim();

                if (!byKey.TryGetValue(key, out MutableProbeChannel? acc))
                {
                    continue;
                }

                acc.Seen = true;
                switch (word)
                {
                    case "unverified":
                        acc.UnverifiedReason = rest;
                        break;
                    case "recorded":
                    case "would record":
                        acc.ChangedParts.Add(rest);
                        ParseVersionAndState(rest, out string ver, out string state);
                        if (ver.Length > 0 && acc.Version.Length == 0)
                        {
                            acc.Version = ver;
                        }

                        if (state.Length > 0 && acc.ObservedState.Length == 0)
                        {
                            acc.ObservedState = state;
                        }

                        break;
                    case "reading":
                        acc.Readings.Add(ScopeSuffixPattern.Replace(rest, string.Empty).Trim());
                        break;
                }
            }

            var outcomes = new List<ReleaseProbeChannelOutcome>(byKey.Count);
            foreach (MutableProbeChannel acc in byKey.Values)
            {
                outcomes.Add(FinalizeChannelOutcome(
                    repoKey,
                    repoPath,
                    ledgerScriptPath,
                    acc,
                    warnings));
            }

            return outcomes.ToArray();
        }

        private static List<ReleaseProbeChannelOutcome> ParseAllChannelProbeOutput(
            string rawOutput,
            string ledgerScriptPath,
            string portfolioRoot,
            string? deliveryRoot,
            ReleaseLedgerAndPrepReader reader,
            bool dryRun,
            IList<string> warnings,
            out ReleaseCenterSnapshot? refreshed)
        {
            refreshed = null;
            var outcomes = new List<ReleaseProbeChannelOutcome>();
            if (string.IsNullOrWhiteSpace(rawOutput))
            {
                return outcomes;
            }

            string trimmed = rawOutput.TrimStart();
            if (trimmed.StartsWith("{", StringComparison.Ordinal))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(rawOutput);
                    JsonElement root = doc.RootElement;
                    Dictionary<string, string> repoPathsByKey = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

                    if (ReleaseCenterFileIo.TryGetProperty(root, "releases", out JsonElement relEl) &&
                        relEl.ValueKind == JsonValueKind.Object)
                    {
                        refreshed = reader.ParsePqReleasesJson(
                            relEl.GetRawText(),
                            portfolioRoot,
                            deliveryRoot,
                            probed: !dryRun);
                        foreach (ReleaseProjectMatrixRow row in refreshed.Repos)
                        {
                            if (!string.IsNullOrWhiteSpace(row.Key) && !string.IsNullOrWhiteSpace(row.Path))
                            {
                                repoPathsByKey[row.Key] = row.Path;
                            }
                        }
                    }

                    if (ReleaseCenterFileIo.TryGetProperty(root, "probe", out JsonElement probeEl) &&
                        probeEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in probeEl.EnumerateArray())
                        {
                            if (item.ValueKind != JsonValueKind.Object)
                            {
                                continue;
                            }

                            string repoKey = ReleaseCenterFileIo.GetString(item, "repo");
                            string chKey = ReleaseCenterFileIo.GetString(item, "key");
                            string kind = ReleaseCenterFileIo.GetString(item, "kind");
                            string rawRes = ReleaseCenterFileIo.GetString(item, "result").Trim().ToLowerInvariant();
                            string detail = ReleaseCenterFileIo.GetString(item, "detail");
                            string confirm = ReleaseCenterFileIo.GetString(item, "confirm");
                            bool isPlay = string.Equals(kind, "play", StringComparison.OrdinalIgnoreCase);

                            ReleaseProbeChannelStatus status = rawRes switch
                            {
                                "changed" => ReleaseProbeChannelStatus.Changed,
                                "unchanged" => ReleaseProbeChannelStatus.Unchanged,
                                "failed" => ReleaseProbeChannelStatus.Failed,
                                _ => ReleaseProbeChannelStatus.Unverified,
                            };

                            ParseVersionAndState(detail, out string ver, out string state);
                            if (isPlay)
                            {
                                if (status == ReleaseProbeChannelStatus.Changed)
                                {
                                    status = ReleaseProbeChannelStatus.Unverified;
                                    warnings.Add($"{repoKey}/{chKey}: Play probe never auto-confirms track states (RELEASE-LEDGER rule 12).");
                                }

                                if (string.IsNullOrWhiteSpace(confirm))
                                {
                                    repoPathsByKey.TryGetValue(repoKey, out string? rp);
                                    confirm = BuildPlayManualConfirmCommand(ledgerScriptPath, rp ?? string.Empty, chKey, ver);
                                }
                            }

                            bool isNewLive = !isPlay &&
                                             status == ReleaseProbeChannelStatus.Changed &&
                                             string.Equals(state, "live", StringComparison.OrdinalIgnoreCase);
                            bool isStalled = IsStalledReviewState(state) || IsStalledReviewDetail(detail);

                            outcomes.Add(new ReleaseProbeChannelOutcome
                            {
                                RepoKey = repoKey,
                                ChannelKey = chKey,
                                Kind = kind,
                                Status = status,
                                Result = StatusWord(status),
                                Detail = detail,
                                Version = ver,
                                ObservedState = state,
                                IsNewlyPublished = isNewLive,
                                IsStalledReview = isStalled,
                                RequiresOwnerConfirm = isPlay,
                                PlayManualConfirmCommand = isPlay ? confirm : string.Empty,
                                Readings = Array.Empty<string>(),
                            });
                        }

                        return outcomes;
                    }
                }
                catch (JsonException ex)
                {
                    warnings.Add($"pq releases -Probe -Json returned unreadable JSON ({ex.Message}); attempting plain-text fallback.");
                }
            }

            // Plain-text fallback matching Invoke-PqReleasesProbe console output.
            string currentRepo = string.Empty;
            foreach (string rawLine in SplitLines(rawOutput))
            {
                string line = rawLine ?? string.Empty;
                Match header = PqProbeHeaderPattern.Match(line);
                if (header.Success)
                {
                    currentRepo = header.Groups[1].Value;
                    continue;
                }

                Match failed = PqProbeFailedLinePattern.Match(line);
                if (failed.Success)
                {
                    outcomes.Add(new ReleaseProbeChannelOutcome
                    {
                        RepoKey = currentRepo,
                        Status = ReleaseProbeChannelStatus.Failed,
                        Result = "failed",
                        Detail = failed.Groups[2].Value.Trim(),
                    });
                    continue;
                }

                Match confirmMatch = PqManualConfirmPattern.Match(line);
                if (confirmMatch.Success && outcomes.Count > 0)
                {
                    int lastIdx = outcomes.Count - 1;
                    ReleaseProbeChannelOutcome prev = outcomes[lastIdx];
                    outcomes[lastIdx] = new ReleaseProbeChannelOutcome
                    {
                        RepoKey = prev.RepoKey,
                        ChannelKey = prev.ChannelKey,
                        Kind = "play",
                        Status = prev.Status == ReleaseProbeChannelStatus.Changed ? ReleaseProbeChannelStatus.Unverified : prev.Status,
                        Result = prev.Status == ReleaseProbeChannelStatus.Changed ? "unverified" : prev.Result,
                        Detail = prev.Detail,
                        Version = prev.Version,
                        ObservedState = prev.ObservedState,
                        IsNewlyPublished = false,
                        IsStalledReview = prev.IsStalledReview,
                        RequiresOwnerConfirm = true,
                        PlayManualConfirmCommand = confirmMatch.Groups[1].Value.Trim(),
                        Readings = prev.Readings,
                    };
                    continue;
                }

                Match chLine = PqProbeChannelLinePattern.Match(line);
                if (chLine.Success)
                {
                    string chKey = chLine.Groups[1].Value;
                    if (chLine.Groups[5].Success)
                    {
                        string readingText = ScopeSuffixPattern.Replace(chLine.Groups[5].Value, string.Empty).Trim();
                        int existingIdx = outcomes.FindLastIndex(o =>
                            string.Equals(o.RepoKey, currentRepo, StringComparison.Ordinal) &&
                            string.Equals(o.ChannelKey, chKey, StringComparison.Ordinal));
                        if (existingIdx >= 0)
                        {
                            ReleaseProbeChannelOutcome prev = outcomes[existingIdx];
                            var updatedReadings = new List<string>(prev.Readings) { readingText };
                            outcomes[existingIdx] = new ReleaseProbeChannelOutcome
                            {
                                RepoKey = prev.RepoKey,
                                ChannelKey = prev.ChannelKey,
                                Kind = prev.Kind,
                                Status = prev.Status,
                                Result = prev.Result,
                                Detail = prev.Detail,
                                Version = prev.Version,
                                ObservedState = prev.ObservedState,
                                IsNewlyPublished = prev.IsNewlyPublished,
                                IsStalledReview = prev.IsStalledReview || IsStalledReviewDetail(readingText),
                                RequiresOwnerConfirm = prev.RequiresOwnerConfirm,
                                PlayManualConfirmCommand = prev.PlayManualConfirmCommand,
                                Readings = updatedReadings.ToArray(),
                            };
                        }
                        continue;
                    }

                    ReleaseProbeChannelStatus status;
                    string detail = string.Empty;
                    if (chLine.Groups[3].Success)
                    {
                        status = ReleaseProbeChannelStatus.Changed;
                        detail = chLine.Groups[3].Value.Trim();
                    }
                    else if (chLine.Groups[4].Success)
                    {
                        status = ReleaseProbeChannelStatus.Unverified;
                        detail = chLine.Groups[4].Value.Trim();
                    }
                    else
                    {
                        status = ReleaseProbeChannelStatus.Unchanged;
                    }

                    ParseVersionAndState(detail, out string ver, out string state);
                    outcomes.Add(new ReleaseProbeChannelOutcome
                    {
                        RepoKey = currentRepo,
                        ChannelKey = chKey,
                        Kind = string.Empty,
                        Status = status,
                        Result = StatusWord(status),
                        Detail = detail,
                        Version = ver,
                        ObservedState = state,
                        IsNewlyPublished = status == ReleaseProbeChannelStatus.Changed &&
                                           string.Equals(state, "live", StringComparison.OrdinalIgnoreCase),
                        IsStalledReview = IsStalledReviewState(state) || IsStalledReviewDetail(detail),
                    });
                }
            }

            return outcomes;
        }

        private static ReleaseProbeChannelOutcome FinalizeChannelOutcome(
            string repoKey,
            string repoPath,
            string ledgerScriptPath,
            MutableProbeChannel acc,
            IList<string>? warnings)
        {
            bool isPlay = string.Equals(acc.Kind, "play", StringComparison.OrdinalIgnoreCase);
            ReleaseProbeChannelStatus status;
            string detail;

            if (!string.IsNullOrWhiteSpace(acc.UnverifiedReason))
            {
                status = ReleaseProbeChannelStatus.Unverified;
                detail = acc.UnverifiedReason;
            }
            else if (acc.ChangedParts.Count > 0)
            {
                if (isPlay)
                {
                    status = ReleaseProbeChannelStatus.Unverified;
                    detail = "Play readings never auto-confirm track states (RELEASE-LEDGER rule 12).";
                    warnings?.Add($"{repoKey}/{acc.ChannelKey}: ignored automatic Play state change; confirm manually.");
                }
                else
                {
                    status = ReleaseProbeChannelStatus.Changed;
                    detail = string.Join(", ", acc.ChangedParts);
                }
            }
            else if (!acc.Seen)
            {
                status = ReleaseProbeChannelStatus.Unverified;
                detail = "the probe printed nothing for this channel";
            }
            else
            {
                status = ReleaseProbeChannelStatus.Unchanged;
                detail = acc.Readings.Count > 0 ? acc.Readings[0] : string.Empty;
            }

            string version = acc.Version;
            if (string.IsNullOrWhiteSpace(version) && acc.Existing?.InFlight.Count > 0)
            {
                version = acc.Existing.InFlight[0].Version;
            }

            string confirmCmd = string.Empty;
            if (isPlay)
            {
                confirmCmd = BuildPlayManualConfirmCommand(ledgerScriptPath, repoPath, acc.ChannelKey, version);
            }

            bool isNewLive = !isPlay &&
                             status == ReleaseProbeChannelStatus.Changed &&
                             string.Equals(acc.ObservedState, "live", StringComparison.OrdinalIgnoreCase);

            bool existingStalled = acc.Existing != null &&
                (acc.Existing.State == ReleaseChannelState.Blocked ||
                 acc.Existing.InFlight.Any(f => IsStalledReviewState(f.State)));
            bool readingStalled = acc.Readings.Any(IsStalledReviewDetail);
            bool isStalled = IsStalledReviewState(acc.ObservedState) || readingStalled ||
                             (status != ReleaseProbeChannelStatus.Changed && existingStalled);

            return new ReleaseProbeChannelOutcome
            {
                RepoKey = repoKey,
                ChannelKey = acc.ChannelKey,
                Kind = acc.Kind,
                Status = status,
                Result = StatusWord(status),
                Detail = detail,
                Version = version,
                ObservedState = isPlay ? string.Empty : acc.ObservedState,
                IsNewlyPublished = isNewLive,
                IsStalledReview = isStalled,
                RequiresOwnerConfirm = isPlay,
                PlayManualConfirmCommand = confirmCmd,
                Readings = acc.Readings.ToArray(),
            };
        }

        private static ReleaseProbeRunResult BuildAggregateProbeResult(
            string scope,
            string projectKey,
            bool dryRun,
            int exitCode,
            IReadOnlyList<ReleaseProbeChannelOutcome> outcomes,
            IReadOnlyList<string> warnings,
            string rawOutput,
            string errorOutput,
            string commandPreview,
            ReleaseCenterSnapshot? refreshedSnapshot,
            DateTimeOffset executedAtUtc,
            bool forceFailed = false)
        {
            int changed = outcomes.Count(o => o.Status == ReleaseProbeChannelStatus.Changed);
            int unchanged = outcomes.Count(o => o.Status == ReleaseProbeChannelStatus.Unchanged);
            int unverified = outcomes.Count(o => o.Status == ReleaseProbeChannelStatus.Unverified);
            int failed = outcomes.Count(o => o.Status == ReleaseProbeChannelStatus.Failed);
            ReleaseProbeChannelOutcome[] newlyPublished = outcomes.Where(o => o.IsNewlyPublished).ToArray();
            ReleaseProbeChannelOutcome[] stalled = outcomes.Where(o => o.IsStalledReview).ToArray();

            bool ok = !forceFailed && failed == 0 && exitCode == 0;
            string drySuffix = dryRun ? " (dry run, nothing written)" : string.Empty;
            string failedSuffix = failed > 0 ? $", failed {failed}" : string.Empty;
            string summary = $"{outcomes.Count} channel(s): changed {changed}, unchanged {unchanged}, unverified {unverified}{failedSuffix}{drySuffix}";
            string message = ok
                ? $"Probe finished: {summary}"
                : $"Probe completed with failures: {summary}";

            return new ReleaseProbeRunResult
            {
                Ok = ok,
                Outcome = ok ? ReleaseActionOutcome.Succeeded : ReleaseActionOutcome.Failed,
                Scope = scope,
                ProjectKey = projectKey,
                DryRun = dryRun,
                ExitCode = exitCode,
                ChangedCount = changed,
                UnchangedCount = unchanged,
                UnverifiedCount = unverified,
                FailedCount = failed,
                Outcomes = outcomes,
                NewlyPublished = newlyPublished,
                StalledReviews = stalled,
                Warnings = warnings,
                Summary = summary,
                Message = message,
                RawOutput = rawOutput,
                ErrorOutput = errorOutput,
                CommandPreview = commandPreview,
                RefreshedSnapshot = refreshedSnapshot,
                ExecutedAtUtc = executedAtUtc,
            };
        }

        private static void InspectStorePrerequisites(
            string repoPath,
            List<StoreStagingStepItem> steps,
            out string identityName,
            out string publisher,
            out string publisherDisplayName,
            out bool frozenAnchorValid,
            out string preflightVerdict,
            List<string> listingSources,
            out string listingMergeNextStep)
        {
            identityName = string.Empty;
            publisher = string.Empty;
            publisherDisplayName = string.Empty;
            frozenAnchorValid = false;
            preflightVerdict = "MISSING";
            listingMergeNextStep = string.Empty;

            // 1. Passive preflight verdict inspection (Invariant 5: never fabricate PASS).
            string preflightFile = string.Empty;
            foreach (string rel in PreflightCandidatePaths)
            {
                string full = Path.Combine(repoPath, rel.Replace('/', Path.DirectorySeparatorChar));
                if (File.Exists(full))
                {
                    preflightFile = full;
                    break;
                }
            }

            if (string.IsNullOrWhiteSpace(preflightFile))
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "preflight",
                    Status = StoreStagingStepStatus.Manual,
                    Verdict = "MANUAL",
                    Detail = "Preflight verdict not found; run preflight before any public release (Invariant 5).",
                    NextAction = "Run preflight and confirm PASS before any public upload.",
                });
            }
            else if (ReleaseCenterFileIo.TryReadAllTextShared(preflightFile, out string pfRaw, out string pfErr))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(pfRaw);
                    string v = ReleaseCenterFileIo.GetString(doc.RootElement, "verdict");
                    if (string.IsNullOrWhiteSpace(v))
                    {
                        v = ReleaseCenterFileIo.GetString(doc.RootElement, "status");
                    }

                    preflightVerdict = string.IsNullOrWhiteSpace(v) ? "MISSING" : v.Trim().ToUpperInvariant();
                    if (string.Equals(preflightVerdict, "PASS", StringComparison.Ordinal))
                    {
                        steps.Add(new StoreStagingStepItem
                        {
                            Step = "preflight",
                            Status = StoreStagingStepStatus.Pass,
                            Verdict = "PASS",
                            Detail = $"Preflight verdict PASS ({Path.GetFileName(preflightFile)}).",
                        });
                    }
                    else if (string.Equals(preflightVerdict, "FAIL", StringComparison.Ordinal))
                    {
                        steps.Add(new StoreStagingStepItem
                        {
                            Step = "preflight",
                            Status = StoreStagingStepStatus.Fail,
                            Verdict = "FAIL",
                            Detail = $"Preflight verdict FAIL ({Path.GetFileName(preflightFile)}).",
                            NextAction = "Fix every failing preflight check before any store submission.",
                        });
                    }
                    else
                    {
                        steps.Add(new StoreStagingStepItem
                        {
                            Step = "preflight",
                            Status = StoreStagingStepStatus.Manual,
                            Verdict = "MANUAL",
                            Detail = $"Preflight verdict '{preflightVerdict}' is not PASS ({Path.GetFileName(preflightFile)}).",
                            NextAction = "Re-run preflight and verify verdict is PASS.",
                        });
                    }
                }
                catch (JsonException ex)
                {
                    preflightVerdict = "INVALID";
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "preflight",
                        Status = StoreStagingStepStatus.Fail,
                        Verdict = "FAIL",
                        Detail = $"Preflight file is unreadable JSON ({ex.Message}).",
                        NextAction = "Regenerate a valid preflight verdict file.",
                    });
                }
            }
            else
            {
                preflightVerdict = "UNREADABLE";
                steps.Add(new StoreStagingStepItem
                {
                    Step = "preflight",
                    Status = StoreStagingStepStatus.Manual,
                    Verdict = "MANUAL",
                    Detail = $"Preflight file unreadable ({pfErr}).",
                    NextAction = "Check permissions or regenerate preflight verdict.",
                });
            }

            // 2. STORE_PUBLISHING.md frozen anchor inspection (Invariant 1).
            string storePubPath = Path.Combine(repoPath, "STORE_PUBLISHING.md");
            if (!File.Exists(storePubPath))
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "frozen-anchors-doc",
                    Status = StoreStagingStepStatus.Manual,
                    Verdict = "MANUAL",
                    Detail = "STORE_PUBLISHING.md not found in repository; IdentityName and Publisher will be verified from staged output.",
                    NextAction = "Add or confirm reserved IdentityName and frozen Publisher before submission.",
                });
            }
            else if (ReleaseCenterFileIo.TryReadAllTextShared(storePubPath, out string spText, out string spErr))
            {
                foreach (string line in SplitLines(spText))
                {
                    Match m = StoreIdentityRowPattern.Match(line);
                    if (!m.Success)
                    {
                        continue;
                    }

                    string field = m.Groups["field"].Value;
                    string val = m.Groups["v"].Value.Trim();
                    if (string.Equals(field, "Identity/Name", StringComparison.Ordinal))
                    {
                        identityName = val;
                    }
                    else if (string.Equals(field, "Identity/Publisher", StringComparison.Ordinal))
                    {
                        publisher = val;
                    }
                    else if (string.Equals(field, "Properties/PublisherDisplayName", StringComparison.Ordinal))
                    {
                        publisherDisplayName = val;
                    }
                }

                if (!string.IsNullOrWhiteSpace(publisher) &&
                    !string.Equals(publisher, FrozenStorePublisher, StringComparison.Ordinal))
                {
                    frozenAnchorValid = false;
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "frozen-anchors-doc",
                        Status = StoreStagingStepStatus.Fail,
                        Verdict = "FAIL",
                        Detail = $"STORE_PUBLISHING.md Publisher '{publisher}' does not match frozen anchor '{FrozenStorePublisher}'.",
                        NextAction = "Restore the frozen Publisher anchor immediately.",
                    });
                }
                else if (string.IsNullOrWhiteSpace(identityName))
                {
                    frozenAnchorValid = false;
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "frozen-anchors-doc",
                        Status = StoreStagingStepStatus.Fail,
                        Verdict = "FAIL",
                        Detail = "STORE_PUBLISHING.md is missing Package/Identity/Name.",
                        NextAction = "Record the reserved Package/Identity/Name in STORE_PUBLISHING.md.",
                    });
                }
                else
                {
                    frozenAnchorValid = true;
                    steps.Add(new StoreStagingStepItem
                    {
                        Step = "frozen-anchors-doc",
                        Status = StoreStagingStepStatus.Pass,
                        Verdict = "PASS",
                        Detail = $"STORE_PUBLISHING.md anchors valid (IdentityName='{identityName}').",
                    });
                }
            }
            else
            {
                steps.Add(new StoreStagingStepItem
                {
                    Step = "frozen-anchors-doc",
                    Status = StoreStagingStepStatus.Manual,
                    Verdict = "MANUAL",
                    Detail = $"Could not read STORE_PUBLISHING.md ({spErr}).",
                    NextAction = "Verify STORE_PUBLISHING.md readability.",
                });
            }

            // 3. Listing sources discovery for export-then-merge next click path.
            foreach (string rel in ListingCandidatePaths)
            {
                string full = Path.Combine(repoPath, rel.Replace('/', Path.DirectorySeparatorChar));
                if (File.Exists(full) || Directory.Exists(full))
                {
                    listingSources.Add(rel);
                }
            }

            if (listingSources.Count > 0)
            {
                string? mergeScript = listingSources.FirstOrDefault(s =>
                    s.EndsWith("merge-listing-export.ps1", StringComparison.OrdinalIgnoreCase));
                listingMergeNextStep = mergeScript != null
                    ? $"Export fresh Partner Center CSV (UTF-8 no BOM, quoted, CRLF), then merge using {mergeScript}."
                    : $"Export fresh Partner Center CSV (UTF-8 no BOM, quoted, CRLF), then merge from: {string.Join(", ", listingSources)}.";
            }
        }

        private static StoreStagingChecklistResult BuildStagingResult(
            string projectKey,
            string version,
            ReleaseActionOutcome outcome,
            int exitCode,
            string identityName,
            string publisher,
            string publisherDisplayName,
            bool frozenAnchorValid,
            string preflightVerdict,
            string wackVerdict,
            string wackCommand,
            string outDir,
            string reportPath,
            string sha256,
            IReadOnlyList<string> stagedFiles,
            IReadOnlyList<string> listingSources,
            string listingMergeNextStep,
            IReadOnlyList<StoreStagingStepItem> steps,
            string message,
            string rawOutput,
            string errorOutput,
            string commandPreview,
            DateTimeOffset executedAtUtc,
            bool forceFail)
        {
            int passCount = steps.Count(s => s.Status == StoreStagingStepStatus.Pass);
            int failCount = steps.Count(s => s.Status == StoreStagingStepStatus.Fail);
            int manualCount = steps.Count(s => s.Status == StoreStagingStepStatus.Manual);

            string overallVerdict = (forceFail || failCount > 0)
                ? "FAIL"
                : (manualCount > 0 ? "MANUAL" : "PASS");

            string nextClickPath = overallVerdict == "FAIL"
                ? "Fix all FAIL items above and re-run Stage Store Package."
                : !string.IsNullOrWhiteSpace(reportPath)
                    ? $"Review {reportPath}; complete any MANUAL steps (WACK / listing CSV merge), then upload manually in Partner Center."
                    : !string.IsNullOrWhiteSpace(listingMergeNextStep)
                        ? listingMergeNextStep
                        : "Open Partner Center > Apps and games > Create new submission (manual owner step).";

            return new StoreStagingChecklistResult
            {
                Ok = !forceFail && failCount == 0 && outcome == ReleaseActionOutcome.Succeeded,
                Outcome = outcome,
                OverallVerdict = overallVerdict,
                ProjectKey = projectKey,
                Version = version,
                Uploaded = false,
                IdentityName = identityName,
                Publisher = publisher,
                PublisherDisplayName = publisherDisplayName,
                FrozenAnchorValid = frozenAnchorValid,
                PreflightVerdict = preflightVerdict,
                WackVerdict = wackVerdict,
                WackCommand = wackCommand,
                OutDir = outDir,
                ReportPath = reportPath,
                Sha256 = sha256,
                StagedFiles = stagedFiles,
                ListingSources = listingSources,
                ListingMergeNextStep = listingMergeNextStep,
                NextClickPath = nextClickPath,
                Steps = steps,
                PassCount = passCount,
                FailCount = failCount,
                ManualCount = manualCount,
                ExitCode = exitCode,
                Message = message,
                RawOutput = rawOutput,
                ErrorOutput = errorOutput,
                CommandPreview = commandPreview,
                ExecutedAtUtc = executedAtUtc,
            };
        }

        private static StoreStagingChecklistResult BuildRefusedStagingResult(
            string projectKey,
            string version,
            DateTimeOffset now,
            string reason)
        {
            var step = new StoreStagingStepItem
            {
                Step = "validation",
                Status = StoreStagingStepStatus.Fail,
                Verdict = "FAIL",
                Detail = reason,
                NextAction = "Fix the input parameters and try again.",
            };
            return new StoreStagingChecklistResult
            {
                Ok = false,
                Outcome = ReleaseActionOutcome.Refused,
                OverallVerdict = "FAIL",
                ProjectKey = projectKey,
                Version = version,
                Uploaded = false,
                Steps = new[] { step },
                FailCount = 1,
                ExitCode = 2,
                Message = reason,
                NextClickPath = "Fix the input parameters and try again.",
                ExecutedAtUtc = now,
            };
        }

        private static ReleaseProbeRunResult BuildRefusedProbeResult(
            string scope,
            string projectKey,
            bool dryRun,
            DateTimeOffset now,
            string reason)
        {
            return new ReleaseProbeRunResult
            {
                Ok = false,
                Outcome = ReleaseActionOutcome.Refused,
                Scope = scope,
                ProjectKey = projectKey,
                DryRun = dryRun,
                ExitCode = 2,
                FailedCount = 0,
                Summary = reason,
                Message = reason,
                ExecutedAtUtc = now,
            };
        }

        private ReleaseProjectMatrixRow? ResolveRepoRow(string projectKey, string? repoPathOverride)
        {
            if (!string.IsNullOrWhiteSpace(repoPathOverride))
            {
                if (!Directory.Exists(repoPathOverride))
                {
                    return null;
                }

                return reader.ReadRepoDirect(
                    new ReleaseRepoDescriptor { Key = projectKey, Path = repoPathOverride },
                    defaultDeliveryRoot);
            }

            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return null;
            }

            ReleaseCenterSnapshot snap = reader.ReadFromPortfolio(portfolioRoot, defaultDeliveryRoot);
            return snap.Repos.FirstOrDefault(r => string.Equals(r.Key, projectKey, StringComparison.Ordinal));
        }

        private string ResolveRepoPath(string projectKey, string? repoPathOverride)
        {
            if (!string.IsNullOrWhiteSpace(repoPathOverride))
            {
                return repoPathOverride.Trim();
            }

            ReleaseProjectMatrixRow? row = ResolveRepoRow(projectKey, repoPathOverride: null);
            return row?.Path ?? string.Empty;
        }

        private static List<ReleaseChannelEntry> FlattenChannels(ReleaseProjectMatrixRow row)
        {
            var result = new List<ReleaseChannelEntry>();
            foreach (string col in ReleaseProjectMatrixRow.MatrixColumns)
            {
                if (row.ChannelsByColumn.TryGetValue(col, out IReadOnlyList<ReleaseChannelEntry>? list) && list != null)
                {
                    result.AddRange(list);
                }
            }

            return result;
        }

        private static string ReadWackCommandPassive(string outDir)
        {
            if (string.IsNullOrWhiteSpace(outDir))
            {
                return string.Empty;
            }

            string path = Path.Combine(outDir, "WACK-COMMAND.txt");
            if (!File.Exists(path))
            {
                return string.Empty;
            }

            return ReleaseCenterFileIo.TryReadAllTextShared(path, out string text, out _)
                ? text.Trim()
                : string.Empty;
        }

        private static void ParseVersionAndState(string detail, out string version, out string state)
        {
            version = string.Empty;
            state = string.Empty;
            if (string.IsNullOrWhiteSpace(detail))
            {
                return;
            }

            string first = detail.Split(',')[0].Trim();
            string[] tokens = first.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            if (tokens.Length >= 1)
            {
                version = tokens[0];
            }

            if (tokens.Length >= 2)
            {
                state = tokens[1].ToLowerInvariant();
            }
        }

        private static bool IsStalledReviewState(string? state)
        {
            if (string.IsNullOrWhiteSpace(state))
            {
                return false;
            }

            string s = state.Trim().ToLowerInvariant();
            return s == "blocked" || s == "rejected" || s == "submitted" || s == "pending";
        }

        private static bool IsStalledReviewDetail(string? detail)
        {
            if (string.IsNullOrWhiteSpace(detail))
            {
                return false;
            }

            return detail.IndexOf("IN_REVIEW", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   detail.IndexOf("APPROVED_NOT_PUBLISHED", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   detail.IndexOf("NOT_APPROVED", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   detail.IndexOf("blocked", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   detail.IndexOf("rejected", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static string ExtractJsonOrLineError(string stderr, string stdout, string fallback)
        {
            if (!string.IsNullOrWhiteSpace(stderr) && stderr.TrimStart().StartsWith("{", StringComparison.Ordinal))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(stderr);
                    string msg = ReleaseCenterFileIo.GetString(doc.RootElement, "error");
                    if (!string.IsNullOrWhiteSpace(msg))
                    {
                        return msg;
                    }
                }
                catch (JsonException)
                {
                }
            }

            return FirstNonEmptyLine(stderr, stdout, fallback);
        }

        private static string FirstNonEmptyLine(string? first, string? second, string fallback)
        {
            foreach (string? candidate in new[] { first, second })
            {
                if (string.IsNullOrWhiteSpace(candidate))
                {
                    continue;
                }

                foreach (string line in SplitLines(candidate))
                {
                    string trimmed = line.Trim();
                    if (trimmed.Length > 0)
                    {
                        return trimmed;
                    }
                }
            }

            return fallback;
        }

        private static string[] SplitLines(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return Array.Empty<string>();
            }

            return text.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
        }

        private static string StatusWord(ReleaseProbeChannelStatus status)
        {
            return status switch
            {
                ReleaseProbeChannelStatus.Changed => "changed",
                ReleaseProbeChannelStatus.Unchanged => "unchanged",
                ReleaseProbeChannelStatus.Failed => "failed",
                _ => "unverified",
            };
        }

        private static string ToVerdictWord(StoreStagingStepStatus status)
        {
            return status switch
            {
                StoreStagingStepStatus.Pass => "PASS",
                StoreStagingStepStatus.Fail => "FAIL",
                _ => "MANUAL",
            };
        }

        private static bool IsSafeKeySegment(string? key)
        {
            if (string.IsNullOrWhiteSpace(key))
            {
                return false;
            }

            return !PathTraversalKeyPattern.IsMatch(key.Trim());
        }

        private sealed class MutableProbeChannel
        {
            public string ChannelKey { get; init; } = string.Empty;
            public string Kind { get; init; } = string.Empty;
            public ReleaseChannelEntry? Existing { get; init; }
            public bool Seen { get; set; }
            public string UnverifiedReason { get; set; } = string.Empty;
            public string Version { get; set; } = string.Empty;
            public string ObservedState { get; set; } = string.Empty;
            public List<string> ChangedParts { get; } = new List<string>();
            public List<string> Readings { get; } = new List<string>();
        }
    }
}
