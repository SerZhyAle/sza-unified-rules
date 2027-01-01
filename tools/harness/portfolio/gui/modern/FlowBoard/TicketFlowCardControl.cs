#nullable enable
// CANONR-1149 (child 4/5 of CANONR-1140): Ticket Flow Card view-model, inline controls,
// active-robot badge formatter, stop/cancel confirmation dialog controllers, and WPF DrawingContext
// card renderer using strictly Sza.UiKit 0.19.1 tokens and dialogs.
// Dual-layer: pure-.NET models/controllers outside #if !PQSHELL_FLOWBOARD_CORE_ONLY.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_FLOWBOARD_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.FlowBoard
{
    /// <summary>Action identifier strings emitted by inline card buttons and click hit targets.</summary>
    public static class TicketFlowCardActionIds
    {
        public const string Select = "select";
        public const string MoveUp = "move-up";
        public const string MoveDown = "move-down";
        public const string Pin = "pin";
        public const string Unpin = "unpin";
        public const string Run = "run";
        public const string Stop = "stop";
        public const string Hold = "hold";
        public const string Release = "release";
        public const string Cancel = "cancel";
        public const string OpenObservatory = "open-observatory";
        public const string StepperTimestamp = "stepper-timestamp";
        public const string RunAnywayClearNotBefore = "run-anyway-clear-not-before";
        public const string ReleaseStaleLease = "release-stale-lease";
        public const string OpenBlockers = "open-blockers";
    }

    /// <summary>Pure-.NET metadata for one inline action button rendered on a ticket card.</summary>
    public sealed class TicketFlowCardActionButtonModel
    {
        public string ActionId { get; init; } = string.Empty;
        public string Label { get; init; } = string.Empty;
        public string AccessibleName { get; init; } = string.Empty;
        public string ToolTip { get; init; } = string.Empty;
        public bool Enabled { get; init; }
        public bool Visible { get; init; } = true;
        public bool IsDestructive { get; init; }
        public bool IsPrimary { get; init; }
        public string GlyphId { get; init; } = string.Empty;
    }

    /// <summary>Pure-.NET confirmation descriptor for destructive stop levels ('halt' and 'kill').</summary>
    public sealed class TicketFlowStopConfirmationModel
    {
        public string Title { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public string Level { get; init; } = string.Empty;
        public string ConfirmCaption { get; init; } = string.Empty;
        public bool RequiresConfirmation { get; init; }

        public static TicketFlowStopConfirmationModel Create(TicketFlowItem item, string level)
        {
            if (item == null) throw new ArgumentNullException(nameof(item));
            string norm = TicketFlowActionController.TryNormalizeStopLevel(level, out string cleaned)
                ? cleaned
                : (level ?? string.Empty).Trim().ToLowerInvariant();
            bool requires = TicketFlowActionController.RequiresStopConfirmation(norm);

            string slotPart = item.IsRobotActive && item.ActiveRobot != null && item.ActiveRobot.Slot > 0
                ? string.Format(CultureInfo.InvariantCulture, " (slot #{0})", item.ActiveRobot.Slot)
                : string.Empty;

            if (norm == "kill")
            {
                return new TicketFlowStopConfirmationModel
                {
                    Title = "Force kill worker",
                    Message = string.Format(CultureInfo.InvariantCulture, "Force kill robot on {0}{1} now? The worker process tree is terminated immediately.", item.Target, slotPart),
                    Level = norm,
                    ConfirmCaption = "Force kill",
                    RequiresConfirmation = true
                };
            }
            if (norm == "halt")
            {
                return new TicketFlowStopConfirmationModel
                {
                    Title = "Halt worker",
                    Message = string.Format(CultureInfo.InvariantCulture, "Halt robot on {0}{1} now? The active pass is interrupted before finishing.", item.Target, slotPart),
                    Level = norm,
                    ConfirmCaption = "Halt now",
                    RequiresConfirmation = true
                };
            }
            return new TicketFlowStopConfirmationModel
            {
                Title = norm == "drain" ? "Drain worker" : "Stop after pass",
                Message = string.Format(CultureInfo.InvariantCulture, "Request '{0}' stop for {1}{2}.", norm, item.Target, slotPart),
                Level = norm,
                ConfirmCaption = norm == "drain" ? "Drain" : "Stop after pass",
                RequiresConfirmation = requires
            };
        }
    }

    /// <summary>
    /// Pure-.NET controller for the validated Cancel / Archive dialog, routing strictly through
    /// <see cref="TicketFlowActionController.CancelTicketAsync"/>.
    /// </summary>
    public sealed class TicketFlowCancelDialogController
    {
        private readonly TicketFlowActionController _actions;

        public TicketFlowCancelDialogController(TicketFlowActionController actions, TicketFlowItem item)
        {
            _actions = actions ?? throw new ArgumentNullException(nameof(actions));
            Item = item ?? throw new ArgumentNullException(nameof(item));
            StopActiveRobotFirst = item.IsRobotActive;
            StopLevel = "halt";
        }

        public TicketFlowItem Item { get; }
        public bool IsRobotActive => Item.IsRobotActive;
        public bool StopActiveRobotFirst { get; set; }
        public string StopLevel { get; set; }
        public TicketFlowActionResult? Result { get; private set; }

        public TicketFlowArchiveReasonValidationResult Validate(string? reason)
        {
            return TicketFlowActionController.ValidateArchiveReason(reason, Item.TicketId);
        }

        public async Task<TicketFlowActionResult> SubmitAsync(
            string? reason,
            bool stopActiveRobotFirst,
            string? stopLevel = null,
            bool confirmWhileRobotActive = false,
            CancellationToken ct = default)
        {
            TicketFlowArchiveReasonValidationResult validation = Validate(reason);
            if (!validation.IsValid)
            {
                Result = TicketFlowActionResult.Fail(validation.ErrorMessage, exitCode: 2);
                return Result;
            }

            string level = string.IsNullOrWhiteSpace(stopLevel) ? StopLevel : stopLevel.Trim();
            Result = await _actions.CancelTicketAsync(
                Item,
                validation.NormalizedReason,
                stopActiveRobotFirst: stopActiveRobotFirst,
                confirmWhileRobotActive: confirmWhileRobotActive || (Item.IsRobotActive && !stopActiveRobotFirst),
                stopLevel: level,
                ct: ct).ConfigureAwait(false);
            return Result;
        }
    }

    /// <summary>Pure-.NET view-model for a single Ticket Flow Board card.</summary>
    public sealed class TicketFlowCardViewModel
    {
        public TicketFlowItem Item { get; init; } = new TicketFlowItem();
        public string Target { get; init; } = string.Empty;
        public string RepoKey { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public int QueuePosition { get; init; }
        public bool IsSelected { get; init; }
        public bool IsPinned { get; init; }
        public bool IsHeld { get; init; }
        public bool IsRecentReady { get; init; }
        public bool IsRobotActive { get; init; }
        public TicketFlowStepperViewModel Stepper { get; init; } = TicketFlowStepperViewModel.Empty;
        public string RobotBadgeText { get; init; } = string.Empty;
        public TicketFlowTone RobotTone { get; init; } = TicketFlowThemeAdapter.ForActiveRobot(null);
        public string RobotTooltip { get; init; } = string.Empty;
        public TicketFlowTone ChromeTone { get; init; } = TicketFlowThemeAdapter.ForCardChrome(false, null, TicketFlowOverlayState.None);
        public string MetaLine { get; init; } = string.Empty;
        public TicketFlowRunHoldKind RunHoldKind { get; init; }
        public string RunHoldReason { get; init; } = string.Empty;
        public TicketFlowItemActionState ActionState { get; init; } = new TicketFlowItemActionState();
        public IReadOnlyList<TicketFlowCardActionButtonModel> InlineActions { get; init; } = Array.Empty<TicketFlowCardActionButtonModel>();
        public string AccessibleName { get; init; } = string.Empty;

        /// <summary>
        /// Formats the unmistakable active-robot indicator:
        /// <c>[ROBOT #slot] agent/model | elapsed | heartbeat</c> or <c>[STOPPING] ..</c>.
        /// </summary>
        public static string FormatActiveRobotIndicator(TicketFlowActiveRobotInfo? robot)
        {
            if (robot == null)
            {
                return string.Empty;
            }

            string agent = string.IsNullOrWhiteSpace(robot.Agent) ? "agent" : robot.Agent.Trim();
            string model = string.IsNullOrWhiteSpace(robot.Model) ? string.Empty : "/" + robot.Model.Trim();
            string who = string.Concat(agent, model);
            string elapsed = string.IsNullOrWhiteSpace(robot.Elapsed) ? "--" : robot.Elapsed.Trim();
            string heartbeat = FormatHeartbeatText(robot);

            string core = string.Format(
                CultureInfo.InvariantCulture,
                "[ROBOT #{0}] {1} | {2} | {3}",
                robot.Slot > 0 ? robot.Slot : 0,
                who,
                elapsed,
                heartbeat);

            if (robot.IsStopping)
            {
                return string.Format(
                    CultureInfo.InvariantCulture,
                    "[STOPPING] ({0}) {1}",
                    robot.PendingStopLevel,
                    core);
            }
            if (robot.IsQuiet)
            {
                return string.Concat(core, " [QUIET]");
            }
            return core;
        }

        private static string FormatHeartbeatText(TicketFlowActiveRobotInfo robot)
        {
            if (robot.SeenMinutes.HasValue)
            {
                int mins = Math.Max(0, robot.SeenMinutes.Value);
                return mins == 0 ? "hb <1m ago" : string.Format(CultureInfo.InvariantCulture, "hb {0}m ago", mins);
            }
            return robot.IsQuiet ? "hb quiet" : "hb ok";
        }

        public static TicketFlowCardViewModel Build(
            TicketFlowItem item,
            TicketFlowItemActionState? actionState = null,
            bool isSelected = false)
        {
            if (item == null) throw new ArgumentNullException(nameof(item));

            TicketFlowItemActionState st = actionState ?? new TicketFlowItemActionState
            {
                CanMove = item.IsInActiveQueue && !item.IsHeld && !item.IsRecentReady,
                CanPin = !item.IsPinned && !item.IsRecentReady,
                CanUnpin = item.IsPinned,
                CanRunNow = !item.IsRobotActive,
                CanStopRobot = item.IsRobotActive,
                CanHold = !item.IsHeld,
                CanRelease = item.IsHeld,
                CanCancel = !TicketFlowStageMapper.IsArchivedStatus(item.RawStatus),
                CancelRequiresActiveRobotConfirmation = item.IsRobotActive,
                CanOpenWorkbench = true,
                CanOpenObservatory = item.IsRobotActive,
                RunHoldKind = item.RunHoldKind,
                RunHoldReason = item.RunHoldReason,
                CanRunAnywayClearNotBefore = !TicketFlowStageMapper.IsArchivedStatus(item.RawStatus) && !item.IsRobotActive && item.RunHoldKind == TicketFlowRunHoldKind.NotBefore,
                CanReleaseStaleLease = !TicketFlowStageMapper.IsArchivedStatus(item.RawStatus) && !item.IsRobotActive && item.RunHoldKind == TicketFlowRunHoldKind.LiveLease && item.RunHoldLeaseIsSilent,
                CanOpenBlockers = item.RunHoldKind == TicketFlowRunHoldKind.OpenBlockers
            };

            TicketFlowStepperViewModel stepper = TicketFlowStepperViewModel.Build(item);
            TicketFlowActiveRobotInfo? robot = item.IsRobotActive ? item.ActiveRobot : null;
            string robotBadge = FormatActiveRobotIndicator(robot);
            TicketFlowTone robotTone = TicketFlowThemeAdapter.ForActiveRobot(robot);
            TicketFlowTone chromeTone = TicketFlowThemeAdapter.ForCardChrome(isSelected, robot, item.OverlayState);

            string robotTooltip = string.Empty;
            if (robot != null)
            {
                string stopPart = robot.IsStopping ? string.Concat(" | pending stop: ", robot.PendingStopLevel) : string.Empty;
                robotTooltip = string.Format(
                    CultureInfo.InvariantCulture,
                    "Active robot on slot #{0} ({1}/{2}) | elapsed {3} | {4}{5}. Click to open Worker Observatory.",
                    robot.Slot,
                    string.IsNullOrWhiteSpace(robot.Agent) ? "agent" : robot.Agent,
                    string.IsNullOrWhiteSpace(robot.Model) ? "default" : robot.Model,
                    string.IsNullOrWhiteSpace(robot.Elapsed) ? "--" : robot.Elapsed,
                    FormatHeartbeatText(robot),
                    stopPart);
            }

            string runHoldReason = !string.IsNullOrWhiteSpace(st.RunHoldReason)
                ? st.RunHoldReason.Trim()
                : (item.RunHoldReason ?? string.Empty).Trim();

            var metaParts = new List<string>();
            if (runHoldReason.Length > 0) metaParts.Add(runHoldReason);
            if (item.QueuePosition > 0) metaParts.Add("#" + item.QueuePosition.ToString(CultureInfo.InvariantCulture));
            if (item.IsPinned) metaParts.Add(TicketFlowThemeAdapter.BadgePin);
            if (item.IsRecentReady) metaParts.Add(TicketFlowThemeAdapter.BadgeReady24h);
            if (!string.IsNullOrWhiteSpace(item.Complexity)) metaParts.Add("C:" + item.Complexity.Trim());
            if (item.Priority > 0) metaParts.Add("P:" + item.Priority.ToString(CultureInfo.InvariantCulture));
            if (item.FreesCount > 0) metaParts.Add("frees " + item.FreesCount.ToString(CultureInfo.InvariantCulture));
            if (!string.IsNullOrWhiteSpace(item.LastPassOutcome)) metaParts.Add("last: " + item.LastPassOutcome.Trim());
            string metaLine = string.Join(" | ", metaParts);

            var actions = new List<TicketFlowCardActionButtonModel>(6)
            {
                new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.MoveUp,
                    Label = "Up",
                    AccessibleName = "Move " + item.Target + " up in queue",
                    ToolTip = st.CanMove ? "Move ticket up one position in the queue." : st.MoveDisabledReason,
                    Enabled = st.CanMove,
                    GlyphId = TicketFlowThemeAdapter.GlyphUp
                },
                new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.MoveDown,
                    Label = "Down",
                    AccessibleName = "Move " + item.Target + " down in queue",
                    ToolTip = st.CanMove ? "Move ticket down one position in the queue." : st.MoveDisabledReason,
                    Enabled = st.CanMove,
                    GlyphId = TicketFlowThemeAdapter.GlyphDown
                },
                item.IsPinned
                    ? new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Unpin,
                        Label = "Unpin",
                        AccessibleName = "Unpin " + item.Target,
                        ToolTip = st.CanUnpin ? "Remove pin marker from this ticket." : st.PinDisabledReason,
                        Enabled = st.CanUnpin,
                        GlyphId = TicketFlowThemeAdapter.GlyphPin
                    }
                    : new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Pin,
                        Label = "Pin",
                        AccessibleName = "Pin " + item.Target + " to top",
                        ToolTip = st.CanPin ? "Pin this ticket near the top of the queue." : st.PinDisabledReason,
                        Enabled = st.CanPin,
                        GlyphId = TicketFlowThemeAdapter.GlyphPin
                    },
                item.IsRobotActive
                    ? new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Stop,
                        Label = "Stop..",
                        AccessibleName = "Stop robot on " + item.Target,
                        ToolTip = "Choose stop level (pass, drain, halt, or kill). Halt and kill ask for confirmation.",
                        Enabled = st.CanStopRobot,
                        IsDestructive = true,
                        GlyphId = TicketFlowThemeAdapter.GlyphStop
                    }
                    : new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Run,
                        Label = "Run",
                        AccessibleName = "Start robot on " + item.Target,
                        ToolTip = !st.CanRunNow
                            ? st.RunNowDisabledReason
                            : (runHoldReason.Length > 0
                                ? runHoldReason
                                : "Start a robot pass on this ticket now."),
                        Enabled = st.CanRunNow,
                        IsPrimary = true,
                        GlyphId = TicketFlowThemeAdapter.GlyphPlay
                    },
                item.IsHeld
                    ? new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Release,
                        Label = "Release",
                        AccessibleName = "Release hold on " + item.Target,
                        ToolTip = "Release the hold so robots can pick this ticket again.",
                        Enabled = st.CanRelease,
                        GlyphId = TicketFlowThemeAdapter.GlyphRelease
                    }
                    : new TicketFlowCardActionButtonModel
                    {
                        ActionId = TicketFlowCardActionIds.Hold,
                        Label = "Hold",
                        AccessibleName = "Hold " + item.Target,
                        ToolTip = "Hold this ticket so robots skip it until released.",
                        Enabled = st.CanHold,
                        GlyphId = TicketFlowThemeAdapter.GlyphHold
                    },
                new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.Cancel,
                    Label = "Cancel..",
                    AccessibleName = "Cancel and archive " + item.Target,
                    ToolTip = st.CanCancel
                        ? (st.CancelRequiresActiveRobotConfirmation
                            ? "Cancel and archive ticket with a required reason (active robot guard applies)."
                            : "Cancel and archive ticket with a required reason.")
                        : st.CancelDisabledReason,
                    Enabled = st.CanCancel,
                    IsDestructive = true,
                    GlyphId = TicketFlowThemeAdapter.GlyphDelete
                }
            };

            if (st.CanRunAnywayClearNotBefore)
            {
                actions.Add(new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.RunAnywayClearNotBefore,
                    Label = "Run anyway (clear Not before)",
                    AccessibleName = "Run anyway and clear Not before on " + item.Target,
                    ToolTip = "Remove the Not before line from this ticket spec and start it now.",
                    Enabled = true,
                    GlyphId = TicketFlowThemeAdapter.GlyphPlay
                });
            }
            if (st.CanReleaseStaleLease)
            {
                actions.Add(new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.ReleaseStaleLease,
                    Label = "Release stale lease",
                    AccessibleName = "Release stale lease on " + item.Target,
                    ToolTip = "Release the stale lease held by a silent session and refresh the board.",
                    Enabled = true,
                    GlyphId = TicketFlowThemeAdapter.GlyphRelease
                });
            }
            if (st.CanOpenBlockers)
            {
                actions.Add(new TicketFlowCardActionButtonModel
                {
                    ActionId = TicketFlowCardActionIds.OpenBlockers,
                    Label = "Open blockers",
                    AccessibleName = "Open blockers for " + item.Target,
                    ToolTip = "Open the blockers and dependency view for this ticket.",
                    Enabled = true,
                    GlyphId = TicketFlowThemeAdapter.GlyphOpen
                });
            }

            string accessibleName = string.Format(
                CultureInfo.InvariantCulture,
                "{0} {1}. {2}{3}",
                item.Target,
                item.Title,
                stepper.AccessibleSummary,
                robotBadge.Length > 0 ? ". " + robotBadge : string.Empty);

            return new TicketFlowCardViewModel
            {
                Item = item,
                Target = item.Target,
                RepoKey = item.RepoKey,
                TicketId = item.TicketId,
                Title = item.Title,
                QueuePosition = item.QueuePosition,
                IsSelected = isSelected,
                IsPinned = item.IsPinned,
                IsHeld = item.IsHeld,
                IsRecentReady = item.IsRecentReady,
                IsRobotActive = item.IsRobotActive,
                Stepper = stepper,
                RobotBadgeText = robotBadge,
                RobotTone = robotTone,
                RobotTooltip = robotTooltip,
                ChromeTone = chromeTone,
                MetaLine = metaLine,
                RunHoldKind = item.RunHoldKind,
                RunHoldReason = runHoldReason,
                ActionState = st,
                InlineActions = actions,
                AccessibleName = accessibleName
            };
        }
    }

