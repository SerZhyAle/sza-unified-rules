#nullable enable
// CANONR-1084 (child 2/5 of CANONR-0938): pure-.NET in-process feed seam, result DTOs,
// and allowlisted CLI runner seam for the PQShell Release Preparation and Build Delivery Command Center.
// Zero WPF, zero listening network ports (Invariant 11), zero file writes, zero auto-probe timers.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    /// <summary>Normalized outcome for release probe, delivery, staging, and Go-gate actions.</summary>
    public enum ReleaseActionOutcome
    {
        Succeeded,
        Refused,
        Skipped,
        Failed,
        Cancelled,
    }

    /// <summary>Per-channel outcome reported by a read-only release ledger probe.</summary>
    public enum ReleaseProbeChannelStatus
    {
        Changed,
        Unchanged,
        Unverified,
        Failed,
    }

    /// <summary>Per-step verdict reported by safe store staging.</summary>
    public enum StoreStagingStepStatus
    {
        Pass,
        Fail,
        Manual,
    }

    /// <summary>Event payload published when the passive release matrix snapshot refreshes.</summary>
    public sealed class ReleaseSnapshotUpdatedEventArgs : EventArgs
    {
        public ReleaseSnapshotUpdatedEventArgs(
            ReleaseCenterSnapshot snapshot,
            long sequence,
            string reason,
            DateTimeOffset updatedAtUtc)
        {
            Snapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
            Sequence = sequence;
            Reason = reason ?? string.Empty;
            UpdatedAtUtc = updatedAtUtc;
        }

        public ReleaseCenterSnapshot Snapshot { get; }
        public long Sequence { get; }
        public string Reason { get; }
        public DateTimeOffset UpdatedAtUtc { get; }
    }

    /// <summary>Event payload published when a live channel probe completes.</summary>
    public sealed class ReleaseProbeCompletedEventArgs : EventArgs
    {
        public ReleaseProbeCompletedEventArgs(ReleaseProbeRunResult result)
        {
            Result = result ?? throw new ArgumentNullException(nameof(result));
        }

        public ReleaseProbeRunResult Result { get; }
    }

    /// <summary>Event payload published when a Build &amp; Deliver operation completes.</summary>
    public sealed class ReleaseDeliveryCompletedEventArgs : EventArgs
    {
        public ReleaseDeliveryCompletedEventArgs(ReleaseDeliveryResult result)
        {
            Result = result ?? throw new ArgumentNullException(nameof(result));
        }

        public ReleaseDeliveryResult Result { get; }
    }

    /// <summary>Event payload published when a safe store staging check completes.</summary>
    public sealed class ReleaseStagingCompletedEventArgs : EventArgs
    {
        public ReleaseStagingCompletedEventArgs(StoreStagingChecklistResult result)
        {
            Result = result ?? throw new ArgumentNullException(nameof(result));
        }

        public StoreStagingChecklistResult Result { get; }
    }

    /// <summary>Structured outcome for one channel from a single-project or all-channel probe.</summary>
    public sealed class ReleaseProbeChannelOutcome
    {
        public string RepoKey { get; init; } = string.Empty;
        public string ChannelKey { get; init; } = string.Empty;
        public string Kind { get; init; } = string.Empty;
        public ReleaseProbeChannelStatus Status { get; init; } = ReleaseProbeChannelStatus.Unverified;
        public string Result { get; init; } = "unverified";
        public string Detail { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string ObservedState { get; init; } = string.Empty;
        public bool IsNewlyPublished { get; init; }
        public bool IsStalledReview { get; init; }
        public bool RequiresOwnerConfirm { get; init; }
        public string PlayManualConfirmCommand { get; init; } = string.Empty;
        public IReadOnlyList<string> Readings { get; init; } = Array.Empty<string>();
    }

    /// <summary>Aggregate outcome of a read-only single-project or all-channel live probe.</summary>
    public sealed class ReleaseProbeRunResult
    {
        public bool Ok { get; init; }
        public ReleaseActionOutcome Outcome { get; init; } = ReleaseActionOutcome.Failed;
        public string Scope { get; init; } = "project";
        public string ProjectKey { get; init; } = string.Empty;
        public bool DryRun { get; init; }
        public bool AlreadyInFlight { get; init; }
        public int ExitCode { get; init; }
        public int ChangedCount { get; init; }
        public int UnchangedCount { get; init; }
        public int UnverifiedCount { get; init; }
        public int FailedCount { get; init; }
        public IReadOnlyList<ReleaseProbeChannelOutcome> Outcomes { get; init; } = Array.Empty<ReleaseProbeChannelOutcome>();
        public IReadOnlyList<ReleaseProbeChannelOutcome> NewlyPublished { get; init; } = Array.Empty<ReleaseProbeChannelOutcome>();
        public IReadOnlyList<ReleaseProbeChannelOutcome> StalledReviews { get; init; } = Array.Empty<ReleaseProbeChannelOutcome>();
        public IReadOnlyList<string> Warnings { get; init; } = Array.Empty<string>();
        public string Summary { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public ReleaseCenterSnapshot? RefreshedSnapshot { get; init; }
        public DateTimeOffset ExecutedAtUtc { get; init; }
    }

    /// <summary>Structured outcome of one-click Build &amp; Deliver to the phone delivery folder.</summary>
    public sealed class ReleaseDeliveryResult
    {
        public bool Ok { get; init; }
        public ReleaseActionOutcome Outcome { get; init; } = ReleaseActionOutcome.Failed;
        public string ProjectKey { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string VersionSource { get; init; } = string.Empty;
        public bool Delivered { get; init; }
        public string DeliveryRoot { get; init; } = string.Empty;
        public string DeliveryDir { get; init; } = string.Empty;
        public IReadOnlyList<string> Artifacts { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> ArtifactNames { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> Sha256Hashes { get; init; } = Array.Empty<string>();
        public IReadOnlyDictionary<string, string> Sha256ByArtifact { get; init; } =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public DateTimeOffset? DeliveredAtUtc { get; init; }
        public double TokenWaitedSeconds { get; init; }
        public bool AndroidNotificationSent { get; init; }
        public string AndroidNotificationError { get; init; } = string.Empty;
        public ReleaseDeliverySummary? RefreshedSummary { get; init; }
        public bool AlreadyInFlight { get; init; }
        public int ExitCode { get; init; }
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAtUtc { get; init; }
    }

    /// <summary>One PASS, FAIL, or MANUAL checklist row produced by safe store staging.</summary>
    public sealed class StoreStagingStepItem
    {
        public string Step { get; init; } = string.Empty;
        public StoreStagingStepStatus Status { get; init; } = StoreStagingStepStatus.Manual;
        public string Verdict { get; init; } = "MANUAL";
        public string Detail { get; init; } = string.Empty;
        public string NextAction { get; init; } = string.Empty;
    }

    /// <summary>Structured checklist produced by safe store staging (never uploads, commits, or tags).</summary>
    public sealed class StoreStagingChecklistResult
    {
        public bool Ok { get; init; }
        public ReleaseActionOutcome Outcome { get; init; } = ReleaseActionOutcome.Failed;
        public string OverallVerdict { get; init; } = "FAIL";
        public string ProjectKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public bool Uploaded { get; init; }
        public string IdentityName { get; init; } = string.Empty;
        public string Publisher { get; init; } = string.Empty;
        public string PublisherDisplayName { get; init; } = string.Empty;
        public bool FrozenAnchorValid { get; init; }
        public string PreflightVerdict { get; init; } = "MISSING";
        public string WackVerdict { get; init; } = string.Empty;
        public string WackCommand { get; init; } = string.Empty;
        public string OutDir { get; init; } = string.Empty;
        public string ReportPath { get; init; } = string.Empty;
        public string Sha256 { get; init; } = string.Empty;
        public IReadOnlyList<string> StagedFiles { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> ListingSources { get; init; } = Array.Empty<string>();
        public string ListingMergeNextStep { get; init; } = string.Empty;
        public string NextClickPath { get; init; } = string.Empty;
        public IReadOnlyList<StoreStagingStepItem> Steps { get; init; } = Array.Empty<StoreStagingStepItem>();
        public int PassCount { get; init; }
        public int FailCount { get; init; }
        public int ManualCount { get; init; }
        public bool AlreadyInFlight { get; init; }
        public int ExitCode { get; init; }
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAtUtc { get; init; }
    }

    /// <summary>Audited owner approval entry written to the local append-only Go-gate trail.</summary>
    public sealed class ReleaseGoApprovalRecord
    {
        public string ProjectKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public IReadOnlyList<string> Channels { get; init; } = Array.Empty<string>();
        public string PreflightVerdict { get; init; } = string.Empty;
        public string Mode { get; init; } = "record-go";
        public string OwnerNote { get; init; } = string.Empty;
        public DateTimeOffset ApprovedAtUtc { get; init; }
    }

    /// <summary>Explicit confirmation payload required to record an Owner Go decision or launch a guided session.</summary>
    public sealed class ReleaseGoRequest
    {
        public string ProjectKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string ConfirmedProjectKey { get; init; } = string.Empty;
        public string ConfirmedVersion { get; init; } = string.Empty;
        public string OwnerConfirmationPhrase { get; init; } = string.Empty;
        public bool ExplicitConfirmed { get; init; }
        public string PreflightVerdict { get; init; } = string.Empty;
        public IReadOnlyList<string> Channels { get; init; } = Array.Empty<string>();
        public string OwnerNote { get; init; } = string.Empty;
        public string Mode { get; init; } = "record-go";
    }

    /// <summary>Outcome of an audited Owner Go gate operation.</summary>
    public sealed class ReleaseGoResult
    {
        public bool Ok { get; init; }
        public ReleaseActionOutcome Outcome { get; init; } = ReleaseActionOutcome.Refused;
        public string ProjectKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string Mode { get; init; } = "record-go";
        public bool SessionLaunched { get; init; }
        public string AuditFilePath { get; init; } = string.Empty;
        public string SessionPrompt { get; init; } = string.Empty;
        public ReleaseGoApprovalRecord? ApprovalRecord { get; init; }
        public string Message { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAtUtc { get; init; }
    }

    /// <summary>
    /// In-process seam for PQShell.Modern Release Preparation and Build Delivery Command Center.
    /// Zero listening network ports (Invariant 11) and zero automatic hourly probe timers.
    /// </summary>
    public interface IReleaseCommandCenterFeed
    {
        ReleaseCenterSnapshot LatestSnapshot { get; }
        int OverdueThreshold { get; set; }

        event EventHandler<ReleaseSnapshotUpdatedEventArgs>? SnapshotUpdated;
        event EventHandler<ReleaseProbeCompletedEventArgs>? ProbeCompleted;
        event EventHandler<ReleaseDeliveryCompletedEventArgs>? DeliveryCompleted;
        event EventHandler<ReleaseStagingCompletedEventArgs>? StagingCompleted;

        ReleaseCenterSnapshot RefreshNow(DateTimeOffset? nowUtc = null);

        Task<ReleaseProbeRunResult> ProbeProjectAsync(
            string projectKey,
            bool dryRun = false,
            CancellationToken ct = default);

        Task<ReleaseProbeRunResult> ProbeAllChannelsAsync(
            string? repoFilterKey = null,
            bool dryRun = false,
            CancellationToken ct = default);

        Task<ReleaseDeliveryResult> BuildAndDeliverAsync(
            string projectKey,
            string? ticketId = null,
            string? deliveryRoot = null,
            CancellationToken ct = default);

        Task<StoreStagingChecklistResult> StageStoreAsync(
            string projectKey,
            string? version = null,
            string? outDir = null,
            CancellationToken ct = default);

        Task<ReleaseGoResult> RecordOwnerGoApprovalAsync(
            ReleaseGoRequest request,
            CancellationToken ct = default);

        Task<ReleaseGoResult> LaunchGuidedReleaseSessionAsync(
            ReleaseGoRequest request,
            CancellationToken ct = default);
    }

    /// <summary>Subprocess invocation request executed by an <see cref="IReleaseCliRunner"/>.</summary>
    public sealed class ReleaseCliRequest
    {
        public string ScriptPath { get; init; } = string.Empty;
        public string ScriptName { get; init; } = string.Empty;
        public string WorkingDirectory { get; init; } = string.Empty;
        public string PortfolioRoot { get; init; } = string.Empty;
        public string DeliveryRoot { get; init; } = string.Empty;
        public IReadOnlyList<string> Arguments { get; init; } = Array.Empty<string>();
        public TimeSpan Timeout { get; init; } = TimeSpan.FromMinutes(5);
    }

    /// <summary>Normalized outcome returned by an <see cref="IReleaseCliRunner"/>.</summary>
    public sealed class ReleaseCliResponse
    {
        public int ExitCode { get; init; }
        public string StandardOutput { get; init; } = string.Empty;
        public string StandardError { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool Cancelled { get; init; }
        public bool TimedOut { get; init; }
        public bool Success => !Cancelled && !TimedOut && ExitCode == 0;
    }

    /// <summary>Injectable CLI runner seam for allowlisted release-center harness scripts.</summary>
    public interface IReleaseCliRunner
    {
        Task<ReleaseCliResponse> RunAsync(ReleaseCliRequest request, CancellationToken ct = default);
    }

    /// <summary>Delegate-backed runner for deterministic unit and integration testing.</summary>
    public sealed class DelegateReleaseCliRunner : IReleaseCliRunner
    {
        private readonly Func<ReleaseCliRequest, CancellationToken, Task<ReleaseCliResponse>> handler;

        public DelegateReleaseCliRunner(Func<ReleaseCliRequest, CancellationToken, Task<ReleaseCliResponse>> handler)
        {
            this.handler = handler ?? throw new ArgumentNullException(nameof(handler));
        }

        public DelegateReleaseCliRunner(Func<ReleaseCliRequest, ReleaseCliResponse> handler)
        {
            if (handler == null)
            {
                throw new ArgumentNullException(nameof(handler));
            }

            this.handler = (req, _) => Task.FromResult(handler(req));
        }

        public Task<ReleaseCliResponse> RunAsync(ReleaseCliRequest request, CancellationToken ct = default)
        {
            return handler(request, ct);
        }
    }

    /// <summary>
    /// Default subprocess runner invoking strictly allowlisted read-only probe, private build-deliver,
    /// and safe store-staging harness scripts via pwsh.exe with no window and ANSI stripping.
    /// Never runs publish, confirm, commit, tag, push, or upload commands.
    /// </summary>
    public sealed class ProcessReleaseCliRunner : IReleaseCliRunner
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly Regex AnsiEscapePattern = new Regex(
            @"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1B\\))",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly HashSet<string> GlobalForbiddenFlags = new HashSet<string>(
            new[] { "-Commit", "-Upload", "-Submit", "-Push", "-Tag", "--commit", "--upload", "--submit", "--push", "--tag" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> StageForbiddenFlags = new HashSet<string>(
            new[] { "-SetStatus", "-Commit", "-Upload", "-Submit", "-Push", "-Tag" },
            StringComparer.OrdinalIgnoreCase);

        private readonly string? pwshExeOverride;

        public ProcessReleaseCliRunner(string? pwshExePath = null)
        {
            pwshExeOverride = string.IsNullOrWhiteSpace(pwshExePath) ? null : pwshExePath.Trim();
        }

        /// <summary>Checks whether a CLI request matches the strict Release Center allowlist.</summary>
        public static bool IsAllowedRequest(ReleaseCliRequest? request, out string reason)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.ScriptPath))
            {
                reason = "Release script path is empty.";
                return false;
            }

            string fileName = Path.GetFileName(request.ScriptPath.Trim());
            IReadOnlyList<string> args = request.Arguments ?? Array.Empty<string>();

            for (int i = 0; i < args.Count; i++)
            {
                string arg = (args[i] ?? string.Empty).Trim();
                if (GlobalForbiddenFlags.Contains(arg))
                {
                    reason = "Forbidden release flag refused: " + arg;
                    return false;
                }
            }

            if (string.Equals(fileName, "release-ledger.ps1", StringComparison.OrdinalIgnoreCase))
            {
                if (args.Count < 1 || !string.Equals((args[0] ?? string.Empty).Trim(), "probe", StringComparison.OrdinalIgnoreCase))
                {
                    reason = "release-ledger.ps1 is allowlisted only for read-only 'probe'.";
                    return false;
                }

                reason = string.Empty;
                return true;
            }

            if (string.Equals(fileName, "pq.ps1", StringComparison.OrdinalIgnoreCase))
            {
                if (args.Count < 2 || !string.Equals((args[0] ?? string.Empty).Trim(), "releases", StringComparison.OrdinalIgnoreCase))
                {
                    reason = "pq.ps1 is allowlisted only for 'releases -Probe'.";
                    return false;
                }

                bool hasProbe = false;
                for (int i = 1; i < args.Count; i++)
                {
                    if (string.Equals((args[i] ?? string.Empty).Trim(), "-Probe", StringComparison.OrdinalIgnoreCase))
                    {
                        hasProbe = true;
                        break;
                    }
                }

                if (!hasProbe)
                {
                    reason = "pq.ps1 releases requires '-Probe' in the Release Center runner.";
                    return false;
                }

                reason = string.Empty;
                return true;
            }

            if (string.Equals(fileName, "build-deliver.ps1", StringComparison.OrdinalIgnoreCase))
            {
                if (!HasFlagWithValue(args, "-Project"))
                {
                    reason = "build-deliver.ps1 requires '-Project <key>'.";
                    return false;
                }

                reason = string.Empty;
                return true;
            }

            if (string.Equals(fileName, "stage-store-publish.ps1", StringComparison.OrdinalIgnoreCase))
            {
                if (!HasFlagWithValue(args, "-Project"))
                {
                    reason = "stage-store-publish.ps1 requires '-Project <key>'.";
                    return false;
                }

                for (int i = 0; i < args.Count; i++)
                {
                    string arg = (args[i] ?? string.Empty).Trim();
                    if (StageForbiddenFlags.Contains(arg))
                    {
                        reason = "stage-store-publish.ps1 forbids flag: " + arg;
                        return false;
                    }
                }

                reason = string.Empty;
                return true;
            }

            reason = "Refused non-allowlisted release script: " + fileName;
            return false;
        }

        public static string BuildCommandPreview(string scriptPath, IReadOnlyList<string>? arguments)
        {
            var sb = new StringBuilder();
            sb.Append("pwsh -NoProfile -File ");
            sb.Append(QuoteIfNeeded(scriptPath ?? string.Empty));
            if (arguments != null)
            {
                for (int i = 0; i < arguments.Count; i++)
                {
                    sb.Append(' ');
                    sb.Append(QuoteIfNeeded(arguments[i] ?? string.Empty));
                }
            }

            return sb.ToString();
        }

        public static string StripAnsi(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }

            return AnsiEscapePattern.Replace(text, string.Empty);
        }

        public async Task<ReleaseCliResponse> RunAsync(ReleaseCliRequest request, CancellationToken ct = default)
        {
            if (!IsAllowedRequest(request, out string refuseReason))
            {
                return new ReleaseCliResponse
                {
                    ExitCode = 2,
                    StandardError = refuseReason,
                    CommandPreview = request != null ? BuildCommandPreview(request.ScriptPath, request.Arguments) : string.Empty,
                };
            }

            string preview = BuildCommandPreview(request.ScriptPath, request.Arguments);
            if (!File.Exists(request.ScriptPath))
            {
                return new ReleaseCliResponse
                {
                    ExitCode = -1,
                    StandardError = "Release script not found: " + request.ScriptPath,
                    CommandPreview = preview,
                };
            }

            var startInfo = new ProcessStartInfo
            {
                FileName = ResolvePwshExe(),
                WorkingDirectory = ResolveWorkingDirectory(request),
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = Utf8NoBom,
                StandardErrorEncoding = Utf8NoBom,
            };

            startInfo.Environment["NO_COLOR"] = "1";
            if (!string.IsNullOrWhiteSpace(request.PortfolioRoot))
            {
                startInfo.Environment["SZA_PORTFOLIO_ROOT"] = request.PortfolioRoot;
            }

            if (!string.IsNullOrWhiteSpace(request.DeliveryRoot))
            {
                startInfo.Environment["SZA_DELIVERY_ROOT"] = request.DeliveryRoot;
            }

            startInfo.ArgumentList.Add("-NoProfile");
            startInfo.ArgumentList.Add("-File");
            startInfo.ArgumentList.Add(request.ScriptPath);
            if (request.Arguments != null)
            {
                for (int i = 0; i < request.Arguments.Count; i++)
                {
                    startInfo.ArgumentList.Add(request.Arguments[i] ?? string.Empty);
                }
            }

            using var timeoutCts = request.Timeout > TimeSpan.Zero
                ? new CancellationTokenSource(request.Timeout)
                : new CancellationTokenSource();
            using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct, timeoutCts.Token);

            var stdout = new StringBuilder();
            var stderr = new StringBuilder();
            Process? process = null;

            try
            {
                process = Process.Start(startInfo);
                if (process == null)
                {
                    return new ReleaseCliResponse
                    {
                        ExitCode = -1,
                        StandardError = "Failed to start PowerShell for release action.",
                        CommandPreview = preview,
                    };
                }

                process.StandardInput.Close();

                Task readOut = ReadStreamAsync(process.StandardOutput, stdout, linkedCts.Token);
                Task readErr = ReadStreamAsync(process.StandardError, stderr, linkedCts.Token);

                await process.WaitForExitAsync(linkedCts.Token).ConfigureAwait(false);
                await Task.WhenAll(readOut, readErr).ConfigureAwait(false);

                return new ReleaseCliResponse
                {
                    ExitCode = process.ExitCode,
                    StandardOutput = StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = StripAnsi(stderr.ToString()).TrimEnd(),
                    CommandPreview = preview,
                };
            }
            catch (OperationCanceledException)
            {
                TryKillProcessTree(process);
                bool timedOut = timeoutCts.IsCancellationRequested && !ct.IsCancellationRequested;
                return new ReleaseCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = timedOut ? "Release command timed out." : "Release command was cancelled.",
                    CommandPreview = preview,
                    Cancelled = !timedOut,
                    TimedOut = timedOut,
                };
            }
            catch (Win32Exception ex)
            {
                return new ReleaseCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = "Failed to launch PowerShell: " + ex.Message,
                    CommandPreview = preview,
                };
            }
            catch (InvalidOperationException ex)
            {
                return new ReleaseCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = "Failed to run release command: " + ex.Message,
                    CommandPreview = preview,
                };
            }
            finally
            {
                process?.Dispose();
            }
        }

        private static bool HasFlagWithValue(IReadOnlyList<string> args, string flagName)
        {
            for (int i = 0; i < args.Count - 1; i++)
            {
                if (string.Equals((args[i] ?? string.Empty).Trim(), flagName, StringComparison.OrdinalIgnoreCase) &&
                    !string.IsNullOrWhiteSpace(args[i + 1]))
                {
                    return true;
                }
            }

            return false;
        }

        private static async Task ReadStreamAsync(StreamReader reader, StringBuilder buffer, CancellationToken ct)
        {
            while (true)
            {
                string? line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                if (line == null)
                {
                    break;
                }

                if (buffer.Length > 0)
                {
                    buffer.AppendLine();
                }

                buffer.Append(line);
            }
        }

        private static void TryKillProcessTree(Process? process)
        {
            if (process == null)
            {
                return;
            }

            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch (InvalidOperationException)
            {
            }
            catch (Win32Exception)
            {
            }
        }

        private string ResolvePwshExe()
        {
            if (pwshExeOverride != null)
            {
                return pwshExeOverride;
            }

            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string[] candidates =
            {
                Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"),
                Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe"),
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

        private static string ResolveWorkingDirectory(ReleaseCliRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.WorkingDirectory) && Directory.Exists(request.WorkingDirectory))
            {
                return request.WorkingDirectory;
            }

            string? scriptDir = Path.GetDirectoryName(request.ScriptPath);
            if (!string.IsNullOrWhiteSpace(scriptDir) && Directory.Exists(scriptDir))
            {
                return scriptDir;
            }

            return Environment.CurrentDirectory;
        }

        private static string QuoteIfNeeded(string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return "\"\"";
            }

            if (value.IndexOfAny(new[] { ' ', '\t', '"' }) < 0)
            {
                return value;
            }

            return "\"" + value.Replace("\"", "\\\"") + "\"";
        }
    }
}
