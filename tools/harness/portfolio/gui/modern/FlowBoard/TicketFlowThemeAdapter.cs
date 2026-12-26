#nullable enable
// CANONR-1149 (child 4/5 of CANONR-1140): maps Ticket Flow Board stages, overlays, active robots,
// queue order cues, counters, filter chips, and card chrome exclusively to Sza.UiKit 0.19.1
// semantic theme role names plus non-color text badges and existing monochrome glyph IDs.
// Pure .NET: zero WPF, zero color construction, zero hex literals, zero network calls, zero writes.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>Semantic severity category for a Ticket Flow Board tone.</summary>
    public enum TicketFlowToneKind
    {
        Neutral = 0,
        Info = 1,
        Ok = 2,
        Warning = 3,
        Danger = 4,
        Accent = 5
    }

    /// <summary>Semantic Sza.UiKit palette role bundle paired with non-color badge, glyph, and label.</summary>
    public sealed class TicketFlowTone
    {
        public TicketFlowTone(
            TicketFlowToneKind kind,
            string fillRole,
            string inkRole,
            string borderRole,
            string badge,
            string glyphId = "",
            string accessibleLabel = "")
        {
            Kind = kind;
            FillRole = fillRole ?? string.Empty;
            InkRole = inkRole ?? string.Empty;
            BorderRole = borderRole ?? string.Empty;
            Badge = badge ?? string.Empty;
            GlyphId = glyphId ?? string.Empty;
            AccessibleLabel = accessibleLabel ?? string.Empty;
        }

        public TicketFlowToneKind Kind { get; }
        public string FillRole { get; }
        public string InkRole { get; }
        public string BorderRole { get; }
        public string Badge { get; }
        public string GlyphId { get; }
        public string AccessibleLabel { get; }

        /// <summary>Composes the non-color badge with an optional caption.</summary>
        public string Compose(string? caption)
        {
            string text = (caption ?? string.Empty).Trim();
            if (Badge.Length == 0)
            {
                return text;
            }
            return text.Length == 0 ? Badge : string.Concat(Badge, " ", text);
        }
    }

    /// <summary>
    /// Central semantic token adapter for the Ticket Flow Board. Every role pair is verified
    /// for WCAG AA (&gt;= 4.5:1) contrast across Light, Dark, and HighContrast themes in Sza.UiKit 0.19.1.
    /// </summary>
    public static class TicketFlowThemeAdapter
    {
        // Existing monochrome glyph IDs declared in Host/PqKitGlyphs.cs.
        public const string GlyphOk = "status.ok";
        public const string GlyphInfo = "status.info";
        public const string GlyphWarning = "status.warning";
        public const string GlyphError = "status.error";
        public const string GlyphLocked = "status.locked";
        public const string GlyphRobot = "pq.workers";
        public const string GlyphWorkspace = "pq.workspace";
        public const string GlyphPin = "action.pin";
        public const string GlyphHold = "action.hold";
        public const string GlyphRelease = "action.release";
        public const string GlyphPlay = "action.play";
        public const string GlyphStop = "action.stop";
        public const string GlyphUp = "action.up";
        public const string GlyphDown = "action.down";
        public const string GlyphRefresh = "action.refresh";
        public const string GlyphOpen = "action.open";
        public const string GlyphDelete = "action.delete";
        public const string GlyphClear = "action.clear";
        public const string GlyphViewSplit = "action.view-split";
        public const string GlyphColumns = "action.columns";

        // Non-color stage badges.
        public const string BadgeDraft = "[DRAFT]";
        public const string BadgeApproved = "[APPR]";
        public const string BadgeTactical = "[PLAN]";
        public const string BadgeInProgress = "[WORK]";
        public const string BadgeImplemented = "[IMPL]";
        public const string BadgeVerified = "[DONE]";

        // Non-color overlay badges aligned with TicketFlowStageMapper.
        public const string BadgePartial = "[PARTIAL]";
        public const string BadgeBroken = "[BROKEN]";
        public const string BadgeBlocked = "[BLOCKED]";
        public const string BadgeTest = "[TEST]";
        public const string BadgeHeld = "[HELD]";
        public const string BadgeStalled = "[STALLED]";
        public const string BadgeQuarantined = "[QUAR]";

        // Non-color robot, queue, and banner badges.
        public const string BadgeRobot = "[ROBOT]";
        public const string BadgeQuiet = "[QUIET]";
        public const string BadgeStopping = "[STOPPING]";
        public const string BadgePin = "[PIN]";
        public const string BadgeReady24h = "[READY 24H]";
        public const string BadgeOrderRank = "[RANK]";
        public const string BadgeOrderList = "[LIST]";
        public const string BadgePaused = "[PAUSED]";
        public const string BadgeStop = "[STOP]";
        public const string BadgeNotice = "[NOTICE]";

        public static string GetStageBadge(TicketFlowStage stage)
        {
            return stage switch
            {
                TicketFlowStage.Draft => BadgeDraft,
                TicketFlowStage.Approved => BadgeApproved,
                TicketFlowStage.Tactical => BadgeTactical,
                TicketFlowStage.InProgress => BadgeInProgress,
                TicketFlowStage.Implemented => BadgeImplemented,
                TicketFlowStage.Verified => BadgeVerified,
                _ => BadgeDraft
            };
        }

        public static string GetStageShortLabel(TicketFlowStage stage)
        {
            return stage switch
            {
                TicketFlowStage.Draft => "Draft",
                TicketFlowStage.Approved => "Appr",
                TicketFlowStage.Tactical => "Plan",
                TicketFlowStage.InProgress => "Work",
                TicketFlowStage.Implemented => "Impl",
                TicketFlowStage.Verified => "Done",
                _ => "Draft"
            };
        }

        public static TicketFlowTone ForStage(TicketFlowStage stage, bool isActive, bool isCompleted)
        {
            string badge = GetStageBadge(stage);
            string label = TicketFlowStageMapper.GetStageLabel(stage);

            if (isActive)
            {
                return stage switch
                {
                    TicketFlowStage.Implemented or TicketFlowStage.Verified =>
                        new TicketFlowTone(TicketFlowToneKind.Ok, "SuccessTint", "SuccessInk", "Success", badge, GlyphOk, label + " (current)"),
                    TicketFlowStage.InProgress =>
                        new TicketFlowTone(TicketFlowToneKind.Accent, "SelectionFill", "SelectionInk", "Accent", badge, GlyphRobot, label + " (current)"),
                    _ =>
                        new TicketFlowTone(TicketFlowToneKind.Info, "InfoTint", "InfoInk", "Info", badge, GlyphInfo, label + " (current)")
                };
            }

            if (isCompleted)
            {
                return new TicketFlowTone(TicketFlowToneKind.Ok, "SuccessTint", "SuccessInk", "Success", badge, GlyphOk, label + " (done)");
            }

            return new TicketFlowTone(TicketFlowToneKind.Neutral, "SurfaceRaised", "TextMuted", "Hairline", badge, string.Empty, label + " (pending)");
        }

        public static TicketFlowTone ForOverlay(TicketFlowOverlayState overlay)
        {
            return overlay switch
            {
                TicketFlowOverlayState.Partial =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgePartial, GlyphWarning, "Partial"),
                TicketFlowOverlayState.Broken =>
                    new TicketFlowTone(TicketFlowToneKind.Danger, "DangerTint", "DangerInk", "DangerFrame", BadgeBroken, GlyphError, "Broken"),
                TicketFlowOverlayState.BlockQuestions =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeBlocked, GlyphLocked, "Blocked on questions"),
                TicketFlowOverlayState.BlockByOtherTask =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeBlocked, GlyphLocked, "Blocked by another ticket"),
                TicketFlowOverlayState.BlockExternal =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeBlocked, GlyphLocked, "Blocked externally"),
                TicketFlowOverlayState.BlockNeedUserTest =>
                    new TicketFlowTone(TicketFlowToneKind.Info, "InfoTint", "InfoInk", "Info", BadgeTest, GlyphInfo, "Needs manual test"),
                TicketFlowOverlayState.Held =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeHeld, GlyphHold, "Held"),
                TicketFlowOverlayState.IdleStalled =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeStalled, GlyphWarning, "Idle stalled"),
                TicketFlowOverlayState.Quarantined =>
                    new TicketFlowTone(TicketFlowToneKind.Danger, "DangerTint", "DangerInk", "DangerFrame", BadgeQuarantined, GlyphError, "Quarantined"),
                _ =>
                    new TicketFlowTone(TicketFlowToneKind.Neutral, "SurfaceRaised", "TextPrimary", "Border", string.Empty, string.Empty, "On track")
            };
        }

        public static TicketFlowTone ForActiveRobot(TicketFlowActiveRobotInfo? robot)
        {
            if (robot == null)
            {
                return new TicketFlowTone(TicketFlowToneKind.Neutral, "SurfaceRaised", "TextMuted", "Hairline", string.Empty, string.Empty, "No active robot");
            }
            if (robot.IsStopping)
            {
                return new TicketFlowTone(TicketFlowToneKind.Danger, "DangerTint", "DangerInk", "DangerFrame", BadgeStopping, GlyphStop, "Robot stopping");
            }
            if (robot.IsQuiet)
            {
                return new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeQuiet, GlyphWarning, "Robot quiet");
            }
            return new TicketFlowTone(TicketFlowToneKind.Accent, "SelectionFill", "SelectionInk", "Accent", BadgeRobot, GlyphRobot, "Robot active");
        }

        public static TicketFlowTone ForPinnedBadge()
        {
            return new TicketFlowTone(TicketFlowToneKind.Info, "InfoTint", "InfoInk", "Info", BadgePin, GlyphPin, "Pinned");
        }

        public static TicketFlowTone ForRecentReadyBadge()
        {
            return new TicketFlowTone(TicketFlowToneKind.Ok, "SuccessTint", "SuccessInk", "Success", BadgeReady24h, GlyphOk, "Ready in last 24h");
        }

        public static TicketFlowTone ForOrderCue(string? queueOrder)
        {
            if (string.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase))
            {
                return new TicketFlowTone(TicketFlowToneKind.Info, "InfoTint", "InfoInk", "Info", BadgeOrderList, GlyphInfo, "List queue order");
            }
            return new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeOrderRank, GlyphWarning, "Rank queue order");
        }

        public static TicketFlowTone ForReorderNotice()
        {
            return new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgeNotice, GlyphWarning, "Queue order notice");
        }

        public static TicketFlowTone ForFilterChip(bool isActive)
        {
            return isActive
                ? new TicketFlowTone(TicketFlowToneKind.Accent, "SelectionFill", "SelectionInk", "Accent", string.Empty, string.Empty, "Active filter")
                : new TicketFlowTone(TicketFlowToneKind.Neutral, "Control", "TextPrimary", "Border", string.Empty, string.Empty, "Filter");
        }

        public static TicketFlowTone ForSelectedPill()
        {
            return new TicketFlowTone(TicketFlowToneKind.Accent, "SelectionFill", "SelectionInk", "Accent", string.Empty, string.Empty, "Selected");
        }

        public static TicketFlowTone ForCardChrome(
            bool isSelected,
            TicketFlowActiveRobotInfo? robot,
            TicketFlowOverlayState overlay)
        {
            // Keep TextPrimary on SurfaceRaised so body copy stays WCAG AA >= 4.5:1 across Light, Dark, and HighContrast;
            // signal selection, live robot activity, and off-track overlays via border role and explicit text badges.
            if (isSelected)
            {
                return new TicketFlowTone(TicketFlowToneKind.Accent, "SurfaceRaised", "TextPrimary", "Accent", string.Empty, string.Empty, "Selected ticket");
            }
            if (robot != null)
            {
                if (robot.IsStopping)
                {
                    return new TicketFlowTone(TicketFlowToneKind.Danger, "SurfaceRaised", "TextPrimary", "DangerFrame", BadgeStopping, GlyphStop, "Robot stopping");
                }
                if (robot.IsQuiet)
                {
                    return new TicketFlowTone(TicketFlowToneKind.Warning, "SurfaceRaised", "TextPrimary", "Warning", BadgeQuiet, GlyphWarning, "Robot quiet");
                }
                return new TicketFlowTone(TicketFlowToneKind.Accent, "SurfaceRaised", "TextPrimary", "Accent", BadgeRobot, GlyphRobot, "Robot active");
            }
            if (overlay == TicketFlowOverlayState.Broken || overlay == TicketFlowOverlayState.Quarantined)
            {
                return new TicketFlowTone(TicketFlowToneKind.Danger, "SurfaceRaised", "TextPrimary", "DangerFrame", ForOverlay(overlay).Badge, GlyphError, ForOverlay(overlay).AccessibleLabel);
            }
            if (overlay == TicketFlowOverlayState.Held
                || overlay == TicketFlowOverlayState.IdleStalled
                || overlay == TicketFlowOverlayState.Partial
                || overlay == TicketFlowOverlayState.BlockQuestions
                || overlay == TicketFlowOverlayState.BlockByOtherTask
                || overlay == TicketFlowOverlayState.BlockExternal)
            {
                return new TicketFlowTone(TicketFlowToneKind.Warning, "SurfaceRaised", "TextPrimary", "Warning", ForOverlay(overlay).Badge, GlyphWarning, ForOverlay(overlay).AccessibleLabel);
            }
            if (overlay == TicketFlowOverlayState.BlockNeedUserTest)
            {
                return new TicketFlowTone(TicketFlowToneKind.Info, "SurfaceRaised", "TextPrimary", "Info", BadgeTest, GlyphInfo, "Needs manual test");
            }
            return new TicketFlowTone(TicketFlowToneKind.Neutral, "SurfaceRaised", "TextPrimary", "Border", string.Empty, string.Empty, "Ticket card");
        }

        public static TicketFlowTone ForCounter(string? counterKey, int count)
        {
            string key = (counterKey ?? string.Empty).Trim().ToLowerInvariant();
            if (count <= 0)
            {
                return new TicketFlowTone(TicketFlowToneKind.Neutral, "Band", "TextPrimary", "Border", string.Empty, string.Empty, key);
            }
            return key switch
            {
                "robots" or "active-robots" =>
                    new TicketFlowTone(TicketFlowToneKind.Accent, "SelectionFill", "SelectionInk", "Accent", BadgeRobot, GlyphRobot, "Active robots"),
                "ready" or "ready-24h" =>
                    new TicketFlowTone(TicketFlowToneKind.Ok, "SuccessTint", "SuccessInk", "Success", string.Empty, GlyphOk, "Ready in last 24h"),
                "blocked" or "blocked-or-held" =>
                    new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", string.Empty, GlyphWarning, "Blocked or held"),
                _ =>
                    new TicketFlowTone(TicketFlowToneKind.Info, "InfoTint", "InfoInk", "Info", string.Empty, GlyphInfo, "Queued")
            };
        }

        public static TicketFlowTone ForPauseStopBanner(bool isPaused, bool globalStopPresent)
        {
            if (globalStopPresent)
            {
                return new TicketFlowTone(TicketFlowToneKind.Danger, "DangerTint", "DangerInk", "DangerFrame", BadgeStop, GlyphStop, "Global stop active");
            }
            if (isPaused)
            {
                return new TicketFlowTone(TicketFlowToneKind.Warning, "WarningTint", "WarningInk", "Warning", BadgePaused, GlyphHold, "Portfolio paused");
            }
            return new TicketFlowTone(TicketFlowToneKind.Neutral, "Band", "TextPrimary", "Border", string.Empty, string.Empty, "Running");
        }

        public static string FormatTimestampSourceLabel(string? source)
        {
            string norm = (source ?? string.Empty).Trim().ToLowerInvariant();
            return norm switch
            {
                TicketFlowTimestampSources.LedgerWatch => "ledger-watch (live snapshot entry)",
                TicketFlowTimestampSources.Events => "events (ticket.transition log)",
                TicketFlowTimestampSources.Runs => "runs (advancing pass record)",
                TicketFlowTimestampSources.CatalogUpdated => "catalog-updated (catalog updated field)",
                TicketFlowTimestampSources.CatalogCreated => "catalog-created (draft created field)",
                _ => "unknown"
            };
        }

        /// <summary>Returns every semantic tone this adapter can emit for WCAG AA verification.</summary>
        public static IReadOnlyList<TicketFlowTone> AllTones()
        {
            var list = new List<TicketFlowTone>();
            foreach (TicketFlowStage stage in Enum.GetValues(typeof(TicketFlowStage)))
            {
                list.Add(ForStage(stage, isActive: false, isCompleted: false));
                list.Add(ForStage(stage, isActive: false, isCompleted: true));
                list.Add(ForStage(stage, isActive: true, isCompleted: false));
            }
            foreach (TicketFlowOverlayState overlay in Enum.GetValues(typeof(TicketFlowOverlayState)))
            {
                list.Add(ForOverlay(overlay));
                list.Add(ForCardChrome(false, null, overlay));
            }

            var activeRobot = new TicketFlowActiveRobotInfo { Slot = 1, Agent = "claude", Model = "sonnet", IsAlive = true };
            var quietRobot = new TicketFlowActiveRobotInfo { Slot = 2, Agent = "codex", Model = "terra", IsAlive = true, IsQuiet = true };
            var stoppingRobot = new TicketFlowActiveRobotInfo { Slot = 3, Agent = "gemini", Model = "neon", IsAlive = true, PendingStopLevel = "halt" };

            list.Add(ForActiveRobot(null));
            list.Add(ForActiveRobot(activeRobot));
            list.Add(ForActiveRobot(quietRobot));
            list.Add(ForActiveRobot(stoppingRobot));
            list.Add(ForCardChrome(true, null, TicketFlowOverlayState.None));
            list.Add(ForCardChrome(false, activeRobot, TicketFlowOverlayState.None));
            list.Add(ForCardChrome(false, quietRobot, TicketFlowOverlayState.None));
            list.Add(ForCardChrome(false, stoppingRobot, TicketFlowOverlayState.None));

            list.Add(ForPinnedBadge());
            list.Add(ForRecentReadyBadge());
            list.Add(ForOrderCue("rank"));
            list.Add(ForOrderCue("list"));
            list.Add(ForReorderNotice());
            list.Add(ForFilterChip(false));
            list.Add(ForFilterChip(true));
            list.Add(ForSelectedPill());
            list.Add(ForCounter("queued", 0));
            list.Add(ForCounter("queued", 3));
            list.Add(ForCounter("robots", 2));
            list.Add(ForCounter("ready", 4));
            list.Add(ForCounter("blocked", 1));
            list.Add(ForPauseStopBanner(false, false));
            list.Add(ForPauseStopBanner(true, false));
            list.Add(ForPauseStopBanner(false, true));
            return list;
        }

        /// <summary>Returns every monochrome glyph ID referenced by this adapter.</summary>
        public static IReadOnlyCollection<string> AllGlyphsUsed()
        {
            var glyphs = new HashSet<string>(StringComparer.Ordinal)
            {
                GlyphOk,
                GlyphInfo,
                GlyphWarning,
                GlyphError,
                GlyphLocked,
                GlyphRobot,
                GlyphWorkspace,
                GlyphPin,
                GlyphHold,
                GlyphRelease,
                GlyphPlay,
                GlyphStop,
                GlyphUp,
                GlyphDown,
                GlyphRefresh,
                GlyphOpen,
                GlyphDelete,
                GlyphClear,
                GlyphViewSplit,
                GlyphColumns
            };
            foreach (TicketFlowTone tone in AllTones())
            {
                if (!string.IsNullOrWhiteSpace(tone.GlyphId))
                {
                    glyphs.Add(tone.GlyphId);
                }
            }
            return glyphs;
        }
    }
}
