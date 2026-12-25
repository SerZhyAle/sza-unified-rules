#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Adapts live ConPTY <see cref="TerminalSession"/> instances and
    /// <see cref="SessionDeckController"/> bindings to the rich-surface
    /// <see cref="ITerminalSurfaceHost"/> contract (CANONR-0962), with zero listening
    /// network ports (invariant 11) and an in-process <see cref="ITerminalSessionMirror"/> seam.
    /// </summary>
    public sealed class TerminalSurfaceHostAdapter : ITerminalSurfaceHost, IDisposable
    {
        public const int DefaultMaxScrollbackLines = TerminalScreenBuffer.DefaultScrollbackLines;
        private const int MinSurfaceScrollback = 100;
        private const int MaxSurfaceScrollback = TerminalScreenBuffer.MaxScrollbackLines;
        private const int MinColumns = 20;
        private const int MaxColumns = 500;
        private const int MinRows = 5;
        private const int MaxRows = 200;

        private readonly object _syncRoot = new object();
        private readonly TerminalSessionManager _sessionManager;
        private readonly SessionDeckController? _deckController;
        private readonly string _adapterViewId;
        private readonly TerminalScreenBuffer _localBuffer;
        private readonly VtAnsiParser _localParser;
        private readonly Dictionary<long, (TerminalSurfaceTone Tone, DateTimeOffset TimestampUtc)> _lineMeta =
            new Dictionary<long, (TerminalSurfaceTone Tone, DateTimeOffset TimestampUtc)>();

        private SessionTabBinding? _attachedBinding;
        private bool _ownsAttachedBinding;
        private TerminalSession? _attachedSession;
        private TerminalScreenBuffer _activeBuffer;
        private VtAnsiParser _activeParser;
        private TerminalScrollbackSearchEngine _searchEngine;
        private string? _attachedSessionId;
        private string _sessionTitle;
        private int _maxScrollbackLines;
        private int _columns = 120;
        private int _rows = 30;
        private int _scrollOffsetLines;
        private bool _followTail = true;
        private bool _disposed;

        public TerminalSurfaceHostAdapter(
            TerminalSessionManager sessionManager,
            SessionDeckController? deckController = null,
            string surfaceId = "terminal-deck",
            string title = "Terminal Deck",
            int maxScrollbackLines = DefaultMaxScrollbackLines)
        {
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _deckController = deckController;
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "terminal-deck" : surfaceId.Trim();
            _sessionTitle = string.IsNullOrWhiteSpace(title) ? "Terminal Deck" : title.Trim();
            _adapterViewId = $"surface-host:{SurfaceId}:{Guid.NewGuid():N}";
            _maxScrollbackLines = Math.Clamp(maxScrollbackLines, MinSurfaceScrollback, MaxSurfaceScrollback);

            _localBuffer = new TerminalScreenBuffer(_columns, _rows, _maxScrollbackLines);
            _localParser = new VtAnsiParser(_localBuffer);
            _activeBuffer = _localBuffer;
            _activeParser = _localParser;
            _searchEngine = new TerminalScrollbackSearchEngine(_activeBuffer);
            _activeBuffer.Changed += OnActiveBufferChanged;

            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = _sessionTitle,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "module.terminal-deck",
                KeyboardHint = "Type input and press Enter, Ctrl+C sends interrupt, Ctrl+F searches scrollback, PageUp/PageDown scroll."
            };
            UpdateLiveStatus();
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.Terminal;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => true;

        public TerminalSessionManager SessionManager => _sessionManager;
        public TerminalScreenBuffer ActiveBuffer { get { lock (_syncRoot) { return _activeBuffer; } } }
        public TerminalSession? AttachedSession { get { lock (_syncRoot) { return _attachedSession; } } }

        public string? AttachedSessionId
        {
            get { lock (_syncRoot) { return _attachedSessionId; } }
        }

        public string SessionTitle
        {
            get { lock (_syncRoot) { return _sessionTitle; } }
        }

        public int Columns
        {
            get { lock (_syncRoot) { return _columns; } }
        }

        public int Rows
        {
            get { lock (_syncRoot) { return _rows; } }
        }

        public int MaxScrollbackLines
        {
            get { lock (_syncRoot) { return _maxScrollbackLines; } }
            set
            {
                TerminalScreenBuffer active;
                int clamped = Math.Clamp(value, MinSurfaceScrollback, MaxSurfaceScrollback);
                lock (_syncRoot)
                {
                    _maxScrollbackLines = clamped;
                    active = _activeBuffer;
                }
                _localBuffer.SetScrollbackCapacity(clamped);
                if (!ReferenceEquals(active, _localBuffer))
                {
                    active.SetScrollbackCapacity(clamped);
                }
                SyncScrollAfterBufferMutation();
                UpdateLiveStatus();
                BufferChanged?.Invoke(this, EventArgs.Empty);
            }
        }

        public bool FollowTail
        {
            get { lock (_syncRoot) { return _followTail; } }
            set
            {
                lock (_syncRoot)
                {
                    _followTail = value;
                }
                if (value)
                {
                    ScrollToEnd();
                }
                else
                {
                    UpdateLiveStatus();
                }
            }
        }

        public int ScrollOffsetLines
        {
            get { lock (_syncRoot) { return _scrollOffsetLines; } }
        }

        public int LineCount
        {
            get
            {
                TerminalScreenBuffer buf;
                lock (_syncRoot)
                {
                    buf = _activeBuffer;
                }
                return GetMaterializedLineCount(buf);
            }
        }

        public IReadOnlyList<TerminalSurfaceLine> VisibleLines
        {
            get
            {
                TerminalScreenBuffer buf;
                int offset;
                int rows;
                lock (_syncRoot)
                {
                    buf = _activeBuffer;
                    offset = _scrollOffsetLines;
                    rows = _rows;
                }

                IReadOnlyList<TerminalLineSnapshot> all = buf.GetAllLinesSnapshot(includeAlternateWhenActive: true);
                int countTotal = TrimTrailingEmptyCount(all);
                if (countTotal == 0)
                {
                    return Array.Empty<TerminalSurfaceLine>();
                }

                int start = Math.Clamp(offset, 0, Math.Max(0, countTotal - 1));
                int take = Math.Min(rows, countTotal - start);
                var result = new TerminalSurfaceLine[take];
                for (int i = 0; i < take; i++)
                {
                    TerminalLineSnapshot snap = all[start + i];
                    TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral;
                    DateTimeOffset ts = DateTimeOffset.UtcNow;
                    lock (_syncRoot)
                    {
                        if (_lineMeta.TryGetValue(snap.AbsoluteLineIndex, out (TerminalSurfaceTone Tone, DateTimeOffset TimestampUtc) meta))
                        {
                            tone = meta.Tone;
                            ts = meta.TimestampUtc;
                        }
                    }
                    result[i] = new TerminalSurfaceLine(snap.AbsoluteLineIndex, snap.GetPlainText(trimTrailingSpaces: true), tone, ts);
                }
                return result;
            }
        }

        public event EventHandler<TerminalInputEventArgs>? InputSubmitted;
        public event EventHandler<TerminalControlSignalEventArgs>? ControlSignalRequested;
        public event EventHandler<TerminalResizeEventArgs>? ViewportResized;
        public event EventHandler<TerminalSessionEventArgs>? SessionAttached;
        public event EventHandler<TerminalSessionEventArgs>? SessionDetached;
        public event EventHandler? BufferChanged;

        public void AttachSession(TerminalSession session)
        {
            if (session == null)
            {
                throw new ArgumentNullException(nameof(session));
            }
            AttachSession(session.SessionId, session.Metadata.Title);
        }

        public void AttachSession(string sessionId, string title)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session id is required.", nameof(sessionId));
            }

            string id = sessionId.Trim();
            string resolvedTitle = string.IsNullOrWhiteSpace(title) ? id : title.Trim();

            // Detach previous attachment without stopping any live ConPTY session.
            DetachSessionInternal(raiseEvent: false);

            SessionTabBinding? deckBinding = null;
            TerminalSession? session = null;
            bool ownsBinding = false;

            if (_deckController != null && _deckController.TryGetBinding(id, out SessionTabBinding? existing) && existing != null)
            {
                deckBinding = existing;
                session = existing.Session;
                session.AttachUi(_adapterViewId);
            }
            else if (_sessionManager.TryGetSession(id, out TerminalSession? managed) && managed != null)
            {
                session = managed;
                session.AttachUi(_adapterViewId);
                deckBinding = new SessionTabBinding(session, _maxScrollbackLines);
                ownsBinding = true;
            }

            TerminalScreenBuffer nextBuffer = deckBinding?.ScreenBuffer ?? _localBuffer;
            VtAnsiParser nextParser = deckBinding?.Parser ?? _localParser;
            nextBuffer.SetScrollbackCapacity(_maxScrollbackLines);

            lock (_syncRoot)
            {
                ThrowIfDisposed();
                _activeBuffer.Changed -= OnActiveBufferChanged;
                _attachedBinding = deckBinding;
                _ownsAttachedBinding = ownsBinding;
                _attachedSession = session;
                _attachedSessionId = id;
                _sessionTitle = string.IsNullOrWhiteSpace(title) && session != null ? session.Metadata.Title : resolvedTitle;
                _activeBuffer = nextBuffer;
                _activeParser = nextParser;
                _searchEngine = new TerminalScrollbackSearchEngine(_activeBuffer);
                _columns = Math.Clamp(_activeBuffer.Columns, MinColumns, MaxColumns);
                _rows = Math.Clamp(_activeBuffer.Rows, MinRows, MaxRows);
                _lineMeta.Clear();
                _activeBuffer.Changed += OnActiveBufferChanged;
                Accessibility.AccessibleName = _sessionTitle;
            }

            SyncScrollAfterBufferMutation();
            UpdateLiveStatus();
            SessionAttached?.Invoke(this, new TerminalSessionEventArgs(id, _sessionTitle));
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void DetachSession()
        {
            DetachSessionInternal(raiseEvent: true);
        }

        public void AppendOutput(string text, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral)
        {
            if (string.IsNullOrEmpty(text))
            {
                return;
            }

            string normalized = text.Replace("\r\n", "\n").Replace('\r', '\n');
            AppendLines(normalized.Split('\n'), tone);
        }

        public void AppendLines(IEnumerable<string> lines, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral)
        {
            if (lines == null)
            {
                return;
            }

            TerminalScreenBuffer buf;
            VtAnsiParser parser;
            lock (_syncRoot)
            {
                buf = _activeBuffer;
                parser = _activeParser;
            }

            DateTimeOffset now = DateTimeOffset.UtcNow;
            bool added = false;
            foreach (string raw in lines)
            {
                string entry = raw ?? string.Empty;
                int beforeCount = GetMaterializedLineCount(buf);
                parser.Feed(entry + "\r\n");
                if (tone != TerminalSurfaceTone.Neutral)
                {
                    IReadOnlyList<TerminalLineSnapshot> all = buf.GetAllLinesSnapshot(includeAlternateWhenActive: true);
                    int afterCount = TrimTrailingEmptyCount(all);
                    int startIdx = Math.Clamp(beforeCount, 0, Math.Max(0, afterCount - 1));
                    lock (_syncRoot)
                    {
                        for (int i = startIdx; i < afterCount; i++)
                        {
                            _lineMeta[all[i].AbsoluteLineIndex] = (tone, now);
                        }
                    }
                }
                added = true;
            }

            if (!added)
            {
                return;
            }

            SyncScrollAfterBufferMutation();
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void Clear()
        {
            TerminalScreenBuffer buf;
            TerminalScrollbackSearchEngine search;
            lock (_syncRoot)
            {
                buf = _activeBuffer;
                search = _searchEngine;
                _lineMeta.Clear();
                _scrollOffsetLines = 0;
            }

            buf.Reset();
            search.Clear();
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SendInput(string text, bool appendNewline = true)
        {
            string payload = text ?? string.Empty;
            string sessionId;
            TerminalSession? session;
            lock (_syncRoot)
            {
                sessionId = _attachedSessionId ?? string.Empty;
                session = _attachedSession;
            }

            if (session != null && session.IsAlive)
            {
                string wireText = appendNewline ? payload + "\r" : payload;
                session.WriteInput(wireText, "surface-adapter");
            }

            InputSubmitted?.Invoke(this, new TerminalInputEventArgs(sessionId, payload, appendNewline));
        }

        public void SendControlSignal(string signalName)
        {
            if (string.IsNullOrWhiteSpace(signalName))
            {
                return;
            }

            string normalized = signalName.Trim().ToUpperInvariant();
            string sessionId;
            TerminalSession? session;
            lock (_syncRoot)
            {
                sessionId = _attachedSessionId ?? string.Empty;
                session = _attachedSession;
            }

            if (session != null && session.IsAlive)
            {
                switch (normalized)
                {
                    case "SIGINT":
                    case "CTRL+C":
                    case "CTRL-C":
                        session.SendCtrlC("surface-adapter");
                        break;
                    case "EOF":
                    case "CTRL+D":
                    case "CTRL-D":
                        session.WriteInput("\x04", "surface-adapter");
                        break;
                    case "SIGQUIT":
                        session.WriteInput("\x1C", "surface-adapter");
                        break;
                }
            }

            ControlSignalRequested?.Invoke(this, new TerminalControlSignalEventArgs(sessionId, normalized));
        }

        public void Resize(int columns, int rows)
        {
            int c = Math.Clamp(columns, MinColumns, MaxColumns);
            int r = Math.Clamp(rows, MinRows, MaxRows);

            string sessionId;
            TerminalSession? session;
            TerminalScreenBuffer buf;
            bool changed;
            lock (_syncRoot)
            {
                changed = c != _columns || r != _rows;
                _columns = c;
                _rows = r;
                sessionId = _attachedSessionId ?? string.Empty;
                session = _attachedSession;
                buf = _activeBuffer;
            }

            if (!changed)
            {
                return;
            }

            if (session != null && session.IsAlive)
            {
                session.Resize(c, r);
            }
            buf.Resize(c, r);
            SyncScrollAfterBufferMutation();
            UpdateLiveStatus();
            ViewportResized?.Invoke(this, new TerminalResizeEventArgs(sessionId, c, r));
        }

        public void ScrollByLines(int deltaLines)
        {
            int total = LineCount;
            lock (_syncRoot)
            {
                int maxStart = Math.Max(0, total - _rows);
                _scrollOffsetLines = Math.Clamp(_scrollOffsetLines + deltaLines, 0, maxStart);
                _followTail = _scrollOffsetLines >= maxStart;
            }
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ScrollToEnd()
        {
            int total = LineCount;
            lock (_syncRoot)
            {
                _followTail = true;
                _scrollOffsetLines = Math.Max(0, total - _rows);
            }
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public int Search(string query, bool caseSensitive = false)
        {
            TerminalScrollbackSearchEngine search;
            lock (_syncRoot)
            {
                search = _searchEngine;
            }

            int count = search.Search(query ?? string.Empty, caseSensitive);
            if (count > 0 && search.ActiveMatch.HasValue)
            {
                ScrollToMatch(search.ActiveMatch.Value);
            }
            UpdateLiveStatus();
            return count;
        }

        public TerminalSearchMatch? NextSearchMatch()
        {
            TerminalScrollbackSearchEngine search;
            lock (_syncRoot)
            {
                search = _searchEngine;
            }

            TerminalScrollbackSearchMatch? match = search.NextMatch();
            if (!match.HasValue)
            {
                return null;
            }
            ScrollToMatch(match.Value);
            UpdateLiveStatus();
            return ToSurfaceMatch(match.Value);
        }

        public TerminalSearchMatch? PreviousSearchMatch()
        {
            TerminalScrollbackSearchEngine search;
            lock (_syncRoot)
            {
                search = _searchEngine;
            }

            TerminalScrollbackSearchMatch? match = search.PreviousMatch();
            if (!match.HasValue)
            {
                return null;
            }
            ScrollToMatch(match.Value);
            UpdateLiveStatus();
            return ToSurfaceMatch(match.Value);
        }

        /// <summary>
        /// Subscribes an in-process <see cref="ITerminalSessionMirror"/> to the currently attached
        /// session (emitting an immediate snapshot before live deltas). Opens zero network ports.
        /// </summary>
        public IDisposable? SubscribeAttachedMirror(ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }
            TerminalSession? session;
            lock (_syncRoot)
            {
                session = _attachedSession;
            }
            return session?.SubscribeMirror(mirror);
        }

        /// <summary>
        /// Subscribes an in-process <see cref="ITerminalSessionMirror"/> to every existing and
        /// future session in <see cref="SessionManager"/>. Opens zero network ports.
        /// </summary>
        public IDisposable SubscribeAllMirrors(ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }
            return _sessionManager.SubscribeAllMirrors(mirror);
        }

        public TerminalSessionSnapshot? GetAttachedSnapshot()
        {
            TerminalSession? session;
            lock (_syncRoot)
            {
                session = _attachedSession;
            }
            return session?.GetSnapshot();
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens)
        {
            ThemeTokens = tokens ?? throw new ArgumentNullException(nameof(tokens));
        }

        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics)
        {
            Metrics = metrics ?? throw new ArgumentNullException(nameof(metrics));
        }

        public string GetAccessibleSummary()
        {
            string? id;
            string title;
            int cols;
            int rows;
            bool follow;
            lock (_syncRoot)
            {
                id = _attachedSessionId;
                title = _sessionTitle;
                cols = _columns;
                rows = _rows;
                follow = _followTail;
            }

            string state = id == null ? "detached" : $"attached to {id}";
            return $"{title} ({state}): {LineCount} line(s), {cols}x{rows}, follow tail: {(follow ? "on" : "off")}.";
        }

        public void Dispose()
        {
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
            }

            DetachSessionInternal(raiseEvent: false);
            _localBuffer.Changed -= OnActiveBufferChanged;
        }

        private void DetachSessionInternal(bool raiseEvent)
        {
            string? oldId;
            string oldTitle;
            TerminalSession? oldSession;
            SessionTabBinding? oldBinding;
            bool disposeBinding;

            lock (_syncRoot)
            {
                oldId = _attachedSessionId;
                oldTitle = _sessionTitle;
                oldSession = _attachedSession;
                oldBinding = _attachedBinding;
                disposeBinding = _ownsAttachedBinding;

                _activeBuffer.Changed -= OnActiveBufferChanged;
                _attachedSessionId = null;
                _attachedSession = null;
                _attachedBinding = null;
                _ownsAttachedBinding = false;
                _activeBuffer = _localBuffer;
                _activeParser = _localParser;
                _searchEngine = new TerminalScrollbackSearchEngine(_localBuffer);
                _lineMeta.Clear();
                _activeBuffer.Changed += OnActiveBufferChanged;
            }

            oldSession?.DetachUi(_adapterViewId);
            if (disposeBinding)
            {
                oldBinding?.Dispose();
            }

            SyncScrollAfterBufferMutation();
            UpdateLiveStatus();
            if (raiseEvent && oldId != null)
            {
                SessionDetached?.Invoke(this, new TerminalSessionEventArgs(oldId, oldTitle));
            }
        }

        private void OnActiveBufferChanged(object? sender, TerminalBufferChangedEventArgs e)
        {
            SyncScrollAfterBufferMutation();
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        private void SyncScrollAfterBufferMutation()
        {
            int total = LineCount;
            lock (_syncRoot)
            {
                int maxStart = Math.Max(0, total - _rows);
                _scrollOffsetLines = _followTail ? maxStart : Math.Clamp(_scrollOffsetLines, 0, maxStart);
            }
        }

        private void ScrollToMatch(TerminalScrollbackSearchMatch match)
        {
            TerminalScreenBuffer buf;
            lock (_syncRoot)
            {
                buf = _activeBuffer;
            }

            IReadOnlyList<TerminalLineSnapshot> all = buf.GetAllLinesSnapshot(includeAlternateWhenActive: true);
            int rowIndex = 0;
            for (int i = 0; i < all.Count; i++)
            {
                if (all[i].AbsoluteLineIndex == match.AbsoluteLineIndex)
                {
                    rowIndex = i;
                    break;
                }
            }

            int total = TrimTrailingEmptyCount(all);
            lock (_syncRoot)
            {
                int maxStart = Math.Max(0, total - _rows);
                _scrollOffsetLines = Math.Clamp(rowIndex, 0, maxStart);
                _followTail = false;
            }
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        private TerminalSearchMatch ToSurfaceMatch(TerminalScrollbackSearchMatch match)
        {
            TerminalScreenBuffer buf;
            lock (_syncRoot)
            {
                buf = _activeBuffer;
            }

            IReadOnlyList<TerminalLineSnapshot> all = buf.GetAllLinesSnapshot(includeAlternateWhenActive: true);
            int lineIndex = 0;
            for (int i = 0; i < all.Count; i++)
            {
                if (all[i].AbsoluteLineIndex == match.AbsoluteLineIndex)
                {
                    lineIndex = i;
                    break;
                }
            }
            return new TerminalSearchMatch(lineIndex, match.StartColumn, match.ColumnLength);
        }

        private void UpdateLiveStatus()
        {
            TerminalScrollbackSearchEngine search;
            lock (_syncRoot)
            {
                search = _searchEngine;
            }

            if (search.MatchCount > 0 && search.ActiveMatchIndex >= 0)
            {
                Accessibility.LiveStatusText = $"Match {search.ActiveMatchIndex + 1} of {search.MatchCount} for '{search.Query}'.";
            }
            else
            {
                Accessibility.LiveStatusText = GetAccessibleSummary();
            }
        }

        private static int GetMaterializedLineCount(TerminalScreenBuffer buffer)
        {
            IReadOnlyList<TerminalLineSnapshot> all = buffer.GetAllLinesSnapshot(includeAlternateWhenActive: true);
            return TrimTrailingEmptyCount(all);
        }

        private static int TrimTrailingEmptyCount(IReadOnlyList<TerminalLineSnapshot> all)
        {
            int count = all.Count;
            while (count > 0 && all[count - 1].GetPlainText(trimTrailingSpaces: true).Length == 0)
            {
                count--;
            }
            return count;
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(TerminalSurfaceHostAdapter));
            }
        }
    }
}
