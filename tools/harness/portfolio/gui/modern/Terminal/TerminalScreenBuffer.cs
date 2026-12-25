#nullable enable
using System;
using System.Collections.Generic;
using System.Text;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Thread-safe dirty-line invalidation snapshot consumed by terminal viewports.
    /// </summary>
    public sealed class TerminalDirtySnapshot
    {
        public TerminalDirtySnapshot(
            int[] dirtyRows,
            bool fullRedraw,
            int cursorRow,
            int cursorColumn,
            bool cursorVisible,
            bool isAlternateScreen,
            int scrollbackCount,
            int columns,
            int rows,
            long version)
        {
            DirtyRows = dirtyRows ?? Array.Empty<int>();
            FullRedraw = fullRedraw;
            CursorRow = cursorRow;
            CursorColumn = cursorColumn;
            CursorVisible = cursorVisible;
            IsAlternateScreen = isAlternateScreen;
            ScrollbackCount = scrollbackCount;
            Columns = columns;
            Rows = rows;
            Version = version;
        }

        public int[] DirtyRows { get; }
        public bool FullRedraw { get; }
        public int CursorRow { get; }
        public int CursorColumn { get; }
        public bool CursorVisible { get; }
        public bool IsAlternateScreen { get; }
        public int ScrollbackCount { get; }
        public int Columns { get; }
        public int Rows { get; }
        public long Version { get; }
    }

    public sealed class TerminalBufferChangedEventArgs : EventArgs
    {
        public TerminalBufferChangedEventArgs(bool fullRedraw, int dirtyRowCount, bool isAlternateScreen, long version)
        {
            FullRedraw = fullRedraw;
            DirtyRowCount = dirtyRowCount;
            IsAlternateScreen = isAlternateScreen;
            Version = version;
        }

        public bool FullRedraw { get; }
        public int DirtyRowCount { get; }
        public bool IsAlternateScreen { get; }
        public long Version { get; }
    }

    /// <summary>
    /// Thread-safe terminal cell buffer with primary/alternate screens, scroll regions,
    /// bounded circular scrollback ring (default 10,000 lines), and dirty-line invalidation.
    /// </summary>
    public sealed class TerminalScreenBuffer
    {
        public const int DefaultScrollbackLines = 10000;
        public const int MinScrollbackLines = 0;
        public const int MaxScrollbackLines = 200000;

        private const int DefaultTabWidth = 8;

        private sealed class TerminalRow
        {
            public TerminalCell[] Cells;
            public bool IsWrapped;

            public TerminalRow(int columns, TerminalCell fill)
            {
                Cells = new TerminalCell[columns];
                Array.Fill(Cells, fill);
            }

            public TerminalRow(TerminalCell[] cells, bool isWrapped)
            {
                Cells = cells;
                IsWrapped = isWrapped;
            }

            public void Clear(TerminalCell fill)
            {
                Array.Fill(Cells, fill);
                IsWrapped = false;
            }

            public TerminalRow Clone()
            {
                var copy = new TerminalCell[Cells.Length];
                Array.Copy(Cells, copy, Cells.Length);
                return new TerminalRow(copy, IsWrapped);
            }
        }

        private readonly object _syncRoot = new object();

        private TerminalRow[] _primaryScreen;
        private TerminalRow[] _alternateScreen;
        private TerminalRow[] _activeScreen;
        private bool[] _dirtyRows;
        private bool _fullRedraw;

        private TerminalRow?[] _scrollbackRing;
        private int _scrollbackCapacity;
        private int _scrollbackHead;
        private int _scrollbackCount;
        private long _totalScrolledOutLines;

        private int _columns;
        private int _rows;
        private int _cursorRow;
        private int _cursorCol;
        private bool _pendingWrap;
        private bool _cursorVisible = true;
        private bool _originMode;
        private bool _autoWrapMode = true;
        private bool _bracketedPasteMode;
        private bool _applicationCursorKeysMode;
        private bool _isAlternateScreen;
        private int _scrollTop;
        private int _scrollBottom;

        private int _savedCursorRowPrimary;
        private int _savedCursorColPrimary;
        private bool _savedPendingWrapPrimary;
        private TerminalCellStyle _savedStylePrimary = TerminalCellStyle.Default;
        private bool _savedOriginModePrimary;

        private int _savedCursorRowAlt;
        private int _savedCursorColAlt;
        private bool _savedPendingWrapAlt;
        private TerminalCellStyle _savedStyleAlt = TerminalCellStyle.Default;
        private bool _savedOriginModeAlt;

        private int _primaryScrollTop;
        private int _primaryScrollBottom;

        private TerminalCellStyle _currentStyle = TerminalCellStyle.Default;
        private string _windowTitle = string.Empty;
        private long _version;
        private int _updateDepth;
        private bool _pendingNotify;

        public TerminalScreenBuffer(
            int columns = 120,
            int rows = 30,
            int scrollbackCapacity = DefaultScrollbackLines)
        {
            ConPtyNative.ValidateDimensions(columns, rows);
            ValidateScrollbackCapacity(scrollbackCapacity);

            _columns = columns;
            _rows = rows;
            _scrollbackCapacity = scrollbackCapacity;
            _scrollTop = 0;
            _scrollBottom = rows - 1;
            _primaryScrollTop = 0;
            _primaryScrollBottom = rows - 1;

            _primaryScreen = AllocateScreen(rows, columns);
            _alternateScreen = AllocateScreen(rows, columns);
            _activeScreen = _primaryScreen;
            _dirtyRows = new bool[rows];
            _scrollbackRing = scrollbackCapacity > 0 ? new TerminalRow?[scrollbackCapacity] : Array.Empty<TerminalRow?>();
            _fullRedraw = true;
        }

        public event EventHandler<TerminalBufferChangedEventArgs>? Changed;

        public int Columns { get { lock (_syncRoot) { return _columns; } } }
        public int Rows { get { lock (_syncRoot) { return _rows; } } }
        public int CursorRow { get { lock (_syncRoot) { return _cursorRow; } } }
        public int CursorColumn { get { lock (_syncRoot) { return _cursorCol; } } }
        public bool CursorVisible { get { lock (_syncRoot) { return _cursorVisible; } } }
        public bool OriginMode { get { lock (_syncRoot) { return _originMode; } } }
        public bool AutoWrapMode { get { lock (_syncRoot) { return _autoWrapMode; } } }
        public bool BracketedPasteMode { get { lock (_syncRoot) { return _bracketedPasteMode; } } }
        public bool ApplicationCursorKeysMode { get { lock (_syncRoot) { return _applicationCursorKeysMode; } } }
        public bool IsAlternateScreen { get { lock (_syncRoot) { return _isAlternateScreen; } } }
        public int ScrollTop { get { lock (_syncRoot) { return _scrollTop; } } }
        public int ScrollBottom { get { lock (_syncRoot) { return _scrollBottom; } } }
        public int ScrollbackCapacity { get { lock (_syncRoot) { return _scrollbackCapacity; } } }
        public int ScrollbackCount { get { lock (_syncRoot) { return _scrollbackCount; } } }
        public long TotalScrolledOutLines { get { lock (_syncRoot) { return _totalScrolledOutLines; } } }
        public TerminalCellStyle CurrentStyle { get { lock (_syncRoot) { return _currentStyle; } } }
        public string WindowTitle { get { lock (_syncRoot) { return _windowTitle; } } }
        public long Version { get { lock (_syncRoot) { return _version; } } }

        public bool HasDirtyLines
        {
            get
            {
                lock (_syncRoot)
                {
                    if (_fullRedraw)
                    {
                        return true;
                    }
                    for (int i = 0; i < _dirtyRows.Length; i++)
                    {
                        if (_dirtyRows[i])
                        {
                            return true;
                        }
                    }
                    return false;
                }
            }
        }

        public bool HasFullRedrawPending
        {
            get { lock (_syncRoot) { return _fullRedraw; } }
        }

        public void BeginUpdate()
        {
            lock (_syncRoot)
            {
                _updateDepth++;
            }
        }

        public void EndUpdate()
        {
            TerminalBufferChangedEventArgs? notifyArgs = null;
            lock (_syncRoot)
            {
                if (_updateDepth > 0)
                {
                    _updateDepth--;
                }
                if (_updateDepth == 0 && _pendingNotify)
                {
                    _pendingNotify = false;
                    notifyArgs = CreateChangedArgsLocked();
                }
            }

            if (notifyArgs != null)
            {
                Changed?.Invoke(this, notifyArgs);
            }
        }

        public void SetScrollbackCapacity(int capacity)
        {
            ValidateScrollbackCapacity(capacity);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (capacity == _scrollbackCapacity)
                {
                    return;
                }

                var nextRing = capacity > 0 ? new TerminalRow?[capacity] : Array.Empty<TerminalRow?>();
                int keep = Math.Min(_scrollbackCount, capacity);
                int startOffset = _scrollbackCount - keep;
                for (int i = 0; i < keep; i++)
                {
                    int srcIndex = (_scrollbackHead + startOffset + i) % _scrollbackCapacity;
                    nextRing[i] = _scrollbackRing[srcIndex];
                }

                _scrollbackRing = nextRing;
                _scrollbackCapacity = capacity;
                _scrollbackHead = 0;
                _scrollbackCount = keep;
                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }

            RaiseChangedIfReady(notifyArgs);
        }

        public void WriteRune(Rune rune)
        {
            TerminalBufferChangedEventArgs? notifyArgs = null;
            lock (_syncRoot)
            {
                int width = UnicodeDisplayWidth.GetDisplayWidth(rune);
                if (width == 0)
                {
                    if (UnicodeDisplayWidth.IsCombining(rune))
                    {
                        AttachCombiningMarkLocked(rune);
                        notifyArgs = RecordChangeLocked();
                    }
                }
                else if (width == 2 && _columns >= 2)
                {
                    WriteWideRuneLocked(rune);
                    notifyArgs = RecordChangeLocked();
                }
                else
                {
                    WriteSingleWidthRuneLocked(rune);
                    notifyArgs = RecordChangeLocked();
                }
            }

            RaiseChangedIfReady(notifyArgs);
        }

        public void CarriageReturn()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _cursorCol = 0;
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void LineFeed()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                LineFeedLocked();
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void NextLine()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _cursorCol = 0;
                _pendingWrap = false;
                LineFeedLocked();
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void ReverseIndex()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _pendingWrap = false;
                if (_cursorRow == _scrollTop)
                {
                    ScrollRegionDownLocked(_scrollTop, _scrollBottom, 1);
                }
                else if (_cursorRow > 0)
                {
                    _cursorRow--;
                }
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void Backspace()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _pendingWrap = false;
                if (_cursorCol > 0)
                {
                    _cursorCol--;
                }
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void Tab()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _pendingWrap = false;
                int nextStop = ((_cursorCol / DefaultTabWidth) + 1) * DefaultTabWidth;
                _cursorCol = Math.Min(_columns - 1, nextStop);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetCursorPosition(int row1Based, int col1Based)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int r = (row1Based <= 0 ? 1 : row1Based) - 1;
                int c = (col1Based <= 0 ? 1 : col1Based) - 1;
                if (_originMode)
                {
                    _cursorRow = Math.Clamp(_scrollTop + r, _scrollTop, _scrollBottom);
                }
                else
                {
                    _cursorRow = Math.Clamp(r, 0, _rows - 1);
                }
                _cursorCol = Math.Clamp(c, 0, _columns - 1);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorUp(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int topLimit = _originMode ? _scrollTop : 0;
                _cursorRow = Math.Max(topLimit, _cursorRow - n);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorDown(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int bottomLimit = _originMode ? _scrollBottom : (_rows - 1);
                _cursorRow = Math.Min(bottomLimit, _cursorRow + n);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorForward(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _cursorCol = Math.Min(_columns - 1, _cursorCol + n);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorBackward(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _cursorCol = Math.Max(0, _cursorCol - n);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetCursorColumn(int col1Based)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int c = (col1Based <= 0 ? 1 : col1Based) - 1;
                _cursorCol = Math.Clamp(c, 0, _columns - 1);
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetCursorRow(int row1Based)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int r = (row1Based <= 0 ? 1 : row1Based) - 1;
                if (_originMode)
                {
                    _cursorRow = Math.Clamp(_scrollTop + r, _scrollTop, _scrollBottom);
                }
                else
                {
                    _cursorRow = Math.Clamp(r, 0, _rows - 1);
                }
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorNextLine(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int bottomLimit = _originMode ? _scrollBottom : (_rows - 1);
                _cursorRow = Math.Min(bottomLimit, _cursorRow + n);
                _cursorCol = 0;
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void MoveCursorPrevLine(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int topLimit = _originMode ? _scrollTop : 0;
                _cursorRow = Math.Max(topLimit, _cursorRow - n);
                _cursorCol = 0;
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SaveCursor()
        {
            lock (_syncRoot)
            {
                SaveCursorLocked(_isAlternateScreen);
            }
        }

        public void RestoreCursor()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                RestoreCursorLocked(_isAlternateScreen);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetCurrentStyle(TerminalCellStyle style)
        {
            lock (_syncRoot)
            {
                _currentStyle = style;
            }
        }

        public void ResetStyle()
        {
            lock (_syncRoot)
            {
                _currentStyle = TerminalCellStyle.Default;
            }
        }

        public void SetWindowTitle(string title)
        {
            lock (_syncRoot)
            {
                _windowTitle = title ?? string.Empty;
            }
        }

        public void SetCursorVisible(bool visible)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (_cursorVisible == visible)
                {
                    return;
                }
                _cursorVisible = visible;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetOriginMode(bool enabled)
        {
            lock (_syncRoot)
            {
                _originMode = enabled;
                _cursorRow = enabled ? _scrollTop : 0;
                _cursorCol = 0;
                _pendingWrap = false;
            }
        }

        public void SetAutoWrapMode(bool enabled)
        {
            lock (_syncRoot)
            {
                _autoWrapMode = enabled;
                if (!enabled)
                {
                    _pendingWrap = false;
                }
            }
        }

        public void SetBracketedPasteMode(bool enabled)
        {
            lock (_syncRoot)
            {
                _bracketedPasteMode = enabled;
            }
        }

        public void SetApplicationCursorKeysMode(bool enabled)
        {
            lock (_syncRoot)
            {
                _applicationCursorKeysMode = enabled;
            }
        }

        public void EnterAlternateScreen(bool saveCursor = true, bool clearAlternate = true)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (saveCursor)
                {
                    SaveCursorLocked(isAlternate: false);
                }

                if (!_isAlternateScreen)
                {
                    _primaryScrollTop = _scrollTop;
                    _primaryScrollBottom = _scrollBottom;
                    _isAlternateScreen = true;
                    _activeScreen = _alternateScreen;
                }

                _scrollTop = 0;
                _scrollBottom = _rows - 1;
                _pendingWrap = false;

                if (clearAlternate)
                {
                    TerminalCell blank = TerminalCell.CreateBlank(TerminalCellStyle.Default);
                    for (int r = 0; r < _rows; r++)
                    {
                        _alternateScreen[r].Clear(blank);
                    }
                    _cursorRow = 0;
                    _cursorCol = 0;
                }

                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }

            RaiseChangedIfReady(notifyArgs);
        }

        public void ExitAlternateScreen(bool restoreCursor = true)
        {
            TerminalBufferChangedEventArgs? notifyArgs = null;
            lock (_syncRoot)
            {
                if (!_isAlternateScreen)
                {
                    return;
                }

                _isAlternateScreen = false;
                _activeScreen = _primaryScreen;
                _scrollTop = Math.Clamp(_primaryScrollTop, 0, Math.Max(0, _rows - 1));
                _scrollBottom = Math.Clamp(_primaryScrollBottom, _scrollTop, _rows - 1);

                if (restoreCursor)
                {
                    RestoreCursorLocked(isAlternate: false);
                }

                _pendingWrap = false;
                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }

            RaiseChangedIfReady(notifyArgs);
        }

        public void EraseInDisplay(int mode)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);
                switch (mode)
                {
                    case 0: // Cursor to end of screen
                        ClearCellRangeLocked(_cursorRow, _cursorCol, _columns - 1, blank);
                        for (int r = _cursorRow + 1; r < _rows; r++)
                        {
                            _activeScreen[r].Clear(blank);
                            MarkRowDirtyLocked(r);
                        }
                        break;

                    case 1: // Beginning of screen to cursor
                        for (int r = 0; r < _cursorRow; r++)
                        {
                            _activeScreen[r].Clear(blank);
                            MarkRowDirtyLocked(r);
                        }
                        ClearCellRangeLocked(_cursorRow, 0, _cursorCol, blank);
                        break;

                    case 2: // Entire screen
                        for (int r = 0; r < _rows; r++)
                        {
                            _activeScreen[r].Clear(blank);
                        }
                        MarkAllDirtyLocked();
                        break;

                    case 3: // Entire screen + scrollback
                        for (int r = 0; r < _rows; r++)
                        {
                            _activeScreen[r].Clear(blank);
                        }
                        if (!_isAlternateScreen)
                        {
                            ClearScrollbackLocked();
                        }
                        MarkAllDirtyLocked();
                        break;
                }

                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void EraseInLine(int mode)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);
                switch (mode)
                {
                    case 0:
                        ClearCellRangeLocked(_cursorRow, _cursorCol, _columns - 1, blank);
                        break;
                    case 1:
                        ClearCellRangeLocked(_cursorRow, 0, _cursorCol, blank);
                        break;
                    case 2:
                        _activeScreen[_cursorRow].Clear(blank);
                        MarkRowDirtyLocked(_cursorRow);
                        break;
                }

                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void EraseCharacters(int count)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int endCol = Math.Min(_columns - 1, _cursorCol + n - 1);
                ClearCellRangeLocked(_cursorRow, _cursorCol, endCol, TerminalCell.CreateBlank(_currentStyle));
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void InsertCharacters(int count)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                TerminalRow row = _activeScreen[_cursorRow];
                BreakWideCharAtLocked(row, _cursorCol);
                int shift = Math.Min(n, _columns - _cursorCol);
                for (int c = _columns - 1; c >= _cursorCol + shift; c--)
                {
                    row.Cells[c] = row.Cells[c - shift];
                }
                TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);
                for (int c = _cursorCol; c < _cursorCol + shift; c++)
                {
                    row.Cells[c] = blank;
                }
                // Clear dangling leading wide char at right edge.
                if (row.Cells[_columns - 1].IsWideLeading)
                {
                    row.Cells[_columns - 1] = blank;
                }
                _pendingWrap = false;
                MarkRowDirtyLocked(_cursorRow);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void DeleteCharacters(int count)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                TerminalRow row = _activeScreen[_cursorRow];
                BreakWideCharAtLocked(row, _cursorCol);
                int shift = Math.Min(n, _columns - _cursorCol);
                if (_cursorCol + shift < _columns)
                {
                    BreakWideCharAtLocked(row, _cursorCol + shift);
                }
                for (int c = _cursorCol; c < _columns - shift; c++)
                {
                    row.Cells[c] = row.Cells[c + shift];
                }
                TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);
                for (int c = _columns - shift; c < _columns; c++)
                {
                    row.Cells[c] = blank;
                }
                _pendingWrap = false;
                MarkRowDirtyLocked(_cursorRow);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void InsertLines(int count)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (_cursorRow >= _scrollTop && _cursorRow <= _scrollBottom)
                {
                    ScrollRegionDownLocked(_cursorRow, _scrollBottom, n);
                }
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void DeleteLines(int count)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (_cursorRow >= _scrollTop && _cursorRow <= _scrollBottom)
                {
                    ScrollRegionUpLocked(_cursorRow, _scrollBottom, n, captureScrollback: false);
                }
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void ScrollUp(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                bool capture = !_isAlternateScreen && _scrollTop == 0;
                ScrollRegionUpLocked(_scrollTop, _scrollBottom, n, captureScrollback: capture);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void ScrollDown(int count = 1)
        {
            int n = Math.Max(1, count);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                ScrollRegionDownLocked(_scrollTop, _scrollBottom, n);
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void SetScrollRegion(int top1Based, int bottom1Based)
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                int top = (top1Based <= 0 ? 1 : top1Based) - 1;
                int bottom = (bottom1Based <= 0 ? _rows : bottom1Based) - 1;
                top = Math.Clamp(top, 0, _rows - 1);
                bottom = Math.Clamp(bottom, 0, _rows - 1);

                if (top < bottom)
                {
                    _scrollTop = top;
                    _scrollBottom = bottom;
                }
                else
                {
                    _scrollTop = 0;
                    _scrollBottom = _rows - 1;
                }

                if (!_isAlternateScreen)
                {
                    _primaryScrollTop = _scrollTop;
                    _primaryScrollBottom = _scrollBottom;
                }

                _cursorRow = _originMode ? _scrollTop : 0;
                _cursorCol = 0;
                _pendingWrap = false;
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void Reset()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                _currentStyle = TerminalCellStyle.Default;
                _cursorRow = 0;
                _cursorCol = 0;
                _pendingWrap = false;
                _cursorVisible = true;
                _originMode = false;
                _autoWrapMode = true;
                _bracketedPasteMode = false;
                _applicationCursorKeysMode = false;
                _isAlternateScreen = false;
                _activeScreen = _primaryScreen;
                _scrollTop = 0;
                _scrollBottom = _rows - 1;
                _primaryScrollTop = 0;
                _primaryScrollBottom = _rows - 1;
                _windowTitle = string.Empty;

                TerminalCell blank = TerminalCell.CreateBlank(TerminalCellStyle.Default);
                for (int r = 0; r < _rows; r++)
                {
                    _primaryScreen[r].Clear(blank);
                    _alternateScreen[r].Clear(blank);
                }

                ClearScrollbackLocked();
                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public void Resize(int columns, int rows)
        {
            ConPtyNative.ValidateDimensions(columns, rows);
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                if (columns == _columns && rows == _rows)
                {
                    return;
                }

                _primaryScreen = ResizeScreen(_primaryScreen, _rows, _columns, rows, columns);
                _alternateScreen = ResizeScreen(_alternateScreen, _rows, _columns, rows, columns);
                _activeScreen = _isAlternateScreen ? _alternateScreen : _primaryScreen;
                _columns = columns;
                _rows = rows;
                _dirtyRows = new bool[rows];
                _cursorRow = Math.Clamp(_cursorRow, 0, rows - 1);
                _cursorCol = Math.Clamp(_cursorCol, 0, columns - 1);
                _scrollTop = 0;
                _scrollBottom = rows - 1;
                _primaryScrollTop = 0;
                _primaryScrollBottom = rows - 1;
                _pendingWrap = false;
                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public int[] PeekDirtyLines()
        {
            lock (_syncRoot)
            {
                return CollectDirtyRowsLocked();
            }
        }

        public int[] ConsumeDirtyLines()
        {
            lock (_syncRoot)
            {
                int[] rows = CollectDirtyRowsLocked();
                Array.Clear(_dirtyRows, 0, _dirtyRows.Length);
                _fullRedraw = false;
                return rows;
            }
        }

        public TerminalDirtySnapshot ConsumeDirtyState()
        {
            lock (_syncRoot)
            {
                int[] rows = CollectDirtyRowsLocked();
                bool full = _fullRedraw;
                Array.Clear(_dirtyRows, 0, _dirtyRows.Length);
                _fullRedraw = false;
                return new TerminalDirtySnapshot(
                    rows,
                    full,
                    _cursorRow,
                    _cursorCol,
                    _cursorVisible,
                    _isAlternateScreen,
                    _scrollbackCount,
                    _columns,
                    _rows,
                    _version);
            }
        }

        public void MarkAllDirty()
        {
            TerminalBufferChangedEventArgs? notifyArgs;
            lock (_syncRoot)
            {
                MarkAllDirtyLocked();
                notifyArgs = RecordChangeLocked();
            }
            RaiseChangedIfReady(notifyArgs);
        }

        public TerminalCell GetCell(int row, int col)
        {
            lock (_syncRoot)
            {
                if (row < 0 || row >= _rows || col < 0 || col >= _columns)
                {
                    throw new ArgumentOutOfRangeException(row < 0 || row >= _rows ? nameof(row) : nameof(col));
                }
                return _activeScreen[row].Cells[col];
            }
        }

        public TerminalLineSnapshot GetVisibleLine(int rowIndex)
        {
            lock (_syncRoot)
            {
                if (rowIndex < 0 || rowIndex >= _rows)
                {
                    throw new ArgumentOutOfRangeException(nameof(rowIndex));
                }
                long absIndex = _isAlternateScreen ? rowIndex : (_totalScrolledOutLines + rowIndex);
                TerminalRow row = _activeScreen[rowIndex];
                var cellsCopy = new TerminalCell[row.Cells.Length];
                Array.Copy(row.Cells, cellsCopy, row.Cells.Length);
                return new TerminalLineSnapshot(absIndex, row.IsWrapped, cellsCopy);
            }
        }

        public IReadOnlyList<TerminalLineSnapshot> GetVisibleLinesSnapshot()
        {
            lock (_syncRoot)
            {
                var list = new List<TerminalLineSnapshot>(_rows);
                for (int r = 0; r < _rows; r++)
                {
                    long absIndex = _isAlternateScreen ? r : (_totalScrolledOutLines + r);
                    TerminalRow row = _activeScreen[r];
                    var cellsCopy = new TerminalCell[row.Cells.Length];
                    Array.Copy(row.Cells, cellsCopy, row.Cells.Length);
                    list.Add(new TerminalLineSnapshot(absIndex, row.IsWrapped, cellsCopy));
                }
                return list;
            }
        }

        public TerminalLineSnapshot GetScrollbackLine(int scrollbackIndex)
        {
            lock (_syncRoot)
            {
                if (scrollbackIndex < 0 || scrollbackIndex >= _scrollbackCount)
                {
                    throw new ArgumentOutOfRangeException(nameof(scrollbackIndex));
                }
                int slot = (_scrollbackHead + scrollbackIndex) % _scrollbackCapacity;
                TerminalRow row = _scrollbackRing[slot]!;
                long absIndex = (_totalScrolledOutLines - _scrollbackCount) + scrollbackIndex;
                var cellsCopy = new TerminalCell[row.Cells.Length];
                Array.Copy(row.Cells, cellsCopy, row.Cells.Length);
                return new TerminalLineSnapshot(absIndex, row.IsWrapped, cellsCopy);
            }
        }

        public IReadOnlyList<TerminalLineSnapshot> GetAllLinesSnapshot(bool includeAlternateWhenActive = false)
        {
            lock (_syncRoot)
            {
                var list = new List<TerminalLineSnapshot>(_scrollbackCount + _rows);
                long firstScrollbackIndex = _totalScrolledOutLines - _scrollbackCount;
                for (int i = 0; i < _scrollbackCount; i++)
                {
                    int slot = (_scrollbackHead + i) % _scrollbackCapacity;
                    TerminalRow row = _scrollbackRing[slot]!;
                    var cellsCopy = new TerminalCell[row.Cells.Length];
                    Array.Copy(row.Cells, cellsCopy, row.Cells.Length);
                    list.Add(new TerminalLineSnapshot(firstScrollbackIndex + i, row.IsWrapped, cellsCopy));
                }

                TerminalRow[] screen = (includeAlternateWhenActive && _isAlternateScreen)
                    ? _alternateScreen
                    : _primaryScreen;
                for (int r = 0; r < _rows; r++)
                {
                    TerminalRow row = screen[r];
                    var cellsCopy = new TerminalCell[row.Cells.Length];
                    Array.Copy(row.Cells, cellsCopy, row.Cells.Length);
                    list.Add(new TerminalLineSnapshot(_totalScrolledOutLines + r, row.IsWrapped, cellsCopy));
                }

                return list;
            }
        }

        public string GetVisibleLineText(int row, bool trimTrailingSpaces = true)
        {
            return GetVisibleLine(row).GetPlainText(trimTrailingSpaces);
        }

        public string GetAllPlainText(bool trimTrailingBlankLines = true)
        {
            IReadOnlyList<TerminalLineSnapshot> lines = GetAllLinesSnapshot(includeAlternateWhenActive: false);
            var textLines = new List<string>(lines.Count);
            for (int i = 0; i < lines.Count; i++)
            {
                textLines.Add(lines[i].GetPlainText(trimTrailingSpaces: true));
            }

            if (trimTrailingBlankLines)
            {
                while (textLines.Count > 0 && textLines[textLines.Count - 1].Length == 0)
                {
                    textLines.RemoveAt(textLines.Count - 1);
                }
            }

            return string.Join("\n", textLines);
        }

        private void WriteSingleWidthRuneLocked(Rune rune)
        {
            if (_pendingWrap)
            {
                if (_autoWrapMode)
                {
                    _activeScreen[_cursorRow].IsWrapped = true;
                    LineFeedLocked();
                    _cursorCol = 0;
                }
                _pendingWrap = false;
            }

            TerminalRow row = _activeScreen[_cursorRow];
            BreakWideCharAtLocked(row, _cursorCol);
            row.Cells[_cursorCol] = new TerminalCell(rune.Value, 1, _currentStyle.RemoveAttribute(TerminalCellAttributes.WideTrailing));
            MarkRowDirtyLocked(_cursorRow);

            if (_cursorCol >= _columns - 1)
            {
                _cursorCol = _columns - 1;
                _pendingWrap = _autoWrapMode;
            }
            else
            {
                _cursorCol++;
            }
        }

        private void WriteWideRuneLocked(Rune rune)
        {
            if (_pendingWrap)
            {
                if (_autoWrapMode)
                {
                    _activeScreen[_cursorRow].IsWrapped = true;
                    LineFeedLocked();
                    _cursorCol = 0;
                }
                _pendingWrap = false;
            }

            if (_cursorCol >= _columns - 1)
            {
                TerminalRow currentRow = _activeScreen[_cursorRow];
                BreakWideCharAtLocked(currentRow, _columns - 1);
                currentRow.Cells[_columns - 1] = TerminalCell.CreateBlank(_currentStyle);
                MarkRowDirtyLocked(_cursorRow);

                if (_autoWrapMode)
                {
                    currentRow.IsWrapped = true;
                    LineFeedLocked();
                    _cursorCol = 0;
                }
                else
                {
                    _cursorCol = Math.Max(0, _columns - 2);
                }
            }

            TerminalRow row = _activeScreen[_cursorRow];
            BreakWideCharAtLocked(row, _cursorCol);
            BreakWideCharAtLocked(row, _cursorCol + 1);

            TerminalCellStyle leadStyle = _currentStyle.RemoveAttribute(TerminalCellAttributes.WideTrailing);
            row.Cells[_cursorCol] = new TerminalCell(rune.Value, 2, leadStyle);
            row.Cells[_cursorCol + 1] = TerminalCell.CreateContinuation(leadStyle);
            MarkRowDirtyLocked(_cursorRow);

            if (_cursorCol + 2 >= _columns)
            {
                _cursorCol = _columns - 1;
                _pendingWrap = _autoWrapMode;
            }
            else
            {
                _cursorCol += 2;
            }
        }

        private void AttachCombiningMarkLocked(Rune mark)
        {
            int targetCol = _pendingWrap ? (_columns - 1) : (_cursorCol - 1);
            if (targetCol < 0)
            {
                return;
            }

            TerminalRow row = _activeScreen[_cursorRow];
            if (row.Cells[targetCol].IsWideContinuation && targetCol > 0)
            {
                targetCol--;
            }

            row.Cells[targetCol] = row.Cells[targetCol].WithCombiningMark(mark);
            MarkRowDirtyLocked(_cursorRow);
        }

        private void LineFeedLocked()
        {
            _pendingWrap = false;
            if (_cursorRow == _scrollBottom)
            {
                bool capture = !_isAlternateScreen && _scrollTop == 0;
                ScrollRegionUpLocked(_scrollTop, _scrollBottom, 1, captureScrollback: capture);
            }
            else if (_cursorRow < _rows - 1)
            {
                _cursorRow++;
            }
        }

        private void ScrollRegionUpLocked(int top, int bottom, int count, bool captureScrollback)
        {
            int regionHeight = (bottom - top) + 1;
            int shift = Math.Min(count, regionHeight);
            TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);

            if (captureScrollback)
            {
                for (int i = 0; i < shift; i++)
                {
                    PushScrollbackLocked(_activeScreen[top + i].Clone());
                }
            }

            for (int r = top; r <= bottom - shift; r++)
            {
                _activeScreen[r] = _activeScreen[r + shift];
            }

            for (int r = bottom - shift + 1; r <= bottom; r++)
            {
                _activeScreen[r] = new TerminalRow(_columns, blank);
            }

            if (top == 0 && bottom == _rows - 1)
            {
                MarkAllDirtyLocked();
            }
            else
            {
                for (int r = top; r <= bottom; r++)
                {
                    MarkRowDirtyLocked(r);
                }
            }
        }

        private void ScrollRegionDownLocked(int top, int bottom, int count)
        {
            int regionHeight = (bottom - top) + 1;
            int shift = Math.Min(count, regionHeight);
            TerminalCell blank = TerminalCell.CreateBlank(_currentStyle);

            for (int r = bottom; r >= top + shift; r--)
            {
                _activeScreen[r] = _activeScreen[r - shift];
            }

            for (int r = top; r < top + shift; r++)
            {
                _activeScreen[r] = new TerminalRow(_columns, blank);
            }

            if (top == 0 && bottom == _rows - 1)
            {
                MarkAllDirtyLocked();
            }
            else
            {
                for (int r = top; r <= bottom; r++)
                {
                    MarkRowDirtyLocked(r);
                }
            }
        }

        private void PushScrollbackLocked(TerminalRow row)
        {
            _totalScrolledOutLines++;
            if (_scrollbackCapacity <= 0)
            {
                return;
            }

            if (_scrollbackCount < _scrollbackCapacity)
            {
                int slot = (_scrollbackHead + _scrollbackCount) % _scrollbackCapacity;
                _scrollbackRing[slot] = row;
                _scrollbackCount++;
            }
            else
            {
                _scrollbackRing[_scrollbackHead] = row;
                _scrollbackHead = (_scrollbackHead + 1) % _scrollbackCapacity;
            }
        }

        private void ClearScrollbackLocked()
        {
            if (_scrollbackRing.Length > 0)
            {
                Array.Clear(_scrollbackRing, 0, _scrollbackRing.Length);
            }
            _scrollbackHead = 0;
            _scrollbackCount = 0;
            _totalScrolledOutLines = 0;
        }

        private void ClearCellRangeLocked(int rowIndex, int startCol, int endCol, TerminalCell blank)
        {
            TerminalRow row = _activeScreen[rowIndex];
            int lo = Math.Clamp(startCol, 0, _columns - 1);
            int hi = Math.Clamp(endCol, 0, _columns - 1);
            if (lo > hi)
            {
                return;
            }

            BreakWideCharAtLocked(row, lo);
            BreakWideCharAtLocked(row, hi);
            for (int c = lo; c <= hi; c++)
            {
                row.Cells[c] = blank;
            }
            if (hi == _columns - 1)
            {
                row.IsWrapped = false;
            }
            MarkRowDirtyLocked(rowIndex);
        }

        private void BreakWideCharAtLocked(TerminalRow row, int col)
        {
            if (col < 0 || col >= _columns)
            {
                return;
            }

            TerminalCell cell = row.Cells[col];
            if (cell.IsWideContinuation && col > 0)
            {
                row.Cells[col - 1] = TerminalCell.CreateBlank(row.Cells[col - 1].Style);
                row.Cells[col] = TerminalCell.CreateBlank(cell.Style);
            }
            else if (cell.IsWideLeading && col + 1 < _columns)
            {
                row.Cells[col] = TerminalCell.CreateBlank(cell.Style);
                row.Cells[col + 1] = TerminalCell.CreateBlank(row.Cells[col + 1].Style);
            }
        }

        private void SaveCursorLocked(bool isAlternate)
        {
            if (isAlternate)
            {
                _savedCursorRowAlt = _cursorRow;
                _savedCursorColAlt = _cursorCol;
                _savedPendingWrapAlt = _pendingWrap;
                _savedStyleAlt = _currentStyle;
                _savedOriginModeAlt = _originMode;
            }
            else
            {
                _savedCursorRowPrimary = _cursorRow;
                _savedCursorColPrimary = _cursorCol;
                _savedPendingWrapPrimary = _pendingWrap;
                _savedStylePrimary = _currentStyle;
                _savedOriginModePrimary = _originMode;
            }
        }

        private void RestoreCursorLocked(bool isAlternate)
        {
            if (isAlternate)
            {
                _cursorRow = Math.Clamp(_savedCursorRowAlt, 0, _rows - 1);
                _cursorCol = Math.Clamp(_savedCursorColAlt, 0, _columns - 1);
                _pendingWrap = _savedPendingWrapAlt;
                _currentStyle = _savedStyleAlt;
                _originMode = _savedOriginModeAlt;
            }
            else
            {
                _cursorRow = Math.Clamp(_savedCursorRowPrimary, 0, _rows - 1);
                _cursorCol = Math.Clamp(_savedCursorColPrimary, 0, _columns - 1);
                _pendingWrap = _savedPendingWrapPrimary;
                _currentStyle = _savedStylePrimary;
                _originMode = _savedOriginModePrimary;
            }
        }

        private void MarkRowDirtyLocked(int row)
        {
            if (row >= 0 && row < _dirtyRows.Length)
            {
                _dirtyRows[row] = true;
            }
        }

        private void MarkAllDirtyLocked()
        {
            _fullRedraw = true;
            Array.Fill(_dirtyRows, true);
        }

        private int[] CollectDirtyRowsLocked()
        {
            if (_fullRedraw)
            {
                var all = new int[_rows];
                for (int i = 0; i < _rows; i++)
                {
                    all[i] = i;
                }
                return all;
            }

            int count = 0;
            for (int i = 0; i < _dirtyRows.Length; i++)
            {
                if (_dirtyRows[i])
                {
                    count++;
                }
            }

            if (count == 0)
            {
                return Array.Empty<int>();
            }

            var dirty = new int[count];
            int idx = 0;
            for (int i = 0; i < _dirtyRows.Length; i++)
            {
                if (_dirtyRows[i])
                {
                    dirty[idx++] = i;
                }
            }
            return dirty;
        }

        private TerminalBufferChangedEventArgs? RecordChangeLocked()
        {
            _version++;
            if (_updateDepth > 0)
            {
                _pendingNotify = true;
                return null;
            }
            return CreateChangedArgsLocked();
        }

        private TerminalBufferChangedEventArgs CreateChangedArgsLocked()
        {
            int dirtyCount = _fullRedraw ? _rows : 0;
            if (!_fullRedraw)
            {
                for (int i = 0; i < _dirtyRows.Length; i++)
                {
                    if (_dirtyRows[i])
                    {
                        dirtyCount++;
                    }
                }
            }
            return new TerminalBufferChangedEventArgs(_fullRedraw, dirtyCount, _isAlternateScreen, _version);
        }

        private void RaiseChangedIfReady(TerminalBufferChangedEventArgs? args)
        {
            if (args != null)
            {
                Changed?.Invoke(this, args);
            }
        }

        private static TerminalRow[] AllocateScreen(int rows, int columns)
        {
            TerminalCell blank = TerminalCell.CreateBlank(TerminalCellStyle.Default);
            var screen = new TerminalRow[rows];
            for (int r = 0; r < rows; r++)
            {
                screen[r] = new TerminalRow(columns, blank);
            }
            return screen;
        }

        private static TerminalRow[] ResizeScreen(
            TerminalRow[] source,
            int oldRows,
            int oldCols,
            int newRows,
            int newCols)
        {
            TerminalCell blank = TerminalCell.CreateBlank(TerminalCellStyle.Default);
            var dest = new TerminalRow[newRows];
            int copyRows = Math.Min(oldRows, newRows);
            int copyCols = Math.Min(oldCols, newCols);

            for (int r = 0; r < newRows; r++)
            {
                dest[r] = new TerminalRow(newCols, blank);
                if (r < copyRows)
                {
                    Array.Copy(source[r].Cells, dest[r].Cells, copyCols);
                    dest[r].IsWrapped = source[r].IsWrapped && newCols == oldCols;
                    if (newCols < oldCols && copyCols > 0 && dest[r].Cells[copyCols - 1].IsWideLeading)
                    {
                        dest[r].Cells[copyCols - 1] = blank;
                    }
                }
            }

            return dest;
        }

        private static void ValidateScrollbackCapacity(int capacity)
        {
            if (capacity < MinScrollbackLines || capacity > MaxScrollbackLines)
            {
                throw new ArgumentOutOfRangeException(
                    nameof(capacity),
                    capacity,
                    $"Scrollback capacity must be between {MinScrollbackLines} and {MaxScrollbackLines}.");
            }
        }
    }
}
