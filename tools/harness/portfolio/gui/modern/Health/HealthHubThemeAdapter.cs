#nullable enable
// CANONR-1041 (child 4/5 of CANONR-0939): maps Health Hub nightly states, alert severities,
// unreadable-source warnings, filter chips, and strips exclusively to Sza.UiKit 0.19.1 semantic
// theme role names plus non-color text badges and existing monochrome glyph IDs.
// Pure .NET: zero WPF, zero color construction, zero hex literals, zero network calls.
using System;
using System.Collections.Generic;
using System.Globalization;

namespace PQShell.Modern.Health
{
    /// <summary>Semantic palette role bundle paired with non-color badge, label, and glyph.</summary>
    public sealed class HealthHubTone
    {
        public HealthHubTone(
            string fillRole,
            string inkRole,
            string borderRole,
            string badge,
            string accessibleLabel,
            string glyphId = "")
        {
            FillRole = fillRole ?? string.Empty;
            InkRole = inkRole ?? string.Empty;
            BorderRole = borderRole ?? string.Empty;
            Badge = badge ?? string.Empty;
            AccessibleLabel = accessibleLabel ?? string.Empty;
            GlyphId = glyphId ?? string.Empty;
        }

        public string FillRole { get; }
        public string InkRole { get; }
        public string BorderRole { get; }
        public string Badge { get; }
        public string AccessibleLabel { get; }
        public string GlyphId { get; }
    }

    public static class HealthHubThemeAdapter
    {
        public const string GlyphOk = "status.ok";
        public const string GlyphWarning = "status.warning";
        public const string GlyphError = "status.error";
        public const string GlyphInfo = "status.info";

        private static readonly string[] ChromeRoles =
        {
            "SurfaceWindow",
            "SurfaceRaised",
            "SurfaceSunken",
            "SurfaceSelected",
            "Border",
            "Hairline",
            "Band",
            "TextPrimary",
            "TextMuted",
            "Accent",
            "AccentInk",
            "AccentRing",
            "Control",
        };

        public static HealthHubTone ForNightlyState(NightlyRunState state)
        {
            return state switch
            {
                NightlyRunState.Green =>
                    new HealthHubTone("SuccessTint", "SuccessInk", "Success", "[GREEN]", "Nightly passed", GlyphOk),
                NightlyRunState.Red =>
                    new HealthHubTone("DangerTint", "DangerInk", "DangerFrame", "[RED]", "Nightly failed", GlyphError),
                NightlyRunState.Stale =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[STALE]", "Nightly stale", GlyphWarning),
                NightlyRunState.Running =>
                    new HealthHubTone("InfoTint", "InfoInk", "Info", "[RUNNING]", "Nightly running", GlyphInfo),
                NightlyRunState.StuckRunning =>
                    new HealthHubTone("DangerTint", "DangerInk", "DangerFrame", "[STUCK]", "Nightly stuck running", GlyphError),
                NightlyRunState.OldTree =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[OLD TREE]", "Nightly tested old tree", GlyphWarning),
                NightlyRunState.NeverRan =>
                    new HealthHubTone("Band", "TextMuted", "Border", "[NEVER RAN]", "Nightly never ran", GlyphInfo),
                NightlyRunState.Unreadable =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[UNREADABLE]", "Nightly unreadable", GlyphWarning),
                _ =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[UNREADABLE]", "Nightly unreadable", GlyphWarning),
            };
        }

        public static HealthHubTone ForAlertSeverity(HealthAlertSeverity severity)
        {
            return severity switch
            {
                HealthAlertSeverity.Critical =>
                    new HealthHubTone("DangerTint", "DangerInk", "DangerFrame", "[CRITICAL]", "Critical alert", GlyphError),
                HealthAlertSeverity.Warning =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[WARNING]", "Warning alert", GlyphWarning),
                HealthAlertSeverity.Info =>
                    new HealthHubTone("InfoTint", "InfoInk", "Info", "[INFO]", "Informational alert", GlyphInfo),
                _ =>
                    new HealthHubTone("InfoTint", "InfoInk", "Info", "[INFO]", "Informational alert", GlyphInfo),
            };
        }

