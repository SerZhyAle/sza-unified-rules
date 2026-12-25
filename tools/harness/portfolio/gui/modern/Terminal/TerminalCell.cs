#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Encoding representation of a terminal foreground or background color.
    /// </summary>
    public enum TerminalColorKind : byte
    {
        Default = 0,
        Indexed16 = 1,
        Indexed256 = 2,
        TrueColor = 3
    }

    /// <summary>
    /// Semantic palette slot mapped independently of any UI framework.
    /// WPF theme adapters map these slots onto <c>KitPalette</c> tokens.
    /// </summary>
    public enum TerminalSemanticPaletteSlot : byte
    {
        DefaultForeground = 0,
        DefaultBackground = 1,
        AnsiBlack = 2,
        AnsiRed = 3,
        AnsiGreen = 4,
        AnsiYellow = 5,
        AnsiBlue = 6,
        AnsiMagenta = 7,
        AnsiCyan = 8,
        AnsiWhite = 9,
        AnsiBrightBlack = 10,
        AnsiBrightRed = 11,
        AnsiBrightGreen = 12,
        AnsiBrightYellow = 13,
        AnsiBrightBlue = 14,
        AnsiBrightMagenta = 15,
        AnsiBrightCyan = 16,
        AnsiBrightWhite = 17,
        Surface = 18,
        Muted = 19,
        Accent = 20,
        Success = 21,
        Warning = 22,
        Danger = 23
    }

    /// <summary>
    /// Immutable terminal color carrying original ANSI/TrueColor info plus its semantic palette slot.
    /// </summary>
    public readonly struct TerminalColor : IEquatable<TerminalColor>
    {
        private static readonly byte[] CubeLevels = { 0, 95, 135, 175, 215, 255 };

        private static readonly (byte R, byte G, byte B)[] Ansi16Rgb =
        {
            (12, 12, 12),    // 0: Black
            (197, 15, 31),   // 1: Red
            (19, 161, 14),   // 2: Green
            (193, 156, 0),   // 3: Yellow
            (0, 55, 218),    // 4: Blue
            (136, 23, 152),  // 5: Magenta
            (58, 150, 221),  // 6: Cyan
            (204, 204, 204), // 7: White
            (118, 118, 118), // 8: Bright Black
            (231, 72, 86),   // 9: Bright Red
            (22, 198, 12),   // 10: Bright Green
            (249, 241, 165), // 11: Bright Yellow
            (59, 120, 255),  // 12: Bright Blue
            (180, 0, 158),   // 13: Bright Magenta
            (97, 214, 214),  // 14: Bright Cyan
            (242, 242, 242)  // 15: Bright White
        };

        public TerminalColor(
            TerminalColorKind kind,
            byte paletteIndex,
            byte r,
            byte g,
            byte b,
            TerminalSemanticPaletteSlot semanticSlot)
        {
            Kind = kind;
            PaletteIndex = paletteIndex;
            R = r;
            G = g;
            B = b;
            SemanticSlot = semanticSlot;
        }

        public TerminalColorKind Kind { get; }
        public byte PaletteIndex { get; }
        public byte R { get; }
        public byte G { get; }
        public byte B { get; }
        public TerminalSemanticPaletteSlot SemanticSlot { get; }

        public bool IsDefault => Kind == TerminalColorKind.Default;

        public static TerminalColor DefaultForeground { get; } =
            new TerminalColor(TerminalColorKind.Default, 0, 0, 0, 0, TerminalSemanticPaletteSlot.DefaultForeground);

        public static TerminalColor DefaultBackground { get; } =
            new TerminalColor(TerminalColorKind.Default, 0, 0, 0, 0, TerminalSemanticPaletteSlot.DefaultBackground);

        public static TerminalColor FromAnsi16(int index, bool isForeground = true)
        {
            int clamped = Math.Clamp(index, 0, 15);
            (byte r, byte g, byte b) = Ansi16Rgb[clamped];
            var slot = (TerminalSemanticPaletteSlot)((int)TerminalSemanticPaletteSlot.AnsiBlack + clamped);
            _ = isForeground;
            return new TerminalColor(TerminalColorKind.Indexed16, (byte)clamped, r, g, b, slot);
        }

        public static TerminalColor FromAnsi256(int index, bool isForeground = true)
        {
            int clamped = Math.Clamp(index, 0, 255);
            if (clamped < 16)
            {
                (byte r16, byte g16, byte b16) = Ansi16Rgb[clamped];
                var slot16 = (TerminalSemanticPaletteSlot)((int)TerminalSemanticPaletteSlot.AnsiBlack + clamped);
                return new TerminalColor(TerminalColorKind.Indexed256, (byte)clamped, r16, g16, b16, slot16);
            }

            byte r;
            byte g;
            byte b;
            if (clamped < 232)
            {
                int cubeIndex = clamped - 16;
                int ri = cubeIndex / 36;
                int gi = (cubeIndex / 6) % 6;
                int bi = cubeIndex % 6;
                r = CubeLevels[ri];
                g = CubeLevels[gi];
                b = CubeLevels[bi];
            }
            else
            {
                byte gray = (byte)(8 + 10 * (clamped - 232));
                r = gray;
                g = gray;
                b = gray;
            }

            TerminalSemanticPaletteSlot slot = MapRgbToSemanticSlot(r, g, b, isForeground);
            return new TerminalColor(TerminalColorKind.Indexed256, (byte)clamped, r, g, b, slot);
        }

        public static TerminalColor FromTrueColor(byte r, byte g, byte b, bool isForeground = true)
        {
            TerminalSemanticPaletteSlot slot = MapRgbToSemanticSlot(r, g, b, isForeground);
            return new TerminalColor(TerminalColorKind.TrueColor, 0, r, g, b, slot);
        }

        /// <summary>
        /// Deterministically maps an arbitrary RGB triplet to the closest semantic ANSI palette slot.
        /// </summary>
        public static TerminalSemanticPaletteSlot MapRgbToSemanticSlot(byte r, byte g, byte b, bool isForeground = true)
        {
            byte max = Math.Max(r, Math.Max(g, b));
            byte min = Math.Min(r, Math.Min(g, b));
            int delta = max - min;
            int brightness = (299 * r + 587 * g + 114 * b) / 1000;
            bool isBright = max >= 170;

            // Low-saturation colors map onto the neutral monochrome ramp.
            if (delta < 28)
            {
                if (brightness < 48)
                {
                    return isForeground ? TerminalSemanticPaletteSlot.AnsiBlack : TerminalSemanticPaletteSlot.Surface;
                }
                if (brightness < 140)
                {
                    return TerminalSemanticPaletteSlot.Muted;
                }
                if (brightness < 215)
                {
                    return TerminalSemanticPaletteSlot.AnsiWhite;
                }
                return TerminalSemanticPaletteSlot.AnsiBrightWhite;
            }

            double hue;
            if (max == r)
            {
                hue = 60.0 * (((g - b) / (double)delta) % 6.0);
            }
            else if (max == g)
            {
                hue = 60.0 * (((b - r) / (double)delta) + 2.0);
            }
            else
            {
                hue = 60.0 * (((r - g) / (double)delta) + 4.0);
            }

            if (hue < 0.0)
            {
                hue += 360.0;
            }

            if (hue < 30.0 || hue >= 330.0)
            {
                return isBright ? TerminalSemanticPaletteSlot.AnsiBrightRed : TerminalSemanticPaletteSlot.AnsiRed;
            }
            if (hue < 75.0)
            {
                return isBright ? TerminalSemanticPaletteSlot.AnsiBrightYellow : TerminalSemanticPaletteSlot.AnsiYellow;
            }
            if (hue < 165.0)
            {
                return isBright ? TerminalSemanticPaletteSlot.AnsiBrightGreen : TerminalSemanticPaletteSlot.AnsiGreen;
            }
            if (hue < 205.0)
            {
                return isBright ? TerminalSemanticPaletteSlot.AnsiBrightCyan : TerminalSemanticPaletteSlot.AnsiCyan;
            }
            if (hue < 265.0)
            {
                return isBright ? TerminalSemanticPaletteSlot.AnsiBrightBlue : TerminalSemanticPaletteSlot.AnsiBlue;
            }

            return isBright ? TerminalSemanticPaletteSlot.AnsiBrightMagenta : TerminalSemanticPaletteSlot.AnsiMagenta;
        }

        /// <summary>
        /// Collapses specific ANSI slots onto coarse semantic theme roles for High Contrast fallback.
        /// </summary>
        public TerminalSemanticPaletteSlot ToSemanticRole()
        {
            return SemanticSlot switch
            {
                TerminalSemanticPaletteSlot.DefaultBackground => TerminalSemanticPaletteSlot.DefaultBackground,
                TerminalSemanticPaletteSlot.Surface => TerminalSemanticPaletteSlot.Surface,
                TerminalSemanticPaletteSlot.AnsiBlack => TerminalSemanticPaletteSlot.Surface,
                TerminalSemanticPaletteSlot.AnsiBrightBlack => TerminalSemanticPaletteSlot.Muted,
                TerminalSemanticPaletteSlot.Muted => TerminalSemanticPaletteSlot.Muted,
                TerminalSemanticPaletteSlot.AnsiRed => TerminalSemanticPaletteSlot.Danger,
                TerminalSemanticPaletteSlot.AnsiBrightRed => TerminalSemanticPaletteSlot.Danger,
                TerminalSemanticPaletteSlot.Danger => TerminalSemanticPaletteSlot.Danger,
                TerminalSemanticPaletteSlot.AnsiGreen => TerminalSemanticPaletteSlot.Success,
                TerminalSemanticPaletteSlot.AnsiBrightGreen => TerminalSemanticPaletteSlot.Success,
                TerminalSemanticPaletteSlot.Success => TerminalSemanticPaletteSlot.Success,
                TerminalSemanticPaletteSlot.AnsiYellow => TerminalSemanticPaletteSlot.Warning,
                TerminalSemanticPaletteSlot.AnsiBrightYellow => TerminalSemanticPaletteSlot.Warning,
                TerminalSemanticPaletteSlot.Warning => TerminalSemanticPaletteSlot.Warning,
                TerminalSemanticPaletteSlot.AnsiBlue => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.AnsiBrightBlue => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.AnsiCyan => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.AnsiBrightCyan => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.AnsiMagenta => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.AnsiBrightMagenta => TerminalSemanticPaletteSlot.Accent,
                TerminalSemanticPaletteSlot.Accent => TerminalSemanticPaletteSlot.Accent,
                _ => TerminalSemanticPaletteSlot.DefaultForeground
            };
        }

        public bool Equals(TerminalColor other)
        {
            return Kind == other.Kind
                && PaletteIndex == other.PaletteIndex
                && R == other.R
                && G == other.G
                && B == other.B
                && SemanticSlot == other.SemanticSlot;
        }

        public override bool Equals(object? obj) => obj is TerminalColor other && Equals(other);

        public override int GetHashCode() => HashCode.Combine(Kind, PaletteIndex, R, G, B, SemanticSlot);

        public static bool operator ==(TerminalColor left, TerminalColor right) => left.Equals(right);
        public static bool operator !=(TerminalColor left, TerminalColor right) => !left.Equals(right);

        public override string ToString()
        {
            return Kind switch
            {
                TerminalColorKind.Default => SemanticSlot.ToString(),
                TerminalColorKind.Indexed16 => $"Ansi16({PaletteIndex}:{SemanticSlot})",
                TerminalColorKind.Indexed256 => $"Ansi256({PaletteIndex}:{SemanticSlot})",
                TerminalColorKind.TrueColor => $"Rgb({R},{G},{B}:{SemanticSlot})",
                _ => SemanticSlot.ToString()
            };
        }
    }

    [Flags]
    public enum TerminalCellAttributes : ushort
    {
        None = 0,
        Bold = 1 << 0,
        Dim = 1 << 1,
        Italic = 1 << 2,
        Underline = 1 << 3,
        Blink = 1 << 4,
        Inverse = 1 << 5,
        Hidden = 1 << 6,
        Strikethrough = 1 << 7,
        WideTrailing = 1 << 8
    }

    /// <summary>
    /// Immutable visual attributes and semantic colors for a terminal cell.
    /// </summary>
    public readonly struct TerminalCellStyle : IEquatable<TerminalCellStyle>
    {
        public TerminalCellStyle(
            TerminalColor foreground,
            TerminalColor background,
            TerminalCellAttributes attributes)
        {
            Foreground = foreground;
            Background = background;
            Attributes = attributes;
        }

        public TerminalColor Foreground { get; }
        public TerminalColor Background { get; }
        public TerminalCellAttributes Attributes { get; }

        public static TerminalCellStyle Default { get; } =
            new TerminalCellStyle(TerminalColor.DefaultForeground, TerminalColor.DefaultBackground, TerminalCellAttributes.None);

        public bool IsDefault =>
            Foreground.IsDefault && Background.IsDefault && Attributes == TerminalCellAttributes.None;

        public TerminalCellStyle WithForeground(TerminalColor foreground) =>
            new TerminalCellStyle(foreground, Background, Attributes);

        public TerminalCellStyle WithBackground(TerminalColor background) =>
            new TerminalCellStyle(Foreground, background, Attributes);

        public TerminalCellStyle WithAttributes(TerminalCellAttributes attributes) =>
            new TerminalCellStyle(Foreground, Background, attributes);

        public TerminalCellStyle AddAttribute(TerminalCellAttributes flag) =>
            new TerminalCellStyle(Foreground, Background, Attributes | flag);

        public TerminalCellStyle RemoveAttribute(TerminalCellAttributes flag) =>
            new TerminalCellStyle(Foreground, Background, Attributes & ~flag);

        public bool Equals(TerminalCellStyle other)
        {
            return Foreground == other.Foreground
                && Background == other.Background
                && Attributes == other.Attributes;
        }

        public override bool Equals(object? obj) => obj is TerminalCellStyle other && Equals(other);

        public override int GetHashCode() => HashCode.Combine(Foreground, Background, Attributes);

        public static bool operator ==(TerminalCellStyle left, TerminalCellStyle right) => left.Equals(right);
        public static bool operator !=(TerminalCellStyle left, TerminalCellStyle right) => !left.Equals(right);
    }

    /// <summary>
    /// Single character cell inside a terminal screen row.
    /// </summary>
    public readonly struct TerminalCell : IEquatable<TerminalCell>
    {
        public TerminalCell(
            int runeValue,
            byte displayWidth,
            TerminalCellStyle style,
            string? combiningMarks = null)
        {
            RuneValue = runeValue;
            DisplayWidth = displayWidth;
            Style = style;
            CombiningMarks = string.IsNullOrEmpty(combiningMarks) ? null : combiningMarks;
        }

        public int RuneValue { get; }
        public byte DisplayWidth { get; }
        public TerminalCellStyle Style { get; }
        public string? CombiningMarks { get; }

        public bool IsWideLeading => DisplayWidth == 2 && (Style.Attributes & TerminalCellAttributes.WideTrailing) == 0;
        public bool IsWideContinuation => (Style.Attributes & TerminalCellAttributes.WideTrailing) != 0;

        public string Text
        {
            get
            {
                if (IsWideContinuation)
                {
                    return string.Empty;
                }

                int value = RuneValue == 0 ? ' ' : RuneValue;
                string baseText = Rune.IsValid(value) ? new Rune(value).ToString() : " ";
                return CombiningMarks == null ? baseText : baseText + CombiningMarks;
            }
        }

        public static TerminalCell Blank { get; } = CreateBlank(TerminalCellStyle.Default);

        public static TerminalCell CreateBlank(TerminalCellStyle style)
        {
            TerminalCellStyle clean = style.RemoveAttribute(TerminalCellAttributes.WideTrailing);
            return new TerminalCell(' ', 1, clean, null);
        }

        public static TerminalCell CreateContinuation(TerminalCellStyle style)
        {
            TerminalCellStyle trailing = style.AddAttribute(TerminalCellAttributes.WideTrailing);
            return new TerminalCell(0, 0, trailing, null);
        }

        public TerminalCell WithCombiningMark(Rune mark)
        {
            string updated = (CombiningMarks ?? string.Empty) + mark.ToString();
            return new TerminalCell(RuneValue, DisplayWidth, Style, updated);
        }

        public bool Equals(TerminalCell other)
        {
            return RuneValue == other.RuneValue
                && DisplayWidth == other.DisplayWidth
                && Style == other.Style
                && string.Equals(CombiningMarks, other.CombiningMarks, StringComparison.Ordinal);
        }

        public override bool Equals(object? obj) => obj is TerminalCell other && Equals(other);

        public override int GetHashCode() => HashCode.Combine(RuneValue, DisplayWidth, Style, CombiningMarks);

        public static bool operator ==(TerminalCell left, TerminalCell right) => left.Equals(right);
        public static bool operator !=(TerminalCell left, TerminalCell right) => !left.Equals(right);
    }

    /// <summary>
    /// Computes terminal column widths for Unicode scalar values (ASCII, Cyrillic/Ukrainian,
    /// combining marks, East Asian Wide/Fullwidth characters, and emoji).
    /// </summary>
    public static class UnicodeDisplayWidth
    {
        public static bool IsCombining(Rune rune)
        {
            int v = rune.Value;
            if (v == 0x200D || (v >= 0xFE00 && v <= 0xFE0F) || (v >= 0xE0100 && v <= 0xE01EF))
            {
                return true;
            }

            UnicodeCategory cat = Rune.GetUnicodeCategory(rune);
            return cat == UnicodeCategory.NonSpacingMark
                || cat == UnicodeCategory.EnclosingMark;
        }

        public static int GetDisplayWidth(Rune rune)
        {
            int v = rune.Value;
            if (v == 0)
            {
                return 0;
            }
            if (v < 0x20 || (v >= 0x7F && v < 0xA0))
            {
                return 0;
            }
            if (IsCombining(rune))
            {
                return 0;
            }
            if (v == 0x200B || v == 0x200C || v == 0xFEFF)
            {
                return 0;
            }

            // Common fast path: printable ASCII, Latin Extended, Cyrillic (U+0400..U+052F), box drawing.
            if (v < 0x1100)
            {
                return 1;
            }

            if (IsEastAsianWide(v))
            {
                return 2;
            }

            return 1;
        }

        private static bool IsEastAsianWide(int v)
        {
            return (v >= 0x1100 && v <= 0x115F)    // Hangul Jamo init
                || v == 0x2329 || v == 0x232A
                || (v >= 0x2E80 && v <= 0x303E)    // CJK Radicals / Symbols
                || (v >= 0x3040 && v <= 0xA4CF)    // Hiragana, Katakana, Bopomofo, CJK Unified
                || (v >= 0xAC00 && v <= 0xD7A3)    // Hangul Syllables
                || (v >= 0xF900 && v <= 0xFAFF)    // CJK Compatibility Ideographs
                || (v >= 0xFE10 && v <= 0xFE19)    // Vertical forms
                || (v >= 0xFE30 && v <= 0xFE6F)    // CJK Compatibility Forms
                || (v >= 0xFF01 && v <= 0xFF60)    // Fullwidth ASCII / Punctuation
                || (v >= 0xFFE0 && v <= 0xFFE6)    // Fullwidth Symbols
                || (v >= 0x1F300 && v <= 0x1FAFF)  // Emoji and Pictographs
                || (v >= 0x20000 && v <= 0x2FFFD)  // CJK Extension B-F
                || (v >= 0x30000 && v <= 0x3FFFD); // CJK Extension G+
        }
    }

    /// <summary>
    /// Immutable snapshot of one terminal row (scrollback or visible screen).
    /// </summary>
    public sealed class TerminalLineSnapshot
    {
        public TerminalLineSnapshot(long absoluteLineIndex, bool isWrapped, IReadOnlyList<TerminalCell> cells)
        {
            AbsoluteLineIndex = absoluteLineIndex;
            IsWrapped = isWrapped;
            Cells = cells ?? Array.Empty<TerminalCell>();
        }

        public long AbsoluteLineIndex { get; }
        public bool IsWrapped { get; }
        public IReadOnlyList<TerminalCell> Cells { get; }

        public string GetPlainText(bool trimTrailingSpaces = true)
        {
            if (Cells.Count == 0)
            {
                return string.Empty;
            }

            int lastIndex = Cells.Count - 1;
            if (trimTrailingSpaces)
            {
                while (lastIndex >= 0)
                {
                    TerminalCell cell = Cells[lastIndex];
                    if (cell.IsWideContinuation)
                    {
                        lastIndex--;
                        continue;
                    }
                    if ((cell.RuneValue == 0 || cell.RuneValue == ' ') && cell.CombiningMarks == null)
                    {
                        lastIndex--;
                        continue;
                    }
                    break;
                }
            }

            if (lastIndex < 0)
            {
                return string.Empty;
            }

            var sb = new StringBuilder(lastIndex + 1);
            for (int i = 0; i <= lastIndex; i++)
            {
                TerminalCell cell = Cells[i];
                if (cell.IsWideContinuation)
                {
                    continue;
                }
                sb.Append(cell.Text);
            }

            return sb.ToString();
        }
    }
}
