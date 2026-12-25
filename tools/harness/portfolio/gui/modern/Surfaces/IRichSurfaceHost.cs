#nullable enable
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Surfaces
{
    public enum RichSurfaceKind
    {
        Markdown = 0,
        CodeDiff = 1,
        Chart = 2,
        ImagePreview = 3,
        Terminal = 4
    }

    /// <summary>
    /// Semantic <c>Sza.UiKit</c> palette role names for rich surfaces. Carries role identifiers
    /// only - never raw hex colors or RGB literals - so Light, Dark, and High Contrast switches
    /// propagate cleanly through <c>ThemeResources</c>.
    /// </summary>
    public sealed class RichSurfaceThemeTokenMap
    {
        public static readonly HashSet<string> KnownUiKitRoles = new HashSet<string>(StringComparer.Ordinal)
        {
            "SurfaceWindow",
            "SurfaceRaised",
            "SurfaceSunken",
            "SurfaceSelected",
            "Control",
            "ControlHover",
            "ControlPressed",
            "Border",
            "TextPrimary",
            "TextMuted",
            "TextDisabled",
            "Accent",
            "AccentInk",
            "Link",
            "Info",
            "Success",
            "Warning",
            "Danger",
            "SelectionFill",
            "SelectionInk",
            "AccentRing",
            "BandMuted",
            "BorderDim",
            "Hairline",
            "Band",
            "InfoTint",
            "SuccessTint",
            "WarningTint",
            "DangerTint",
            "LockTint",
            "MarkBack",
            "DangerFrame",
            "RowAlternate",
            "SuccessInk",
            "InfoInk",
            "WarningInk",
            "DangerInk",
            "StatusInk",
            "StatusUnknownFill",
            "WarningGlyph",
            "DisabledFrame",
            "DisabledHairline"
        };

        public string SurfaceWindow { get; set; } = "SurfaceWindow";
        public string SurfaceRaised { get; set; } = "SurfaceRaised";
        public string SurfaceSunken { get; set; } = "SurfaceSunken";
        public string SurfaceSelected { get; set; } = "SurfaceSelected";
        public string Border { get; set; } = "Border";
        public string Hairline { get; set; } = "Hairline";
        public string Band { get; set; } = "Band";
        public string RowAlternate { get; set; } = "RowAlternate";
        public string TextPrimary { get; set; } = "TextPrimary";
        public string TextMuted { get; set; } = "TextMuted";
        public string TextDisabled { get; set; } = "TextDisabled";
        public string Accent { get; set; } = "Accent";
        public string AccentInk { get; set; } = "AccentInk";
        public string AccentRing { get; set; } = "AccentRing";
        public string Link { get; set; } = "Link";
        public string InfoInk { get; set; } = "InfoInk";
        public string InfoTint { get; set; } = "InfoTint";
        public string SuccessInk { get; set; } = "SuccessInk";
        public string SuccessTint { get; set; } = "SuccessTint";
        public string WarningInk { get; set; } = "WarningInk";
        public string WarningTint { get; set; } = "WarningTint";
        public string DangerInk { get; set; } = "DangerInk";
        public string DangerTint { get; set; } = "DangerTint";
        public string MarkBack { get; set; } = "MarkBack";

        public bool IsDark { get; set; }
        public bool IsHighContrast { get; set; }
        public string ProfileName { get; set; } = "Compact";

        public static RichSurfaceThemeTokenMap CreateDefault(
            bool isDark = false,
            bool isHighContrast = false,
            string profileName = "Compact")
        {
            return new RichSurfaceThemeTokenMap
            {
                IsDark = isDark,
                IsHighContrast = isHighContrast,
                ProfileName = string.IsNullOrWhiteSpace(profileName) ? "Compact" : profileName
            };
        }

        public IReadOnlyDictionary<string, string> AllRoleValues()
        {
            return new Dictionary<string, string>(StringComparer.Ordinal)
            {
                [nameof(SurfaceWindow)] = SurfaceWindow,
                [nameof(SurfaceRaised)] = SurfaceRaised,
                [nameof(SurfaceSunken)] = SurfaceSunken,
                [nameof(SurfaceSelected)] = SurfaceSelected,
                [nameof(Border)] = Border,
                [nameof(Hairline)] = Hairline,
                [nameof(Band)] = Band,
                [nameof(RowAlternate)] = RowAlternate,
                [nameof(TextPrimary)] = TextPrimary,
                [nameof(TextMuted)] = TextMuted,
                [nameof(TextDisabled)] = TextDisabled,
                [nameof(Accent)] = Accent,
                [nameof(AccentInk)] = AccentInk,
                [nameof(AccentRing)] = AccentRing,
                [nameof(Link)] = Link,
                [nameof(InfoInk)] = InfoInk,
                [nameof(InfoTint)] = InfoTint,
                [nameof(SuccessInk)] = SuccessInk,
                [nameof(SuccessTint)] = SuccessTint,
                [nameof(WarningInk)] = WarningInk,
                [nameof(WarningTint)] = WarningTint,
                [nameof(DangerInk)] = DangerInk,
                [nameof(DangerTint)] = DangerTint,
                [nameof(MarkBack)] = MarkBack
            };
        }

        public IReadOnlyList<string> ValidateRoleNames()
        {
            var errors = new List<string>();
            foreach (KeyValuePair<string, string> pair in AllRoleValues())
            {
                string val = pair.Value ?? string.Empty;
                if (string.IsNullOrWhiteSpace(val))
                {
                    errors.Add($"{pair.Key}: role name is empty");
                }
                else if (val.StartsWith("#", StringComparison.Ordinal))
                {
                    errors.Add($"{pair.Key}: raw hex literal '{val}' is forbidden");
                }
                else if (!KnownUiKitRoles.Contains(val))
                {
                    errors.Add($"{pair.Key}: unknown Sza.UiKit role '{val}'");
                }
            }
            return errors;
        }
    }

    /// <summary>
    /// Pure-.NET snapshot of <c>Sza.UiKit</c> <c>KitMetrics</c> values scaled for display density
    /// (Compact/Comfortable) and Windows text scaling.
    /// </summary>
    public sealed class RichSurfaceMetricsSnapshot
    {
        public string ProfileName { get; set; } = "Compact";
        public double TextSize { get; set; } = 12.0;
        public double SmallTextSize { get; set; } = 11.0;
        public double TitleTextSize { get; set; } = 15.0;
        public double MonospaceTextSize { get; set; } = 12.0;
        public double LineHeight { get; set; } = 18.0;
        public double RowHeight { get; set; } = 24.0;
        public double ControlHeight { get; set; } = 24.0;
        public double Gap { get; set; } = 4.0;
        public double Gutter { get; set; } = 8.0;
        public double BorderThickness { get; set; } = 1.0;
        public double CornerRadius { get; set; } = 4.0;
        public double TextScaleFactor { get; set; } = 1.0;

        public static RichSurfaceMetricsSnapshot Compact(double textScale = 1.0)
        {
            double s = ClampScale(textScale);
            return new RichSurfaceMetricsSnapshot
            {
                ProfileName = "Compact",
                TextSize = Math.Round(12.0 * s, 2),
                SmallTextSize = Math.Round(11.0 * s, 2),
                TitleTextSize = Math.Round(15.0 * s, 2),
                MonospaceTextSize = Math.Round(12.0 * s, 2),
                LineHeight = Math.Round(17.0 * s, 2),
                RowHeight = Math.Round(24.0 * s, 2),
                ControlHeight = Math.Round(24.0 * s, 2),
                Gap = 4.0,
                Gutter = 8.0,
                BorderThickness = 1.0,
                CornerRadius = 4.0,
                TextScaleFactor = s
            };
        }

        public static RichSurfaceMetricsSnapshot Comfortable(double textScale = 1.0)
        {
            double s = ClampScale(textScale);
            return new RichSurfaceMetricsSnapshot
            {
                ProfileName = "Comfortable",
                TextSize = Math.Round(13.0 * s, 2),
                SmallTextSize = Math.Round(12.0 * s, 2),
                TitleTextSize = Math.Round(16.0 * s, 2),
                MonospaceTextSize = Math.Round(12.5 * s, 2),
                LineHeight = Math.Round(20.0 * s, 2),
                RowHeight = Math.Round(30.0 * s, 2),
                ControlHeight = Math.Round(30.0 * s, 2),
                Gap = 8.0,
                Gutter = 12.0,
                BorderThickness = 1.0,
                CornerRadius = 4.0,
                TextScaleFactor = s
            };
        }

        private static double ClampScale(double textScale)
        {
            if (double.IsNaN(textScale) || double.IsInfinity(textScale))
            {
                return 1.0;
            }
            return Math.Clamp(textScale, 1.0, 2.25);
        }
    }

    public sealed class RichSurfaceAccessibility
    {
        public string AccessibleName { get; set; } = string.Empty;
        public string AutomationId { get; set; } = string.Empty;
        public string HelpTopicKey { get; set; } = string.Empty;
        public string KeyboardHint { get; set; } = string.Empty;
        public string LiveStatusText { get; set; } = string.Empty;
    }

    /// <summary>
    /// Common contract implemented by every reusable rich surface host inside PQShell.Modern.
    /// </summary>
    public interface IRichSurfaceHost
    {
        string SurfaceId { get; }
        RichSurfaceKind Kind { get; }
        RichSurfaceAccessibility Accessibility { get; }
        RichSurfaceThemeTokenMap ThemeTokens { get; }
        RichSurfaceMetricsSnapshot Metrics { get; }
        bool SupportsSearch { get; }

        void ApplyTheme(RichSurfaceThemeTokenMap tokens);
        void ApplyMetrics(RichSurfaceMetricsSnapshot metrics);
        string GetAccessibleSummary();
    }

    public enum TerminalSurfaceTone
    {
        Neutral = 0,
        Info = 1,
        Success = 2,
        Warning = 3,
        Danger = 4
    }

    public sealed class TerminalSurfaceLine
    {
        public long Sequence { get; }
        public string Text { get; }
        public TerminalSurfaceTone Tone { get; }
        public string ToneBadge { get; }
        public string PaletteRole { get; }
        public DateTimeOffset TimestampUtc { get; }

        public TerminalSurfaceLine(
            long sequence,
            string text,
            TerminalSurfaceTone tone,
            DateTimeOffset timestampUtc)
        {
            Sequence = sequence;
            Text = text ?? string.Empty;
            Tone = tone;
            ToneBadge = GetToneBadge(tone);
            PaletteRole = GetPaletteRole(tone);
            TimestampUtc = timestampUtc;
        }

        public static string GetToneBadge(TerminalSurfaceTone tone)
        {
            return tone switch
            {
                TerminalSurfaceTone.Info => "[INFO]",
                TerminalSurfaceTone.Success => "[OK]",
                TerminalSurfaceTone.Warning => "[WARN]",
                TerminalSurfaceTone.Danger => "[ERR]",
                _ => string.Empty
            };
        }

        public static string GetPaletteRole(TerminalSurfaceTone tone)
        {
            return tone switch
            {
                TerminalSurfaceTone.Info => "InfoInk",
                TerminalSurfaceTone.Success => "SuccessInk",
                TerminalSurfaceTone.Warning => "WarningInk",
                TerminalSurfaceTone.Danger => "DangerInk",
                _ => "TextPrimary"
            };
        }
    }

    public sealed class TerminalSearchMatch
    {
        public int LineIndex { get; }
        public int StartColumn { get; }
        public int Length { get; }

        public TerminalSearchMatch(int lineIndex, int startColumn, int length)
        {
            LineIndex = lineIndex;
            StartColumn = startColumn;
            Length = length;
        }
    }

    public sealed class TerminalInputEventArgs : EventArgs
    {
        public string SessionId { get; }
        public string Text { get; }
        public bool AppendNewline { get; }

        public TerminalInputEventArgs(string sessionId, string text, bool appendNewline)
        {
            SessionId = sessionId ?? string.Empty;
            Text = text ?? string.Empty;
            AppendNewline = appendNewline;
        }
    }

    public sealed class TerminalControlSignalEventArgs : EventArgs
    {
        public string SessionId { get; }
        public string SignalName { get; }

        public TerminalControlSignalEventArgs(string sessionId, string signalName)
        {
            SessionId = sessionId ?? string.Empty;
            SignalName = signalName ?? string.Empty;
        }
    }

    public sealed class TerminalResizeEventArgs : EventArgs
    {
        public string SessionId { get; }
        public int Columns { get; }
        public int Rows { get; }

        public TerminalResizeEventArgs(string sessionId, int columns, int rows)
        {
            SessionId = sessionId ?? string.Empty;
            Columns = columns;
            Rows = rows;
        }
    }

    public sealed class TerminalSessionEventArgs : EventArgs
    {
        public string SessionId { get; }
        public string Title { get; }

        public TerminalSessionEventArgs(string sessionId, string title)
        {
            SessionId = sessionId ?? string.Empty;
            Title = title ?? string.Empty;
        }
    }

    /// <summary>
    /// Host contract for an interactive, themed console surface ready for <c>CANONR-0931</c>
    /// ConPTY integration (<c>CANONR-0987</c>).
    /// </summary>
    public interface ITerminalSurfaceHost : IRichSurfaceHost
    {
        string? AttachedSessionId { get; }
        string SessionTitle { get; }
        int Columns { get; }
        int Rows { get; }
        int MaxScrollbackLines { get; set; }
        bool FollowTail { get; set; }
        int ScrollOffsetLines { get; }
        int LineCount { get; }
        IReadOnlyList<TerminalSurfaceLine> VisibleLines { get; }

        event EventHandler<TerminalInputEventArgs>? InputSubmitted;
        event EventHandler<TerminalControlSignalEventArgs>? ControlSignalRequested;
        event EventHandler<TerminalResizeEventArgs>? ViewportResized;
        event EventHandler<TerminalSessionEventArgs>? SessionAttached;
        event EventHandler<TerminalSessionEventArgs>? SessionDetached;
        event EventHandler? BufferChanged;

        void AttachSession(string sessionId, string title);
        void DetachSession();
        void AppendOutput(string text, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral);
        void AppendLines(IEnumerable<string> lines, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral);
        void Clear();
        void SendInput(string text, bool appendNewline = true);
        void SendControlSignal(string signalName);
        void Resize(int columns, int rows);
        void ScrollByLines(int deltaLines);
        void ScrollToEnd();
        int Search(string query, bool caseSensitive = false);
        TerminalSearchMatch? NextSearchMatch();
        TerminalSearchMatch? PreviousSearchMatch();
    }
}