        public static HealthHubTone ForUnreadableBanner()
        {
            return new HealthHubTone(
                "WarningTint",
                "WarningInk",
                "Warning",
                "[UNREADABLE]",
                "Unreadable source or overdue watch warning",
                GlyphWarning);
        }

        public static HealthHubTone ForUnreadableStatus(UnreadableSourceStatus status)
        {
            return status switch
            {
                UnreadableSourceStatus.Partial =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[PARTIAL]", "Source partially read", GlyphWarning),
                UnreadableSourceStatus.Failed =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[FAILED]", "Source read failed", GlyphWarning),
                UnreadableSourceStatus.NotRun =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[NOT RUN]", "Source did not run", GlyphWarning),
                UnreadableSourceStatus.Unavailable =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[UNAVAILABLE]", "Source unavailable", GlyphWarning),
                UnreadableSourceStatus.AccessRestricted =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[RESTRICTED]", "Source access restricted", GlyphWarning),
                UnreadableSourceStatus.Overdue =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[OVERDUE]", "Daily Watch routine overdue", GlyphWarning),
                UnreadableSourceStatus.Missing =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[MISSING]", "Source record missing", GlyphWarning),
                UnreadableSourceStatus.Unreadable =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[UNREADABLE]", "Source unreadable", GlyphWarning),
                _ =>
                    new HealthHubTone("WarningTint", "WarningInk", "Warning", "[UNREADABLE]", "Source unreadable", GlyphWarning),
            };
        }

        public static HealthHubTone ForNewBadge()
        {
            return new HealthHubTone("InfoTint", "InfoInk", "Info", "[NEW]", "New today", GlyphInfo);
        }

        public static HealthHubTone ForSnoozedBadge()
        {
            return new HealthHubTone("Band", "TextMuted", "Border", "[SNOOZED]", "Snoozed until tomorrow", GlyphInfo);
        }

        public static HealthHubTone ForStuckExternalWaitStrip()
        {
            return new HealthHubTone(
                "Band",
                "TextPrimary",
                "Border",
                "[EXTERNAL WAIT]",
                "Stuck external waits excluded from primary badge",
                GlyphInfo);
        }

        public static HealthHubTone ForFilterChip(bool isActive)
        {
            return isActive
                ? new HealthHubTone("Accent", "AccentInk", "Accent", "[ACTIVE]", "Active filter chip")
                : new HealthHubTone("Control", "TextPrimary", "Border", string.Empty, "Filter chip");
        }

        public static HealthHubTone ForActionableBadge(bool hasActionable, bool hasUnreadable)
        {
            if (hasActionable)
            {
                return new HealthHubTone("DangerTint", "DangerInk", "DangerFrame", "[ACTION]", "Actionable health issues", GlyphError);
            }

            if (hasUnreadable)
            {
                return new HealthHubTone("WarningTint", "WarningInk", "Warning", "[CHECK GAPS]", "Some health sources were not read", GlyphWarning);
            }

            return new HealthHubTone("SuccessTint", "SuccessInk", "Success", "[CLEAR]", "No actionable health issues", GlyphOk);
        }

        public static string CategoryTitle(HealthAlertCategory category)
        {
            return category switch
            {
                HealthAlertCategory.ReadyToPublish => "Ready to Publish",
                HealthAlertCategory.StuckReviews => "Stuck Reviews",
                HealthAlertCategory.StoreCrashesAnrs => "Store Crashes & ANRs",
                HealthAlertCategory.UnrepliedUserReviews => "Unreplied User Reviews",
                HealthAlertCategory.ForumsDueForUpdate => "Forums Due for Update",
                HealthAlertCategory.CommunityMentions => "Community Mentions",
                _ => category.ToString(),
            };
        }

        public static string FormatRedStreak(TimeSpan? streak)
        {
            if (!streak.HasValue || streak.Value <= TimeSpan.Zero)
            {
                return string.Empty;
            }

            TimeSpan span = streak.Value;
            int totalDays = (int)Math.Floor(span.TotalDays);
            if (totalDays > 0)
            {
                return string.Format(CultureInfo.InvariantCulture, "red for {0}d {1}h", totalDays, span.Hours);
            }

            int hours = span.Hours;
            if (hours > 0)
            {
                return string.Format(CultureInfo.InvariantCulture, "red for {0}h {1}m", hours, span.Minutes);
            }

            int minutes = span.Minutes;
            if (minutes > 0)
            {
                return string.Format(CultureInfo.InvariantCulture, "red for {0}m", minutes);
            }

            return "red for <1m";
        }

