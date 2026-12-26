#nullable enable
using System;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Result of mapping a raw ledger status and operational flags onto the 6-step flow track.
    /// </summary>
    public sealed class TicketFlowStageMapping
    {
        public TicketFlowStage PrimaryStage { get; init; }
        public int StageStepIndex { get; init; }
        public TicketFlowOverlayState OverlayState { get; init; }
        public string OverlayBadgeText { get; init; } = string.Empty;
        public string StageLabel { get; init; } = string.Empty;
    }

    /// <summary>
    /// Maps raw catalog statuses and operational states to <see cref="TicketFlowStage"/> and
    /// <see cref="TicketFlowOverlayState"/> values with non-color text badges.
    /// </summary>
    public static class TicketFlowStageMapper
    {
        public static readonly TicketFlowStage[] AllStages =
        {
            TicketFlowStage.Draft,
            TicketFlowStage.Approved,
            TicketFlowStage.Tactical,
            TicketFlowStage.InProgress,
            TicketFlowStage.Implemented,
            TicketFlowStage.Verified
        };

        public static bool TryParsePrimaryStage(string? rawStatus, out TicketFlowStage stage)
        {
            string norm = (rawStatus ?? string.Empty).Trim();
            if (string.Equals(norm, "Draft", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Draft;
                return true;
            }
            if (string.Equals(norm, "Approved", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Approved;
                return true;
            }
            if (string.Equals(norm, "Tactical", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Tactical;
                return true;
            }
            if (string.Equals(norm, "In Progress", StringComparison.OrdinalIgnoreCase)
                || string.Equals(norm, "InProgress", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.InProgress;
                return true;
            }
            if (string.Equals(norm, "Implemented", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Implemented;
                return true;
            }
            if (string.Equals(norm, "Verified", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Verified;
                return true;
            }

            stage = TicketFlowStage.Draft;
            return false;
        }

        public static TicketFlowStageMapping Map(
            string? rawStatus,
            bool isHeld = false,
            bool isIdleStalled = false,
            bool isQuarantined = false,
            string? priorPrimaryStatus = null)
        {
            string norm = (rawStatus ?? string.Empty).Trim();
            TicketFlowStage stage;
            TicketFlowOverlayState statusOverlay = TicketFlowOverlayState.None;

            if (TryParsePrimaryStage(norm, out TicketFlowStage direct))
            {
                stage = direct;
            }
            else if (string.Equals(norm, "Partial", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.InProgress;
                statusOverlay = TicketFlowOverlayState.Partial;
            }
            else if (string.Equals(norm, "Broken", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.InProgress;
                statusOverlay = TicketFlowOverlayState.Broken;
            }
            else if (string.Equals(norm, "BlockNeedUserTest", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Implemented;
                statusOverlay = TicketFlowOverlayState.BlockNeedUserTest;
            }
            else if (string.Equals(norm, "BlockQuestions", StringComparison.OrdinalIgnoreCase))
            {
                stage = TryParsePrimaryStage(priorPrimaryStatus, out TicketFlowStage prev)
                    ? prev
                    : TicketFlowStage.Draft;
                statusOverlay = TicketFlowOverlayState.BlockQuestions;
            }
            else if (string.Equals(norm, "BlockByOtherTask", StringComparison.OrdinalIgnoreCase))
            {
                stage = TryParsePrimaryStage(priorPrimaryStatus, out TicketFlowStage prev)
                    ? prev
                    : TicketFlowStage.Draft;
                statusOverlay = TicketFlowOverlayState.BlockByOtherTask;
            }
            else if (string.Equals(norm, "BlockExternal", StringComparison.OrdinalIgnoreCase))
            {
                stage = TryParsePrimaryStage(priorPrimaryStatus, out TicketFlowStage prev)
                    ? prev
                    : TicketFlowStage.Draft;
                statusOverlay = TicketFlowOverlayState.BlockExternal;
            }
            else if (string.Equals(norm, "Archived", StringComparison.OrdinalIgnoreCase))
            {
                stage = TicketFlowStage.Verified;
            }
            else
            {
                stage = TicketFlowStage.Draft;
            }

            TicketFlowOverlayState overlay;
            if (isQuarantined)
            {
                overlay = TicketFlowOverlayState.Quarantined;
            }
            else if (isIdleStalled)
            {
                overlay = TicketFlowOverlayState.IdleStalled;
            }
            else if (statusOverlay != TicketFlowOverlayState.None)
            {
                overlay = statusOverlay;
            }
            else if (isHeld)
            {
                overlay = TicketFlowOverlayState.Held;
            }
            else
            {
                overlay = TicketFlowOverlayState.None;
            }

            return new TicketFlowStageMapping
            {
                PrimaryStage = stage,
                StageStepIndex = (int)stage,
                OverlayState = overlay,
                OverlayBadgeText = GetOverlayBadgeText(overlay),
                StageLabel = GetStageLabel(stage)
            };
        }

        public static string GetStageLabel(TicketFlowStage stage)
        {
            return stage switch
            {
                TicketFlowStage.Draft => "Draft",
                TicketFlowStage.Approved => "Approved",
                TicketFlowStage.Tactical => "Tactical",
                TicketFlowStage.InProgress => "In Progress",
                TicketFlowStage.Implemented => "Implemented",
                TicketFlowStage.Verified => "Verified",
                _ => "Draft"
            };
        }

        public static string GetOverlayBadgeText(TicketFlowOverlayState overlay)
        {
            return overlay switch
            {
                TicketFlowOverlayState.None => string.Empty,
                TicketFlowOverlayState.Partial => "[PARTIAL]",
                TicketFlowOverlayState.Broken => "[BROKEN]",
                TicketFlowOverlayState.BlockQuestions => "[BLOCKED]",
                TicketFlowOverlayState.BlockByOtherTask => "[BLOCKED]",
                TicketFlowOverlayState.BlockExternal => "[BLOCKED]",
                TicketFlowOverlayState.BlockNeedUserTest => "[TEST]",
                TicketFlowOverlayState.Held => "[HELD]",
                TicketFlowOverlayState.IdleStalled => "[STALLED]",
                TicketFlowOverlayState.Quarantined => "[QUAR]",
                _ => string.Empty
            };
        }

        public static bool IsRecentReadyStatus(string? rawStatus)
        {
            string norm = (rawStatus ?? string.Empty).Trim();
            return string.Equals(norm, "Implemented", StringComparison.OrdinalIgnoreCase)
                || string.Equals(norm, "Verified", StringComparison.OrdinalIgnoreCase)
                || string.Equals(norm, "BlockNeedUserTest", StringComparison.OrdinalIgnoreCase);
        }

        public static bool IsArchivedStatus(string? rawStatus)
        {
            return string.Equals((rawStatus ?? string.Empty).Trim(), "Archived", StringComparison.OrdinalIgnoreCase);
        }

        public static bool IsBlockedOrHeld(TicketFlowOverlayState overlay, bool isHeld)
        {
            return isHeld || overlay switch
            {
                TicketFlowOverlayState.Held => true,
                TicketFlowOverlayState.BlockQuestions => true,
                TicketFlowOverlayState.BlockByOtherTask => true,
                TicketFlowOverlayState.BlockExternal => true,
                TicketFlowOverlayState.IdleStalled => true,
                TicketFlowOverlayState.Quarantined => true,
                _ => false
            };
        }
    }
}
