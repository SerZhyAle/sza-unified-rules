#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Seam allowing the Ticket Flow Board to jump to a live worker inside the Worker Observatory
    /// without coupling to WPF shell views.
    /// </summary>
    public interface IWorkerObservatoryOpener
    {
        bool OpenWorker(int slot, string? repoKey = null, string? ticketId = null);
    }

    /// <summary>
    /// Queue reorder direction supported by <c>pq move</c>.
    /// </summary>
    public enum TicketFlowMoveMode
    {
        Up = 0,
        Down = 1,
        Top = 2,
        Bottom = 3,
        Before = 4,
        After = 5
    }

    /// <summary>
    /// Metadata describing a single stop level and whether UI callers must confirm before invoking it.
    /// </summary>
    public sealed class TicketFlowStopOption
    {
        public string Level { get; init; } = string.Empty;
        public string Label { get; init; } = string.Empty;
        public string Description { get; init; } = string.Empty;
        public bool RequiresConfirmation { get; init; }
        public bool IsDestructive { get; init; }
    }

    /// <summary>
    /// Outcome returned by every action coordinated by <see cref="TicketFlowActionController"/>.
    /// </summary>
    public sealed class TicketFlowActionResult
    {
        public bool Success { get; init; }
        public int ExitCode { get; init; }
        public string Message { get; init; } = string.Empty;
        public string Notice { get; init; } = string.Empty;
        public bool RequiresConfirmation { get; init; }
        public bool RefreshRecommended { get; init; }
        public PortfolioCliResult? CliResult { get; init; }

        public static TicketFlowActionResult Ok(
            string message,
            string notice = "",
            bool refreshRecommended = true,
            PortfolioCliResult? cliResult = null)
        {
            return new TicketFlowActionResult
            {
                Success = true,
                ExitCode = cliResult?.ExitCode ?? 0,
                Message = message ?? string.Empty,
                Notice = notice ?? string.Empty,
                RequiresConfirmation = false,
                RefreshRecommended = refreshRecommended,
                CliResult = cliResult
            };
        }

        public static TicketFlowActionResult Fail(
            string message,
            int exitCode = 2,
            PortfolioCliResult? cliResult = null)
        {
            return new TicketFlowActionResult
            {
                Success = false,
                ExitCode = cliResult?.ExitCode ?? exitCode,
                Message = message ?? string.Empty,
                Notice = string.Empty,
                RequiresConfirmation = false,
                RefreshRecommended = false,
                CliResult = cliResult
            };
        }

        public static TicketFlowActionResult ConfirmationRequired(string message)
        {
            return new TicketFlowActionResult
            {
                Success = false,
                ExitCode = 2,
                Message = message ?? "Confirmation is required.",
                Notice = string.Empty,
                RequiresConfirmation = true,
                RefreshRecommended = false,
                CliResult = null
            };
        }
    }

    /// <summary>
    /// Validation outcome for an archive reason passed to <see cref="TicketFlowActionController.CancelTicketAsync"/>.
    /// </summary>
    public sealed class TicketFlowArchiveReasonValidationResult
    {
        public bool IsValid { get; init; }
        public string NormalizedReason { get; init; } = string.Empty;
        public string ErrorMessage { get; init; } = string.Empty;
    }

    /// <summary>
    /// Computed button/command availability and disabled reasons for a single <see cref="TicketFlowItem"/>.
    /// </summary>
    public sealed class TicketFlowItemActionState
    {
        public bool CanMove { get; init; }
        public string MoveDisabledReason { get; init; } = string.Empty;
        public bool CanPin { get; init; }
        public bool CanUnpin { get; init; }
        public string PinDisabledReason { get; init; } = string.Empty;
        public bool CanRunNow { get; init; }
        public string RunNowDisabledReason { get; init; } = string.Empty;
        public TicketFlowRunHoldKind RunHoldKind { get; init; }
        public string RunHoldReason { get; init; } = string.Empty;
        public bool CanRunAnywayClearNotBefore { get; init; }
        public bool CanReleaseStaleLease { get; init; }
        public bool CanOpenBlockers { get; init; }
        public bool CanLaunchSelectiveSession { get; init; }
        public string LaunchSelectiveSessionDisabledReason { get; init; } = string.Empty;
        public bool CanStopRobot { get; init; }
        public string StopRobotDisabledReason { get; init; } = string.Empty;
        public IReadOnlyList<TicketFlowStopOption> StopOptions { get; init; } = Array.Empty<TicketFlowStopOption>();
        public bool CanHold { get; init; }
        public bool CanRelease { get; init; }
        public bool CanCancel { get; init; }
        public string CancelDisabledReason { get; init; } = string.Empty;
        public bool CancelRequiresActiveRobotConfirmation { get; init; }
        public bool CanOpenWorkbench { get; init; }
        public bool CanOpenObservatory { get; init; }
    }

    /// <summary>
    /// Headless pure-.NET action and steering controller coordinating reorder, pin/unpin, start/stop
    /// robot, hold/release, validated cancel/archive, and navigation hooks on <see cref="TicketFlowItem"/>.
    /// </summary>
    public sealed class TicketFlowActionController
    {
        private const int MaxArchiveReasonLength = 300;

        private static readonly Regex ControlCharRegex = new Regex(
            @"[\x00-\x1f]",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex NotNeededReasonRegex = new Regex(
            @"^not needed: \S.*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex DuplicateReasonRegex = new Regex(
            @"^duplicate of (?<ref>(?:[A-Za-z0-9][A-Za-z0-9_.-]*:)?[A-Za-z][A-Za-z0-9]{0,11}-?\d{1,9})$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly TicketFlowStopOption[] StopOptionsCatalog =
        {
            new TicketFlowStopOption
            {
                Level = "pass",
                Label = "Stop after pass",
                Description = "Let the current ticket pass finish, then stop before picking another.",
                RequiresConfirmation = false,
                IsDestructive = false
            },
            new TicketFlowStopOption
            {
                Level = "drain",
                Label = "Drain gracefully",
                Description = "Finish current work across the target and exit cleanly.",
                RequiresConfirmation = false,
                IsDestructive = false
            },
            new TicketFlowStopOption
            {
                Level = "halt",
                Label = "Halt now",
                Description = "Interrupt the active run immediately (confirmation required).",
                RequiresConfirmation = true,
                IsDestructive = true
            },
            new TicketFlowStopOption
            {
                Level = "kill",
                Label = "Force kill",
                Description = "Terminate the worker process tree immediately (confirmation required).",
                RequiresConfirmation = true,
                IsDestructive = true
            }
        };

        private readonly IPortfolioDataService _dataService;
        private readonly CommandLogConsoleController? _console;
        private readonly DashboardSteeringState? _steering;
        private ITicketWorkbenchOpener? _workbenchOpener;
        private ISelectiveSessionLauncher? _sessionLauncher;
        private IWorkerObservatoryOpener? _observatoryOpener;
        private Func<TicketFlowItem, bool>? _blockersOpener;
        private string _lastReorderNotice = string.Empty;
        private string _lastRunRefusalBanner = string.Empty;
        private TicketFlowItem? _lastRunRefusalItem;

        public TicketFlowActionController(
            IPortfolioDataService dataService,
            CommandLogConsoleController? console = null,
            DashboardSteeringState? steering = null,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ISelectiveSessionLauncher? sessionLauncher = null,
            IWorkerObservatoryOpener? observatoryOpener = null,
            Func<TicketFlowItem, bool>? blockersOpener = null)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _console = console;
            _steering = steering;
            _workbenchOpener = workbenchOpener;
            _sessionLauncher = sessionLauncher;
            _observatoryOpener = observatoryOpener;
            _blockersOpener = blockersOpener;
        }

        public event EventHandler? StateChanged;

        public string LastReorderNotice => _lastReorderNotice;
        public string LastRunRefusalBanner => _lastRunRefusalBanner;
        public TicketFlowItem? LastRunRefusalItem => _lastRunRefusalItem;

        public void SetBlockersOpener(Func<TicketFlowItem, bool>? opener)
        {
            _blockersOpener = opener;
            RaiseChanged();
        }

        public void SetWorkbenchOpener(ITicketWorkbenchOpener? opener)
        {
            _workbenchOpener = opener;
            RaiseChanged();
        }

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher)
        {
            _sessionLauncher = launcher;
            RaiseChanged();
        }

        public void SetObservatoryOpener(IWorkerObservatoryOpener? opener)
        {
            _observatoryOpener = opener;
            RaiseChanged();
        }

        public void DismissReorderNotice()
        {
            if (_lastReorderNotice.Length == 0)
            {
                return;
            }
            _lastReorderNotice = string.Empty;
            _steering?.DismissPinNotice();
            RaiseChanged();
        }

        public void DismissRunRefusalBanner()
        {
            if (_lastRunRefusalBanner.Length == 0 && _lastRunRefusalItem == null)
            {
                return;
            }
            _lastRunRefusalBanner = string.Empty;
            _lastRunRefusalItem = null;
            RaiseChanged();
        }

        public static IReadOnlyList<TicketFlowStopOption> GetStopOptions()
        {
            return StopOptionsCatalog;
        }

        public static bool TryNormalizeStopLevel(string? level, out string normalized)
        {
            string norm = (level ?? string.Empty).Trim().ToLowerInvariant();
            if (norm == "pass" || norm == "drain" || norm == "halt" || norm == "kill")
            {
                normalized = norm;
                return true;
            }
            normalized = string.Empty;
            return false;
        }

        public static bool RequiresStopConfirmation(string? level)
        {
            if (!TryNormalizeStopLevel(level, out string norm))
            {
                return false;
            }
            return norm == "halt" || norm == "kill";
        }

        public static TicketFlowArchiveReasonValidationResult ValidateArchiveReason(
            string? reason,
            string? selfTicketId = null)
        {
            string text = reason ?? string.Empty;
            if (string.IsNullOrWhiteSpace(text))
            {
                return new TicketFlowArchiveReasonValidationResult
                {
                    IsValid = false,
                    ErrorMessage = "Archive reason is required: use 'not needed: <reason>' or 'duplicate of <id>'."
                };
            }
            if (ControlCharRegex.IsMatch(text))
            {
                return new TicketFlowArchiveReasonValidationResult
                {
                    IsValid = false,
                    ErrorMessage = "Archive reason must be a single line with no control characters."
                };
            }

            string trimmed = text.Trim();
            if (trimmed.Length > MaxArchiveReasonLength)
            {
                return new TicketFlowArchiveReasonValidationResult
                {
                    IsValid = false,
                    ErrorMessage = $"Archive reason is {trimmed.Length} characters; maximum is {MaxArchiveReasonLength}."
                };
            }

            if (NotNeededReasonRegex.IsMatch(trimmed))
            {
                return new TicketFlowArchiveReasonValidationResult
                {
                    IsValid = true,
                    NormalizedReason = trimmed
                };
            }

            Match dupMatch = DuplicateReasonRegex.Match(trimmed);
            if (dupMatch.Success)
            {
                string reference = dupMatch.Groups["ref"].Value;
                if (!string.IsNullOrWhiteSpace(selfTicketId))
                {
                    string selfClean = selfTicketId.Trim();
                    string refIdPart = reference;
                    int colon = reference.IndexOf(':');
                    if (colon >= 0 && colon < reference.Length - 1)
                    {
                        refIdPart = reference.Substring(colon + 1);
                    }
                    if (string.Equals(reference, selfClean, StringComparison.OrdinalIgnoreCase)
                        || string.Equals(refIdPart, selfClean, StringComparison.OrdinalIgnoreCase))
                    {
                        return new TicketFlowArchiveReasonValidationResult
                        {
                            IsValid = false,
                            ErrorMessage = $"Archive reason cannot reference the ticket itself ('{reference}')."
                        };
                    }
                }
                return new TicketFlowArchiveReasonValidationResult
                {
                    IsValid = true,
                    NormalizedReason = trimmed
                };
            }

            return new TicketFlowArchiveReasonValidationResult
            {
                IsValid = false,
                ErrorMessage = $"Invalid archive reason '{trimmed}'. Use 'not needed: <reason>' or 'duplicate of <id>'."
            };
        }

        public TicketFlowItemActionState GetItemActionState(TicketFlowItem? item)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                const string missing = "No ticket selected.";
                return new TicketFlowItemActionState
                {
                    CanMove = false,
                    MoveDisabledReason = missing,
                    CanPin = false,
                    CanUnpin = false,
                    PinDisabledReason = missing,
                    CanRunNow = false,
                    RunNowDisabledReason = missing,
                    CanLaunchSelectiveSession = false,
                    LaunchSelectiveSessionDisabledReason = missing,
                    CanStopRobot = false,
                    StopRobotDisabledReason = missing,
                    StopOptions = StopOptionsCatalog,
                    CanHold = false,
                    CanRelease = false,
                    CanCancel = false,
                    CancelDisabledReason = missing,
                    CancelRequiresActiveRobotConfirmation = false,
                    CanOpenWorkbench = false,
                    CanOpenObservatory = false
                };
            }

            bool archived = TicketFlowStageMapper.IsArchivedStatus(item.RawStatus);
            string moveDisabled = string.Empty;
            if (archived)
            {
                moveDisabled = "Archived tickets cannot be reordered.";
            }
            else if (item.IsHeld)
            {
                moveDisabled = "Held tickets cannot be moved; release the hold first.";
            }
            else if (item.IsRecentReady)
            {
                moveDisabled = "Recently finished tickets are not in the active queue.";
            }
            else if (!item.IsInActiveQueue)
            {
                moveDisabled = "Only active queued tickets can be moved.";
            }

            string pinDisabled = archived
                ? "Archived tickets cannot be pinned or unpinned."
                : (item.IsRecentReady ? "Recently finished tickets cannot be pinned." : string.Empty);

            string activeRobotReason = item.IsRobotActive
                ? FormatActiveRobotBusyReason(item)
                : string.Empty;

            string runDisabled = archived
                ? "Archived tickets cannot be started."
                : activeRobotReason;

            string sessionDisabled;
            if (_sessionLauncher == null)
            {
                sessionDisabled = "Selective session launcher is not connected.";
            }
            else if (archived)
            {
                sessionDisabled = "Archived tickets cannot start a session.";
            }
            else
            {
                sessionDisabled = activeRobotReason;
            }

            bool canStop = item.IsRobotActive;
            string stopDisabled = canStop ? string.Empty : "No active robot is working on this ticket.";

            string cancelDisabled = archived ? "Ticket is already archived." : string.Empty;
            bool hasLiveSlot = item.IsRobotActive && item.ActiveRobot != null && item.ActiveRobot.Slot > 0;

            return new TicketFlowItemActionState
            {
                CanMove = moveDisabled.Length == 0,
                MoveDisabledReason = moveDisabled,
                CanPin = pinDisabled.Length == 0 && !item.IsPinned,
                CanUnpin = pinDisabled.Length == 0 && item.IsPinned,
                PinDisabledReason = pinDisabled,
                CanRunNow = runDisabled.Length == 0,
                RunNowDisabledReason = runDisabled,
                RunHoldKind = item.RunHoldKind,
                RunHoldReason = item.RunHoldReason,
                CanRunAnywayClearNotBefore = !archived && !item.IsRobotActive && item.RunHoldKind == TicketFlowRunHoldKind.NotBefore,
                CanReleaseStaleLease = !archived && !item.IsRobotActive && item.RunHoldKind == TicketFlowRunHoldKind.LiveLease && item.RunHoldLeaseIsSilent,
                CanOpenBlockers = item.RunHoldKind == TicketFlowRunHoldKind.OpenBlockers && (_blockersOpener != null || _workbenchOpener != null),
                CanLaunchSelectiveSession = sessionDisabled.Length == 0,
                LaunchSelectiveSessionDisabledReason = sessionDisabled,
                CanStopRobot = canStop,
                StopRobotDisabledReason = stopDisabled,
                StopOptions = StopOptionsCatalog,
                CanHold = !archived && !item.IsHeld,
                CanRelease = !archived && item.IsHeld,
                CanCancel = cancelDisabled.Length == 0,
                CancelDisabledReason = cancelDisabled,
                CancelRequiresActiveRobotConfirmation = !archived && item.IsRobotActive,
                CanOpenWorkbench = _workbenchOpener != null,
                CanOpenObservatory = _observatoryOpener != null && hasLiveSlot
            };
        }

        public Task<TicketFlowActionResult> MoveUpAsync(TicketFlowItem item, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.Up, anchorTarget: null, queueOrder: queueOrder, ct: ct);

        public Task<TicketFlowActionResult> MoveDownAsync(TicketFlowItem item, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.Down, anchorTarget: null, queueOrder: queueOrder, ct: ct);

        public Task<TicketFlowActionResult> MoveTopAsync(TicketFlowItem item, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.Top, anchorTarget: null, queueOrder: queueOrder, ct: ct);

        public Task<TicketFlowActionResult> MoveBottomAsync(TicketFlowItem item, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.Bottom, anchorTarget: null, queueOrder: queueOrder, ct: ct);

        public Task<TicketFlowActionResult> MoveBeforeAsync(TicketFlowItem item, string anchorTarget, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.Before, anchorTarget: anchorTarget, queueOrder: queueOrder, ct: ct);

        public Task<TicketFlowActionResult> MoveAfterAsync(TicketFlowItem item, string anchorTarget, string? queueOrder = null, CancellationToken ct = default)
            => MoveAsync(item, TicketFlowMoveMode.After, anchorTarget: anchorTarget, queueOrder: queueOrder, ct: ct);

        public async Task<TicketFlowActionResult> MoveAsync(
            TicketFlowItem item,
            TicketFlowMoveMode mode,
            string? anchorTarget = null,
            string? queueOrder = null,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be reordered.");
            }
            if (item.IsHeld)
            {
                return TicketFlowActionResult.Fail("Held tickets cannot be moved; release the hold first.");
            }
            if (item.IsRecentReady)
            {
                return TicketFlowActionResult.Fail("Recently finished tickets are not in the active queue.");
            }
            if (!item.IsInActiveQueue)
            {
                return TicketFlowActionResult.Fail("Only active queued tickets can be moved.");
            }

            string modeName = mode.ToString();
            string label = string.IsNullOrWhiteSpace(anchorTarget)
                ? $"pq move {item.Target} -{modeName}"
                : $"pq move {item.Target} -{modeName} {anchorTarget.Trim()}";

            _console?.Append($"Running '{label}'..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.MoveQueueRowAsync(item.Target, modeName, anchorTarget, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            string notice = BuildRankOrderNotice(item.Target, queueOrder, isPinAction: false);
            if (notice.Length > 0)
            {
                SetReorderNotice(notice);
                _console?.Append("Note: " + notice, CommandLogTone.Warning);
            }
            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Moved {item.Target} ({modeName})." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                notice: notice,
                refreshRecommended: true,
                cliResult: cli);
        }

        public async Task<TicketFlowActionResult> PinAsync(
            TicketFlowItem item,
            string? queueOrder = null,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be pinned.");
            }
            if (item.IsRecentReady)
            {
                return TicketFlowActionResult.Fail("Recently finished tickets cannot be pinned.");
            }

            string label = $"pq pin {item.Target}";
            _console?.Append($"Running '{label}'..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.PinTicketAsync(item.RepoKey, item.TicketId, pin: true, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            string notice = BuildRankOrderNotice(item.Target, queueOrder, isPinAction: true);
            if (notice.Length > 0)
            {
                SetReorderNotice(notice);
                _console?.Append("Note: " + notice, CommandLogTone.Warning);
            }
            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Pinned {item.Target}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                notice: notice,
                refreshRecommended: true,
                cliResult: cli);
        }

        public async Task<TicketFlowActionResult> UnpinAsync(
            TicketFlowItem item,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be unpinned.");
            }

            string label = $"pq unpin {item.Target}";
            _console?.Append($"Running '{label}'..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.PinTicketAsync(item.RepoKey, item.TicketId, pin: false, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Unpinned {item.Target}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                refreshRecommended: true,
                cliResult: cli);
        }

        public async Task<TicketFlowActionResult> RunNowAsync(
            TicketFlowItem item,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be started.");
            }
            if (item.IsRobotActive)
            {
                string busy = FormatActiveRobotBusyReason(item);
                _console?.Append(busy, CommandLogTone.Warning);
                return TicketFlowActionResult.Fail(busy);
            }
            if (item.HasRunHold)
            {
                string refused = $"Run now {item.Target}: refused - {item.RunHoldReason}";
                _console?.Append(refused, CommandLogTone.Warning);
                SetRunRefusalBanner(refused, item);
                return TicketFlowActionResult.Fail(refused, exitCode: 3);
            }

            string label = $"pq start -Ticket {item.Target}";
            _console?.Append($"Run now: '{label}'..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.RunTicketNowAsync(item.Target, ct).ConfigureAwait(false);
            if (cli.ExitCode == 3)
            {
                string detail = FilePortfolioDataService.StripAnsi(cli.Message).Trim();
                if (string.IsNullOrWhiteSpace(detail) && !string.IsNullOrWhiteSpace(cli.Output))
                {
                    detail = FilePortfolioDataService.StripAnsi(cli.Output).Trim();
                }
                string notRun = string.IsNullOrWhiteSpace(detail)
                    ? $"Run now {item.Target}: not run (exit 3)."
                    : $"Run now {item.Target}: not run (exit 3) - {detail}";
                _console?.Append(notRun, CommandLogTone.Warning);
                SetRunRefusalBanner(notRun, item);
                return TicketFlowActionResult.Fail(notRun, cli.ExitCode, cli);
            }

            _console?.AppendCliResult(label, cli);
            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            DismissRunRefusalBanner();
            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Started robot on {item.Target}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                refreshRecommended: true,
                cliResult: cli);
        }

        public async Task<TicketFlowActionResult> RunAnywayClearNotBeforeAsync(TicketFlowItem item, CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.Target) || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be started.");
            }
            if (item.IsRobotActive)
            {
                string busy = FormatActiveRobotBusyReason(item);
                _console?.Append(busy, CommandLogTone.Warning);
                return TicketFlowActionResult.Fail(busy);
            }
            if (item.RunHoldKind != TicketFlowRunHoldKind.NotBefore)
            {
                return TicketFlowActionResult.Fail($"Run anyway (clear Not before) is only available for tickets held by a future Not before date.");
            }

            _console?.Append($"Clearing Not before on {item.Target}..", CommandLogTone.Command);
            PortfolioCliResult clearCli = await _dataService.ClearTicketNotBeforeAsync(item.RepoKey, item.TicketId, ct).ConfigureAwait(false);
            if (!clearCli.Success)
            {
                string err = string.IsNullOrWhiteSpace(clearCli.Message)
                    ? $"Failed to clear Not before on {item.Target}."
                    : clearCli.Message;
                _console?.Append(err, CommandLogTone.Error);
                SetRunRefusalBanner(err, item);
                return TicketFlowActionResult.Fail(err, clearCli.ExitCode, clearCli);
            }

            string label = $"pq start -Ticket {item.Target}";
            _console?.Append($"Run now: '{label}'..", CommandLogTone.Command);
            PortfolioCliResult runCli = await _dataService.RunTicketNowAsync(item.Target, ct).ConfigureAwait(false);
            if (runCli.ExitCode == 3)
            {
                string detail = FilePortfolioDataService.StripAnsi(runCli.Message).Trim();
                if (string.IsNullOrWhiteSpace(detail) && !string.IsNullOrWhiteSpace(runCli.Output))
                {
                    detail = FilePortfolioDataService.StripAnsi(runCli.Output).Trim();
                }
                string notRun = string.IsNullOrWhiteSpace(detail)
                    ? $"Run now {item.Target}: not run (exit 3)."
                    : $"Run now {item.Target}: not run (exit 3) - {detail}";
                _console?.Append(notRun, CommandLogTone.Warning);
                SetRunRefusalBanner(notRun, item);
                return TicketFlowActionResult.Fail(notRun, runCli.ExitCode, runCli);
            }

            _console?.AppendCliResult(label, runCli);
            if (!runCli.Success)
            {
                return TicketFlowActionResult.Fail(runCli.Message, runCli.ExitCode, runCli);
            }

            DismissRunRefusalBanner();
            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(runCli.Output) ? $"Cleared Not before and started robot on {item.Target}." : FilePortfolioDataService.StripAnsi(runCli.Output).Trim(),
                refreshRecommended: true,
                cliResult: runCli);
        }

        public async Task<TicketFlowActionResult> ReleaseStaleLeaseAsync(TicketFlowItem item, CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.Target) || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (item.RunHoldKind != TicketFlowRunHoldKind.LiveLease)
            {
                return TicketFlowActionResult.Fail($"Ticket {item.Target} is not held by a lease.");
            }
            if (!item.RunHoldLeaseIsSilent)
            {
                string refused = $"Refused to release lease on {item.Target}: holder is still active.";
                _console?.Append(refused, CommandLogTone.Warning);
                return TicketFlowActionResult.Fail(refused, exitCode: 3);
            }

            string label = $"ticket-lease -Verb Release -Id {item.TicketId}";
            _console?.Append($"Releasing stale lease on {item.Target}..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.ReleaseStaleLeaseAsync(item.RepoKey, item.TicketId, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);
            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            DismissRunRefusalBanner();
            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Released stale lease on {item.Target}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                refreshRecommended: true,
                cliResult: cli);
        }

        public bool OpenBlockers(TicketFlowItem? item)
        {
            if (item == null || item.RunHoldKind != TicketFlowRunHoldKind.OpenBlockers || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return false;
            }
            if (_blockersOpener != null)
            {
                return _blockersOpener(item);
            }
            return OpenInWorkbench(item);
        }

        public async Task<TicketFlowActionResult> LaunchSelectiveSessionAsync(
            TicketFlowItem item,
            string? workingDirectory = null,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot start a session.");
            }
            if (item.IsRobotActive)
            {
                string busy = FormatActiveRobotBusyReason(item);
                _console?.Append(busy, CommandLogTone.Warning);
                return TicketFlowActionResult.Fail(busy);
            }
            if (_sessionLauncher == null)
            {
                return TicketFlowActionResult.Fail("Selective session launcher is not connected.");
            }

            string specPath = !string.IsNullOrWhiteSpace(item.SpecPath)
                ? item.SpecPath
                : (_dataService.FindTicketSpecPath(item.RepoKey, item.TicketId) ?? string.Empty);

            string workDir = !string.IsNullOrWhiteSpace(workingDirectory)
                ? workingDirectory.Trim()
                : InferWorkingDirectory(specPath);

            var request = new SelectiveSessionRequest
            {
                RepoKey = item.RepoKey,
                TicketId = item.TicketId,
                Target = item.Target,
                SpecPath = specPath,
                WorkingDirectory = workDir
            };

            try
            {
                SelectiveSessionLaunchResult? res = await _sessionLauncher.LaunchAsync(request, ct).ConfigureAwait(false);
                if (res == null || !res.Launched)
                {
                    string msg = res?.Message ?? "Selective session launch failed.";
                    _console?.Append(msg, CommandLogTone.Warning);
                    return TicketFlowActionResult.Fail(msg, exitCode: 1);
                }
                string okMsg = string.IsNullOrWhiteSpace(res.Message)
                    ? $"Launched selective session for {item.Target}."
                    : res.Message;
                _console?.Append(okMsg, CommandLogTone.Success);
                return TicketFlowActionResult.Ok(okMsg, refreshRecommended: false);
            }
            catch (OperationCanceledException)
            {
                return TicketFlowActionResult.Fail("Cancelled.", exitCode: 1);
            }
            catch (Exception ex)
            {
                _console?.Append($"Selective session error: {ex.Message}", CommandLogTone.Error);
                return TicketFlowActionResult.Fail(ex.Message, exitCode: -1);
            }
        }

        public async Task<TicketFlowActionResult> StopTicketAsync(
            TicketFlowItem item,
            string level,
            bool confirmed = false,
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (!TryNormalizeStopLevel(level, out string normLevel))
            {
                return TicketFlowActionResult.Fail($"Invalid stop level '{level ?? string.Empty}'. Expected pass, drain, halt, or kill.");
            }
            if (RequiresStopConfirmation(normLevel) && !confirmed)
            {
                return TicketFlowActionResult.ConfirmationRequired(
                    $"Stopping {item.Target} with level '{normLevel}' requires confirmation.");
            }

            string label = $"pq stop -Level {normLevel} -Ticket {item.Target}";
            _console?.Append($"Requesting ticket stop ('{label}')..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.StopAsync(normLevel, "ticket", item.Target, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Requested stop ({normLevel}) for {item.Target}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                refreshRecommended: true,
                cliResult: cli);
        }

        public Task<TicketFlowActionResult> StopWorkerAsync(
            TicketFlowItem item,
            string level,
            bool confirmed = false,
            CancellationToken ct = default)
        {
            if (item == null || !item.IsRobotActive || item.ActiveRobot == null || item.ActiveRobot.Slot <= 0)
            {
                return Task.FromResult(TicketFlowActionResult.Fail("No active worker slot is associated with this ticket."));
            }
            return StopWorkerAsync(item.ActiveRobot.Slot, level, confirmed, ct);
        }

        public async Task<TicketFlowActionResult> StopWorkerAsync(
            int slot,
            string level,
            bool confirmed = false,
            CancellationToken ct = default)
        {
            if (slot <= 0)
            {
                return TicketFlowActionResult.Fail("Worker slot must be a positive integer.");
            }
            if (!TryNormalizeStopLevel(level, out string normLevel))
            {
                return TicketFlowActionResult.Fail($"Invalid stop level '{level ?? string.Empty}'. Expected pass, drain, halt, or kill.");
            }
            if (RequiresStopConfirmation(normLevel) && !confirmed)
            {
                return TicketFlowActionResult.ConfirmationRequired(
                    $"Stopping worker slot #{slot} with level '{normLevel}' requires confirmation.");
            }

            string slotText = slot.ToString(CultureInfo.InvariantCulture);
            string label = $"pq stop -Level {normLevel} -Worker {slotText}";
            _console?.Append($"Requesting worker stop ('{label}')..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.StopAsync(normLevel, "worker", slotText, ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            return TicketFlowActionResult.Ok(
                string.IsNullOrWhiteSpace(cli.Output) ? $"Requested stop ({normLevel}) for worker #{slotText}." : FilePortfolioDataService.StripAnsi(cli.Output).Trim(),
                refreshRecommended: true,
                cliResult: cli);
        }

        public Task<TicketFlowActionResult> HoldAsync(TicketFlowItem item, CancellationToken ct = default)
            => SetHoldAsync(item, hold: true, ct);

        public Task<TicketFlowActionResult> ReleaseAsync(TicketFlowItem item, CancellationToken ct = default)
            => SetHoldAsync(item, hold: false, ct);

        public Task<TicketFlowActionResult> ToggleHoldAsync(TicketFlowItem item, CancellationToken ct = default)
        {
            if (item == null)
            {
                return Task.FromResult(TicketFlowActionResult.Fail("A valid ticket item is required."));
            }
            return SetHoldAsync(item, hold: !item.IsHeld, ct);
        }

        private async Task<TicketFlowActionResult> SetHoldAsync(TicketFlowItem item, bool hold, CancellationToken ct)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail("Archived tickets cannot be held or released.");
            }

            string verb = hold ? "hold" : "release";
            string label = $"pq {verb} {item.Target}";
            _console?.Append($"Running '{label}'..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.HoldTargetAsync(item.Target, hold, ct).ConfigureAwait(false);
            if (cli.Success)
            {
                string formatted = PqDashboardFormatters.FormatSteerConsoleOutput(verb, item.Target, cli.Output);
                _console?.Append(formatted, CommandLogTone.Success);
                return TicketFlowActionResult.Ok(formatted, refreshRecommended: true, cliResult: cli);
            }

            _console?.AppendCliResult(label, cli);
            return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
        }

        public async Task<TicketFlowActionResult> CancelTicketAsync(
            TicketFlowItem item,
            string? reason,
            bool stopActiveRobotFirst = false,
            bool confirmWhileRobotActive = false,
            string stopLevel = "halt",
            CancellationToken ct = default)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.RepoKey) || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return TicketFlowActionResult.Fail("A valid ticket item is required.");
            }
            if (TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
            {
                return TicketFlowActionResult.Fail($"Ticket {item.Target} is already archived.");
            }

            TicketFlowArchiveReasonValidationResult validation = ValidateArchiveReason(reason, item.TicketId);
            if (!validation.IsValid)
            {
                return TicketFlowActionResult.Fail(validation.ErrorMessage, exitCode: 2);
            }

            if (item.IsRobotActive)
            {
                if (!stopActiveRobotFirst && !confirmWhileRobotActive)
                {
                    return TicketFlowActionResult.ConfirmationRequired(
                        $"Cannot silently cancel {item.Target} while a robot is actively running on it. Stop the robot first or confirm cancellation.");
                }

                if (stopActiveRobotFirst)
                {
                    if (!TryNormalizeStopLevel(stopLevel, out string normStopLevel))
                    {
                        return TicketFlowActionResult.Fail($"Invalid stop level '{stopLevel ?? string.Empty}'. Expected pass, drain, halt, or kill.");
                    }

                    string stopLabel = $"pq stop -Level {normStopLevel} -Ticket {item.Target}";
                    _console?.Append($"Stopping active robot before archive ('{stopLabel}')..", CommandLogTone.Command);
                    PortfolioCliResult stopCli = await _dataService.StopAsync(normStopLevel, "ticket", item.Target, ct).ConfigureAwait(false);
                    _console?.AppendCliResult(stopLabel, stopCli);
                    if (!stopCli.Success)
                    {
                        return TicketFlowActionResult.Fail(
                            $"Could not stop active robot on {item.Target} before archive: {stopCli.Message}",
                            stopCli.ExitCode,
                            stopCli);
                    }
                }
            }

            string? expectedStatus = string.IsNullOrWhiteSpace(item.RawStatus)
                ? null
                : item.RawStatus.Trim();

            string label = $"update.ps1 -Id {item.TicketId} -Status Archived";
            _console?.Append($"Archiving {item.Target} ('{label}')..", CommandLogTone.Command);
            PortfolioCliResult cli = await _dataService.UpdateTicketStatusAsync(
                item.RepoKey,
                item.TicketId,
                "Archived",
                validation.NormalizedReason,
                expectedStatus,
                ct).ConfigureAwait(false);
            _console?.AppendCliResult(label, cli);

            if (!cli.Success)
            {
                return TicketFlowActionResult.Fail(cli.Message, cli.ExitCode, cli);
            }

            return TicketFlowActionResult.Ok(
                $"Archived {item.Target}: {validation.NormalizedReason}",
                refreshRecommended: true,
                cliResult: cli);
        }

        public bool OpenInWorkbench(TicketFlowItem? item)
        {
            if (item == null || _workbenchOpener == null || string.IsNullOrWhiteSpace(item.TicketId))
            {
                return false;
            }
            string? specPath = string.IsNullOrWhiteSpace(item.SpecPath)
                ? _dataService.FindTicketSpecPath(item.RepoKey, item.TicketId)
                : item.SpecPath;
            return _workbenchOpener.OpenTicket(item.RepoKey.Trim(), item.TicketId.Trim(), string.IsNullOrWhiteSpace(specPath) ? null : specPath);
        }

        public bool OpenInObservatory(TicketFlowItem? item)
        {
            if (item == null
                || _observatoryOpener == null
                || !item.IsRobotActive
                || item.ActiveRobot == null
                || item.ActiveRobot.Slot <= 0)
            {
                return false;
            }
            return _observatoryOpener.OpenWorker(item.ActiveRobot.Slot, item.RepoKey, item.TicketId);
        }

        private void SetReorderNotice(string notice)
        {
            _lastReorderNotice = notice;
            _steering?.SetPinNotice(notice);
            RaiseChanged();
        }

        private void SetRunRefusalBanner(string message, TicketFlowItem? item = null)
        {
            _lastRunRefusalBanner = message ?? string.Empty;
            _lastRunRefusalItem = item;
            RaiseChanged();
        }

        private void RaiseChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private static string BuildRankOrderNotice(string target, string? queueOrder, bool isPinAction)
        {
            if (string.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase))
            {
                return string.Empty;
            }
            if (isPinAction)
            {
                return $"Pinned {target}. Because the portfolio runs in project-rank order ('order=rank'), cross-project reordering only affects order within each project until list order ('pq order list') is enabled.";
            }
            return PqDashboardFormatters.BuildMoveRankNotice(target, queueOrder);
        }

        private static string FormatActiveRobotBusyReason(TicketFlowItem item)
        {
            if (item.ActiveRobot != null && item.ActiveRobot.Slot > 0)
            {
                string who = string.IsNullOrWhiteSpace(item.ActiveRobot.Agent)
                    ? string.Empty
                    : $" ({item.ActiveRobot.Agent}{(string.IsNullOrWhiteSpace(item.ActiveRobot.Model) ? string.Empty : "/" + item.ActiveRobot.Model)})";
                return $"A robot is already active on {item.Target} (slot #{item.ActiveRobot.Slot}{who}).";
            }
            return $"A robot is already active on {item.Target}.";
        }

        private static string InferWorkingDirectory(string specPath)
        {
            if (string.IsNullOrWhiteSpace(specPath))
            {
                return string.Empty;
            }
            string? dir = Path.GetDirectoryName(specPath);
            if (string.IsNullOrWhiteSpace(dir))
            {
                return string.Empty;
            }
            string name = Path.GetFileName(dir);
            if (string.Equals(name, "DONE", StringComparison.OrdinalIgnoreCase))
            {
                string? parent = Path.GetDirectoryName(dir);
                if (!string.IsNullOrWhiteSpace(parent))
                {
                    dir = parent;
                    name = Path.GetFileName(dir);
                }
            }
            if (string.Equals(name, "PLAN", StringComparison.OrdinalIgnoreCase))
            {
                string? repoRoot = Path.GetDirectoryName(dir);
                if (!string.IsNullOrWhiteSpace(repoRoot))
                {
                    return repoRoot;
                }
            }
            return dir;
        }
    }
}
