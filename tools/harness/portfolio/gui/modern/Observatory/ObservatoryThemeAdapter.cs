#nullable enable
// CANONR-1012 (child 3/5 of CANONR-0936): maps observatory states to Sza.UiKit palette ROLE names plus a text badge.
// Pure .NET - it carries role identifiers only (never a color value), so Light, Dark and High Contrast switches
// flow through ThemeResources unchanged. Every state also has a text badge, so color is never the only signal.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Observatory
{
    /// <summary>Palette roles for one visual state: fill, ink (text on that fill) and border.</summary>
    public sealed class ObservatoryTone
    {
        public ObservatoryTone(string fillRole, string inkRole, string borderRole, string badge)
        {
            FillRole = fillRole;
            InkRole = inkRole;
            BorderRole = borderRole;
            Badge = badge;
        }

        public string FillRole { get; }
        public string InkRole { get; }
        public string BorderRole { get; }
        /// <summary>Text badge such as [QUIET]; empty when the state needs none.</summary>
        public string Badge { get; }
    }

    public static class ObservatoryThemeAdapter
    {
        public const string BadgeLive = "[LIVE]";
        public const string BadgeHeartbeat = "[HEARTBEAT]";
        public const string BadgeQuiet = "[QUIET]";
        public const string BadgeThrash = "[THRASH]";
        public const string BadgeError = "[ERR]";
        public const string BadgeNote = "[NOTE]";
        public const string BadgeEdit = "[EDIT]";
        public const string BadgeCommand = "[CMD]";
        public const string BadgeTest = "[TEST]";
        public const string BadgeRead = "[READ]";
        public const string BadgeStage = "[STAGE]";

        /// <summary>Card chrome: Normal keeps the neutral raised surface, amber and red shift border and header.</summary>
        public static ObservatoryTone ForAlert(ObservatoryAlertLevel level)
        {
            switch (level)
            {
                case ObservatoryAlertLevel.QuietWarning:
                    return new ObservatoryTone("WarningTint", "WarningInk", "Warning", BadgeQuiet);
                case ObservatoryAlertLevel.ThrashDanger:
                    return new ObservatoryTone("DangerTint", "DangerInk", "DangerFrame", BadgeThrash);
                default:
                    return new ObservatoryTone("SurfaceRaised", "TextPrimary", "Border", "");
            }
        }

        /// <summary>Stream mode pill: a live transcript is info-toned, a heartbeat-only provider is muted.</summary>
        public static ObservatoryTone ForStream(WorkerStreamMode mode)
        {
            return mode == WorkerStreamMode.HeartbeatOnly
                ? new ObservatoryTone("Band", "TextMuted", "Hairline", BadgeHeartbeat)
                : new ObservatoryTone("InfoTint", "InfoInk", "Hairline", BadgeLive);
        }

        public static ObservatoryTone ForActivity(WorkerActivityKind kind, bool isError)
        {
            string badge = ActivityBadge(kind, isError);
            if (isError || kind == WorkerActivityKind.ToolError)
            {
                return new ObservatoryTone("DangerTint", "DangerInk", "DangerFrame", badge);
            }
            switch (kind)
            {
                case WorkerActivityKind.FileEdit:
                case WorkerActivityKind.CommandRun:
                case WorkerActivityKind.StageChange:
                    return new ObservatoryTone("SurfaceRaised", "InfoInk", "Hairline", badge);
                case WorkerActivityKind.TestOutcome:
                    return new ObservatoryTone("SurfaceRaised", "SuccessInk", "Hairline", badge);
                case WorkerActivityKind.FileRead:
                case WorkerActivityKind.Heartbeat:
                    return new ObservatoryTone("SurfaceRaised", "TextMuted", "Hairline", badge);
                default:
                    return new ObservatoryTone("SurfaceRaised", "TextPrimary", "Hairline", badge);
            }
        }

        public static string ActivityBadge(WorkerActivityKind kind, bool isError)
        {
            if (isError || kind == WorkerActivityKind.ToolError) return BadgeError;
            switch (kind)
            {
                case WorkerActivityKind.AgentNote: return BadgeNote;
                case WorkerActivityKind.FileRead: return BadgeRead;
                case WorkerActivityKind.FileEdit: return BadgeEdit;
                case WorkerActivityKind.CommandRun: return BadgeCommand;
                case WorkerActivityKind.TestOutcome: return BadgeTest;
                case WorkerActivityKind.Heartbeat: return BadgeHeartbeat;
                case WorkerActivityKind.StageChange: return BadgeStage;
                default: return BadgeNote;
            }
        }

        /// <summary>Every palette role this adapter can return, so a test can check them against the UiKit role list.</summary>
        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (ObservatoryAlertLevel level in Enum.GetValues(typeof(ObservatoryAlertLevel))) AddTone(roles, ForAlert(level));
            foreach (WorkerStreamMode mode in Enum.GetValues(typeof(WorkerStreamMode))) AddTone(roles, ForStream(mode));
            foreach (WorkerActivityKind kind in Enum.GetValues(typeof(WorkerActivityKind)))
            {
                AddTone(roles, ForActivity(kind, false));
                AddTone(roles, ForActivity(kind, true));
            }
            return roles;
        }

        private static void AddTone(HashSet<string> roles, ObservatoryTone tone)
        {
            roles.Add(tone.FillRole);
            roles.Add(tone.InkRole);
            roles.Add(tone.BorderRole);
        }
    }
}
