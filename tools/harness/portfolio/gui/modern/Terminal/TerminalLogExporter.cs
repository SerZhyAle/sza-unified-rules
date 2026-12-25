#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace PQShell.Modern.Terminal
{
    public enum TerminalLogFormat
    {
        PlainText = 0,
        RawAnsi = 1
    }

    /// <summary>
    /// Thread-safe bounded buffer retaining raw ANSI output chunks for full-log export.
    /// </summary>
    public sealed class TerminalRawLogBuffer
    {
        public const int DefaultMaxChars = 4 * 1024 * 1024;

        private readonly object _syncRoot = new object();
        private readonly Queue<string> _chunks = new Queue<string>();
        private readonly int _maxChars;
        private int _charCount;
        private long _droppedChars;

        public TerminalRawLogBuffer(int maxChars = DefaultMaxChars)
        {
            if (maxChars <= 0)
            {
                throw new ArgumentOutOfRangeException(nameof(maxChars), maxChars, "MaxChars must be positive.");
            }
            _maxChars = maxChars;
        }

        public int MaxChars => _maxChars;

        public int CharCount
        {
            get { lock (_syncRoot) { return _charCount; } }
        }

        public long DroppedChars
        {
            get { lock (_syncRoot) { return _droppedChars; } }
        }

        public void Append(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return;
            }

            lock (_syncRoot)
            {
                if (text.Length > _maxChars)
                {
                    _droppedChars += _charCount + (text.Length - _maxChars);
                    _chunks.Clear();
                    _charCount = 0;
                    string tail = text.Substring(text.Length - _maxChars);
                    _chunks.Enqueue(tail);
                    _charCount = tail.Length;
                    return;
                }

                while (_chunks.Count > 0 && _charCount + text.Length > _maxChars)
                {
                    string evicted = _chunks.Dequeue();
                    _charCount -= evicted.Length;
                    _droppedChars += evicted.Length;
                }

                _chunks.Enqueue(text);
                _charCount += text.Length;
            }
        }

        public void Clear()
        {
            lock (_syncRoot)
            {
                _chunks.Clear();
                _charCount = 0;
                _droppedChars = 0;
            }
        }

        public string GetSnapshotText()
        {
            lock (_syncRoot)
            {
                if (_chunks.Count == 0)
                {
                    return string.Empty;
                }

                var sb = new StringBuilder(_charCount);
                foreach (string chunk in _chunks)
                {
                    sb.Append(chunk);
                }
                return sb.ToString();
            }
        }
    }

    /// <summary>
    /// On-demand exporter for full terminal session logs as plain text (ANSI stripped)
    /// or raw ANSI (verbatim stream or reconstructed SGR codes from the screen buffer).
    /// </summary>
    public static class TerminalLogExporter
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        private enum StripState
        {
            Text = 0,
            Escape = 1,
            EscapeIntermediate = 2,
            Csi = 3,
            Osc = 4,
            OscEscape = 5,
            StringSeq = 6,
            StringSeqEscape = 7
        }

        public static string StripAnsi(string rawText)
        {
            if (string.IsNullOrEmpty(rawText))
            {
                return string.Empty;
            }

            var sb = new StringBuilder(rawText.Length);
            StripState state = StripState.Text;

            for (int i = 0; i < rawText.Length; i++)
            {
                char ch = rawText[i];
                switch (state)
                {
                    case StripState.Text:
                        if (ch == '\x1B')
                        {
                            state = StripState.Escape;
                        }
                        else if (ch >= 0x20 || ch == '\r' || ch == '\n' || ch == '\t')
                        {
                            sb.Append(ch);
                        }
                        break;

                    case StripState.Escape:
                        if (ch == '[')
                        {
                            state = StripState.Csi;
                        }
                        else if (ch == ']')
                        {
                            state = StripState.Osc;
                        }
                        else if (ch == 'P' || ch == 'X' || ch == '^' || ch == '_')
                        {
                            state = StripState.StringSeq;
                        }
                        else if (ch == '(' || ch == ')' || ch == '*' || ch == '+' || ch == '#')
                        {
                            state = StripState.EscapeIntermediate;
                        }
                        else
                        {
                            state = StripState.Text;
                        }
                        break;

                    case StripState.EscapeIntermediate:
                        state = StripState.Text;
                        break;

                    case StripState.Csi:
                        if (ch >= 0x40 && ch <= 0x7E)
                        {
                            state = StripState.Text;
                        }
                        else if (ch == '\x1B')
                        {
                            state = StripState.Escape;
                        }
                        break;

                    case StripState.Osc:
                        if (ch == '\x07')
                        {
                            state = StripState.Text;
                        }
                        else if (ch == '\x1B')
                        {
                            state = StripState.OscEscape;
                        }
                        break;

                    case StripState.OscEscape:
                        if (ch == '\\')
                        {
                            state = StripState.Text;
                        }
                        else if (ch != '\x1B')
                        {
                            state = StripState.Osc;
                        }
                        break;

                    case StripState.StringSeq:
                        if (ch == '\x1B')
                        {
                            state = StripState.StringSeqEscape;
                        }
                        break;

                    case StripState.StringSeqEscape:
                        if (ch == '\\')
                        {
                            state = StripState.Text;
                        }
                        else if (ch != '\x1B')
                        {
                            state = StripState.StringSeq;
                        }
                        break;
                }
            }

            return sb.ToString();
        }

        public static string ExportFromBuffer(
            TerminalScreenBuffer buffer,
            TerminalLogFormat format,
            bool includeAlternateWhenActive = false)
        {
            if (buffer == null)
            {
                throw new ArgumentNullException(nameof(buffer));
            }

            IReadOnlyList<TerminalLineSnapshot> lines = buffer.GetAllLinesSnapshot(includeAlternateWhenActive);
            int lastNonEmpty = lines.Count - 1;
            while (lastNonEmpty >= 0 && IsBlankLine(lines[lastNonEmpty]))
            {
                lastNonEmpty--;
            }

            if (lastNonEmpty < 0)
            {
                return string.Empty;
            }

            var sb = new StringBuilder((lastNonEmpty + 1) * 48);
            for (int i = 0; i <= lastNonEmpty; i++)
            {
                if (i > 0)
                {
                    sb.Append('\n');
                }

                if (format == TerminalLogFormat.PlainText)
                {
                    sb.Append(lines[i].GetPlainText(trimTrailingSpaces: true));
                }
                else
                {
                    AppendRawAnsiLine(sb, lines[i]);
                }
            }

            return sb.ToString();
        }

        public static string Export(
            TerminalScreenBuffer buffer,
            TerminalLogFormat format,
            TerminalRawLogBuffer? rawLog = null)
        {
            if (buffer == null)
            {
                throw new ArgumentNullException(nameof(buffer));
            }

            if (format == TerminalLogFormat.RawAnsi && rawLog != null)
            {
                string raw = rawLog.GetSnapshotText();
                if (raw.Length > 0)
                {
                    return raw;
                }
            }

            return ExportFromBuffer(buffer, format, includeAlternateWhenActive: false);
        }

        public static string ExportFromRawChunks(IEnumerable<string> rawChunks, TerminalLogFormat format)
        {
            if (rawChunks == null)
            {
                throw new ArgumentNullException(nameof(rawChunks));
            }

            var sb = new StringBuilder();
            foreach (string chunk in rawChunks)
            {
                if (!string.IsNullOrEmpty(chunk))
                {
                    sb.Append(chunk);
                }
            }

            string combined = sb.ToString();
            return format == TerminalLogFormat.PlainText ? StripAnsi(combined) : combined;
        }

        public static string ExportFromSessionSnapshot(TerminalSessionSnapshot snapshot, TerminalLogFormat format)
        {
            if (snapshot == null)
            {
                throw new ArgumentNullException(nameof(snapshot));
            }

            var sb = new StringBuilder();
            foreach (TerminalMirrorChunk chunk in snapshot.RecentChunks)
            {
                if (!string.IsNullOrEmpty(chunk.Text))
                {
                    sb.Append(chunk.Text);
                }
            }

            string combined = sb.ToString();
            return format == TerminalLogFormat.PlainText ? StripAnsi(combined) : combined;
        }

        public static void ExportToFile(string content, string filePath)
        {
            if (content == null)
            {
                throw new ArgumentNullException(nameof(content));
            }
            if (string.IsNullOrWhiteSpace(filePath))
            {
                throw new ArgumentException("File path must not be empty.", nameof(filePath));
            }

            string fullPath = Path.GetFullPath(filePath);
            string? directory = Path.GetDirectoryName(fullPath);
            if (!string.IsNullOrEmpty(directory) && !Directory.Exists(directory))
            {
                Directory.CreateDirectory(directory);
            }

            string tempPath = fullPath + ".tmp";
            File.WriteAllText(tempPath, content, Utf8NoBom);
            File.Move(tempPath, fullPath, overwrite: true);
        }

        public static void ExportToFile(
            TerminalScreenBuffer buffer,
            string filePath,
            TerminalLogFormat format,
            TerminalRawLogBuffer? rawLog = null)
        {
            string content = Export(buffer, format, rawLog);
            ExportToFile(content, filePath);
        }

        private static bool IsBlankLine(TerminalLineSnapshot line)
        {
            for (int i = 0; i < line.Cells.Count; i++)
            {
                TerminalCell cell = line.Cells[i];
                if (cell.IsWideContinuation)
                {
                    continue;
                }
                if ((cell.RuneValue != 0 && cell.RuneValue != ' ') || cell.CombiningMarks != null)
                {
                    return false;
                }
                if (!cell.Style.IsDefault)
                {
                    return false;
                }
            }
            return true;
        }

        private static void AppendRawAnsiLine(StringBuilder sb, TerminalLineSnapshot line)
        {
            int lastNonDefault = line.Cells.Count - 1;
            while (lastNonDefault >= 0)
            {
                TerminalCell cell = line.Cells[lastNonDefault];
                if (cell.IsWideContinuation)
                {
                    lastNonDefault--;
                    continue;
                }
                bool isBlankChar = (cell.RuneValue == 0 || cell.RuneValue == ' ') && cell.CombiningMarks == null;
                if (isBlankChar && cell.Style.IsDefault)
                {
                    lastNonDefault--;
                    continue;
                }
                break;
            }

            if (lastNonDefault < 0)
            {
                return;
            }

            TerminalCellStyle activeStyle = TerminalCellStyle.Default;
            for (int i = 0; i <= lastNonDefault; i++)
            {
                TerminalCell cell = line.Cells[i];
                if (cell.IsWideContinuation)
                {
                    continue;
                }

                TerminalCellStyle cellStyle = cell.Style.RemoveAttribute(TerminalCellAttributes.WideTrailing);
                if (cellStyle != activeStyle)
                {
                    AppendSgrSequence(sb, cellStyle);
                    activeStyle = cellStyle;
                }

                sb.Append(cell.Text);
            }

            if (!activeStyle.IsDefault)
            {
                sb.Append("\x1B[0m");
            }
        }

        private static void AppendSgrSequence(StringBuilder sb, TerminalCellStyle style)
        {
            if (style.IsDefault)
            {
                sb.Append("\x1B[0m");
                return;
            }

            sb.Append("\x1B[0");

            TerminalCellAttributes attrs = style.Attributes;
            if ((attrs & TerminalCellAttributes.Bold) != 0) sb.Append(";1");
            if ((attrs & TerminalCellAttributes.Dim) != 0) sb.Append(";2");
            if ((attrs & TerminalCellAttributes.Italic) != 0) sb.Append(";3");
            if ((attrs & TerminalCellAttributes.Underline) != 0) sb.Append(";4");
            if ((attrs & TerminalCellAttributes.Blink) != 0) sb.Append(";5");
            if ((attrs & TerminalCellAttributes.Inverse) != 0) sb.Append(";7");
            if ((attrs & TerminalCellAttributes.Hidden) != 0) sb.Append(";8");
            if ((attrs & TerminalCellAttributes.Strikethrough) != 0) sb.Append(";9");

            AppendColorSgr(sb, style.Foreground, isForeground: true);
            AppendColorSgr(sb, style.Background, isForeground: false);
            sb.Append('m');
        }

        private static void AppendColorSgr(StringBuilder sb, TerminalColor color, bool isForeground)
        {
            switch (color.Kind)
            {
                case TerminalColorKind.Default:
                    return;

                case TerminalColorKind.Indexed16:
                    if (color.PaletteIndex < 8)
                    {
                        sb.Append(';').Append((isForeground ? 30 : 40) + color.PaletteIndex);
                    }
                    else
                    {
                        sb.Append(';').Append((isForeground ? 90 : 100) + (color.PaletteIndex - 8));
                    }
                    return;

                case TerminalColorKind.Indexed256:
                    sb.Append(isForeground ? ";38;5;" : ";48;5;").Append(color.PaletteIndex);
                    return;

                case TerminalColorKind.TrueColor:
                    sb.Append(isForeground ? ";38;2;" : ";48;2;")
                      .Append(color.R).Append(';')
                      .Append(color.G).Append(';')
                      .Append(color.B);
                    return;
            }
        }
    }
}
