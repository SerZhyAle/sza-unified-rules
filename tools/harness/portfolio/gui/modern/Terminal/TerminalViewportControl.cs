#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Framework-independent virtual keys translated into VT/xterm terminal input sequences.
    /// </summary>
    public enum TerminalVirtualKey
    {
        None = 0,
        Up,
        Down,
        Left,
        Right,
        Enter,
        Escape,
        Tab,
        Backspace,
        Insert,
        Delete,
        Home,
        End,
        PageUp,
        PageDown,
        F1,
        F2,
        F3,
        F4,
        F5,
        F6,
        F7,
        F8,
        F9,
        F10,
        F11,
        F12,
        Space,
        A, B, C, D, E, F, G, H, I, J, K, L, M,
        N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
        D0, D1, D2, D3, D4, D5, D6, D7, D8, D9,
        OemOpenBrackets,
        OemPipe,
        OemCloseBrackets,
        OemMinus,
        Oem2
    }

    [Flags]
    public enum TerminalKeyModifiers : byte
    {
        None = 0,
        Shift = 1,
        Alt = 2,
        Control = 4
    }

    /// <summary>
    /// Translates interactive keyboard events and Unicode/IME text (including Cyrillic/Ukrainian)
    /// into VT100/xterm byte-ready strings for ConPTY sessions.
    /// </summary>
    public static class TerminalKeyTranslator
    {
        public static bool IsCopyShortcut(TerminalVirtualKey key, TerminalKeyModifiers modifiers, bool hasSelection)
        {
            bool ctrl = (modifiers & TerminalKeyModifiers.Control) != 0;
            bool shift = (modifiers & TerminalKeyModifiers.Shift) != 0;
            bool alt = (modifiers & TerminalKeyModifiers.Alt) != 0;
            if (alt)
            {
                return false;
            }
            if (ctrl && shift && key == TerminalVirtualKey.C)
            {
                return true;
            }
            if (ctrl && !shift && key == TerminalVirtualKey.Insert)
            {
                return true;
            }
            return ctrl && !shift && key == TerminalVirtualKey.C && hasSelection;
        }

        public static bool IsPasteShortcut(TerminalVirtualKey key, TerminalKeyModifiers modifiers)
        {
            bool ctrl = (modifiers & TerminalKeyModifiers.Control) != 0;
            bool shift = (modifiers & TerminalKeyModifiers.Shift) != 0;
            bool alt = (modifiers & TerminalKeyModifiers.Alt) != 0;
            if (alt)
            {
                return false;
            }
            return (ctrl && key == TerminalVirtualKey.V)
                || (shift && !ctrl && key == TerminalVirtualKey.Insert);
        }

        public static bool IsSearchShortcut(TerminalVirtualKey key, TerminalKeyModifiers modifiers)
        {
            bool ctrl = (modifiers & TerminalKeyModifiers.Control) != 0;
            bool alt = (modifiers & TerminalKeyModifiers.Alt) != 0;
            return ctrl && !alt && key == TerminalVirtualKey.F;
        }

        /// <summary>
        /// Computes the xterm modifier parameter (1 + Shift:1 + Alt:2 + Ctrl:4), or 0 when unmodified.
        /// </summary>
        public static int GetXtermModifierParam(TerminalKeyModifiers modifiers)
        {
            int mask = 0;
            if ((modifiers & TerminalKeyModifiers.Shift) != 0) mask |= 1;
            if ((modifiers & TerminalKeyModifiers.Alt) != 0) mask |= 2;
            if ((modifiers & TerminalKeyModifiers.Control) != 0) mask |= 4;
            return mask == 0 ? 0 : (1 + mask);
        }

        /// <summary>
        /// Translates a non-text key press (or Ctrl/Alt chord) into its VT/xterm sequence.
        /// Returns <c>null</c> when the key should be handled as text input instead.
        /// </summary>
        public static string? TranslateKey(
            TerminalVirtualKey key,
            TerminalKeyModifiers modifiers,
            bool applicationCursorKeysMode = false)
        {
            bool shift = (modifiers & TerminalKeyModifiers.Shift) != 0;
            bool alt = (modifiers & TerminalKeyModifiers.Alt) != 0;
            bool ctrl = (modifiers & TerminalKeyModifiers.Control) != 0;
            int xtermMod = GetXtermModifierParam(modifiers);

            switch (key)
            {
                case TerminalVirtualKey.Up:
                    return EncodeCursorOrNav('A', xtermMod, applicationCursorKeysMode);
                case TerminalVirtualKey.Down:
                    return EncodeCursorOrNav('B', xtermMod, applicationCursorKeysMode);
                case TerminalVirtualKey.Right:
                    return EncodeCursorOrNav('C', xtermMod, applicationCursorKeysMode);
                case TerminalVirtualKey.Left:
                    return EncodeCursorOrNav('D', xtermMod, applicationCursorKeysMode);
                case TerminalVirtualKey.Home:
                    return EncodeCursorOrNav('H', xtermMod, applicationCursorKeysMode);
                case TerminalVirtualKey.End:
                    return EncodeCursorOrNav('F', xtermMod, applicationCursorKeysMode);

                case TerminalVirtualKey.Enter:
                    return alt ? "\x1B\r" : "\r";
                case TerminalVirtualKey.Escape:
                    return alt ? "\x1B\x1B" : "\x1B";
                case TerminalVirtualKey.Tab:
                    if (shift) return alt ? "\x1B\x1B[Z" : "\x1B[Z";
                    return alt ? "\x1B\t" : "\t";
                case TerminalVirtualKey.Backspace:
                    string bs = ctrl ? "\x08" : "\x7F";
                    return alt ? "\x1B" + bs : bs;

                case TerminalVirtualKey.Insert:
                    return EncodeTilde(2, xtermMod);
                case TerminalVirtualKey.Delete:
                    return EncodeTilde(3, xtermMod);
                case TerminalVirtualKey.PageUp:
                    return EncodeTilde(5, xtermMod);
                case TerminalVirtualKey.PageDown:
                    return EncodeTilde(6, xtermMod);

                case TerminalVirtualKey.F1:
                    return EncodeSs3OrModified('P', xtermMod);
                case TerminalVirtualKey.F2:
                    return EncodeSs3OrModified('Q', xtermMod);
                case TerminalVirtualKey.F3:
                    return EncodeSs3OrModified('R', xtermMod);
                case TerminalVirtualKey.F4:
                    return EncodeSs3OrModified('S', xtermMod);
                case TerminalVirtualKey.F5:
                    return EncodeTilde(15, xtermMod);
                case TerminalVirtualKey.F6:
                    return EncodeTilde(17, xtermMod);
                case TerminalVirtualKey.F7:
                    return EncodeTilde(18, xtermMod);
                case TerminalVirtualKey.F8:
                    return EncodeTilde(19, xtermMod);
                case TerminalVirtualKey.F9:
                    return EncodeTilde(20, xtermMod);
                case TerminalVirtualKey.F10:
                    return EncodeTilde(21, xtermMod);
                case TerminalVirtualKey.F11:
                    return EncodeTilde(23, xtermMod);
                case TerminalVirtualKey.F12:
                    return EncodeTilde(24, xtermMod);
            }

            if (ctrl)
            {
                if (key >= TerminalVirtualKey.A && key <= TerminalVirtualKey.Z)
                {
                    char ctrlChar = (char)(1 + (key - TerminalVirtualKey.A));
                    return alt ? "\x1B" + ctrlChar : ctrlChar.ToString();
                }

                char? specialCtrl = key switch
                {
                    TerminalVirtualKey.Space => '\x00',
                    TerminalVirtualKey.D2 => '\x00',
                    TerminalVirtualKey.OemOpenBrackets => '\x1B',
                    TerminalVirtualKey.OemPipe => '\x1C',
                    TerminalVirtualKey.OemCloseBrackets => '\x1D',
                    TerminalVirtualKey.D6 => '\x1E',
                    TerminalVirtualKey.OemMinus => '\x1F',
                    TerminalVirtualKey.Oem2 => '\x1F',
                    _ => null
                };

                if (specialCtrl.HasValue)
                {
                    return alt ? "\x1B" + specialCtrl.Value : specialCtrl.Value.ToString();
                }
            }

            return null;
        }

        /// <summary>
        /// Translates committed Unicode/IME text (including Cyrillic/Ukrainian, combining marks,
        /// CJK, and emoji) into PTY input while ignoring C0 control characters handled by key events.
        /// </summary>
        public static string? TranslateTextInput(string? text, bool altPressed = false)
        {
            if (string.IsNullOrEmpty(text))
            {
                return null;
            }

            if (text.Length == 1 && (text[0] < 0x20 || text[0] == 0x7F))
            {
                return null;
            }

            return altPressed ? "\x1B" + text : text;
        }

        private static string EncodeCursorOrNav(char finalChar, int xtermMod, bool applicationMode)
        {
            if (xtermMod > 0)
            {
                return $"\x1B[1;{xtermMod}{finalChar}";
            }
            return applicationMode ? $"\x1BO{finalChar}" : $"\x1B[{finalChar}";
        }

        private static string EncodeSs3OrModified(char finalChar, int xtermMod)
        {
            if (xtermMod > 0)
            {
                return $"\x1B[1;{xtermMod}{finalChar}";
            }
            return $"\x1BO{finalChar}";
        }

        private static string EncodeTilde(int code, int xtermMod)
        {
            if (xtermMod > 0)
            {
                return $"\x1B[{code};{xtermMod}~";
            }
            return $"\x1B[{code}~";
        }
    }

    /// <summary>
    /// Details presented to the owner when pasting multi-line text into an interactive terminal.
    /// </summary>
    public sealed class TerminalPasteConfirmationRequest
    {
        public TerminalPasteConfirmationRequest(
            string rawText,
            int lineCount,
            int charCount,
            bool bracketedPasteMode,
            string preview)
        {
            RawText = rawText;
            LineCount = lineCount;
            CharCount = charCount;
            BracketedPasteMode = bracketedPasteMode;
            Preview = preview;
        }

        public string RawText { get; }
        public int LineCount { get; }
        public int CharCount { get; }
        public bool BracketedPasteMode { get; }
        public string Preview { get; }
    }

    /// <summary>
    /// Result of evaluating a clipboard paste against bracketed-paste and multi-line safety rules.
    /// </summary>
    public sealed class TerminalPasteEvaluation
    {
        public TerminalPasteEvaluation(
            bool allowed,
            bool requiresConfirmation,
            bool wasBracketed,
            int lineCount,
            string? payload,
            string? reason)
        {
            Allowed = allowed;
            RequiresConfirmation = requiresConfirmation;
            WasBracketed = wasBracketed;
            LineCount = lineCount;
            Payload = payload;
            Reason = reason;
        }

        public bool Allowed { get; }
        public bool RequiresConfirmation { get; }
        public bool WasBracketed { get; }
        public int LineCount { get; }
        public string? Payload { get; }
        public string? Reason { get; }
    }

    /// <summary>
    /// Guards clipboard pastes so multi-line text is never injected/auto-executed without explicit
    /// owner confirmation, and bracketed-paste payloads cannot break out of ESC[200~ .. ESC[201~.
    /// </summary>
    public static class TerminalPasteGuard
    {
        public const string BracketedPasteStart = "\x1B[200~";
        public const string BracketedPasteEnd = "\x1B[201~";

        public static bool RequiresConfirmation(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return false;
            }
            return text.IndexOf('\n') >= 0 || text.IndexOf('\r') >= 0;
        }

        public static int CountLines(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return 0;
            }

            int lines = 1;
            for (int i = 0; i < text.Length; i++)
            {
                if (text[i] == '\r')
                {
                    lines++;
                    if (i + 1 < text.Length && text[i + 1] == '\n')
                    {
                        i++;
                    }
                }
                else if (text[i] == '\n')
                {
                    lines++;
                }
            }
            return lines;
        }

        public static string BuildPreview(string? text, int maxLines = 4, int maxChars = 240)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }

            string normalized = text.Replace("\r\n", "\n").Replace('\r', '\n');
            string[] split = normalized.Split('\n');
            int take = Math.Min(Math.Max(1, maxLines), split.Length);
            var sb = new StringBuilder();
            for (int i = 0; i < take; i++)
            {
                if (i > 0)
                {
                    sb.AppendLine();
                }
                sb.Append(split[i]);
            }

            if (split.Length > take)
            {
                sb.AppendLine();
                sb.Append($".. ({split.Length - take} more line(s))");
            }

            string preview = sb.ToString();
            if (preview.Length > maxChars && maxChars > 4)
            {
                return preview.Substring(0, maxChars - 2) + "..";
            }
            return preview;
        }

        public static string SanitizeForBracketedPaste(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }
            return text
                .Replace(BracketedPasteStart, string.Empty, StringComparison.Ordinal)
                .Replace(BracketedPasteEnd, string.Empty, StringComparison.Ordinal);
        }

        public static string NormalizeLineEndingsForPty(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }
            return text.Replace("\r\n", "\r").Replace('\n', '\r');
        }

        /// <summary>
        /// Evaluates and formats a clipboard paste payload. Fails closed whenever multi-line or
        /// newline-bearing text lacks <paramref name="ownerConfirmed"/> == <c>true</c>.
        /// </summary>
        public static TerminalPasteEvaluation PreparePastePayload(
            string? rawClipboardText,
            bool bracketedPasteMode,
            bool ownerConfirmed)
        {
            if (string.IsNullOrEmpty(rawClipboardText))
            {
                return new TerminalPasteEvaluation(false, false, false, 0, null, "Clipboard is empty.");
            }

            bool needsConfirm = RequiresConfirmation(rawClipboardText);
            int lineCount = CountLines(rawClipboardText);
            if (needsConfirm && !ownerConfirmed)
            {
                return new TerminalPasteEvaluation(
                    allowed: false,
                    requiresConfirmation: true,
                    wasBracketed: bracketedPasteMode,
                    lineCount: lineCount,
                    payload: null,
                    reason: "Multi-line paste requires explicit confirmation.");
            }

            if (bracketedPasteMode)
            {
                string sanitized = SanitizeForBracketedPaste(rawClipboardText);
                string normalized = NormalizeLineEndingsForPty(sanitized);
                return new TerminalPasteEvaluation(
                    allowed: true,
                    requiresConfirmation: needsConfirm,
                    wasBracketed: true,
                    lineCount: lineCount,
                    payload: BracketedPasteStart + normalized + BracketedPasteEnd,
                    reason: null);
            }

            string plainPayload = NormalizeLineEndingsForPty(rawClipboardText);
            return new TerminalPasteEvaluation(
                allowed: true,
                requiresConfirmation: needsConfirm,
                wasBracketed: false,
                lineCount: lineCount,
                payload: plainPayload,
                reason: null);
        }
    }

    public readonly struct TerminalGridPoint : IComparable<TerminalGridPoint>, IEquatable<TerminalGridPoint>
    {
        public TerminalGridPoint(long absoluteLine, int column)
        {
            AbsoluteLine = absoluteLine;
            Column = column;
        }

        public long AbsoluteLine { get; }
        public int Column { get; }

        public int CompareTo(TerminalGridPoint other)
        {
            int lineCmp = AbsoluteLine.CompareTo(other.AbsoluteLine);
            return lineCmp != 0 ? lineCmp : Column.CompareTo(other.Column);
        }

        public bool Equals(TerminalGridPoint other) => AbsoluteLine == other.AbsoluteLine && Column == other.Column;
        public override bool Equals(object? obj) => obj is TerminalGridPoint other && Equals(other);
        public override int GetHashCode() => HashCode.Combine(AbsoluteLine, Column);
        public static bool operator ==(TerminalGridPoint left, TerminalGridPoint right) => left.Equals(right);
        public static bool operator !=(TerminalGridPoint left, TerminalGridPoint right) => !left.Equals(right);
    }

    public readonly struct TerminalSelectionRange : IEquatable<TerminalSelectionRange>
    {
        public TerminalSelectionRange(TerminalGridPoint start, TerminalGridPoint end)
        {
            if (start.CompareTo(end) <= 0)
            {
                Start = start;
                End = end;
            }
            else
            {
                Start = end;
                End = start;
            }
        }

        public TerminalGridPoint Start { get; }
        public TerminalGridPoint End { get; }

        public bool Contains(long absoluteLine, int column)
        {
            if (absoluteLine < Start.AbsoluteLine || absoluteLine > End.AbsoluteLine)
            {
                return false;
            }
            if (Start.AbsoluteLine == End.AbsoluteLine)
            {
                return column >= Start.Column && column <= End.Column;
            }
            if (absoluteLine == Start.AbsoluteLine)
            {
                return column >= Start.Column;
            }
            if (absoluteLine == End.AbsoluteLine)
            {
                return column <= End.Column;
            }
            return true;
        }

        public bool Equals(TerminalSelectionRange other) => Start == other.Start && End == other.End;
        public override bool Equals(object? obj) => obj is TerminalSelectionRange other && Equals(other);
        public override int GetHashCode() => HashCode.Combine(Start, End);
    }

    /// <summary>
    /// Tracks mouse/keyboard cell selection across scrollback and visible rows.
    /// </summary>
    public sealed class TerminalSelectionModel
    {
        private TerminalGridPoint? _anchor;
        private TerminalGridPoint? _active;

        public bool HasSelection => _anchor.HasValue && _active.HasValue;

        public TerminalSelectionRange? Range =>
            HasSelection ? new TerminalSelectionRange(_anchor!.Value, _active!.Value) : null;

        public event EventHandler? SelectionChanged;

        public void BeginSelection(long absoluteLine, int column)
        {
            var point = new TerminalGridPoint(absoluteLine, Math.Max(0, column));
            _anchor = point;
            _active = point;
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateSelection(long absoluteLine, int column)
        {
            if (!_anchor.HasValue)
            {
                BeginSelection(absoluteLine, column);
                return;
            }
            var point = new TerminalGridPoint(absoluteLine, Math.Max(0, column));
            if (_active.HasValue && _active.Value == point)
            {
                return;
            }
            _active = point;
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SelectRange(TerminalGridPoint start, TerminalGridPoint end)
        {
            _anchor = start;
            _active = end;
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SelectLine(long absoluteLine, int maxColumn)
        {
            _anchor = new TerminalGridPoint(absoluteLine, 0);
            _active = new TerminalGridPoint(absoluteLine, Math.Max(0, maxColumn));
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SelectWord(TerminalLineSnapshot line, int column)
        {
            if (line == null || line.Cells.Count == 0)
            {
                return;
            }

            int clamped = Math.Clamp(column, 0, line.Cells.Count - 1);
            if (line.Cells[clamped].IsWideContinuation && clamped > 0)
            {
                clamped--;
            }

            bool isWord = IsWordCell(line.Cells[clamped]);
            int start = clamped;
            while (start > 0 && IsWordCell(line.Cells[start - 1]) == isWord)
            {
                start--;
            }

            int end = clamped;
            while (end + 1 < line.Cells.Count && IsWordCell(line.Cells[end + 1]) == isWord)
            {
                end++;
            }

            _anchor = new TerminalGridPoint(line.AbsoluteLineIndex, start);
            _active = new TerminalGridPoint(line.AbsoluteLineIndex, end);
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public void Clear()
        {
            if (!HasSelection)
            {
                return;
            }
            _anchor = null;
            _active = null;
            SelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        public bool IsCellSelected(long absoluteLine, int column)
        {
            return Range.HasValue && Range.Value.Contains(absoluteLine, column);
        }

        public string ExtractSelectedText(IReadOnlyList<TerminalLineSnapshot> allLines)
        {
            TerminalSelectionRange? range = Range;
            if (!range.HasValue || allLines == null || allLines.Count == 0)
            {
                return string.Empty;
            }

            TerminalSelectionRange r = range.Value;
            var sb = new StringBuilder();
            bool wroteAny = false;
            bool previousWrapped = false;

            for (int i = 0; i < allLines.Count; i++)
            {
                TerminalLineSnapshot line = allLines[i];
                if (line.AbsoluteLineIndex < r.Start.AbsoluteLine)
                {
                    continue;
                }
                if (line.AbsoluteLineIndex > r.End.AbsoluteLine)
                {
                    break;
                }

                if (wroteAny && !previousWrapped)
                {
                    sb.Append('\n');
                }

                int startCol = line.AbsoluteLineIndex == r.Start.AbsoluteLine ? Math.Max(0, r.Start.Column) : 0;
                int endCol = line.AbsoluteLineIndex == r.End.AbsoluteLine
                    ? Math.Min(line.Cells.Count - 1, r.End.Column)
                    : line.Cells.Count - 1;

                var lineSb = new StringBuilder();
                for (int c = startCol; c <= endCol && c < line.Cells.Count; c++)
                {
                    TerminalCell cell = line.Cells[c];
                    if (cell.IsWideContinuation)
                    {
                        continue;
                    }
                    lineSb.Append(cell.Text);
                }

                string fragment = lineSb.ToString();
                if (!line.IsWrapped || line.AbsoluteLineIndex == r.End.AbsoluteLine)
                {
                    fragment = fragment.TrimEnd(' ');
                }

                sb.Append(fragment);
                wroteAny = true;
                previousWrapped = line.IsWrapped;
            }

            return sb.ToString();
        }

        private static bool IsWordCell(TerminalCell cell)
        {
            if (cell.IsWideContinuation)
            {
                return true;
            }
            int v = cell.RuneValue;
            if (v <= 0 || v == ' ')
            {
                return false;
            }
            if (!Rune.IsValid(v))
            {
                return false;
            }
            var rune = new Rune(v);
            return Rune.IsLetterOrDigit(rune) || v == '_' || v == '-' || v == '.' || v == '/' || v == '\\' || v == ':';
        }
    }

    public sealed class TerminalInputProducedEventArgs : EventArgs
    {
        public TerminalInputProducedEventArgs(string payload, string source)
        {
            Payload = payload;
            Source = source;
        }

        public string Payload { get; }
        public string Source { get; }
    }

    public sealed class TerminalViewportResizedEventArgs : EventArgs
    {
        public TerminalViewportResizedEventArgs(int columns, int rows)
        {
            Columns = columns;
            Rows = rows;
        }

        public int Columns { get; }
        public int Rows { get; }
    }

    public sealed class TerminalLinkClickEventArgs : EventArgs
    {
        public TerminalLinkClickEventArgs(long absoluteLine, int column, string lineText)
        {
            AbsoluteLine = absoluteLine;
            Column = column;
            LineText = lineText;
        }

        public long AbsoluteLine { get; }
        public int Column { get; }
        public string LineText { get; }
    }

    /// <summary>
    /// Pure-.NET controller backing <c>TerminalViewportControl</c>.
    /// Coordinates buffer snapshots, dirty-line consumption, scrollback offset, keyboard/IME
    /// input forwarding, fail-safe paste confirmation, selection copy, and search navigation.
    /// </summary>
    public sealed class TerminalViewportController : IDisposable
    {
        private readonly TerminalScreenBuffer _buffer;
        private readonly TerminalSelectionModel _selection = new TerminalSelectionModel();
        private readonly TerminalScrollbackSearchEngine _searchEngine;
        private TerminalSession? _session;
        private TerminalMetricsSnapshot _metrics;
        private int _scrollOffsetFromBottom;
        private bool _forceFullRedraw = true;
        private bool _disposed;

        public TerminalViewportController(
            TerminalScreenBuffer buffer,
            TerminalSession? session = null,
            TerminalMetricsSnapshot? metrics = null)
        {
            _buffer = buffer ?? throw new ArgumentNullException(nameof(buffer));
            _session = session;
            _metrics = metrics ?? TerminalMetricsSnapshot.FromDensity(isComfortable: false, 1.0);
            _searchEngine = new TerminalScrollbackSearchEngine(_buffer);

            _buffer.Changed += OnBufferChanged;
            _selection.SelectionChanged += (_, _) => RaiseRenderRequested();
            _searchEngine.ResultsChanged += (_, _) => RaiseRenderRequested();
            _searchEngine.ActiveMatchChanged += OnActiveSearchMatchChanged;
        }

        public TerminalScreenBuffer Buffer => _buffer;
        public TerminalSession? Session => _session;
        public TerminalSelectionModel Selection => _selection;
        public TerminalScrollbackSearchEngine SearchEngine => _searchEngine;
        public TerminalMetricsSnapshot Metrics => _metrics;

        public int ScrollOffsetFromBottom => _scrollOffsetFromBottom;
        public bool FollowTail => _scrollOffsetFromBottom == 0;

        public event EventHandler? RenderRequested;
        public event EventHandler<TerminalInputProducedEventArgs>? InputProduced;
        public event EventHandler<string>? CopyRequested;
        public event EventHandler? SearchRequested;
        public event EventHandler<TerminalViewportResizedEventArgs>? ViewportResized;
        public event EventHandler<TerminalLinkClickEventArgs>? LinkClickRequested;

        public void AttachSession(TerminalSession? session)
        {
            _session = session;
            _forceFullRedraw = true;
            RaiseRenderRequested();
        }

        public void UpdateMetrics(TerminalMetricsSnapshot metrics)
        {
            _metrics = metrics ?? throw new ArgumentNullException(nameof(metrics));
            _forceFullRedraw = true;
            RaiseRenderRequested();
        }

        public void InvalidateAll()
        {
            _forceFullRedraw = true;
            RaiseRenderRequested();
        }

        public TerminalDirtySnapshot ConsumePendingDirtyRender(out bool forceFullRedraw)
        {
            TerminalDirtySnapshot snapshot = _buffer.ConsumeDirtyState();
            forceFullRedraw = _forceFullRedraw || snapshot.FullRedraw;
            _forceFullRedraw = false;
            ClampScrollOffset(snapshot.ScrollbackCount);
            return snapshot;
        }

        public IReadOnlyList<TerminalLineSnapshot> GetViewportLines()
        {
            if (_buffer.IsAlternateScreen)
            {
                _scrollOffsetFromBottom = 0;
                return _buffer.GetVisibleLinesSnapshot();
            }

            IReadOnlyList<TerminalLineSnapshot> allLines = _buffer.GetAllLinesSnapshot(includeAlternateWhenActive: false);
            int rows = _buffer.Rows;
            int maxOffset = Math.Max(0, allLines.Count - rows);
            _scrollOffsetFromBottom = Math.Clamp(_scrollOffsetFromBottom, 0, maxOffset);

            int start = Math.Max(0, allLines.Count - rows - _scrollOffsetFromBottom);
            int count = Math.Min(rows, allLines.Count - start);
            var view = new List<TerminalLineSnapshot>(count);
            for (int i = 0; i < count; i++)
            {
                view.Add(allLines[start + i]);
            }
            return view;
        }

        public void ScrollByLines(int deltaLines)
        {
            if (_buffer.IsAlternateScreen || deltaLines == 0)
            {
                return;
            }

            int maxOffset = _buffer.ScrollbackCount;
            // Negative deltaLines scrolls up into history (increasing ScrollOffsetFromBottom).
            int next = Math.Clamp(_scrollOffsetFromBottom - deltaLines, 0, maxOffset);
            if (next != _scrollOffsetFromBottom)
            {
                _scrollOffsetFromBottom = next;
                _forceFullRedraw = true;
                RaiseRenderRequested();
            }
        }

        public void ScrollToBottom()
        {
            if (_scrollOffsetFromBottom != 0)
            {
                _scrollOffsetFromBottom = 0;
                _forceFullRedraw = true;
                RaiseRenderRequested();
            }
        }

        public void ScrollToAbsoluteLine(long absoluteLineIndex)
        {
            if (_buffer.IsAlternateScreen)
            {
                return;
            }

            IReadOnlyList<TerminalLineSnapshot> allLines = _buffer.GetAllLinesSnapshot(includeAlternateWhenActive: false);
            if (allLines.Count == 0)
            {
                return;
            }

            long firstAbs = allLines[0].AbsoluteLineIndex;
            int rowPos = (int)Math.Clamp(absoluteLineIndex - firstAbs, 0, allLines.Count - 1);
            int visibleRows = _buffer.Rows;
            int targetStart = Math.Clamp(rowPos - (visibleRows / 2), 0, Math.Max(0, allLines.Count - visibleRows));
            int offsetFromBottom = Math.Max(0, allLines.Count - visibleRows - targetStart);
            if (offsetFromBottom != _scrollOffsetFromBottom)
            {
                _scrollOffsetFromBottom = offsetFromBottom;
                _forceFullRedraw = true;
                RaiseRenderRequested();
            }
        }

        public bool HandleKey(TerminalVirtualKey key, TerminalKeyModifiers modifiers)
        {
            if (TerminalKeyTranslator.IsSearchShortcut(key, modifiers))
            {
                SearchRequested?.Invoke(this, EventArgs.Empty);
                return true;
            }

            if (TerminalKeyTranslator.IsCopyShortcut(key, modifiers, _selection.HasSelection))
            {
                CopySelection();
                return true;
            }

            if (key == TerminalVirtualKey.PageUp && (modifiers & TerminalKeyModifiers.Shift) != 0 && !_buffer.IsAlternateScreen)
            {
                ScrollByLines(-Math.Max(1, _buffer.Rows - 1));
                return true;
            }

            if (key == TerminalVirtualKey.PageDown && (modifiers & TerminalKeyModifiers.Shift) != 0 && !_buffer.IsAlternateScreen)
            {
                ScrollByLines(Math.Max(1, _buffer.Rows - 1));
                return true;
            }

            string? seq = TerminalKeyTranslator.TranslateKey(key, modifiers, _buffer.ApplicationCursorKeysMode);
            if (seq == null)
            {
                return false;
            }

            EmitInput(seq, "keyboard");
            ScrollToBottom();
            return true;
        }

        public bool HandleTextInput(string? text, bool altPressed = false)
        {
            string? payload = TerminalKeyTranslator.TranslateTextInput(text, altPressed);
            if (payload == null)
            {
                return false;
            }
            EmitInput(payload, "text");
            ScrollToBottom();
            return true;
        }

        /// <summary>
        /// Evaluates a clipboard paste and forwards it only when safe. Multi-line text fails closed
        /// if <paramref name="confirmMultiLine"/> is null or returns <c>false</c>.
        /// </summary>
        public TerminalPasteEvaluation RequestPaste(
            string? rawClipboardText,
            Func<TerminalPasteConfirmationRequest, bool>? confirmMultiLine)
        {
            bool bracketed = _buffer.BracketedPasteMode;
            bool needsConfirm = TerminalPasteGuard.RequiresConfirmation(rawClipboardText);
            bool ownerConfirmed = false;

            if (needsConfirm && confirmMultiLine != null && rawClipboardText != null)
            {
                var req = new TerminalPasteConfirmationRequest(
                    rawClipboardText,
                    TerminalPasteGuard.CountLines(rawClipboardText),
                    rawClipboardText.Length,
                    bracketed,
                    TerminalPasteGuard.BuildPreview(rawClipboardText));
                ownerConfirmed = confirmMultiLine(req);
            }

            TerminalPasteEvaluation eval = TerminalPasteGuard.PreparePastePayload(rawClipboardText, bracketed, ownerConfirmed);
            if (eval.Allowed && !string.IsNullOrEmpty(eval.Payload))
            {
                EmitInput(eval.Payload, "paste");
                ScrollToBottom();
            }
            return eval;
        }

        public string CopySelection()
        {
            if (!_selection.HasSelection)
            {
                return string.Empty;
            }

            IReadOnlyList<TerminalLineSnapshot> all = _buffer.GetAllLinesSnapshot(includeAlternateWhenActive: true);
            string selected = _selection.ExtractSelectedText(all);
            if (selected.Length > 0)
            {
                CopyRequested?.Invoke(this, selected);
            }
            return selected;
        }

        public void RequestResize(double viewportWidthDip, double viewportHeightDip)
        {
            (int cols, int rows) = _metrics.ComputeGridDimensions(viewportWidthDip, viewportHeightDip);
            if (cols == _buffer.Columns && rows == _buffer.Rows)
            {
                return;
            }

            _buffer.Resize(cols, rows);
            if (_session != null && _session.IsAlive)
            {
                _session.Resize(cols, rows);
            }
            _forceFullRedraw = true;
            ViewportResized?.Invoke(this, new TerminalViewportResizedEventArgs(cols, rows));
        }

        public void RaiseLinkClick(long absoluteLine, int column, string lineText)
        {
            LinkClickRequested?.Invoke(this, new TerminalLinkClickEventArgs(absoluteLine, column, lineText));
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _buffer.Changed -= OnBufferChanged;
            _searchEngine.ActiveMatchChanged -= OnActiveSearchMatchChanged;
        }

        private void EmitInput(string payload, string source)
        {
            if (_session != null && _session.IsAlive)
            {
                _session.WriteInput(payload, source);
            }
            InputProduced?.Invoke(this, new TerminalInputProducedEventArgs(payload, source));
        }

        private void OnBufferChanged(object? sender, TerminalBufferChangedEventArgs e)
        {
            RaiseRenderRequested();
        }

        private void OnActiveSearchMatchChanged(object? sender, TerminalScrollbackSearchMatch? match)
        {
            if (match.HasValue)
            {
                ScrollToAbsoluteLine(match.Value.AbsoluteLineIndex);
            }
            RaiseRenderRequested();
        }

        private void ClampScrollOffset(int scrollbackCount)
        {
            if (_buffer.IsAlternateScreen)
            {
                _scrollOffsetFromBottom = 0;
            }
            else if (_scrollOffsetFromBottom > scrollbackCount)
            {
                _scrollOffsetFromBottom = scrollbackCount;
            }
        }

        private void RaiseRenderRequested()
        {
            RenderRequested?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Interactive, DPI-aware WPF terminal viewport rendering dirty lines from a
    /// <see cref="TerminalScreenBuffer"/> using <see cref="TerminalThemePalette"/> (<c>Sza.UiKit</c>
    /// tokens), supporting keyboard/Cyrillic/IME input, mouse text selection, bracketed safe
    /// Copy/Paste, and incremental scrollback search highlighting.
    /// </summary>
    public sealed class TerminalViewportControl : FrameworkElement, IDisposable
    {
        private readonly TerminalThemePalette _palette;
        private readonly TerminalViewportController _controller;
        private readonly Func<TerminalPasteConfirmationRequest, bool>? _customPasteConfirm;
        private DrawingGroup?[] _rowCache = Array.Empty<DrawingGroup?>();
        private bool _isSelecting;
        private bool _renderScheduled;
        private bool _disposed;
        private string _accessibleName = "Terminal viewport";
        private string _automationId = "pqshell.terminal.viewport";

        public TerminalViewportControl(
            TerminalScreenBuffer buffer,
            TerminalThemePalette palette,
            TerminalSession? session = null,
            Func<TerminalPasteConfirmationRequest, bool>? multiLinePasteConfirm = null)
        {
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _controller = new TerminalViewportController(buffer, session, _palette.Metrics);
            _customPasteConfirm = multiLinePasteConfirm;

            Focusable = true;
            FocusVisualStyle = null;
            ClipToBounds = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            Cursor = Cursors.IBeam;

            InputMethod.SetIsInputMethodEnabled(this, true);
            AutomationProperties.SetName(this, _accessibleName);
            AutomationProperties.SetAutomationId(this, _automationId);
            AutomationProperties.SetHelpText(this, "Interactive terminal. Use Ctrl+F to search, Ctrl+Shift+C to copy, Ctrl+V to paste.");

            _controller.RenderRequested += OnRenderRequested;
            _controller.CopyRequested += OnCopyRequested;
            _palette.Changed += OnPaletteChanged;

            SizeChanged += OnViewportSizeChanged;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        public TerminalViewportController Controller => _controller;
        public TerminalThemePalette Palette => _palette;
        public TerminalScrollbackSearchEngine SearchEngine => _controller.SearchEngine;
        public int ViewportColumns => _controller.Buffer.Columns;
        public int ViewportRows => _controller.Buffer.Rows;

        public string AccessibleName
        {
            get => _accessibleName;
            set
            {
                _accessibleName = string.IsNullOrWhiteSpace(value) ? "Terminal viewport" : value;
                AutomationProperties.SetName(this, _accessibleName);
            }
        }

        public string TerminalAutomationId
        {
            get => _automationId;
            set
            {
                _automationId = string.IsNullOrWhiteSpace(value) ? "pqshell.terminal.viewport" : value;
                AutomationProperties.SetAutomationId(this, _automationId);
            }
        }

        public void AttachSession(TerminalSession? session) => _controller.AttachSession(session);

        public void ExecutePaste()
        {
            string raw;
            try
            {
                if (!Clipboard.ContainsText())
                {
                    return;
                }
                raw = Clipboard.GetText();
            }
            catch
            {
                return;
            }

            Func<TerminalPasteConfirmationRequest, bool> confirm = _customPasteConfirm ?? ShowMultiLinePasteDialog;
            _ = _controller.RequestPaste(raw, confirm);
        }

        public void ExecuteCopy()
        {
            _ = _controller.CopySelection();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _controller.RenderRequested -= OnRenderRequested;
            _controller.CopyRequested -= OnCopyRequested;
            _palette.Changed -= OnPaletteChanged;
            SizeChanged -= OnViewportSizeChanged;
            _controller.Dispose();
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new TerminalViewportAutomationPeer(this);
        }

        protected override void OnPreviewKeyDown(KeyEventArgs e)
        {
            // Allow IME composition keys (Cyrillic/Ukrainian/CJK) to flow to OnTextInput.
            if (e.Key == Key.ImeProcessed || e.Key == Key.DeadCharProcessed)
            {
                base.OnPreviewKeyDown(e);
                return;
            }

            TerminalKeyModifiers mods = ReadModifiers();
            TerminalVirtualKey key = MapWpfKey(e.Key == Key.System ? e.SystemKey : e.Key);

            if (TerminalKeyTranslator.IsPasteShortcut(key, mods))
            {
                ExecutePaste();
                e.Handled = true;
                return;
            }

            if (key != TerminalVirtualKey.None && _controller.HandleKey(key, mods))
            {
                e.Handled = true;
                return;
            }

            base.OnPreviewKeyDown(e);
        }

        protected override void OnTextInput(TextCompositionEventArgs e)
        {
            if (!string.IsNullOrEmpty(e.Text))
            {
                bool alt = (Keyboard.Modifiers & ModifierKeys.Alt) != 0;
                if (_controller.HandleTextInput(e.Text, alt))
                {
                    e.Handled = true;
                    return;
                }
            }
            base.OnTextInput(e);
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            Focus();
            Point pos = e.GetPosition(this);
            IReadOnlyList<TerminalLineSnapshot> lines = _controller.GetViewportLines();
            if (TryHitTestCell(pos, lines, out TerminalLineSnapshot line, out int col))
            {
                if ((Keyboard.Modifiers & ModifierKeys.Control) != 0)
                {
                    _controller.RaiseLinkClick(line.AbsoluteLineIndex, col, line.GetPlainText(trimTrailingSpaces: true));
                    e.Handled = true;
                    return;
                }

                if (e.ClickCount == 2)
                {
                    _controller.Selection.SelectWord(line, col);
                }
                else if (e.ClickCount >= 3)
                {
                    _controller.Selection.SelectLine(line.AbsoluteLineIndex, Math.Max(0, line.Cells.Count - 1));
                }
                else
                {
                    _isSelecting = true;
                    CaptureMouse();
                    _controller.Selection.BeginSelection(line.AbsoluteLineIndex, col);
                }
                e.Handled = true;
            }
            base.OnMouseLeftButtonDown(e);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (_isSelecting && e.LeftButton == MouseButtonState.Pressed)
            {
                IReadOnlyList<TerminalLineSnapshot> lines = _controller.GetViewportLines();
                if (TryHitTestCell(e.GetPosition(this), lines, out TerminalLineSnapshot line, out int col))
                {
                    _controller.Selection.UpdateSelection(line.AbsoluteLineIndex, col);
                }
                e.Handled = true;
            }
            base.OnMouseMove(e);
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (_isSelecting)
            {
                _isSelecting = false;
                ReleaseMouseCapture();
                e.Handled = true;
            }
            base.OnMouseLeftButtonUp(e);
        }

        protected override void OnMouseWheel(MouseWheelEventArgs e)
        {
            int step = e.Delta > 0 ? -3 : 3;
            if (_controller.Buffer.IsAlternateScreen)
            {
                TerminalVirtualKey arrow = step < 0 ? TerminalVirtualKey.Up : TerminalVirtualKey.Down;
                for (int i = 0; i < Math.Abs(step); i++)
                {
                    _controller.HandleKey(arrow, TerminalKeyModifiers.None);
                }
            }
            else
            {
                _controller.ScrollByLines(step);
            }
            e.Handled = true;
            base.OnMouseWheel(e);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 1.0 || height <= 1.0)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            TerminalMetricsSnapshot m = _palette.Metrics;

            dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.Background), null, new Rect(0, 0, width, height));

            TerminalDirtySnapshot dirty = _controller.ConsumePendingDirtyRender(out bool forceFullRedraw);
            IReadOnlyList<TerminalLineSnapshot> lines = _controller.GetViewportLines();
            if (_rowCache.Length != lines.Count || forceFullRedraw)
            {
                _rowCache = new DrawingGroup?[lines.Count];
            }
            else if (_controller.FollowTail)
            {
                for (int i = 0; i < dirty.DirtyRows.Length; i++)
                {
                    int r = dirty.DirtyRows[i];
                    if (r >= 0 && r < _rowCache.Length)
                    {
                        _rowCache[r] = null;
                    }
                }
            }
            else
            {
                Array.Clear(_rowCache, 0, _rowCache.Length);
            }

            double lineH = TerminalMetricsSnapshot.SnapToDevicePixels(m.LineHeight, ppd);
            double cellW = TerminalMetricsSnapshot.SnapToDevicePixels(m.CellWidth, ppd);
            double originX = TerminalMetricsSnapshot.SnapToDevicePixels(m.PaddingX, ppd);
            double originY = TerminalMetricsSnapshot.SnapToDevicePixels(m.PaddingY, ppd);

            Brush selBg = _palette.GetChromeBrush(TerminalChromeToken.SelectionBackground);
            Brush matchBg = _palette.GetChromeBrush(TerminalChromeToken.SearchMatchBackground);
            Brush activeMatchBg = _palette.GetChromeBrush(TerminalChromeToken.SearchActiveMatchBackground);
            TerminalScrollbackSearchMatch? activeMatch = _controller.SearchEngine.ActiveMatch;

            var typefaceNormal = new Typeface(new FontFamily(m.MonospaceFontFamily), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var typefaceBold = new Typeface(new FontFamily(m.MonospaceFontFamily), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
            var typefaceItalic = new Typeface(new FontFamily(m.MonospaceFontFamily), FontStyles.Italic, FontWeights.Normal, FontStretches.Normal);
            var typefaceBoldItalic = new Typeface(new FontFamily(m.MonospaceFontFamily), FontStyles.Italic, FontWeights.Bold, FontStretches.Normal);

            for (int rowIndex = 0; rowIndex < lines.Count; rowIndex++)
            {
                double y = TerminalMetricsSnapshot.SnapToDevicePixels(originY + rowIndex * lineH, ppd);
                if (y > height)
                {
                    break;
                }

                TerminalLineSnapshot line = lines[rowIndex];
                DrawingGroup? group = _rowCache[rowIndex];
                if (group == null)
                {
                    group = BuildRowDrawingGroup(line, y, originX, cellW, lineH, m.FontSize, ppd, typefaceNormal, typefaceBold, typefaceItalic, typefaceBoldItalic);
                    _rowCache[rowIndex] = group;
                }

                dc.DrawDrawing(group);

                // Search match highlights overlay.
                IReadOnlyList<TerminalScrollbackSearchMatch> lineMatches = _controller.SearchEngine.GetMatchesForLine(line.AbsoluteLineIndex);
                for (int mi = 0; mi < lineMatches.Count; mi++)
                {
                    TerminalScrollbackSearchMatch match = lineMatches[mi];
                    bool isActive = activeMatch.HasValue && activeMatch.Value.Equals(match);
                    double mx = TerminalMetricsSnapshot.SnapToDevicePixels(originX + match.StartColumn * cellW, ppd);
                    double mw = TerminalMetricsSnapshot.SnapToDevicePixels(Math.Max(1, match.ColumnLength) * cellW, ppd);
                    dc.DrawRectangle(isActive ? activeMatchBg : matchBg, null, new Rect(mx, y, mw, lineH));
                }

                // Selection highlight overlay.
                if (_controller.Selection.HasSelection)
                {
                    DrawSelectionOverlay(dc, line, y, originX, cellW, lineH, ppd, selBg);
                }
            }

            // Cursor rendering when following the tail.
            if (_controller.FollowTail && dirty.CursorVisible && dirty.CursorRow >= 0 && dirty.CursorRow < lines.Count)
            {
                double cx = TerminalMetricsSnapshot.SnapToDevicePixels(originX + dirty.CursorColumn * cellW, ppd);
                double cy = TerminalMetricsSnapshot.SnapToDevicePixels(originY + dirty.CursorRow * lineH, ppd);
                Brush cursorBrush = _palette.GetChromeBrush(TerminalChromeToken.CursorFill);
                if (IsKeyboardFocused)
                {
                    dc.DrawRectangle(cursorBrush, null, new Rect(cx, cy, Math.Max(2.0, cellW), lineH));
                }
                else
                {
                    dc.DrawRectangle(null, _palette.FocusRingPen, new Rect(cx, cy, Math.Max(2.0, cellW), lineH));
                }
            }

            // Scrollback position thumb indicator.
            if (!_controller.Buffer.IsAlternateScreen && dirty.ScrollbackCount > 0)
            {
                double trackW = TerminalMetricsSnapshot.SnapToDevicePixels(m.ScrollbarWidth, ppd);
                double trackX = TerminalMetricsSnapshot.SnapToDevicePixels(width - trackW, ppd);
                dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.ScrollIndicatorTrack), null, new Rect(trackX, 0, trackW, height));

                double totalLines = Math.Max(1, dirty.ScrollbackCount + dirty.Rows);
                double thumbH = Math.Max(16.0, height * (dirty.Rows / totalLines));
                double ratio = 1.0 - (_controller.ScrollOffsetFromBottom / (double)Math.Max(1, dirty.ScrollbackCount));
                double thumbY = TerminalMetricsSnapshot.SnapToDevicePixels((height - thumbH) * Math.Clamp(ratio, 0.0, 1.0), ppd);
                dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.ScrollIndicatorThumb), null, new Rect(trackX + 1.0, thumbY, Math.Max(2.0, trackW - 2.0), thumbH));
            }

            if (IsKeyboardFocused && width > 4.0 && height > 4.0)
            {
                dc.DrawRectangle(null, _palette.FocusRingPen, new Rect(1.0, 1.0, width - 2.0, height - 2.0));
            }
        }

        private DrawingGroup BuildRowDrawingGroup(
            TerminalLineSnapshot line,
            double y,
            double originX,
            double cellW,
            double lineH,
            double fontSize,
            double ppd,
            Typeface normal,
            Typeface bold,
            Typeface italic,
            Typeface boldItalic)
        {
            var group = new DrawingGroup();
            // The context writes into the group when disposed, so it must close before Freeze().
            using (DrawingContext rowDc = group.Open())
            {
                DrawRow(rowDc, line, y, originX, cellW, lineH, fontSize, ppd, normal, bold, italic, boldItalic);
            }

            group.Freeze();
            return group;
        }

        private void DrawRow(
            DrawingContext rowDc,
            TerminalLineSnapshot line,
            double y,
            double originX,
            double cellW,
            double lineH,
            double fontSize,
            double ppd,
            Typeface normal,
            Typeface bold,
            Typeface italic,
            Typeface boldItalic)
        {
            IReadOnlyList<TerminalCell> cells = line.Cells;
            int count = cells.Count;
            int col = 0;

            while (col < count)
            {
                TerminalCell cell = cells[col];
                if (cell.IsWideContinuation)
                {
                    col++;
                    continue;
                }

                TerminalCellStyle runStyle = cell.Style;
                int runStart = col;
                var runText = new StringBuilder();
                while (col < count)
                {
                    TerminalCell cur = cells[col];
                    if (cur.IsWideContinuation)
                    {
                        col++;
                        continue;
                    }
                    if (cur.Style != runStyle)
                    {
                        break;
                    }
                    runText.Append(cur.Text);
                    col += cur.DisplayWidth == 2 ? 2 : 1;
                }

                int spanCols = Math.Max(1, col - runStart);
                double x = TerminalMetricsSnapshot.SnapToDevicePixels(originX + runStart * cellW, ppd);
                double w = TerminalMetricsSnapshot.SnapToDevicePixels(spanCols * cellW, ppd);

                _palette.ResolveCellBrushes(runStyle, out Brush fg, out Brush bg);
                if (!runStyle.Background.IsDefault || (runStyle.Attributes & TerminalCellAttributes.Inverse) != 0)
                {
                    rowDc.DrawRectangle(bg, null, new Rect(x, y, w, lineH));
                }

                string text = runText.ToString();
                if (!string.IsNullOrEmpty(text) && !string.IsNullOrWhiteSpace(text))
                {
                    bool isBold = (runStyle.Attributes & TerminalCellAttributes.Bold) != 0;
                    bool isItalic = (runStyle.Attributes & TerminalCellAttributes.Italic) != 0;
                    Typeface tf = isBold && isItalic ? boldItalic : isBold ? bold : isItalic ? italic : normal;
                    var formatted = new FormattedText(
                        text,
                        System.Globalization.CultureInfo.CurrentUICulture,
                        FlowDirection.LeftToRight,
                        tf,
                        Math.Max(8.0, fontSize),
                        fg,
                        ppd);
                    rowDc.DrawText(formatted, new Point(x, y));

                    if ((runStyle.Attributes & TerminalCellAttributes.Underline) != 0)
                    {
                        var ulPen = new Pen(fg, 1.0);
                        ulPen.Freeze();
                        double uy = TerminalMetricsSnapshot.SnapToDevicePixels(y + lineH - 2.0, ppd);
                        rowDc.DrawLine(ulPen, new Point(x, uy), new Point(x + w, uy));
                    }

                    if ((runStyle.Attributes & TerminalCellAttributes.Strikethrough) != 0)
                    {
                        var stPen = new Pen(fg, 1.0);
                        stPen.Freeze();
                        double sy = TerminalMetricsSnapshot.SnapToDevicePixels(y + (lineH * 0.52), ppd);
                        rowDc.DrawLine(stPen, new Point(x, sy), new Point(x + w, sy));
                    }
                }
            }
        }

        private void DrawSelectionOverlay(
            DrawingContext dc,
            TerminalLineSnapshot line,
            double y,
            double originX,
            double cellW,
            double lineH,
            double ppd,
            Brush selBg)
        {
            int startCol = -1;
            int endCol = -1;
            for (int c = 0; c < line.Cells.Count; c++)
            {
                if (_controller.Selection.IsCellSelected(line.AbsoluteLineIndex, c))
                {
                    if (startCol < 0) startCol = c;
                    endCol = c;
                }
            }
            if (startCol >= 0)
            {
                double sx = TerminalMetricsSnapshot.SnapToDevicePixels(originX + startCol * cellW, ppd);
                double sw = TerminalMetricsSnapshot.SnapToDevicePixels((endCol - startCol + 1) * cellW, ppd);
                dc.DrawRectangle(selBg, null, new Rect(sx, y, sw, lineH));
            }
        }

        private bool TryHitTestCell(Point pos, IReadOnlyList<TerminalLineSnapshot> lines, out TerminalLineSnapshot line, out int column)
        {
            if (lines.Count == 0)
            {
                line = null!;
                column = 0;
                return false;
            }

            TerminalMetricsSnapshot m = _palette.Metrics;
            int rowIdx = (int)Math.Floor((pos.Y - m.PaddingY) / Math.Max(1.0, m.LineHeight));
            rowIdx = Math.Clamp(rowIdx, 0, lines.Count - 1);
            line = lines[rowIdx];

            int col = (int)Math.Floor((pos.X - m.PaddingX) / Math.Max(1.0, m.CellWidth));
            column = Math.Clamp(col, 0, Math.Max(0, line.Cells.Count - 1));
            return true;
        }

        private bool ShowMultiLinePasteDialog(TerminalPasteConfirmationRequest request)
        {
            Window? owner = Window.GetWindow(this);
            IntPtr hwnd = owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;

            var dlg = new QuestionDialog(
                "terminal.paste-multiline",
                "Confirm multi-line paste",
                $"Paste {request.LineCount} lines ({request.CharCount} characters) into this terminal session?")
            {
                Detail = request.BracketedPasteMode
                    ? "Bracketed paste mode is active; the shell receives the text as a single pasted block.\n\nPreview:\n" + request.Preview
                    : "Line breaks may execute commands immediately inside the active shell.\n\nPreview:\n" + request.Preview,
                Severity = Tone.Warning,
                Width = DialogWidth.Medium,
                Answers = new[]
                {
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true },
                    new DialogAnswer("paste", "Paste text", AnswerRole.Affirmative)
                }
            };

            DialogOutcome outcome = KitDialogs.Show(hwnd, dlg);
            return string.Equals(outcome.AnswerId, "paste", StringComparison.Ordinal);
        }

        private void OnRenderRequested(object? sender, EventArgs e)
        {
            if (_renderScheduled || _disposed)
            {
                return;
            }
            _renderScheduled = true;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                _renderScheduled = false;
                if (!_disposed)
                {
                    InvalidateVisual();
                }
            }));
        }

        private void OnCopyRequested(object? sender, string text)
        {
            try
            {
                Clipboard.SetText(text);
            }
            catch
            {
                // Ignore transient clipboard lock by another desktop process.
            }
        }

        private void OnPaletteChanged(object? sender, EventArgs e)
        {
            _controller.UpdateMetrics(_palette.Metrics);
            _rowCache = Array.Empty<DrawingGroup?>();
            InvalidateVisual();
        }

        private void OnViewportSizeChanged(object sender, SizeChangedEventArgs e)
        {
            _controller.RequestResize(e.NewSize.Width, e.NewSize.Height);
            _rowCache = Array.Empty<DrawingGroup?>();
        }

        private static TerminalKeyModifiers ReadModifiers()
        {
            ModifierKeys mk = Keyboard.Modifiers;
            TerminalKeyModifiers mods = TerminalKeyModifiers.None;
            if ((mk & ModifierKeys.Shift) != 0) mods |= TerminalKeyModifiers.Shift;
            if ((mk & ModifierKeys.Alt) != 0) mods |= TerminalKeyModifiers.Alt;
            if ((mk & ModifierKeys.Control) != 0) mods |= TerminalKeyModifiers.Control;
            return mods;
        }

        private static TerminalVirtualKey MapWpfKey(Key key)
        {
            return key switch
            {
                Key.Up => TerminalVirtualKey.Up,
                Key.Down => TerminalVirtualKey.Down,
                Key.Left => TerminalVirtualKey.Left,
                Key.Right => TerminalVirtualKey.Right,
                Key.Enter => TerminalVirtualKey.Enter,
                Key.Escape => TerminalVirtualKey.Escape,
                Key.Tab => TerminalVirtualKey.Tab,
                Key.Back => TerminalVirtualKey.Backspace,
                Key.Insert => TerminalVirtualKey.Insert,
                Key.Delete => TerminalVirtualKey.Delete,
                Key.Home => TerminalVirtualKey.Home,
                Key.End => TerminalVirtualKey.End,
                Key.PageUp => TerminalVirtualKey.PageUp,
                Key.PageDown => TerminalVirtualKey.PageDown,
                Key.F1 => TerminalVirtualKey.F1,
                Key.F2 => TerminalVirtualKey.F2,
                Key.F3 => TerminalVirtualKey.F3,
                Key.F4 => TerminalVirtualKey.F4,
                Key.F5 => TerminalVirtualKey.F5,
                Key.F6 => TerminalVirtualKey.F6,
                Key.F7 => TerminalVirtualKey.F7,
                Key.F8 => TerminalVirtualKey.F8,
                Key.F9 => TerminalVirtualKey.F9,
                Key.F10 => TerminalVirtualKey.F10,
                Key.F11 => TerminalVirtualKey.F11,
                Key.F12 => TerminalVirtualKey.F12,
                Key.Space => TerminalVirtualKey.Space,
                Key.A => TerminalVirtualKey.A,
                Key.B => TerminalVirtualKey.B,
                Key.C => TerminalVirtualKey.C,
                Key.D => TerminalVirtualKey.D,
                Key.E => TerminalVirtualKey.E,
                Key.F => TerminalVirtualKey.F,
                Key.G => TerminalVirtualKey.G,
                Key.H => TerminalVirtualKey.H,
                Key.I => TerminalVirtualKey.I,
                Key.J => TerminalVirtualKey.J,
                Key.K => TerminalVirtualKey.K,
                Key.L => TerminalVirtualKey.L,
                Key.M => TerminalVirtualKey.M,
                Key.N => TerminalVirtualKey.N,
                Key.O => TerminalVirtualKey.O,
                Key.P => TerminalVirtualKey.P,
                Key.Q => TerminalVirtualKey.Q,
                Key.R => TerminalVirtualKey.R,
                Key.S => TerminalVirtualKey.S,
                Key.T => TerminalVirtualKey.T,
                Key.U => TerminalVirtualKey.U,
                Key.V => TerminalVirtualKey.V,
                Key.W => TerminalVirtualKey.W,
                Key.X => TerminalVirtualKey.X,
                Key.Y => TerminalVirtualKey.Y,
                Key.Z => TerminalVirtualKey.Z,
                Key.D0 => TerminalVirtualKey.D0,
                Key.D1 => TerminalVirtualKey.D1,
                Key.D2 => TerminalVirtualKey.D2,
                Key.D3 => TerminalVirtualKey.D3,
                Key.D4 => TerminalVirtualKey.D4,
                Key.D5 => TerminalVirtualKey.D5,
                Key.D6 => TerminalVirtualKey.D6,
                Key.D7 => TerminalVirtualKey.D7,
                Key.D8 => TerminalVirtualKey.D8,
                Key.D9 => TerminalVirtualKey.D9,
                Key.OemOpenBrackets => TerminalVirtualKey.OemOpenBrackets,
                Key.OemPipe => TerminalVirtualKey.OemPipe,
                Key.OemCloseBrackets => TerminalVirtualKey.OemCloseBrackets,
                Key.OemMinus => TerminalVirtualKey.OemMinus,
                Key.Oem2 => TerminalVirtualKey.Oem2,
                _ => TerminalVirtualKey.None
            };
        }
    }

    internal sealed class TerminalViewportAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TerminalViewportControl _owner;

        public TerminalViewportAutomationPeer(TerminalViewportControl owner)
            : base(owner)
        {
            _owner = owner;
        }

        protected override string GetNameCore() => _owner.AccessibleName;
        protected override string GetAutomationIdCore() => _owner.TerminalAutomationId;
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Document;
        protected override string GetItemStatusCore() =>
            $"{_owner.ViewportColumns}x{_owner.ViewportRows}, scrollback {_owner.Controller.Buffer.ScrollbackCount}";
    }
#endif
}
