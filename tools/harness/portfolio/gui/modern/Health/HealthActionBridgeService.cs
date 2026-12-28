#nullable enable
// CANONR-1039 (child 3/5 of CANONR-0939): safe one-click Action Bridge payload builders,
// draft-only AI reply/fix prompt guardrails, and single-flight read-only daily-watch.ps1 runner
// wired to HealthHubCoordinator.ForceRefresh.
// Pure .NET: zero WPF, zero network/socket APIs, zero file writes, zero product literals.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Health
{
    /// <summary>Live status update emitted during a read-only Daily Watch refresh.</summary>
    public sealed class DailyWatchRunProgress
    {
        public DateTimeOffset Timestamp { get; init; }
        public string Phase { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public bool IsError { get; init; }
    }

    /// <summary>Read-only invocation options passed to tools/daily-watch.ps1.</summary>
    public sealed class DailyWatchRunOptions
    {
        public static DailyWatchRunOptions Default { get; } = new DailyWatchRunOptions();

        public bool SkipConsolePass { get; init; } = true;
        public bool SkipGmail { get; init; }
        public bool Offline { get; init; }
        public int? TimeoutSec { get; init; }
        public bool UsePqReleasesForForum { get; init; } = true;
    }

    /// <summary>Subprocess request passed to an <see cref="IDailyWatchRunner"/>.</summary>
    public sealed class DailyWatchProcessRequest
    {
        public string ScriptPath { get; init; } = string.Empty;
        public string WorkingDirectory { get; init; } = string.Empty;
        public string PortfolioRoot { get; init; } = string.Empty;
        public IReadOnlyList<string> Arguments { get; init; } = Array.Empty<string>();
    }

    /// <summary>Raw process outcome returned by an <see cref="IDailyWatchRunner"/>.</summary>
    public sealed class DailyWatchProcessResult
    {
        public int ExitCode { get; init; }
        public string Output { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool Cancelled { get; init; }
        public bool Success => !Cancelled && ExitCode == 0;
    }

    /// <summary>High-level outcome of a single-flight Run Daily Watch Now refresh.</summary>
    public sealed class DailyWatchRefreshResult
    {
        public bool Executed { get; init; }
        public bool AlreadyRunning { get; init; }
        public bool Success { get; init; }
        public bool Cancelled { get; init; }
        public int ExitCode { get; init; }
        public string Summary { get; init; } = string.Empty;
        public string Output { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool CoordinatorRefreshed { get; init; }
        public HealthHubFeedState? RefreshedState { get; init; }
        public DateTimeOffset StartedAt { get; init; }
        public DateTimeOffset FinishedAt { get; init; }
    }

    /// <summary>Injectable runner seam for executing tools/daily-watch.ps1 read-only.</summary>
    public interface IDailyWatchRunner
    {
        Task<DailyWatchProcessResult> RunAsync(
            DailyWatchProcessRequest request,
            Action<DailyWatchRunProgress>? onProgress,
            CancellationToken ct);
    }

    /// <summary>Default subprocess runner executing <c>pwsh -NoProfile -File &lt;script&gt;</c> without a window.</summary>
    public sealed class ProcessDailyWatchRunner : IDailyWatchRunner
    {
        private static readonly Regex AnsiEscapeRegex = new Regex(
            @"\x1B\[[0-?]*[ -/]*[@-~]",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        private readonly string? pwshExeOverride;
        private readonly Func<DateTimeOffset> clock;

        public ProcessDailyWatchRunner(string? pwshExePath = null, Func<DateTimeOffset>? clock = null)
        {
            pwshExeOverride = string.IsNullOrWhiteSpace(pwshExePath) ? null : pwshExePath.Trim();
            this.clock = clock ?? (() => DateTimeOffset.Now);
        }

        public async Task<DailyWatchProcessResult> RunAsync(
            DailyWatchProcessRequest request,
            Action<DailyWatchRunProgress>? onProgress,
            CancellationToken ct)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.ScriptPath))
            {
                return new DailyWatchProcessResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Daily Watch script path is empty.",
                };
            }

            string preview = BuildCommandPreview(request.ScriptPath, request.Arguments);
            if (!File.Exists(request.ScriptPath))
            {
                return new DailyWatchProcessResult
                {
                    ExitCode = -1,
                    ErrorOutput = $"Daily Watch script not found: {request.ScriptPath}",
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

            var stdout = new StringBuilder();
            var stderr = new StringBuilder();

            Process? process = null;
            try
            {
                process = Process.Start(startInfo);
                if (process == null)
                {
                    return new DailyWatchProcessResult
                    {
                        ExitCode = -1,
                        ErrorOutput = "Failed to start PowerShell process for Daily Watch.",
                        CommandPreview = preview,
                    };
                }

                process.StandardInput.Close();

                Task readOut = PumpStreamAsync(process.StandardOutput, stdout, isError: false, onProgress, ct);
                Task readErr = PumpStreamAsync(process.StandardError, stderr, isError: true, onProgress, ct);

                await process.WaitForExitAsync(ct).ConfigureAwait(false);
                await Task.WhenAll(readOut, readErr).ConfigureAwait(false);

                return new DailyWatchProcessResult
                {
                    ExitCode = process.ExitCode,
                    Output = stdout.ToString().TrimEnd(),
                    ErrorOutput = stderr.ToString().TrimEnd(),
                    CommandPreview = preview,
                    Cancelled = false,
                };
            }
            catch (OperationCanceledException)
            {
                TryKillProcessTree(process);
                return new DailyWatchProcessResult
                {
                    ExitCode = -1,
                    Output = stdout.ToString().TrimEnd(),
                    ErrorOutput = "Daily Watch refresh was cancelled.",
                    CommandPreview = preview,
                    Cancelled = true,
                };
            }
            catch (Win32Exception ex)
            {
                return new DailyWatchProcessResult
                {
                    ExitCode = -1,
                    Output = stdout.ToString().TrimEnd(),
                    ErrorOutput = $"Failed to launch Daily Watch: {ex.Message}",
                    CommandPreview = preview,
                };
            }
            catch (InvalidOperationException ex)
            {
                return new DailyWatchProcessResult
                {
                    ExitCode = -1,
                    Output = stdout.ToString().TrimEnd(),
                    ErrorOutput = $"Failed to run Daily Watch: {ex.Message}",
                    CommandPreview = preview,
                };
            }
            finally
            {
                process?.Dispose();
            }
        }

        private async Task PumpStreamAsync(
            StreamReader reader,
            StringBuilder buffer,
            bool isError,
            Action<DailyWatchRunProgress>? onProgress,
            CancellationToken ct)
        {
            while (true)
            {
                string? rawLine = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                if (rawLine == null)
                {
                    break;
                }

                string clean = StripAnsi(rawLine);
                lock (buffer)
                {
                    if (buffer.Length > 0)
                    {
                        buffer.AppendLine();
                    }

                    buffer.Append(clean);
                }

                if (!string.IsNullOrWhiteSpace(clean) && onProgress != null)
                {
                    onProgress(new DailyWatchRunProgress
                    {
                        Timestamp = clock(),
                        Phase = "running",
                        Message = clean.Trim(),
                        IsError = isError,
                    });
                }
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

        private static string ResolveWorkingDirectory(DailyWatchProcessRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.WorkingDirectory) && Directory.Exists(request.WorkingDirectory))
            {
                return request.WorkingDirectory;
            }

            if (!string.IsNullOrWhiteSpace(request.PortfolioRoot) && Directory.Exists(request.PortfolioRoot))
            {
                return request.PortfolioRoot;
            }

            string? scriptDir = Path.GetDirectoryName(request.ScriptPath);
            return !string.IsNullOrWhiteSpace(scriptDir) && Directory.Exists(scriptDir)
                ? scriptDir
                : Environment.CurrentDirectory;
        }

        private static string BuildCommandPreview(string scriptPath, IReadOnlyList<string>? arguments)
        {
            var sb = new StringBuilder();
            sb.Append("pwsh -NoProfile -File ");
            sb.Append(scriptPath);
            if (arguments != null)
            {
                for (int i = 0; i < arguments.Count; i++)
                {
                    string arg = arguments[i] ?? string.Empty;
                    if (arg.Length == 0)
                    {
                        continue;
                    }

                    sb.Append(' ');
                    sb.Append(arg.IndexOf(' ') >= 0 ? string.Concat("\"", arg, "\"") : arg);
                }
            }

            return sb.ToString();
        }

        private static string StripAnsi(string text)
        {
            if (string.IsNullOrEmpty(text) || text.IndexOf('\x1B') < 0)
            {
                return text ?? string.Empty;
            }

            return AnsiEscapeRegex.Replace(text, string.Empty);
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
                // Process already exited.
            }
            catch (Win32Exception)
            {
                // Best-effort cleanup on cancellation.
            }
        }
    }

    /// <summary>
    /// Deterministic payload builder, safe action dispatcher, and single-flight read-only
    /// Daily Watch refresh service for the Portfolio Health Hub.
    /// </summary>
    public sealed class HealthActionBridgeService
    {
        public const string DefaultBugDraftComplexity = "35";
        public const string DraftOnlyGuardrailLine =
            "HARD GUARDRAIL (DRAFT ONLY): Do NOT post, publish, submit, or send any reply automatically to any store console, forum, Reddit, email, or external site. Produce the reply text locally for owner review and manual posting only.";

        private const string FixSessionGuardrailLine =
            "Do not push, release, publish, or post externally without explicit owner confirmation. Reproduce the failing tests, diagnose the root cause, and verify any fix with fresh test output.";

        private const int MaxSlugLength = 64;

        private static readonly Regex SlugSanitizeRegex = new Regex(
            @"[^a-z0-9]+",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly HealthHubCoordinator? coordinator;
        private HealthNavigationHooks hooks;
        private readonly IDailyWatchRunner dailyWatchRunner;
        private readonly string? dailyWatchScriptOverride;
        private readonly string portfolioRoot;
        private readonly DailyWatchRunOptions dailyWatchOptions;
        private readonly Func<DateTimeOffset> clock;

        private int dailyWatchInFlight;

        public HealthActionBridgeService(
            HealthHubCoordinator? coordinator = null,
            HealthNavigationHooks? hooks = null,
            IDailyWatchRunner? dailyWatchRunner = null,
            string? dailyWatchScriptPath = null,
            string? portfolioRoot = null,
            DailyWatchRunOptions? dailyWatchOptions = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.coordinator = coordinator;
            this.hooks = hooks ?? HealthNavigationHooks.Empty;
            this.clock = clock ?? (() => DateTimeOffset.Now);
            this.dailyWatchRunner = dailyWatchRunner ?? new ProcessDailyWatchRunner(clock: this.clock);
            dailyWatchScriptOverride = string.IsNullOrWhiteSpace(dailyWatchScriptPath)
                ? null
                : dailyWatchScriptPath.Trim();
            this.dailyWatchOptions = dailyWatchOptions ?? DailyWatchRunOptions.Default;

            if (!string.IsNullOrWhiteSpace(portfolioRoot))
            {
                this.portfolioRoot = Path.GetFullPath(portfolioRoot);
            }
            else if (coordinator != null && !string.IsNullOrWhiteSpace(coordinator.PortfolioRoot))
            {
                this.portfolioRoot = coordinator.PortfolioRoot;
            }
            else
            {
                this.portfolioRoot = HealthSnoozeStore.ResolveDefaultPortfolioRoot();
            }
        }

        public HealthNavigationHooks Hooks => Volatile.Read(ref hooks);
        public void SetHooks(HealthNavigationHooks? nextHooks) => Volatile.Write(ref hooks, nextHooks ?? HealthNavigationHooks.Empty);
        public string PortfolioRoot => portfolioRoot;
        public bool IsDailyWatchRunning => Volatile.Read(ref dailyWatchInFlight) != 0;

        public event EventHandler<DailyWatchRunProgress>? DailyWatchProgressChanged;

        public string BuildCopyFailuresText(NightlyProjectRow? row)
        {
            if (row == null)
            {
                return string.Empty;
            }

            var sb = new StringBuilder();
            sb.Append("Project: ").AppendLine(row.RepoKey);
            sb.Append("State: ").Append(row.State.ToString());
            if (!string.IsNullOrWhiteSpace(row.StatusSummary))
            {
                sb.Append(" - ").Append(row.StatusSummary);
            }

            sb.AppendLine();

            if (row.LastRunAt.HasValue)
            {
                sb.Append("Last run: ")
                    .AppendLine(HealthFileIo.FormatLocalStamp(row.LastRunAt.Value));
            }

            if (row.RedStreak.HasValue && row.RedStreak.Value > TimeSpan.Zero)
            {
                sb.Append("Red streak: ")
                    .AppendLine(FormatDuration(row.RedStreak.Value));
            }

            if (!string.IsNullOrWhiteSpace(row.TicketId))
            {
                sb.Append("Ticket: ").AppendLine(row.TicketId);
            }

            string[] failures = ExtractFailures(row);
            if (failures.Length > 0)
            {
                sb.Append("Failing tests (").Append(failures.Length.ToString(CultureInfo.InvariantCulture)).AppendLine("):");
                for (int i = 0; i < failures.Length; i++)
                {
                    sb.AppendLine(failures[i]);
                }
            }

            if (!string.IsNullOrWhiteSpace(row.Diagnostic))
            {
                sb.Append("Diagnostic: ").AppendLine(row.Diagnostic);
            }

            return sb.ToString().TrimEnd();
        }

        public DraftSpecRequest BuildNightlyBugDraft(NightlyProjectRow? row)
        {
            if (row == null)
            {
                throw new ArgumentNullException(nameof(row));
            }

            string[] failures = ExtractFailures(row);
            string slugTopic = failures.Length > 0 ? failures[0] : row.State.ToString();
            var sb = new StringBuilder();
            sb.Append("Nightly check failure for project ").Append(row.RepoKey).AppendLine(".");
            sb.AppendLine();
            sb.Append("Project: ").AppendLine(row.RepoKey);
            sb.Append("State: ").AppendLine(row.State.ToString());
            if (!string.IsNullOrWhiteSpace(row.StatusSummary))
            {
                sb.Append("Status summary: ").AppendLine(row.StatusSummary);
            }

            if (row.LastRunAt.HasValue)
            {
                sb.Append("Last run: ").AppendLine(HealthFileIo.FormatLocalStamp(row.LastRunAt.Value));
            }

            if (row.RedStreak.HasValue && row.RedStreak.Value > TimeSpan.Zero)
            {
                sb.Append("Red streak: ").AppendLine(FormatDuration(row.RedStreak.Value));
            }

            if (!string.IsNullOrWhiteSpace(row.TicketId))
            {
                sb.Append("Linked ticket: ").AppendLine(row.TicketId);
            }

            if (!string.IsNullOrWhiteSpace(row.ResultFilePath))
            {
                sb.Append("Result file: ").AppendLine(row.ResultFilePath);
            }

            if (failures.Length > 0)
            {
                sb.AppendLine();
                sb.Append("Failing tests (").Append(failures.Length.ToString(CultureInfo.InvariantCulture)).AppendLine("):");
                for (int i = 0; i < failures.Length; i++)
                {
                    sb.Append("- ").AppendLine(failures[i]);
                }
            }

            if (!string.IsNullOrWhiteSpace(row.Diagnostic))
            {
                sb.AppendLine();
                sb.Append("Diagnostic: ").AppendLine(row.Diagnostic);
            }

            return new DraftSpecRequest
            {
                ProjectKey = (row.RepoKey ?? string.Empty).Trim(),
                Slug = BuildBugfixSlug("nightly", slugTopic),
                TextContent = sb.ToString().TrimEnd(),
                Complexity = DefaultBugDraftComplexity,
                Pin = false,
                AllowClosedDuplicate = false,
            };
        }

        public DraftSpecRequest BuildCrashBugDraft(HealthAlertCard? card)
        {
            if (card == null)
            {
                throw new ArgumentNullException(nameof(card));
            }

            string slugPrefix = card.Category == HealthAlertCategory.StoreCrashesAnrs
                ? "store-crash"
                : card.Category.ToString();
            string slugTopic = string.IsNullOrWhiteSpace(card.ProductChannel)
                ? card.Title
                : string.Concat(card.ProductChannel, "-", card.Title);

            HealthUrlValidationResult urlCheck = ValidateSourceUrl(card.SourceUrl);
            var sb = new StringBuilder();
            sb.Append("Health Hub alert: ").AppendLine(card.Title);
            sb.AppendLine();
            sb.Append("Project: ").AppendLine(card.RepoKey);
            if (!string.IsNullOrWhiteSpace(card.ProductChannel))
            {
                sb.Append("Product/channel: ").AppendLine(card.ProductChannel);
            }

            sb.Append("Category: ").AppendLine(card.Category.ToString());
            sb.Append("Severity: ").AppendLine(card.Severity.ToString());
            if (!string.IsNullOrWhiteSpace(card.FirstSeenIso))
            {
                sb.Append("First seen: ")
                    .Append(card.FirstSeenIso)
                    .Append(" (age ")
                    .Append(card.AgeDays.ToString(CultureInfo.InvariantCulture))
                    .AppendLine(" day(s))");
            }

            if (!string.IsNullOrWhiteSpace(card.Detail))
            {
                sb.Append("Details: ").AppendLine(card.Detail);
            }

            if (urlCheck.IsValid)
            {
                sb.Append("Source URL: ").AppendLine(urlCheck.NormalizedUrl);
            }

            AppendLinkedTickets(sb, card.LinkedTickets);

            if (!string.IsNullOrWhiteSpace(card.DedupKey))
            {
                sb.Append("Dedup key: ").AppendLine(card.DedupKey);
            }

            return new DraftSpecRequest
            {
                ProjectKey = (card.RepoKey ?? string.Empty).Trim(),
                Slug = BuildBugfixSlug(slugPrefix, slugTopic),
                TextContent = sb.ToString().TrimEnd(),
                Complexity = DefaultBugDraftComplexity,
                Pin = false,
                AllowClosedDuplicate = false,
            };
        }

        public HealthAiSessionRequest BuildReplyDraftPrompt(HealthAlertCard? card, string? workingDirectory = null)
        {
            if (card == null)
            {
                throw new ArgumentNullException(nameof(card));
            }

            HealthUrlValidationResult urlCheck = ValidateSourceUrl(card.SourceUrl);
            string safeUrl = urlCheck.IsValid ? urlCheck.NormalizedUrl : string.Empty;

            var sb = new StringBuilder();
            sb.AppendLine(DraftOnlyGuardrailLine);
            sb.AppendLine();
            sb.Append("Project: ").AppendLine(card.RepoKey);
            if (!string.IsNullOrWhiteSpace(card.ProductChannel))
            {
                sb.Append("Channel: ").AppendLine(card.ProductChannel);
            }

            sb.Append("Category: ").AppendLine(card.Category.ToString());
            sb.Append("Title: ").AppendLine(card.Title);
            if (!string.IsNullOrWhiteSpace(card.Detail))
            {
                sb.Append("Details: ").AppendLine(card.Detail);
            }

            if (!string.IsNullOrWhiteSpace(card.FirstSeenIso))
            {
                sb.Append("First seen: ")
                    .Append(card.FirstSeenIso)
                    .Append(" (age ")
                    .Append(card.AgeDays.ToString(CultureInfo.InvariantCulture))
                    .AppendLine(" day(s))");
            }

            if (safeUrl.Length > 0)
            {
                sb.Append("Source URL: ").AppendLine(safeUrl);
            }

            AppendLinkedTickets(sb, card.LinkedTickets);

            if (!string.IsNullOrWhiteSpace(card.ReplyDraft))
            {
                sb.AppendLine();
                sb.AppendLine("Canonical reply draft (verify against the current product before keeping):");
                sb.AppendLine(card.ReplyDraft);
            }

            sb.AppendLine();
            sb.AppendLine(
                "Task: Produce a concise plain-text reply draft locally for owner review, and list any product facts the owner should double-check before posting manually.");

            string titleSuffix = string.IsNullOrWhiteSpace(card.Title) ? card.RepoKey : card.Title;
            return new HealthAiSessionRequest
            {
                Kind = HealthAiSessionKind.DraftPublicReply,
                RepoKey = (card.RepoKey ?? string.Empty).Trim(),
                WorkingDirectory = workingDirectory ?? string.Empty,
                Title = "Draft reply - " + titleSuffix,
                Prompt = sb.ToString().TrimEnd(),
                SourceUrl = safeUrl,
                ProductChannel = card.ProductChannel ?? string.Empty,
                DraftOnly = true,
                ForbidAutoPost = true,
            };
        }

        public HealthAiSessionRequest BuildFixSessionPrompt(NightlyProjectRow? row)
        {
            if (row == null)
            {
                throw new ArgumentNullException(nameof(row));
            }

            string[] failures = ExtractFailures(row);
            var sb = new StringBuilder();
            sb.AppendLine(FixSessionGuardrailLine);
            sb.AppendLine();
            sb.Append("Project: ").AppendLine(row.RepoKey);
            if (!string.IsNullOrWhiteSpace(row.RepoPath))
            {
                sb.Append("Repository path: ").AppendLine(row.RepoPath);
            }

            sb.Append("State: ").AppendLine(row.State.ToString());
            if (!string.IsNullOrWhiteSpace(row.StatusSummary))
            {
                sb.Append("Status summary: ").AppendLine(row.StatusSummary);
            }

            if (row.RedStreak.HasValue && row.RedStreak.Value > TimeSpan.Zero)
            {
                sb.Append("Red streak: ").AppendLine(FormatDuration(row.RedStreak.Value));
            }

            if (!string.IsNullOrWhiteSpace(row.TicketId))
            {
                sb.Append("Linked ticket: ").AppendLine(row.TicketId);
            }

            if (!string.IsNullOrWhiteSpace(row.ResultFilePath))
            {
                sb.Append("Result file: ").AppendLine(row.ResultFilePath);
            }

            if (failures.Length > 0)
            {
                sb.AppendLine();
                sb.Append("Failing tests (").Append(failures.Length.ToString(CultureInfo.InvariantCulture)).AppendLine("):");
                for (int i = 0; i < failures.Length; i++)
                {
                    sb.Append("- ").AppendLine(failures[i]);
                }
            }

            if (!string.IsNullOrWhiteSpace(row.Diagnostic))
            {
                sb.AppendLine();
                sb.Append("Diagnostic: ").AppendLine(row.Diagnostic);
            }

            string title = string.IsNullOrWhiteSpace(row.TicketId)
                ? "Fix nightly - " + row.RepoKey
                : string.Concat("Fix nightly - ", row.RepoKey, " (", row.TicketId, ")");

            return new HealthAiSessionRequest
            {
                Kind = HealthAiSessionKind.FixNightlyFailure,
                RepoKey = (row.RepoKey ?? string.Empty).Trim(),
                WorkingDirectory = row.RepoPath ?? string.Empty,
                TicketId = row.TicketId ?? string.Empty,
                Title = title,
                Prompt = sb.ToString().TrimEnd(),
                DraftOnly = true,
                ForbidAutoPost = true,
            };
        }

        public HealthUrlValidationResult ValidateSourceUrl(string? rawUrl) =>
            HealthSourceUrlValidator.Validate(rawUrl);

        public HealthHookResult OpenLinkedTicket(NightlyProjectRow? row, string? specPath = null)
        {
            if (row == null || string.IsNullOrWhiteSpace(row.TicketId))
            {
                return HealthHookResult.Unavailable("No ticket is linked to this nightly project.");
            }

            return Hooks.OpenTicket(new HealthTicketTarget
            {
                RepoKey = row.RepoKey,
                TicketId = row.TicketId,
                SpecPath = specPath ?? string.Empty,
            });
        }

        public HealthHookResult OpenLinkedTicket(HealthLinkedTicket? ticket, string? specPath = null)
        {
            if (ticket == null || string.IsNullOrWhiteSpace(ticket.TicketId))
            {
                return HealthHookResult.Unavailable("No linked ticket was provided.");
            }

            return Hooks.OpenTicket(new HealthTicketTarget
            {
                RepoKey = ticket.RepoKey,
                TicketId = ticket.TicketId,
                SpecPath = specPath ?? string.Empty,
            });
        }

        public HealthHookResult OpenDraftBugTicket(NightlyProjectRow? row)
        {
            if (row == null)
            {
                return HealthHookResult.Unavailable("Nightly project row is empty.");
            }

            return Hooks.OpenDraftSpecDialog(BuildNightlyBugDraft(row));
        }

        public HealthHookResult OpenDraftBugTicket(HealthAlertCard? card)
        {
            if (card == null)
            {
                return HealthHookResult.Unavailable("Alert card is empty.");
            }

            return Hooks.OpenDraftSpecDialog(BuildCrashBugDraft(card));
        }

        public HealthHookResult StartFixSession(NightlyProjectRow? row)
        {
            if (row == null)
            {
                return HealthHookResult.Unavailable("Nightly project row is empty.");
            }

            return Hooks.LaunchAiSession(BuildFixSessionPrompt(row));
        }

        public HealthHookResult StartReplyDraftSession(HealthAlertCard? card, string? workingDirectory = null)
        {
            if (card == null)
            {
                return HealthHookResult.Unavailable("Alert card is empty.");
            }

            return Hooks.LaunchAiSession(BuildReplyDraftPrompt(card, workingDirectory));
        }

        public HealthHookResult TriggerNightlyCheck(NightlyProjectRow? row)
        {
            if (row == null || string.IsNullOrWhiteSpace(row.RepoKey))
            {
                return HealthHookResult.Unavailable("Nightly project row is empty.");
            }

            return Hooks.TriggerNightlyCheck(new HealthNightlyCheckRequest
            {
                RepoKey = row.RepoKey,
                RepoPath = row.RepoPath,
                ResultFilePath = row.ResultFilePath,
                TicketId = row.TicketId,
            });
        }

        public HealthHookResult OpenSourceUrl(string? rawUrl) =>
            Hooks.OpenExternalUrl(rawUrl);

        public IReadOnlyList<string> BuildDailyWatchArguments(string? reportPathOverride = null)
        {
            string statePath = Path.Combine(portfolioRoot, HealthHubCoordinator.DailyWatchStateFileName);
            string runRecordPath = Path.Combine(portfolioRoot, HealthHubCoordinator.DailyWatchRunFileName);
            string reportPath = string.IsNullOrWhiteSpace(reportPathOverride)
                ? Path.Combine(portfolioRoot, HealthHubCoordinator.DailyWatchReportFileName)
                : Path.GetFullPath(reportPathOverride);
            string outreachPath = Path.Combine(portfolioRoot, HealthHubCoordinator.OutreachRegistryFileName);
            string storeStatePath = Path.Combine(portfolioRoot, "store-watch-state.json");
            string forumStatePath = Path.Combine(portfolioRoot, "forum-threads-state.json");

            var args = new List<string>
            {
                "-StatePath", statePath,
                "-PortfolioSummaryPath", statePath,
                "-RunRecordPath", runRecordPath,
                "-ReportPath", reportPath,
                "-OutreachRegistryPath", outreachPath,
                "-StoreStatePath", storeStatePath,
                "-ForumStatePath", forumStatePath,
            };

            if (dailyWatchOptions.UsePqReleasesForForum)
            {
                args.Add("-UsePqReleasesForForum");
            }

            if (dailyWatchOptions.SkipConsolePass)
            {
                args.Add("-SkipConsolePass");
            }

            if (dailyWatchOptions.SkipGmail)
            {
                args.Add("-SkipGmail");
            }

            if (dailyWatchOptions.Offline)
            {
                args.Add("-Offline");
            }

            if (dailyWatchOptions.TimeoutSec.HasValue && dailyWatchOptions.TimeoutSec.Value > 0)
            {
                args.Add("-TimeoutSec");
                args.Add(dailyWatchOptions.TimeoutSec.Value.ToString(CultureInfo.InvariantCulture));
            }

            return args.ToArray();
        }

        public string ResolveDailyWatchScriptPath()
        {
            if (dailyWatchScriptOverride != null)
            {
                return dailyWatchScriptOverride;
            }

            string? envScript = Environment.GetEnvironmentVariable("SZA_DAILY_WATCH_SCRIPT");
            if (!string.IsNullOrWhiteSpace(envScript) && File.Exists(envScript))
            {
                return Path.GetFullPath(envScript);
            }

            string? harnessRoot = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            if (!string.IsNullOrWhiteSpace(harnessRoot))
            {
                string candidate = Path.GetFullPath(Path.Combine(harnessRoot, "..", "daily-watch.ps1"));
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }

            string? discovered = FindDailyWatchFromAncestors(AppContext.BaseDirectory)
                ?? FindDailyWatchFromAncestors(Environment.CurrentDirectory);
            if (discovered != null)
            {
                return discovered;
            }

            return PQShell.Modern.Data.PqCheckout.Find("..", "daily-watch.ps1")
                ?? Path.Combine("tools", "daily-watch.ps1");
        }

        public Task<DailyWatchRefreshResult> RunDailyWatchNowAsync(CancellationToken ct = default) =>
            RunDailyWatchNowAsync(progress: null, ct);

        public async Task<DailyWatchRefreshResult> RunDailyWatchNowAsync(
            IProgress<DailyWatchRunProgress>? progress,
            CancellationToken ct = default)
        {
            DateTimeOffset startedAt = clock();
            if (Interlocked.CompareExchange(ref dailyWatchInFlight, 1, 0) != 0)
            {
                const string busyMessage = "Daily Watch refresh is already running.";
                EmitProgress(progress, "already-running", busyMessage, isError: false);
                return new DailyWatchRefreshResult
                {
                    Executed = false,
                    AlreadyRunning = true,
                    Success = false,
                    Cancelled = false,
                    ExitCode = 0,
                    Summary = busyMessage,
                    StartedAt = startedAt,
                    FinishedAt = clock(),
                };
            }

            try
            {
                EmitProgress(progress, "starting", "Starting read-only Daily Watch refresh..", isError: false);

                string scriptPath = ResolveDailyWatchScriptPath();
                IReadOnlyList<string> args = BuildDailyWatchArguments();
                var request = new DailyWatchProcessRequest
                {
                    ScriptPath = scriptPath,
                    WorkingDirectory = portfolioRoot,
                    PortfolioRoot = portfolioRoot,
                    Arguments = args,
                };

                DailyWatchProcessResult procResult = await dailyWatchRunner.RunAsync(
                    request,
                    update => ForwardProgress(progress, update),
                    ct).ConfigureAwait(false);

                bool refreshed = false;
                HealthHubFeedState? refreshedState = null;
                if (!procResult.Cancelled && coordinator != null)
                {
                    EmitProgress(progress, "reloading", "Reloading Health Hub snapshot..", isError: false);
                    refreshedState = coordinator.ForceRefresh(clock());
                    refreshed = true;
                }

                string phase;
                string summary;
                bool isError;
                if (procResult.Cancelled)
                {
                    phase = "cancelled";
                    summary = "Daily Watch refresh was cancelled.";
                    isError = false;
                }
                else if (procResult.Success)
                {
                    phase = "completed";
                    summary = refreshed
                        ? "Daily Watch refresh completed and Health Hub reloaded."
                        : "Daily Watch refresh completed.";
                    isError = false;
                }
                else
                {
                    phase = "failed";
                    summary = refreshed
                        ? $"Daily Watch exited with code {procResult.ExitCode}; Health Hub reloaded with latest available data."
                        : $"Daily Watch exited with code {procResult.ExitCode}.";
                    isError = true;
                }

                EmitProgress(progress, phase, summary, isError);
                return new DailyWatchRefreshResult
                {
                    Executed = true,
                    AlreadyRunning = false,
                    Success = procResult.Success,
                    Cancelled = procResult.Cancelled,
                    ExitCode = procResult.ExitCode,
                    Summary = summary,
                    Output = procResult.Output,
                    ErrorOutput = procResult.ErrorOutput,
                    CommandPreview = procResult.CommandPreview,
                    CoordinatorRefreshed = refreshed,
                    RefreshedState = refreshedState,
                    StartedAt = startedAt,
                    FinishedAt = clock(),
                };
            }
            catch (OperationCanceledException)
            {
                const string cancelMessage = "Daily Watch refresh was cancelled.";
                EmitProgress(progress, "cancelled", cancelMessage, isError: false);
                return new DailyWatchRefreshResult
                {
                    Executed = true,
                    AlreadyRunning = false,
                    Success = false,
                    Cancelled = true,
                    ExitCode = -1,
                    Summary = cancelMessage,
                    StartedAt = startedAt,
                    FinishedAt = clock(),
                };
            }
            finally
            {
                Interlocked.Exchange(ref dailyWatchInFlight, 0);
            }
        }

        private void EmitProgress(
            IProgress<DailyWatchRunProgress>? progress,
            string phase,
            string message,
            bool isError)
        {
            ForwardProgress(
                progress,
                new DailyWatchRunProgress
                {
                    Timestamp = clock(),
                    Phase = phase,
                    Message = message,
                    IsError = isError,
                });
        }

        private void ForwardProgress(IProgress<DailyWatchRunProgress>? progress, DailyWatchRunProgress update)
        {
            progress?.Report(update);
            EventHandler<DailyWatchRunProgress>? handler = DailyWatchProgressChanged;
            if (handler != null)
            {
                handler(this, update);
            }
        }

        private static string[] ExtractFailures(NightlyProjectRow row)
        {
            if (row.Failures == null || row.Failures.Count == 0)
            {
                return Array.Empty<string>();
            }

            return row.Failures
                .Where(f => !string.IsNullOrWhiteSpace(f))
                .ToArray();
        }

        private static void AppendLinkedTickets(StringBuilder sb, IReadOnlyList<HealthLinkedTicket>? tickets)
        {
            if (tickets == null || tickets.Count == 0)
            {
                return;
            }

            sb.Append("Linked tickets: ")
                .AppendLine(string.Join(", ", tickets.Where(t => t != null && !string.IsNullOrWhiteSpace(t.TicketId)).Select(t => t.Pair)));
        }

        private static string BuildBugfixSlug(string category, string topic)
        {
            const string prefix = "bugfix-";
            string raw = string.Concat(category ?? string.Empty, "-", topic ?? string.Empty).ToLowerInvariant();
            string cleaned = SlugSanitizeRegex.Replace(raw, "-").Trim('-');
            if (cleaned.Length == 0)
            {
                cleaned = "health-issue";
            }

            string slug = string.Concat(prefix, cleaned);
            if (slug.Length > MaxSlugLength)
            {
                slug = slug.Substring(0, MaxSlugLength).TrimEnd('-');
            }

            return slug.StartsWith(prefix, StringComparison.Ordinal) ? slug : string.Concat(prefix, "health-issue");
        }

        private static string FormatDuration(TimeSpan duration)
        {
            int totalMinutes = (int)Math.Max(0, Math.Truncate(duration.TotalMinutes));
            int days = totalMinutes / (24 * 60);
            int hours = (totalMinutes % (24 * 60)) / 60;
            int minutes = totalMinutes % 60;

            if (days > 0)
            {
                return string.Create(CultureInfo.InvariantCulture, $"{days}d {hours}h");
            }

            if (hours > 0)
            {
                return string.Create(CultureInfo.InvariantCulture, $"{hours}h {minutes}m");
            }

            return string.Create(CultureInfo.InvariantCulture, $"{minutes}m");
        }

        private static string? FindDailyWatchFromAncestors(string startDir)
        {
            if (string.IsNullOrWhiteSpace(startDir))
            {
                return null;
            }

            try
            {
                DirectoryInfo? dir = new DirectoryInfo(startDir);
                while (dir != null)
                {
                    string nested = Path.Combine(dir.FullName, "tools", "daily-watch.ps1");
                    if (File.Exists(nested))
                    {
                        return nested;
                    }

                    string direct = Path.Combine(dir.FullName, "daily-watch.ps1");
                    if (File.Exists(direct))
                    {
                        return direct;
                    }

                    dir = dir.Parent;
                }
            }
            catch (IOException)
            {
                return null;
            }
            catch (ArgumentException)
            {
                return null;
            }

            return null;
        }
    }
}
