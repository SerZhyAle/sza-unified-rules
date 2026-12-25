#nullable enable
using System;
using System.Collections.Generic;
using System.Text;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Streaming VT100/ANSI/xterm parser driving a <see cref="TerminalScreenBuffer"/>.
    /// Supports CSI/SGR (16, 256, and 24-bit TrueColor mapped to semantic palette slots),
    /// cursor positioning, erase operations, scroll regions, alternate screen buffers,
    /// OSC window titles, and split multi-byte UTF-8 Cyrillic/Ukrainian/wide-character streams.
    /// </summary>
    public sealed class VtAnsiParser
    {
        private const int MaxOscLength = 4096;
        private const int MaxCsiParams = 32;

        private enum ParserState
        {
            Ground = 0,
            Escape = 1,
            EscapeIntermediate = 2,
            CsiEntry = 3,
            CsiParam = 4,
            CsiIntermediate = 5,
            CsiIgnore = 6,
            OscString = 7,
            OscEscape = 8,
            StringIgnore = 9,
            StringIgnoreEscape = 10
        }

        private sealed class CsiParamBuilder
        {
            public bool IsPrivate;
            public readonly List<int[]> Groups = new List<int[]>(8);
            private readonly List<int> _currentSubParams = new List<int>(4);
            private int _currentValue;
            private bool _hasDigits;
            private bool _hasSubParams;

            public void Clear()
            {
                IsPrivate = false;
                Groups.Clear();
                _currentSubParams.Clear();
                _currentValue = 0;
                _hasDigits = false;
                _hasSubParams = false;
            }

            public void PushDigit(char ch)
            {
                int digit = ch - '0';
                if (_currentValue < 1_000_000)
                {
                    _currentValue = _currentValue * 10 + digit;
                }
                _hasDigits = true;
            }

            public void NextSubParam()
            {
                _currentSubParams.Add(_hasDigits ? _currentValue : -1);
                _currentValue = 0;
                _hasDigits = false;
                _hasSubParams = true;
            }

            public void NextParam()
            {
                if (Groups.Count < MaxCsiParams)
                {
                    if (_hasSubParams)
                    {
                        _currentSubParams.Add(_hasDigits ? _currentValue : -1);
                        Groups.Add(_currentSubParams.ToArray());
                        _currentSubParams.Clear();
                    }
                    else
                    {
                        Groups.Add(new[] { _hasDigits ? _currentValue : -1 });
                    }
                }
                _currentValue = 0;
                _hasDigits = false;
                _hasSubParams = false;
            }

            public void Finish()
            {
                if (_hasDigits || _hasSubParams || Groups.Count > 0)
                {
                    NextParam();
                }
            }

            public int GetParam(int index, int defaultValue)
            {
                if (index < 0 || index >= Groups.Count || Groups[index].Length == 0)
                {
                    return defaultValue;
                }
                int val = Groups[index][0];
                return val < 0 ? defaultValue : val;
            }
        }

        private readonly object _parseLock = new object();
        private readonly TerminalScreenBuffer _buffer;
        private readonly TerminalRawLogBuffer? _rawLog;
        private readonly Decoder _utf8Decoder = Encoding.UTF8.GetDecoder();
        private readonly CsiParamBuilder _csiParams = new CsiParamBuilder();
        private readonly StringBuilder _csiIntermediates = new StringBuilder(4);
        private readonly StringBuilder _oscBuffer = new StringBuilder(128);

        private ParserState _state = ParserState.Ground;
        private char _pendingHighSurrogate;

        public VtAnsiParser(TerminalScreenBuffer buffer, TerminalRawLogBuffer? rawLog = null)
        {
            _buffer = buffer ?? throw new ArgumentNullException(nameof(buffer));
            _rawLog = rawLog;
        }

        public TerminalScreenBuffer Buffer => _buffer;
        public TerminalRawLogBuffer? RawLog => _rawLog;

        public event EventHandler? BellReceived;

        public void Feed(byte[] bytes)
        {
            if (bytes == null)
            {
                throw new ArgumentNullException(nameof(bytes));
            }
            if (bytes.Length == 0)
            {
                return;
            }
            Feed(bytes, 0, bytes.Length);
        }

        public void Feed(byte[] bytes, int offset, int count)
        {
            if (bytes == null)
            {
                throw new ArgumentNullException(nameof(bytes));
            }
            if (offset < 0 || count < 0 || offset + count > bytes.Length)
            {
                throw new ArgumentOutOfRangeException(nameof(count));
            }
            if (count == 0)
            {
                return;
            }

            Feed(bytes.AsSpan(offset, count));
        }

        public void Feed(ReadOnlySpan<byte> bytes)
        {
            if (bytes.IsEmpty)
            {
                return;
            }

            string decoded;
            lock (_parseLock)
            {
                // Call GetChars exactly once on the stateful Decoder (never pair with GetCharCount).
                char[] chars = new char[Encoding.UTF8.GetMaxCharCount(bytes.Length)];
                int charCount = _utf8Decoder.GetChars(bytes, chars, flush: false);
                if (charCount == 0)
                {
                    return;
                }
                decoded = new string(chars, 0, charCount);
                FeedCoreLocked(decoded.AsSpan());
            }

            _rawLog?.Append(decoded);
        }

        public void Feed(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return;
            }
            Feed(text.AsSpan());
        }

        public void Feed(ReadOnlySpan<char> chars)
        {
            if (chars.IsEmpty)
            {
                return;
            }

            string? rawCopy = _rawLog != null ? new string(chars) : null;
            lock (_parseLock)
            {
                FeedCoreLocked(chars);
            }

            if (rawCopy != null)
            {
                _rawLog?.Append(rawCopy);
            }
        }

        public void Reset()
        {
            lock (_parseLock)
            {
                _state = ParserState.Ground;
                _pendingHighSurrogate = '\0';
                _utf8Decoder.Reset();
                _csiParams.Clear();
                _csiIntermediates.Clear();
                _oscBuffer.Clear();
            }
        }

        private void FeedCoreLocked(ReadOnlySpan<char> chars)
        {
            bool ringBell = false;
            _buffer.BeginUpdate();
            try
            {
                for (int i = 0; i < chars.Length; i++)
                {
                    char ch = chars[i];
                    if (ProcessCharLocked(ch))
                    {
                        ringBell = true;
                    }
                }
            }
            finally
            {
                _buffer.EndUpdate();
            }

            if (ringBell)
            {
                BellReceived?.Invoke(this, EventArgs.Empty);
            }
        }

        private bool ProcessCharLocked(char ch)
        {
            // Complete a split UTF-16 surrogate pair when arriving in Ground state.
            if (_pendingHighSurrogate != '\0')
            {
                char high = _pendingHighSurrogate;
                _pendingHighSurrogate = '\0';
                if (_state == ParserState.Ground && char.IsLowSurrogate(ch))
                {
                    int scalar = char.ConvertToUtf32(high, ch);
                    _buffer.WriteRune(new Rune(scalar));
                    return false;
                }
                if (_state == ParserState.Ground)
                {
                    _buffer.WriteRune(Rune.ReplacementChar);
                }
            }

            switch (_state)
            {
                case ParserState.Ground:
                    return HandleGroundLocked(ch);

                case ParserState.Escape:
                    HandleEscapeLocked(ch);
                    return false;

                case ParserState.EscapeIntermediate:
                    if (ch == 0x1B)
                    {
                        _state = ParserState.Escape;
                    }
                    else if (ch >= 0x30 && ch <= 0x7E)
                    {
                        // Charset selection (ESC ( B, ESC ) 0, etc.) is consumed cleanly.
                        _state = ParserState.Ground;
                    }
                    else if (ch < 0x20 || ch > 0x2F)
                    {
                        _state = ParserState.Ground;
                    }
                    return false;

                case ParserState.CsiEntry:
                    HandleCsiEntryLocked(ch);
                    return false;

                case ParserState.CsiParam:
                    HandleCsiParamLocked(ch);
                    return false;

                case ParserState.CsiIntermediate:
                    HandleCsiIntermediateLocked(ch);
                    return false;

                case ParserState.CsiIgnore:
                    if (ch == 0x1B)
                    {
                        _state = ParserState.Escape;
                    }
                    else if (ch >= 0x40 && ch <= 0x7E)
                    {
                        _state = ParserState.Ground;
                    }
                    return false;

                case ParserState.OscString:
                    if (ch == 0x07)
                    {
                        DispatchOscLocked();
                        _state = ParserState.Ground;
                    }
                    else if (ch == 0x1B)
                    {
                        _state = ParserState.OscEscape;
                    }
                    else if (_oscBuffer.Length < MaxOscLength)
                    {
                        _oscBuffer.Append(ch);
                    }
                    return false;

                case ParserState.OscEscape:
                    if (ch == '\\')
                    {
                        DispatchOscLocked();
                        _state = ParserState.Ground;
                    }
                    else if (ch == 0x1B)
                    {
                        // Stay in OscEscape.
                    }
                    else
                    {
                        _state = ParserState.Escape;
                        HandleEscapeLocked(ch);
                    }
                    return false;

                case ParserState.StringIgnore:
                    if (ch == 0x1B)
                    {
                        _state = ParserState.StringIgnoreEscape;
                    }
                    return false;

                case ParserState.StringIgnoreEscape:
                    if (ch == '\\')
                    {
                        _state = ParserState.Ground;
                    }
                    else if (ch != 0x1B)
                    {
                        _state = ParserState.StringIgnore;
                    }
                    return false;

                default:
                    _state = ParserState.Ground;
                    return false;
            }
        }

        private bool HandleGroundLocked(char ch)
        {
            if (ch < 0x20 || ch == 0x7F)
            {
                return HandleC0Locked(ch);
            }

            if (char.IsHighSurrogate(ch))
            {
                _pendingHighSurrogate = ch;
                return false;
            }

            if (char.IsLowSurrogate(ch))
            {
                _buffer.WriteRune(Rune.ReplacementChar);
                return false;
            }

            _buffer.WriteRune(new Rune(ch));
            return false;
        }

        private bool HandleC0Locked(char ch)
        {
            switch (ch)
            {
                case '\x07': // BEL
                    return true;
                case '\b': // BS
                    _buffer.Backspace();
                    return false;
                case '\t': // HT
                    _buffer.Tab();
                    return false;
                case '\n': // LF
                case '\v': // VT
                case '\f': // FF
                    _buffer.LineFeed();
                    return false;
                case '\r': // CR
                    _buffer.CarriageReturn();
                    return false;
                case '\x1B': // ESC
                    _state = ParserState.Escape;
                    return false;
                default:
                    return false;
            }
        }

        private void HandleEscapeLocked(char ch)
        {
            if (ch < 0x20)
            {
                HandleC0Locked(ch);
                return;
            }

            switch (ch)
            {
                case '[': // CSI
                    _csiParams.Clear();
                    _csiIntermediates.Clear();
                    _state = ParserState.CsiEntry;
                    return;

                case ']': // OSC
                    _oscBuffer.Clear();
                    _state = ParserState.OscString;
                    return;

                case 'P': // DCS
                case 'X': // SOS
                case '^': // PM
                case '_': // APC
                    _state = ParserState.StringIgnore;
                    return;

                case '7': // DECSC
                    _buffer.SaveCursor();
                    _state = ParserState.Ground;
                    return;

                case '8': // DECRC
                    _buffer.RestoreCursor();
                    _state = ParserState.Ground;
                    return;

                case 'D': // IND
                    _buffer.LineFeed();
                    _state = ParserState.Ground;
                    return;

                case 'E': // NEL
                    _buffer.NextLine();
                    _state = ParserState.Ground;
                    return;

                case 'M': // RI
                    _buffer.ReverseIndex();
                    _state = ParserState.Ground;
                    return;

                case 'c': // RIS
                    _buffer.Reset();
                    _state = ParserState.Ground;
                    return;

                case '(':
                case ')':
                case '*':
                case '+':
                case '#':
                    _state = ParserState.EscapeIntermediate;
                    return;

                case '\\': // ST outside string
                case '=':  // DECKPAM
                case '>':  // DECKPNM
                default:
                    _state = ParserState.Ground;
                    return;
            }
        }

        private void HandleCsiEntryLocked(char ch)
        {
            if (ch < 0x20)
            {
                if (ch == '\x1B')
                {
                    _state = ParserState.Escape;
                }
                else
                {
                    HandleC0Locked(ch);
                }
                return;
            }

            if (ch == '?')
            {
                _csiParams.IsPrivate = true;
                _state = ParserState.CsiParam;
                return;
            }

            if (ch == '>' || ch == '<' || ch == '=')
            {
                _csiIntermediates.Append(ch);
                _state = ParserState.CsiParam;
                return;
            }

            if (ch >= '0' && ch <= '9')
            {
                _csiParams.PushDigit(ch);
                _state = ParserState.CsiParam;
                return;
            }

            if (ch == ';')
            {
                _csiParams.NextParam();
                _state = ParserState.CsiParam;
                return;
            }

            if (ch == ':')
            {
                _csiParams.NextSubParam();
                _state = ParserState.CsiParam;
                return;
            }

            if (ch >= 0x20 && ch <= 0x2F)
            {
                _csiIntermediates.Append(ch);
                _state = ParserState.CsiIntermediate;
                return;
            }

            if (ch >= 0x40 && ch <= 0x7E)
            {
                DispatchCsiLocked(ch);
                _state = ParserState.Ground;
                return;
            }

            _state = ParserState.CsiIgnore;
        }

        private void HandleCsiParamLocked(char ch)
        {
            if (ch < 0x20)
            {
                if (ch == '\x1B')
                {
                    _state = ParserState.Escape;
                }
                else
                {
                    HandleC0Locked(ch);
                }
                return;
            }

            if (ch >= '0' && ch <= '9')
            {
                _csiParams.PushDigit(ch);
                return;
            }

            if (ch == ';')
            {
                _csiParams.NextParam();
                return;
            }

            if (ch == ':')
            {
                _csiParams.NextSubParam();
                return;
            }

            if (ch >= 0x20 && ch <= 0x2F)
            {
                _csiIntermediates.Append(ch);
                _state = ParserState.CsiIntermediate;
                return;
            }

            if (ch >= 0x40 && ch <= 0x7E)
            {
                _csiParams.Finish();
                DispatchCsiLocked(ch);
                _state = ParserState.Ground;
                return;
            }

            _state = ParserState.CsiIgnore;
        }

        private void HandleCsiIntermediateLocked(char ch)
        {
            if (ch == 0x1B)
            {
                _state = ParserState.Escape;
            }
            else if (ch >= 0x20 && ch <= 0x2F)
            {
                _csiIntermediates.Append(ch);
            }
            else if (ch >= 0x40 && ch <= 0x7E)
            {
                _csiParams.Finish();
                DispatchCsiLocked(ch);
                _state = ParserState.Ground;
            }
            else if (ch >= 0x30 && ch <= 0x3F)
            {
                _state = ParserState.CsiIgnore;
            }
        }

        private void DispatchCsiLocked(char finalChar)
        {
            if (_csiParams.IsPrivate)
            {
                DispatchPrivateModeLocked(finalChar);
                return;
            }

            // Ignore CSI sequences carrying non-standard prefix intermediates (e.g. '>', '<', '=').
            if (_csiIntermediates.Length > 0)
            {
                return;
            }

            switch (finalChar)
            {
                case 'm':
                    DispatchSgrLocked();
                    break;
                case 'A':
                    _buffer.MoveCursorUp(_csiParams.GetParam(0, 1));
                    break;
                case 'B':
                    _buffer.MoveCursorDown(_csiParams.GetParam(0, 1));
                    break;
                case 'C':
                    _buffer.MoveCursorForward(_csiParams.GetParam(0, 1));
                    break;
                case 'D':
                    _buffer.MoveCursorBackward(_csiParams.GetParam(0, 1));
                    break;
                case 'E':
                    _buffer.MoveCursorNextLine(_csiParams.GetParam(0, 1));
                    break;
                case 'F':
                    _buffer.MoveCursorPrevLine(_csiParams.GetParam(0, 1));
                    break;
                case 'G':
                case '`':
                    _buffer.SetCursorColumn(_csiParams.GetParam(0, 1));
                    break;
                case 'H':
                case 'f':
                    _buffer.SetCursorPosition(_csiParams.GetParam(0, 1), _csiParams.GetParam(1, 1));
                    break;
                case 'd':
                    _buffer.SetCursorRow(_csiParams.GetParam(0, 1));
                    break;
                case 's':
                    _buffer.SaveCursor();
                    break;
                case 'u':
                    _buffer.RestoreCursor();
                    break;
                case 'J':
                    _buffer.EraseInDisplay(_csiParams.GetParam(0, 0));
                    break;
                case 'K':
                    _buffer.EraseInLine(_csiParams.GetParam(0, 0));
                    break;
                case 'X':
                    _buffer.EraseCharacters(_csiParams.GetParam(0, 1));
                    break;
                case '@':
                    _buffer.InsertCharacters(_csiParams.GetParam(0, 1));
                    break;
                case 'P':
                    _buffer.DeleteCharacters(_csiParams.GetParam(0, 1));
                    break;
                case 'L':
                    _buffer.InsertLines(_csiParams.GetParam(0, 1));
                    break;
                case 'M':
                    _buffer.DeleteLines(_csiParams.GetParam(0, 1));
                    break;
                case 'S':
                    _buffer.ScrollUp(_csiParams.GetParam(0, 1));
                    break;
                case 'T':
                    _buffer.ScrollDown(_csiParams.GetParam(0, 1));
                    break;
                case 'r':
                    _buffer.SetScrollRegion(_csiParams.GetParam(0, 1), _csiParams.GetParam(1, _buffer.Rows));
                    break;
            }
        }

        private void DispatchPrivateModeLocked(char finalChar)
        {
            if (finalChar != 'h' && finalChar != 'l')
            {
                return;
            }

            bool enable = finalChar == 'h';
            for (int i = 0; i < _csiParams.Groups.Count; i++)
            {
                int mode = _csiParams.GetParam(i, -1);
                switch (mode)
                {
                    case 1:
                        _buffer.SetApplicationCursorKeysMode(enable);
                        break;
                    case 6:
                        _buffer.SetOriginMode(enable);
                        break;
                    case 7:
                        _buffer.SetAutoWrapMode(enable);
                        break;
                    case 25:
                        _buffer.SetCursorVisible(enable);
                        break;
                    case 47:
                        if (enable)
                        {
                            _buffer.EnterAlternateScreen(saveCursor: false, clearAlternate: false);
                        }
                        else
                        {
                            _buffer.ExitAlternateScreen(restoreCursor: false);
                        }
                        break;
                    case 1047:
                        if (enable)
                        {
                            _buffer.EnterAlternateScreen(saveCursor: false, clearAlternate: true);
                        }
                        else
                        {
                            _buffer.ExitAlternateScreen(restoreCursor: false);
                        }
                        break;
                    case 1048:
                        if (enable)
                        {
                            _buffer.SaveCursor();
                        }
                        else
                        {
                            _buffer.RestoreCursor();
                        }
                        break;
                    case 1049:
                        if (enable)
                        {
                            _buffer.EnterAlternateScreen(saveCursor: true, clearAlternate: true);
                        }
                        else
                        {
                            _buffer.ExitAlternateScreen(restoreCursor: true);
                        }
                        break;
                    case 2004:
                        _buffer.SetBracketedPasteMode(enable);
                        break;
                }
            }
        }

        private void DispatchSgrLocked()
        {
            if (_csiParams.Groups.Count == 0)
            {
                _buffer.ResetStyle();
                return;
            }

            TerminalCellStyle style = _buffer.CurrentStyle;
            for (int i = 0; i < _csiParams.Groups.Count; i++)
            {
                int[] group = _csiParams.Groups[i];
                int code = group.Length > 0 && group[0] >= 0 ? group[0] : 0;

                switch (code)
                {
                    case 0:
                        style = TerminalCellStyle.Default;
                        break;
                    case 1:
                        style = style.AddAttribute(TerminalCellAttributes.Bold);
                        break;
                    case 2:
                        style = style.AddAttribute(TerminalCellAttributes.Dim);
                        break;
                    case 3:
                        style = style.AddAttribute(TerminalCellAttributes.Italic);
                        break;
                    case 4:
                        style = style.AddAttribute(TerminalCellAttributes.Underline);
                        break;
                    case 5:
                    case 6:
                        style = style.AddAttribute(TerminalCellAttributes.Blink);
                        break;
                    case 7:
                        style = style.AddAttribute(TerminalCellAttributes.Inverse);
                        break;
                    case 8:
                        style = style.AddAttribute(TerminalCellAttributes.Hidden);
                        break;
                    case 9:
                        style = style.AddAttribute(TerminalCellAttributes.Strikethrough);
                        break;
                    case 21:
                        style = style.AddAttribute(TerminalCellAttributes.Underline);
                        break;
                    case 22:
                        style = style.RemoveAttribute(TerminalCellAttributes.Bold | TerminalCellAttributes.Dim);
                        break;
                    case 23:
                        style = style.RemoveAttribute(TerminalCellAttributes.Italic);
                        break;
                    case 24:
                        style = style.RemoveAttribute(TerminalCellAttributes.Underline);
                        break;
                    case 25:
                        style = style.RemoveAttribute(TerminalCellAttributes.Blink);
                        break;
                    case 27:
                        style = style.RemoveAttribute(TerminalCellAttributes.Inverse);
                        break;
                    case 28:
                        style = style.RemoveAttribute(TerminalCellAttributes.Hidden);
                        break;
                    case 29:
                        style = style.RemoveAttribute(TerminalCellAttributes.Strikethrough);
                        break;
                    case 38:
                        if (TryParseExtendedColor(ref i, isForeground: true, out TerminalColor fgExt))
                        {
                            style = style.WithForeground(fgExt);
                        }
                        break;
                    case 39:
                        style = style.WithForeground(TerminalColor.DefaultForeground);
                        break;
                    case 48:
                        if (TryParseExtendedColor(ref i, isForeground: false, out TerminalColor bgExt))
                        {
                            style = style.WithBackground(bgExt);
                        }
                        break;
                    case 49:
                        style = style.WithBackground(TerminalColor.DefaultBackground);
                        break;
                    default:
                        if (code >= 30 && code <= 37)
                        {
                            style = style.WithForeground(TerminalColor.FromAnsi16(code - 30, isForeground: true));
                        }
                        else if (code >= 40 && code <= 47)
                        {
                            style = style.WithBackground(TerminalColor.FromAnsi16(code - 40, isForeground: false));
                        }
                        else if (code >= 90 && code <= 97)
                        {
                            style = style.WithForeground(TerminalColor.FromAnsi16(code - 90 + 8, isForeground: true));
                        }
                        else if (code >= 100 && code <= 107)
                        {
                            style = style.WithBackground(TerminalColor.FromAnsi16(code - 100 + 8, isForeground: false));
                        }
                        break;
                }
            }

            _buffer.SetCurrentStyle(style);
        }

        private bool TryParseExtendedColor(ref int index, bool isForeground, out TerminalColor color)
        {
            color = isForeground ? TerminalColor.DefaultForeground : TerminalColor.DefaultBackground;
            int[] group = _csiParams.Groups[index];

            // Colon-separated subparameter form: 38:5:n or 38:2:r:g:b or 38:2::r:g:b
            if (group.Length >= 3)
            {
                int mode = group[1];
                if (mode == 5 && group[2] >= 0)
                {
                    color = TerminalColor.FromAnsi256(group[2], isForeground);
                    return true;
                }
                if (mode == 2)
                {
                    if (group.Length >= 6 && group[2] < 0)
                    {
                        byte r = (byte)Math.Clamp(group[3], 0, 255);
                        byte g = (byte)Math.Clamp(group[4], 0, 255);
                        byte b = (byte)Math.Clamp(group[5], 0, 255);
                        color = TerminalColor.FromTrueColor(r, g, b, isForeground);
                        return true;
                    }
                    if (group.Length >= 5)
                    {
                        byte r = (byte)Math.Clamp(Math.Max(0, group[2]), 0, 255);
                        byte g = (byte)Math.Clamp(Math.Max(0, group[3]), 0, 255);
                        byte b = (byte)Math.Clamp(Math.Max(0, group[4]), 0, 255);
                        color = TerminalColor.FromTrueColor(r, g, b, isForeground);
                        return true;
                    }
                }
                return false;
            }

            // Semicolon-separated form: 38;5;n or 38;2;r;g;b
            if (index + 1 >= _csiParams.Groups.Count)
            {
                return false;
            }

            int nextMode = _csiParams.GetParam(index + 1, -1);
            if (nextMode == 5 && index + 2 < _csiParams.Groups.Count)
            {
                int paletteIndex = _csiParams.GetParam(index + 2, 0);
                color = TerminalColor.FromAnsi256(paletteIndex, isForeground);
                index += 2;
                return true;
            }

            if (nextMode == 2 && index + 4 < _csiParams.Groups.Count)
            {
                byte r = (byte)Math.Clamp(_csiParams.GetParam(index + 2, 0), 0, 255);
                byte g = (byte)Math.Clamp(_csiParams.GetParam(index + 3, 0), 0, 255);
                byte b = (byte)Math.Clamp(_csiParams.GetParam(index + 4, 0), 0, 255);
                color = TerminalColor.FromTrueColor(r, g, b, isForeground);
                index += 4;
                return true;
            }

            return false;
        }

        private void DispatchOscLocked()
        {
            string payload = _oscBuffer.ToString();
            _oscBuffer.Clear();
            if (payload.Length == 0)
            {
                return;
            }

            int sep = payload.IndexOf(';');
            if (sep <= 0)
            {
                return;
            }

            string code = payload.Substring(0, sep);
            if (string.Equals(code, "0", StringComparison.Ordinal) || string.Equals(code, "2", StringComparison.Ordinal))
            {
                _buffer.SetWindowTitle(payload.Substring(sep + 1));
            }
        }
    }
}