#if !PQSHELL_FLOWBOARD_CORE_ONLY
    /// <summary>Hit-test region produced when rendering a Ticket Flow card onto a DrawingContext.</summary>
    public sealed class TicketFlowCardHitTarget
    {
        public TicketFlowCardHitTarget(Rect bounds, string actionId, string toolTip, string target)
        {
            Bounds = bounds;
            ActionId = actionId ?? string.Empty;
            ToolTip = toolTip ?? string.Empty;
            Target = target ?? string.Empty;
        }

        public Rect Bounds { get; }
        public string ActionId { get; }
        public string ToolTip { get; }
        public string Target { get; }
    }

    /// <summary>Reusable Sza.UiKit confirmation and cancel/archive dialogs for the Ticket Flow Board.</summary>
    public static class TicketFlowDialogs
    {
        public const string CancelDialogId = "pqshell-flow-board-cancel";

        public static bool ConfirmStop(Window? owner, TicketFlowItem item, string level)
        {
            TicketFlowStopConfirmationModel model = TicketFlowStopConfirmationModel.Create(item, level);
            if (!model.RequiresConfirmation)
            {
                return true;
            }

            var dialog = new QuestionDialog(
                "flowboard.stop.confirm." + model.Level,
                model.Title,
                model.Message)
            {
                Severity = model.Level == "kill" ? Tone.Danger : Tone.Warning,
                Modal = true,
                Answers = new[]
                {
                    new DialogAnswer("confirm", model.ConfirmCaption, AnswerRole.Destructive),
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true }
                }
            };
            IntPtr hwnd = owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;
            DialogOutcome outcome = KitDialogs.Show(hwnd, dialog);
            return outcome != null && string.Equals(outcome.AnswerId, "confirm", StringComparison.Ordinal);
        }

        public static string? ChooseStopLevel(Window? owner, TicketFlowItem item)
        {
            var options = TicketFlowActionController.GetStopOptions();
            var answers = new List<DialogAnswer>(options.Count + 1);
            foreach (TicketFlowStopOption opt in options)
            {
                answers.Add(new DialogAnswer(
                    opt.Level,
                    opt.Label,
                    opt.IsDestructive ? AnswerRole.Destructive : AnswerRole.Affirmative));
            }
            answers.Add(new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true });

            var dialog = new QuestionDialog(
                "flowboard.stop.choose",
                "Stop robot on " + item.Target,
                "Choose how to stop the active robot. Halt and kill ask for a second confirmation.")
            {
                Severity = Tone.Warning,
                Modal = true,
                Answers = answers.ToArray()
            };

            IntPtr hwnd = owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;
            DialogOutcome outcome = KitDialogs.Show(hwnd, dialog);
            if (outcome == null || string.Equals(outcome.AnswerId, "cancel", StringComparison.Ordinal))
            {
                return null;
            }

            string chosen = outcome.AnswerId ?? string.Empty;
            if (!TicketFlowActionController.TryNormalizeStopLevel(chosen, out string normLevel))
            {
                return null;
            }
            if (TicketFlowActionController.RequiresStopConfirmation(normLevel) && !ConfirmStop(owner, item, normLevel))
            {
                return null;
            }
            return normLevel;
        }

        public static async Task<TicketFlowActionResult?> ShowCancelDialogAsync(
            Window? owner,
            TicketFlowCancelDialogController controller)
        {
            if (controller == null) throw new ArgumentNullException(nameof(controller));
            string reason = string.Empty;
            bool stopFirst = controller.StopActiveRobotFirst;

            var rows = new List<SettingBase>
            {
                new InfoSetting("flow.cancel.target", "Ticket")
                {
                    Value = () => controller.Item.Target + " - " + controller.Item.Title
                },
                new InfoSetting("flow.cancel.format", "Required reason format")
                {
                    Value = () => "Use 'not needed: <reason>' or 'duplicate of <id>'."
                },
                new TextSetting("flow.cancel.reason", "Archive reason")
                {
                    Placeholder = "not needed: superseded by newer ticket",
                    MaxLength = 300,
                    Read = () => reason,
                    Write = v => reason = v
                }
            };

            if (controller.IsRobotActive)
            {
                rows.Add(new BoolSetting("flow.cancel.stop-first", "Stop active robot first (halt)")
                {
                    Read = () => stopFirst,
                    Write = v => stopFirst = v,
                    DefaultValue = () => true
                });
            }

            static string TypedReason(DraftValues draft, string fallback) =>
                draft.IsChanged("flow.cancel.reason") ? (draft.Get<string>("flow.cancel.reason") ?? string.Empty) : fallback;

            static bool TypedStop(DraftValues draft, bool fallback) =>
                draft.IsChanged("flow.cancel.stop-first") ? draft.Get<bool>("flow.cancel.stop-first") : fallback;

            var dialog = new EditorDialog(
                CancelDialogId,
                "Cancel and archive " + controller.Item.Target,
                new[]
                {
                    new SettingGroup("flow.cancel.group", "Confirm cancellation")
                    {
                        InitiallyOpen = true,
                        Collapsible = false,
                        Rows = rows.ToArray()
                    }
                },
                async (draft, ct) =>
                {
                    TicketFlowActionResult res = await controller.SubmitAsync(
                        TypedReason(draft, reason),
                        controller.IsRobotActive && TypedStop(draft, stopFirst),
                        "halt",
                        confirmWhileRobotActive: controller.IsRobotActive,
                        ct: ct).ConfigureAwait(true);
                    return res.Success ? DraftResult.Applied : DraftResult.Refused(res.Message);
                })
            {
                Modal = true,
                Width = DialogWidth.Medium,
                InitialFocus = "flow.cancel.reason",
                Validate = draft =>
                {
                    TicketFlowArchiveReasonValidationResult v = controller.Validate(TypedReason(draft, reason));
                    return v.IsValid ? DraftResult.Applied : DraftResult.Refused(v.ErrorMessage);
                },
                Answers = new[]
                {
                    new DialogAnswer("archive", "Cancel & Archive", AnswerRole.Destructive),
                    new DialogAnswer("close", "Keep ticket", AnswerRole.Cancel) { IsDefault = true }
                }
            };

            await KitDialogs.ShowAsync(owner!, dialog).ConfigureAwait(true);
            return controller.Result;
        }
    }

    /// <summary>
    /// Standalone WPF DrawingContext control for a single Ticket Flow card, also exposing static
    /// <see cref="EstimateCardHeight"/> and <see cref="RenderCard"/> helpers used by the board canvas.
    /// </summary>
    public sealed class TicketFlowCardControl : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly List<TicketFlowCardHitTarget> _hitTargets = new List<TicketFlowCardHitTarget>();
        private TicketFlowCardViewModel? _viewModel;

        public TicketFlowCardControl(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            Focusable = true;
            ClipToBounds = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetAutomationId(this, "pq.flow.card");

            Loaded += (_, _) => _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            Unloaded += (_, _) => _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            MouseLeftButtonDown += OnMouseLeftButtonDown;
            MouseMove += OnMouseMove;
        }

        public event EventHandler<string>? ActionRequested;
        public event EventHandler<TicketFlowItem>? OpenWorkbenchRequested;
        public event EventHandler<TicketFlowItem>? OpenObservatoryRequested;

        public TicketFlowCardViewModel? ViewModel => _viewModel;

        public void Update(TicketFlowCardViewModel? viewModel)
        {
            _viewModel = viewModel;
            if (viewModel != null)
            {
                AutomationProperties.SetName(this, viewModel.AccessibleName);
                ToolTip = viewModel.Stepper.TimestampTooltip;
            }
            InvalidateMeasure();
            InvalidateVisual();
        }

        public static double EstimateCardHeight(
            TicketFlowCardViewModel vm,
            RichSurfaceMetricsSnapshot m,
            bool compactColumnMode)
        {
            double gap = Math.Max(4.0, m.Gap);
            double headerH = Math.Max(22.0, m.TextSize + 8.0);
            double stepperH = compactColumnMode ? Math.Max(24.0, m.SmallTextSize + 12.0) : Math.Max(26.0, m.SmallTextSize + 14.0);
            double actionsH = Math.Max(24.0, m.SmallTextSize + 12.0);
            double robotRowH = vm.IsRobotActive && compactColumnMode ? Math.Max(20.0, m.SmallTextSize + 10.0) + gap * 0.5 : 0.0;
            double metaRowH = compactColumnMode ? Math.Max(18.0, m.SmallTextSize + 6.0) + gap * 0.5 : 0.0;
            return gap * 2.0 + headerH + gap * 0.75 + robotRowH + stepperH + gap * 0.75 + metaRowH + actionsH + gap;
        }

        public static void RenderCard(
            DrawingContext dc,
            FrameworkElement scope,
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowCardViewModel vm,
            Rect cardRect,
            RichSurfaceMetricsSnapshot m,
            double ppd,
            bool compactColumnMode,
            IList<TicketFlowCardHitTarget> hitTargets)
        {
            if (cardRect.Width <= 40 || cardRect.Height <= 24)
            {
                return;
            }

            double gap = Math.Max(4.0, m.Gap);
            double padX = Math.Max(8.0, m.Gutter);
            double radius = m.CornerRadius;
            double borderThick = (vm.IsSelected || vm.IsRobotActive) ? Math.Max(2.0, m.BorderThickness * 2.0) : Math.Max(1.0, m.BorderThickness);

            Brush? cardFill = resolver.ResolveBrush(scope, vm.ChromeTone.FillRole);
            Pen? cardBorder = resolver.CreatePen(scope, vm.ChromeTone.BorderRole, borderThick);
            dc.DrawRoundedRectangle(cardFill, cardBorder, cardRect, radius, radius);

            // Non-color left rail bar marking active robot, selection, or overlay tone.
            if (vm.IsRobotActive || vm.IsSelected || vm.Stepper.HasOverlay)
            {
                string railRole = vm.IsRobotActive ? vm.RobotTone.BorderRole : (vm.IsSelected ? "Accent" : vm.Stepper.OverlayTone.BorderRole);
                Brush? railBrush = resolver.ResolveBrush(scope, railRole);
                if (railBrush != null)
                {
                    dc.DrawRoundedRectangle(railBrush, null, new Rect(cardRect.X, cardRect.Y, 4.0, cardRect.Height), radius, radius);
                }
            }

            hitTargets.Add(new TicketFlowCardHitTarget(cardRect, TicketFlowCardActionIds.Select, string.Empty, vm.Target));

            var bodyFace = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var boldFace = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Brush? textPrimary = resolver.ResolveBrush(scope, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(scope, "TextMuted");

            double innerX = cardRect.X + padX + 2.0;
            double innerRight = cardRect.Right - padX;
            double innerW = Math.Max(40.0, innerRight - innerX);
            double y = cardRect.Y + gap;

            // Row 1: target + title, and right-aligned active-robot pill in wide row mode.
            double titleRight = innerRight;
            double row1H = Math.Max(22.0, m.TextSize + 8.0);
            if (vm.IsRobotActive && !compactColumnMode && innerW >= 420.0)
            {
                titleRight = DrawRobotPill(dc, scope, host, resolver, vm, innerRight, y, row1H, m, boldFace, ppd, hitTargets, alignRight: true, maxWidth: innerW * 0.48) - gap;
            }

            double tx = innerX;
            if (vm.IsPinned)
            {
                TicketFlowTone pinTone = TicketFlowThemeAdapter.ForPinnedBadge();
                tx = DrawPill(dc, scope, host, resolver, pinTone.Badge, pinTone, tx, y + 1.0, row1H - 2.0, m, boldFace, ppd) + gap * 0.75;
            }
            if (vm.IsRecentReady)
            {
                TicketFlowTone readyTone = TicketFlowThemeAdapter.ForRecentReadyBadge();
                tx = DrawPill(dc, scope, host, resolver, readyTone.Badge, readyTone, tx, y + 1.0, row1H - 2.0, m, boldFace, ppd) + gap * 0.75;
            }

            string headline = string.IsNullOrWhiteSpace(vm.Title) ? vm.Target : string.Concat(vm.Target, "  ", vm.Title);
            var titleFt = new FormattedText(headline, host.UiCulture, FlowDirection.LeftToRight, boldFace, m.TextSize, textPrimary, ppd)
            {
                MaxTextWidth = Math.Max(24.0, titleRight - tx),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(titleFt, new Point(tx, y + (row1H - titleFt.Height) * 0.5));
            y += row1H + gap * 0.75;

            // Optional compact row for active robot indicator inside narrow Stage Columns.
            if (vm.IsRobotActive && compactColumnMode)
            {
                double robotH = Math.Max(20.0, m.SmallTextSize + 10.0);
                _ = DrawRobotPill(dc, scope, host, resolver, vm, innerX, y, robotH, m, boldFace, ppd, hitTargets, alignRight: false, maxWidth: innerW);
                y += robotH + gap * 0.5;
            }

            // Row 2: 6-stage horizontal stepper + overlay pill + timestamp.
            double stepperH = compactColumnMode ? Math.Max(24.0, m.SmallTextSize + 12.0) : Math.Max(26.0, m.SmallTextSize + 14.0);
            Rect tsRect = TicketFlowStageStepperControl.RenderStepper(
                dc,
                scope,
                host,
                resolver,
                vm.Stepper,
                new Rect(innerX, y, innerW, stepperH),
                m,
                ppd,
                compactColumnMode);
            if (!tsRect.IsEmpty)
            {
                hitTargets.Add(new TicketFlowCardHitTarget(tsRect, TicketFlowCardActionIds.StepperTimestamp, vm.Stepper.TimestampTooltip, vm.Target));
            }
            y += stepperH + gap * 0.75;

            // Row 3: meta line (compact mode places above actions; wide mode puts on right of actions).
            double actionsH = Math.Max(24.0, m.SmallTextSize + 12.0);
            if (compactColumnMode)
            {
                string compactMeta = vm.Stepper.TimestampDisplayText;
                if (vm.MetaLine.Length > 0)
                {
                    compactMeta = string.Concat(compactMeta, " | ", vm.MetaLine);
                }
                var metaFt = new FormattedText(compactMeta, host.UiCulture, FlowDirection.LeftToRight, bodyFace, Math.Max(9.0, m.SmallTextSize), textMuted, ppd)
                {
                    MaxTextWidth = innerW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(metaFt, new Point(innerX, y + 1.0));
                y += Math.Max(18.0, m.SmallTextSize + 6.0) + gap * 0.5;
            }

            // Inline action buttons row.
            double ax = innerX;
            for (int i = 0; i < vm.InlineActions.Count; i++)
            {
                TicketFlowCardActionButtonModel btn = vm.InlineActions[i];
                if (!btn.Visible) continue;
                double bw = DrawActionButton(dc, scope, host, resolver, btn, ax, y, actionsH, m, boldFace, ppd, vm.Target, hitTargets, maxRight: innerRight);
                if (bw <= 0) break;
                ax += bw + gap * 0.75;
            }

            if (!compactColumnMode && vm.MetaLine.Length > 0 && innerRight - ax > 90.0)
            {
                var metaFt = new FormattedText(vm.MetaLine, host.UiCulture, FlowDirection.LeftToRight, bodyFace, Math.Max(9.0, m.SmallTextSize), textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(40.0, innerRight - ax - gap),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                double mx = innerRight - Math.Min(metaFt.Width, innerRight - ax - gap);
                dc.DrawText(metaFt, new Point(mx, y + (actionsH - metaFt.Height) * 0.5));
            }
        }

        private static double DrawRobotPill(
            DrawingContext dc,
            FrameworkElement scope,
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowCardViewModel vm,
            double anchorX,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface boldFace,
            double ppd,
            IList<TicketFlowCardHitTarget> hitTargets,
            bool alignRight,
            double maxWidth)
        {
            TicketFlowTone tone = vm.RobotTone;
            Brush? fill = resolver.ResolveBrush(scope, tone.FillRole);
            Brush? ink = resolver.ResolveBrush(scope, tone.InkRole);
            Pen? border = resolver.CreatePen(scope, tone.BorderRole, Math.Max(1.0, m.BorderThickness));
            double pad = Math.Max(6.0, m.Gap);
            var ft = new FormattedText(vm.RobotBadgeText, host.UiCulture, FlowDirection.LeftToRight, boldFace, Math.Max(9.5, m.SmallTextSize), ink, ppd)
            {
                MaxTextWidth = Math.Max(40.0, maxWidth - pad * 2.0),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            double w = Math.Min(maxWidth, ft.Width + pad * 2.0);
            double x = alignRight ? anchorX - w : anchorX;
            var rect = new Rect(x, y, w, h);
            dc.DrawRoundedRectangle(fill, border, rect, m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + pad, y + (h - ft.Height) * 0.5));
            hitTargets.Add(new TicketFlowCardHitTarget(rect, TicketFlowCardActionIds.OpenObservatory, vm.RobotTooltip, vm.Target));
            return x;
        }

        private static double DrawPill(
            DrawingContext dc,
            FrameworkElement scope,
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            string text,
            TicketFlowTone tone,
            double x,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface boldFace,
            double ppd)
        {
            Brush? fill = resolver.ResolveBrush(scope, tone.FillRole);
            Brush? ink = resolver.ResolveBrush(scope, tone.InkRole);
            Pen? border = resolver.CreatePen(scope, tone.BorderRole, Math.Max(0.75, m.BorderThickness));
            double pad = Math.Max(5.0, m.Gap * 0.75);
            var ft = new FormattedText(text, host.UiCulture, FlowDirection.LeftToRight, boldFace, Math.Max(9.0, m.SmallTextSize - 0.5), ink, ppd);
            double w = ft.Width + pad * 2.0;
            dc.DrawRoundedRectangle(fill, border, new Rect(x, y, w, h), m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + pad, y + (h - ft.Height) * 0.5));
            return x + w;
        }

        private static double DrawActionButton(
            DrawingContext dc,
            FrameworkElement scope,
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowCardActionButtonModel btn,
            double x,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface boldFace,
            double ppd,
            string target,
            IList<TicketFlowCardHitTarget> hitTargets,
            double maxRight)
        {
            double pad = Math.Max(6.0, m.Gap);
            string fillRole;
            string inkRole;
            string borderRole;
            if (!btn.Enabled)
            {
                fillRole = "SurfaceRaised";
                inkRole = "TextMuted";
                borderRole = "Hairline";
            }
            else if (btn.IsPrimary)
            {
                fillRole = "SelectionFill";
                inkRole = "SelectionInk";
                borderRole = "Accent";
            }
            else if (btn.IsDestructive)
            {
                fillRole = "DangerTint";
                inkRole = "DangerInk";
                borderRole = "DangerFrame";
            }
            else
            {
                fillRole = "Control";
                inkRole = "TextPrimary";
                borderRole = "Border";
            }

            var ft = new FormattedText(btn.Label, host.UiCulture, FlowDirection.LeftToRight, boldFace, Math.Max(9.5, m.SmallTextSize), resolver.ResolveBrush(scope, inkRole), ppd);
            double w = ft.Width + pad * 2.0;
            if (x + w > maxRight)
            {
                return 0.0;
            }

            var rect = new Rect(x, y, w, h);
            Brush? fill = resolver.ResolveBrush(scope, fillRole);
            Pen? border = resolver.CreatePen(scope, borderRole, Math.Max(0.75, m.BorderThickness));
            dc.DrawRoundedRectangle(fill, border, rect, m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + pad, y + (h - ft.Height) * 0.5));
            hitTargets.Add(new TicketFlowCardHitTarget(rect, btn.Enabled ? btn.ActionId : string.Empty, btn.ToolTip, target));
            return w;
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 760.0 : Math.Max(220.0, availableSize.Width);
            double height = _viewModel != null ? EstimateCardHeight(_viewModel, m, width < 480.0) : 96.0;
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            _hitTargets.Clear();
            if (_viewModel == null || ActualWidth <= 20 || ActualHeight <= 20)
            {
                return;
            }
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            RenderCard(
                dc,
                this,
                _host,
                _resolver,
                _viewModel,
                new Rect(0, 0, ActualWidth, ActualHeight),
                m,
                ppd,
                compactColumnMode: ActualWidth < 480.0,
                _hitTargets);
        }

        private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (_viewModel == null) return;
            Point pt = e.GetPosition(this);
            for (int i = _hitTargets.Count - 1; i >= 0; i--)
            {
                TicketFlowCardHitTarget hit = _hitTargets[i];
                if (!hit.Bounds.Contains(pt)) continue;
                if (hit.ActionId == TicketFlowCardActionIds.OpenObservatory)
                {
                    OpenObservatoryRequested?.Invoke(this, _viewModel.Item);
                    e.Handled = true;
                    return;
                }
                if (hit.ActionId != TicketFlowCardActionIds.Select && hit.ActionId != TicketFlowCardActionIds.StepperTimestamp && hit.ActionId.Length > 0)
                {
                    ActionRequested?.Invoke(this, hit.ActionId);
                    e.Handled = true;
                    return;
                }
                break;
            }

            if (e.ClickCount == 2)
            {
                OpenWorkbenchRequested?.Invoke(this, _viewModel.Item);
                e.Handled = true;
            }
        }

        private void OnMouseMove(object sender, MouseEventArgs e)
        {
            if (_viewModel == null) return;
            Point pt = e.GetPosition(this);
            for (int i = _hitTargets.Count - 1; i >= 0; i--)
            {
                TicketFlowCardHitTarget hit = _hitTargets[i];
                if (hit.Bounds.Contains(pt) && hit.ToolTip.Length > 0)
                {
                    ToolTip = hit.ToolTip;
                    return;
                }
            }
            ToolTip = _viewModel.Stepper.TimestampTooltip;
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            if (Dispatcher.CheckAccess())
            {
                InvalidateMeasure();
                InvalidateVisual();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(new Action(() =>
                {
                    InvalidateMeasure();
                    InvalidateVisual();
                }));
            }
        }
    }
#endif
}
