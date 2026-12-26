#nullable enable
// CANONR-1086 (child 4/5 of CANONR-0938): maps release channel states, backlog, window freeze and
// staging verdicts exclusively to Sza.UiKit 0.19.1 semantic theme role names plus non-color badges.
// Pure .NET: zero WPF, zero color construction, zero hex literals.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PQShell.Modern.Releases
{
    /// <summary>Severity of a tone, mapped to the kit tone by the interface half.</summary>
    public enum ReleaseToneKind
    {
        Neutral,
        Ok,
        Info,
        Warning,
        Danger,
    }

    /// <summary>Semantic palette roles paired with a non-color badge and an accessible label.</summary>
    public sealed class ReleaseTone
    {
        public ReleaseTone(ReleaseToneKind kind, string fillRole, string inkRole, string borderRole, string badge, string label)
        {
            Kind = kind;
            FillRole = fillRole;
            InkRole = inkRole;
            BorderRole = borderRole;
            Badge = badge;
            Label = label;
        }

        public ReleaseToneKind Kind { get; }
        public string FillRole { get; }
        public string InkRole { get; }
        public string BorderRole { get; }
        public string Badge { get; }
        public string Label { get; }

        /// <summary>Badge followed by a caption; either part may be empty.</summary>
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

    public static class ReleaseCenterThemeAdapter
    {
        public const string BadgeLive = "[LIVE]";
        public const string BadgeWait = "[WAIT]";
        public const string BadgeSuperseded = "[SUP]";
        public const string BadgeOff = "[OFF]";
        public const string BadgeError = "[ERR]";
        public const string BadgeNone = "[NONE]";
        public const string BadgeOverdue = "[OVERDUE]";
        public const string BadgeFreeze = "[FREEZE]";
        public const string BadgePass = "[PASS]";
        public const string BadgeFail = "[FAIL]";
        public const string BadgeManual = "[MANUAL]";

        public static IReadOnlyList<string> AllBadges { get; } = new[]
        {
            BadgeLive, BadgeWait, BadgeSuperseded, BadgeOff, BadgeError, BadgeNone,
            BadgeOverdue, BadgeFreeze, BadgePass, BadgeFail, BadgeManual,
        };

        private static ReleaseTone Ok(string badge, string label) =>
            new ReleaseTone(ReleaseToneKind.Ok, "SuccessTint", "SuccessInk", "Success", badge, label);

        private static ReleaseTone Info(string badge, string label) =>
            new ReleaseTone(ReleaseToneKind.Info, "InfoTint", "InfoInk", "Info", badge, label);

        private static ReleaseTone Warning(string badge, string label) =>
            new ReleaseTone(ReleaseToneKind.Warning, "WarningTint", "WarningInk", "Warning", badge, label);

        private static ReleaseTone Danger(string badge, string label) =>
            new ReleaseTone(ReleaseToneKind.Danger, "DangerTint", "DangerInk", "DangerFrame", badge, label);

        private static ReleaseTone Muted(string badge, string label) =>
            new ReleaseTone(ReleaseToneKind.Neutral, "Band", "TextPrimary", "Border", badge, label);

        public static ReleaseTone Plain { get; } = Muted(string.Empty, string.Empty);

        public static ReleaseTone ForChannelState(ReleaseChannelState state)
        {
            return state switch
            {
                ReleaseChannelState.Live => Ok(BadgeLive, "live"),
                ReleaseChannelState.InReview => Info(BadgeWait, "in review"),
                ReleaseChannelState.Superseded => Muted(BadgeSuperseded, "superseded"),
                ReleaseChannelState.Withdrawn => Muted(BadgeOff, "withdrawn"),
                ReleaseChannelState.Blocked => Danger(BadgeError, "blocked"),
                ReleaseChannelState.Error => Danger(BadgeError, "error"),
                ReleaseChannelState.Unverified => Muted(BadgeNone, "unverified"),
                _ => Muted(BadgeNone, "nothing released"),
            };
        }

        public static ReleaseTone ForNoLedger() => Muted(BadgeNone, "no ledger");

        public static ReleaseTone ForLedgerError() => Danger(BadgeError, "unreadable");

        public static ReleaseTone ForBacklog(bool overdue) =>
            overdue ? Warning(BadgeOverdue, "backlog overdue") : Muted(string.Empty, "backlog");

        public static ReleaseTone ForFreeze() => Warning(BadgeFreeze, "window freeze active");

        public static ReleaseTone ForStepStatus(StoreStagingStepStatus status)
        {
            return status switch
            {
                StoreStagingStepStatus.Pass => Ok(BadgePass, "passed"),
                StoreStagingStepStatus.Fail => Danger(BadgeFail, "failed"),
                _ => Warning(BadgeManual, "needs a manual step"),
            };
        }

        /// <summary>Tone of a preflight verdict; everything that is not exactly PASS or FAIL needs the owner.</summary>
        public static ReleaseTone ForVerdict(string? verdict)
        {
            if (string.Equals(verdict, "PASS", StringComparison.Ordinal))
            {
                return Ok(BadgePass, "preflight passed");
            }

            return string.Equals(verdict, "FAIL", StringComparison.Ordinal)
                ? Danger(BadgeFail, "preflight failed")
                : Danger(BadgeNone, "no usable preflight verdict");
        }

        public static ReleaseTone ForProbeStatus(ReleaseProbeChannelStatus status)
        {
            return status switch
            {
                ReleaseProbeChannelStatus.Changed => Info(string.Empty, "changed"),
                ReleaseProbeChannelStatus.Failed => Danger(BadgeError, "probe failed"),
                ReleaseProbeChannelStatus.Unverified => Warning(BadgeManual, "unverified"),
                _ => Muted(string.Empty, "unchanged"),
            };
        }

        /// <summary>Every theme role the adapter can return, for the token compliance check.</summary>
        public static IReadOnlyList<ReleaseTone> AllTones()
        {
            var tones = new List<ReleaseTone> { Plain, ForNoLedger(), ForLedgerError(), ForBacklog(true), ForBacklog(false), ForFreeze() };
            tones.AddRange(Enum.GetValues(typeof(ReleaseChannelState)).Cast<ReleaseChannelState>().Select(ForChannelState));
            tones.AddRange(Enum.GetValues(typeof(StoreStagingStepStatus)).Cast<StoreStagingStepStatus>().Select(ForStepStatus));
            tones.AddRange(Enum.GetValues(typeof(ReleaseProbeChannelStatus)).Cast<ReleaseProbeChannelStatus>().Select(ForProbeStatus));
            tones.Add(ForVerdict("PASS"));
            tones.Add(ForVerdict("FAIL"));
            tones.Add(ForVerdict("MISSING"));
            return tones;
        }

        public static string FormatLocal(DateTimeOffset value) =>
            value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
    }
}