        public static string FormatAlertAge(int ageDays, DateOnly? firstSeenDate, string? firstSeenIso)
        {
            bool hasDate = firstSeenDate.HasValue || !string.IsNullOrWhiteSpace(firstSeenIso);
            if (!hasDate || ageDays < 0)
            {
                return string.Empty;
            }

            if (ageDays == 0)
            {
                return "first seen today";
            }

            if (ageDays == 1)
            {
                return "first seen 1 day ago";
            }

            return string.Format(CultureInfo.InvariantCulture, "first seen {0} days ago", ageDays);
        }

        public static string FormatLastRun(DateTimeOffset? lastRunAt)
        {
            if (!lastRunAt.HasValue)
            {
                return "Never ran";
            }

            return HealthFileIo.FormatLocalStamp(lastRunAt.Value);
        }

        /// <summary>Every semantic palette role returned by this adapter, for token compliance checks.</summary>
        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (string chrome in ChromeRoles)
            {
                roles.Add(chrome);
            }

            foreach (NightlyRunState state in Enum.GetValues(typeof(NightlyRunState)))
            {
                AddToneRoles(roles, ForNightlyState(state));
            }

            foreach (HealthAlertSeverity severity in Enum.GetValues(typeof(HealthAlertSeverity)))
            {
                AddToneRoles(roles, ForAlertSeverity(severity));
            }

            foreach (UnreadableSourceStatus status in Enum.GetValues(typeof(UnreadableSourceStatus)))
            {
                AddToneRoles(roles, ForUnreadableStatus(status));
            }

            AddToneRoles(roles, ForUnreadableBanner());
            AddToneRoles(roles, ForNewBadge());
            AddToneRoles(roles, ForSnoozedBadge());
            AddToneRoles(roles, ForStuckExternalWaitStrip());
            AddToneRoles(roles, ForFilterChip(true));
            AddToneRoles(roles, ForFilterChip(false));
            AddToneRoles(roles, ForActionableBadge(true, false));
            AddToneRoles(roles, ForActionableBadge(false, true));
            AddToneRoles(roles, ForActionableBadge(false, false));

            return roles;
        }

        /// <summary>Every monochrome glyph ID referenced by this adapter, verified against PqKitGlyphs.</summary>
        public static IReadOnlyCollection<string> AllGlyphsUsed()
        {
            var glyphs = new HashSet<string>(StringComparer.Ordinal);

            void Add(HealthHubTone tone)
            {
                if (!string.IsNullOrWhiteSpace(tone.GlyphId))
                {
                    glyphs.Add(tone.GlyphId);
                }
            }

            foreach (NightlyRunState state in Enum.GetValues(typeof(NightlyRunState)))
            {
                Add(ForNightlyState(state));
            }

            foreach (HealthAlertSeverity severity in Enum.GetValues(typeof(HealthAlertSeverity)))
            {
                Add(ForAlertSeverity(severity));
            }

            foreach (UnreadableSourceStatus status in Enum.GetValues(typeof(UnreadableSourceStatus)))
            {
                Add(ForUnreadableStatus(status));
            }

            Add(ForUnreadableBanner());
            Add(ForNewBadge());
            Add(ForSnoozedBadge());
            Add(ForStuckExternalWaitStrip());
            Add(ForActionableBadge(true, false));
            Add(ForActionableBadge(false, true));
            Add(ForActionableBadge(false, false));

            return glyphs;
        }

        private static void AddToneRoles(HashSet<string> roles, HealthHubTone tone)
        {
            if (!string.IsNullOrWhiteSpace(tone.FillRole))
            {
                roles.Add(tone.FillRole);
            }

            if (!string.IsNullOrWhiteSpace(tone.InkRole))
            {
                roles.Add(tone.InkRole);
            }

            if (!string.IsNullOrWhiteSpace(tone.BorderRole))
            {
                roles.Add(tone.BorderRole);
            }
        }
    }
}
