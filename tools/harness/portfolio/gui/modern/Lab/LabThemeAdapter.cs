#nullable enable
// CANONR-1052 (child 4/5 of CANONR-0940): maps LabTargetState, LabLeaseLiveness, and
// shared resource-token pressure exclusively to Sza.UiKit 0.19.1 semantic theme role names
// paired with non-color text badges and existing monochrome glyph identifiers.
// Pure .NET: zero WPF, zero color construction, zero hex literals, zero network, zero writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace PQShell.Modern.Lab
{
    /// <summary>Semantic palette role bundle paired with a non-color text badge, label, and glyph.</summary>
    public sealed class LabTone
    {
        public LabTone(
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

    /// <summary>Normalized pressure classification for a shared resource token pool.</summary>
    public enum LabResourcePressureLevel
    {
        Idle,
        Normal,
        High,
        AtCapacity,
        Unconfigured,
    }

    /// <summary>
    /// Semantic Sza.UiKit theme adapter and pure-.NET text formatters for the Lab Control Center.
    /// Every color is expressed exclusively as a semantic role name from uikit-tokens.json.
    /// </summary>
    public static class LabThemeAdapter
    {
        public const string GlyphOk = "status.ok";
        public const string GlyphWarning = "status.warning";
        public const string GlyphError = "status.error";
        public const string GlyphInfo = "status.info";
        public const string GlyphLocked = "status.locked";
        public const string GlyphRefresh = "action.refresh";
        public const string GlyphPlay = "action.play";
        public const string GlyphPause = "action.pause";
        public const string GlyphPreview = "action.preview";
        public const string GlyphCopy = "action.copy";
        public const string GlyphClear = "action.clear";
        public const string GlyphDoctor = "action.doctor";
        public const string GlyphAdd = "action.add";
        public const string GlyphOpen = "action.open";
        public const string GlyphClose = "nav.close";
        public const string GlyphLab = "pq.lab";
        public const string GlyphSleep = "action.lab-sleep";
        public const string GlyphSweep = "action.lab-sweep";
        public const string GlyphScreenshot = "action.lab-screenshot";
        public const string GlyphApk = "action.lab-apk";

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

        private static readonly string[] ActionGlyphIds =
        {
            GlyphOk,
            GlyphWarning,
            GlyphError,
            GlyphInfo,
            GlyphLocked,
            GlyphRefresh,
            GlyphPlay,
            GlyphPause,
            GlyphPreview,
            GlyphCopy,
            GlyphClear,
            GlyphDoctor,
            GlyphAdd,
            GlyphOpen,
            GlyphClose,
            GlyphLab,
            GlyphSleep,
            GlyphSweep,
            GlyphScreenshot,
            GlyphApk,
        };

        public static LabTone ForTargetState(LabTargetState state)
        {
            return state switch
            {
                LabTargetState.Online =>
                    new LabTone("SuccessTint", "SuccessInk", "Success", "[ONLINE]", "Target online", GlyphOk),
                LabTargetState.Running =>
                    new LabTone("SuccessTint", "SuccessInk", "Success", "[RUNNING]", "Target running", GlyphOk),
                LabTargetState.Sleeping =>
                    new LabTone("Band", "TextMuted", "Border", "[SLEEPING]", "Target sleeping", GlyphInfo),
                LabTargetState.OwnerHeld =>
                    new LabTone("LockTint", "TextPrimary", "Warning", "[OWNER HOLD]", "Target protected by Owner Hold", GlyphLocked),
                LabTargetState.Offline =>
                    new LabTone("DangerTint", "DangerInk", "DangerFrame", "[OFFLINE]", "Target offline", GlyphError),
                LabTargetState.Unreachable =>
                    new LabTone("DangerTint", "DangerInk", "DangerFrame", "[UNREACHABLE]", "Target unreachable", GlyphError),
                LabTargetState.Unknown =>
                    new LabTone("StatusUnknownFill", "TextMuted", "Border", "[UNKNOWN]", "Target state unknown", GlyphInfo),
                _ =>
                    new LabTone("StatusUnknownFill", "TextMuted", "Border", "[UNKNOWN]", "Target state unknown", GlyphInfo),
            };
        }

        public static LabTone ForLeaseLiveness(LabLeaseLiveness liveness)
        {
            return liveness switch
            {
                LabLeaseLiveness.Free =>
                    new LabTone("Band", "TextMuted", "Border", "[FREE]", "Target free", GlyphInfo),
                LabLeaseLiveness.Mine =>
                    new LabTone("InfoTint", "InfoInk", "Info", "[LEASED]", "Leased by this session", GlyphInfo),
                LabLeaseLiveness.ForeignLive =>
                    new LabTone("InfoTint", "InfoInk", "Info", "[LEASED]", "Leased by another active session", GlyphInfo),
                LabLeaseLiveness.ForeignStale =>
                    new LabTone("WarningTint", "WarningInk", "Warning", "[STALE]", "Stale foreign lease", GlyphWarning),
                LabLeaseLiveness.OwnerHold =>
                    new LabTone("LockTint", "TextPrimary", "Warning", "[OWNER HOLD]", "Protected by Owner Hold", GlyphLocked),
                LabLeaseLiveness.Undetermined =>
                    new LabTone("Band", "TextMuted", "Border", "[LEASED]", "Lease ownership undetermined", GlyphInfo),
                _ =>
                    new LabTone("Band", "TextMuted", "Border", "[FREE]", "Target free", GlyphInfo),
            };
        }

        public static LabResourcePressureLevel ComputeResourcePressure(int heldCount, int capacity, int staleCount)
        {
            if (capacity <= 0)
            {
                return LabResourcePressureLevel.Unconfigured;
            }

            if (heldCount >= capacity)
            {
                return LabResourcePressureLevel.AtCapacity;
            }

            if (heldCount * 4 >= capacity * 3 || staleCount > 0)
            {
                return LabResourcePressureLevel.High;
            }

            if (heldCount > 0)
            {
                return LabResourcePressureLevel.Normal;
            }

            return LabResourcePressureLevel.Idle;
        }

        public static LabTone ForResourcePressure(LabResourcePressureLevel pressure)
        {
            return pressure switch
            {
                LabResourcePressureLevel.AtCapacity =>
                    new LabTone("DangerTint", "DangerInk", "DangerFrame", "[FULL]", "Resource pool at capacity", GlyphError),
                LabResourcePressureLevel.High =>
                    new LabTone("WarningTint", "WarningInk", "Warning", "[BUSY]", "Resource pool pressure high or stale tokens present", GlyphWarning),
                LabResourcePressureLevel.Normal =>
                    new LabTone("InfoTint", "InfoInk", "Info", "[IN USE]", "Resource pool in use", GlyphInfo),
                LabResourcePressureLevel.Idle =>
                    new LabTone("SuccessTint", "SuccessInk", "Success", "[IDLE]", "Resource pool idle", GlyphOk),
                LabResourcePressureLevel.Unconfigured =>
                    new LabTone("Band", "TextMuted", "Border", "[NONE]", "Resource pool not configured", GlyphInfo),
                _ =>
                    new LabTone("Band", "TextMuted", "Border", "[NONE]", "Resource pool not configured", GlyphInfo),
            };
        }

        public static LabTone ForResourceToken(LabResourceTokenSummary? summary)
        {
            if (summary == null)
            {
                return ForResourcePressure(LabResourcePressureLevel.Unconfigured);
            }

            return ForResourcePressure(ComputeResourcePressure(summary.HeldCount, summary.Capacity, summary.StaleCount));
        }

        public static LabTone ForStaleCounter(int staleCount)
        {
            return staleCount > 0
                ? new LabTone("WarningTint", "WarningInk", "Warning", "[STALE]", "Stale leases awaiting sweep", GlyphWarning)
                : new LabTone("Band", "TextMuted", "Border", "[OK]", "No stale leases", GlyphOk);
        }

        public static LabTone ForWarningBanner()
        {
            return new LabTone(
                "WarningTint",
                "WarningInk",
                "Warning",
                "[WARNING]",
                "Lab source warning or unreachable target",
                GlyphWarning);
        }

        public static LabTone ForFilterChip(bool isActive)
        {
            return isActive
                ? new LabTone("Accent", "AccentInk", "Accent", "[ACTIVE]", "Active filter chip")
                : new LabTone("Control", "TextPrimary", "Border", string.Empty, "Filter chip");
        }

        public static LabTone ForPreviewError(bool isSleeping)
        {
            return isSleeping
                ? new LabTone("Band", "TextMuted", "Border", "[SLEEPING]", "Target is sleeping", GlyphInfo)
                : new LabTone("WarningTint", "WarningInk", "Warning", "[ERROR]", "Screenshot capture unavailable", GlyphWarning);
        }

        public static string GroupTitle(LabTargetGroup group)
        {
            return group switch
            {
                LabTargetGroup.AndroidDevices => "Android Phones & Watches",
                LabTargetGroup.Emulators => "Emulators",
                LabTargetGroup.WindowsStages => "Windows Stages",
                LabTargetGroup.Computers => "Computers",
                LabTargetGroup.BrowserProfiles => "Browser Profiles",
                _ => group.ToString(),
            };
        }

        public static string TokenTitle(string? token)
        {
            string key = (token ?? string.Empty).Trim().ToLowerInvariant();
            return key switch
            {
                "build" => "Build",
                "emulator" => "Emulator",
                "stage" => "Stage",
                _ => string.IsNullOrWhiteSpace(token) ? "Resource" : token.Trim(),
            };
        }

        public static string FormatHeldDuration(double ageMinutes)
        {
            if (double.IsNaN(ageMinutes) || double.IsInfinity(ageMinutes) || ageMinutes < 1.0)
            {
                return "<1m";
            }

            int totalMinutes = (int)Math.Floor(ageMinutes);
            if (totalMinutes < 60)
            {
                return string.Format(CultureInfo.InvariantCulture, "{0}m", totalMinutes);
            }

            int hours = totalMinutes / 60;
            int minutes = totalMinutes % 60;
            if (hours < 24)
            {
                return minutes > 0
                    ? string.Format(CultureInfo.InvariantCulture, "{0}h {1}m", hours, minutes)
                    : string.Format(CultureInfo.InvariantCulture, "{0}h", hours);
            }

            int days = hours / 24;
            int remHours = hours % 24;
            return remHours > 0
                ? string.Format(CultureInfo.InvariantCulture, "{0}d {1}h", days, remHours)
                : string.Format(CultureInfo.InvariantCulture, "{0}d", days);
        }

        public static string FormatLeaseSummary(LabLeaseInfo? lease)
        {
            if (lease == null || lease.Liveness == LabLeaseLiveness.Free)
            {
                return "Free - no active lease";
            }

            var sb = new StringBuilder();
            LabTone tone = ForLeaseLiveness(lease.Liveness);
            sb.Append(tone.Badge);

            string owner = !string.IsNullOrWhiteSpace(lease.Project)
                ? lease.Project
                : (!string.IsNullOrWhiteSpace(lease.SessionId) ? lease.SessionId : "unknown");
            sb.Append(' ').Append(owner);

            if (!string.IsNullOrWhiteSpace(lease.SessionId) &&
                !string.Equals(lease.SessionId, owner, StringComparison.OrdinalIgnoreCase))
            {
                sb.Append(" (").Append(lease.SessionId);
                if (!string.IsNullOrWhiteSpace(lease.Holder))
                {
                    sb.Append('/').Append(lease.Holder);
                }

                sb.Append(')');
            }
            else if (!string.IsNullOrWhiteSpace(lease.Holder))
            {
                sb.Append(" (").Append(lease.Holder).Append(')');
            }

            if (!string.IsNullOrWhiteSpace(lease.Reason))
            {
                sb.Append(" - ").Append(lease.Reason.Trim());
            }

            if (lease.ClaimedAt.HasValue || lease.AgeMinutes > 0)
            {
                sb.Append(" | held ").Append(FormatHeldDuration(lease.AgeMinutes));
            }

            if (lease.IsStale)
            {
                sb.Append(" | STALE - sweep recommended");
            }

            return sb.ToString();
        }

        public static string FormatTargetSpecs(LabTargetCard? card)
        {
            if (card == null)
            {
                return string.Empty;
            }

            var parts = new List<string>(6);
            if (card.Group == LabTargetGroup.WindowsStages)
            {
                if (!string.IsNullOrWhiteSpace(card.VmName))
                {
                    parts.Add("VM " + card.VmName);
                }

                if (!string.IsNullOrWhiteSpace(card.Resolution))
                {
                    parts.Add(card.Resolution);
                }

                if (!string.IsNullOrWhiteSpace(card.DisplayScale))
                {
                    parts.Add(card.DisplayScale);
                }

                if (!string.IsNullOrWhiteSpace(card.FreeDiskText))
                {
                    parts.Add("Free " + card.FreeDiskText);
                }

                if (parts.Count == 0 && !string.IsNullOrWhiteSpace(card.SshAlias))
                {
                    parts.Add("SSH " + card.SshAlias);
                }
            }
            else if (card.Group == LabTargetGroup.Computers)
            {
                if (!string.IsNullOrWhiteSpace(card.Role))
                {
                    parts.Add(card.Role);
                }

                if (!card.AllowRestart)
                {
                    parts.Add("no restart");
                }

                if (card.ReadOnlyFolders != null && card.ReadOnlyFolders.Count > 0)
                {
                    parts.Add("read-only: " + string.Join(", ", card.ReadOnlyFolders));
                }

                if (!string.IsNullOrWhiteSpace(card.OsVersion))
                {
                    parts.Add(card.OsVersion);
                }

                if (!string.IsNullOrWhiteSpace(card.FreeDiskText))
                {
                    parts.Add("Free " + card.FreeDiskText);
                }

                if (parts.Count == 0 && !string.IsNullOrWhiteSpace(card.SshAlias))
                {
                    parts.Add("SSH " + card.SshAlias);
                }
            }
            else if (card.Group == LabTargetGroup.BrowserProfiles)
            {
                parts.Add("Profile " + (string.IsNullOrWhiteSpace(card.DisplayName) ? card.Key : card.DisplayName));
            }
            else
            {
                if (!string.IsNullOrWhiteSpace(card.Transport))
                {
                    parts.Add(card.Transport);
                }

                if (!string.IsNullOrWhiteSpace(card.DeviceModel))
                {
                    parts.Add(card.DeviceModel);
                }

                if (!string.IsNullOrWhiteSpace(card.OsVersion))
                {
                    string os = "Android " + card.OsVersion;
                    if (!string.IsNullOrWhiteSpace(card.SdkVersion))
                    {
                        os += " (API " + card.SdkVersion + ")";
                    }

                    parts.Add(os);
                }

                if (card.BatteryPercent.HasValue)
                {
                    parts.Add(string.Format(CultureInfo.InvariantCulture, "Battery {0}%", card.BatteryPercent.Value));
                }

                if (!string.IsNullOrWhiteSpace(card.ScreenState))
                {
                    parts.Add("Screen " + card.ScreenState);
                }
            }

            return string.Join(" | ", parts);
        }

        /// <summary>Every semantic palette role returned by this adapter, for token compliance checks.</summary>
        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (string chrome in ChromeRoles)
            {
                roles.Add(chrome);
            }

            foreach (LabTargetState state in Enum.GetValues(typeof(LabTargetState)))
            {
                AddToneRoles(roles, ForTargetState(state));
            }

            foreach (LabLeaseLiveness liveness in Enum.GetValues(typeof(LabLeaseLiveness)))
            {
                AddToneRoles(roles, ForLeaseLiveness(liveness));
            }

            foreach (LabResourcePressureLevel pressure in Enum.GetValues(typeof(LabResourcePressureLevel)))
            {
                AddToneRoles(roles, ForResourcePressure(pressure));
            }

            AddToneRoles(roles, ForStaleCounter(0));
            AddToneRoles(roles, ForStaleCounter(2));
            AddToneRoles(roles, ForWarningBanner());
            AddToneRoles(roles, ForFilterChip(true));
            AddToneRoles(roles, ForFilterChip(false));
            AddToneRoles(roles, ForPreviewError(false));
            AddToneRoles(roles, ForPreviewError(true));

            return roles;
        }

        /// <summary>Every monochrome glyph ID referenced by this adapter, verified against PqKitGlyphs.</summary>
        public static IReadOnlyCollection<string> AllGlyphsUsed()
        {
            var glyphs = new HashSet<string>(StringComparer.Ordinal);
            foreach (string g in ActionGlyphIds)
            {
                glyphs.Add(g);
            }

            void Add(LabTone tone)
            {
                if (!string.IsNullOrWhiteSpace(tone.GlyphId))
                {
                    glyphs.Add(tone.GlyphId);
                }
            }

            foreach (LabTargetState state in Enum.GetValues(typeof(LabTargetState)))
            {
                Add(ForTargetState(state));
            }

            foreach (LabLeaseLiveness liveness in Enum.GetValues(typeof(LabLeaseLiveness)))
            {
                Add(ForLeaseLiveness(liveness));
            }

            foreach (LabResourcePressureLevel pressure in Enum.GetValues(typeof(LabResourcePressureLevel)))
            {
                Add(ForResourcePressure(pressure));
            }

            Add(ForStaleCounter(0));
            Add(ForStaleCounter(2));
            Add(ForWarningBanner());
            Add(ForPreviewError(false));
            Add(ForPreviewError(true));

            return glyphs;
        }

        private static void AddToneRoles(HashSet<string> roles, LabTone tone)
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
