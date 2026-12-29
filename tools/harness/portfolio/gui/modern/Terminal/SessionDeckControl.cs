#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using PQShell.Modern.Host;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Tab grouping mode inside the Session Deck.
    /// </summary>
    public enum DeckGroupMode
    {
        ByProject = 0,
        BySessionType = 1
    }

    /// <summary>
    /// Canonical human-facing group labels for session types in the Session Deck.
    /// </summary>
    public static class DeckSessionTypeLabels
    {
        public const string AgentSessions = "Agent Sessions";
        public const string Workers = "Workers";
        public const string Builds = "Builds";
        public const string Shells = "Shells";

        public static string GetLabel(TerminalSessionType type)
        {
            return type switch
            {
                TerminalSessionType.Agent => AgentSessions,
                TerminalSessionType.Worker => Workers,
                TerminalSessionType.Build => Builds,
                TerminalSessionType.Shell => Shells,
                _ => Shells
            };
        }

        public static int GetSortOrder(TerminalSessionType type)
        {
            return type switch
            {
                TerminalSessionType.Agent => 0,
                TerminalSessionType.Worker => 1,
                TerminalSessionType.Build => 2,
                TerminalSessionType.Shell => 3,
                _ => 99
            };
        }
    }

    /// <summary>
    /// Long-lived binding uniting one <see cref="TerminalSession"/> with its continuous
    /// <see cref="TerminalScreenBuffer"/>, <see cref="VtAnsiParser"/>, and
    /// <see cref="TerminalRawLogBuffer"/> so output and scrollback never interrupt across
    /// tab switches, split layouts, tear-off windows, or redocking.
    /// </summary>
    public sealed class SessionTabBinding : IDisposable
    {
        private readonly object _feedLock = new object();
        private long _lastFedSequence;
        private string _lastObservedTitle;
        private IFileDoManagedHost? _subscribedManagedHost;
        private FileDoMessageDeliveryFeedback? _lastMessageDelivery;
        private string _lastDeliveryFeedback = string.Empty;
        private bool _disposed;

        public SessionTabBinding(
            TerminalSession session,
            int scrollbackLines = TerminalScreenBuffer.DefaultScrollbackLines,
            int rawLogCapacityChars = TerminalRawLogBuffer.DefaultMaxChars,
            int dockOrder = 0)
        {
            Session = session ?? throw new ArgumentNullException(nameof(session));
            DockOrder = dockOrder;

            int cols = Math.Max(1, session.Columns);
            int rows = Math.Max(1, session.Rows);
            ScreenBuffer = new TerminalScreenBuffer(cols, rows, scrollbackLines);
            RawLogBuffer = new TerminalRawLogBuffer(rawLogCapacityChars);
            Parser = new VtAnsiParser(ScreenBuffer, RawLogBuffer);
            _lastObservedTitle = session.Metadata.Title;

            // Subscribe before snapshotting so no chunk can fall between snapshot and live events,
            // then de-duplicate strictly by sequence number under _feedLock.
            Session.OutputChunkReceived += OnSessionOutputChunkReceived;
            Session.Resized += OnSessionResized;
            Session.MetadataChanged += OnSessionMetadataChanged;
            Session.StateChanged += OnSessionStateChanged;
            ScreenBuffer.Changed += OnScreenBufferChanged;
            EnsureManagedHostSubscribed();

            TerminalSessionSnapshot snapshot = Session.GetSnapshot();
            lock (_feedLock)
            {
                IReadOnlyList<TerminalMirrorChunk> recent = snapshot.RecentChunks;
                for (int i = 0; i < recent.Count; i++)
                {
                    FeedChunkLocked(recent[i]);
                }
            }
        }

        public TerminalSession Session { get; }
        public TerminalScreenBuffer ScreenBuffer { get; }
        public VtAnsiParser Parser { get; }
        public TerminalRawLogBuffer RawLogBuffer { get; }

        public string SessionId => Session.SessionId;
        public string ProjectKey => Session.Metadata.ProjectKey;
        public TerminalSessionType SessionType => Session.Metadata.SessionType;
        public string SessionTypeLabel => DeckSessionTypeLabels.GetLabel(Session.Metadata.SessionType);
        public bool IsHostBacked => Session.IsHostBacked;
        public string HostSessionId => Session.Metadata.HostSessionId;
        public string HostProfile => Session.Metadata.Profile;
        public string HostModel => Session.Metadata.Model;
        public string StartedBy => Session.Metadata.StartedBy;
        public string HostBadgeCue => FormatHostBadgeCue(Session.Metadata);
        public FileDoMessageDeliveryFeedback? LastMessageDelivery
        {
            get { lock (_feedLock) { return _lastMessageDelivery; } }
        }
        public string LastDeliveryFeedback
        {
            get { lock (_feedLock) { return _lastDeliveryFeedback; } }
        }

        public static string FormatHostBadgeCue(TerminalSessionMetadata? metadata)
        {
            if (metadata == null || !metadata.IsHostBacked)
            {
                return string.Empty;
            }

            string profile = (metadata.Profile ?? string.Empty).Trim();
            if (profile.Length == 0)
            {
                return "HOST";
            }

            string cue = "HOST:" + profile;
            return cue.Length <= 18 ? cue : cue.Substring(0, 16) + "..";
        }

        public string DisplayTitle
        {
            get
            {
                string oscTitle = ScreenBuffer.WindowTitle;
                if (!string.IsNullOrWhiteSpace(oscTitle))
                {
                    return oscTitle;
                }
                return Session.Metadata.Title;
            }
        }

        public bool IsFloating { get; internal set; }
        public string? FloatingWindowId { get; internal set; }
        public int DockOrder { get; internal set; }

        public event EventHandler<string>? TitleChanged;
        public event EventHandler<TerminalSessionMetadata>? MetadataChanged;
        public event EventHandler<FileDoMessageDeliveryFeedback>? HostMessageDelivered;

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            Session.OutputChunkReceived -= OnSessionOutputChunkReceived;
            Session.Resized -= OnSessionResized;
            Session.MetadataChanged -= OnSessionMetadataChanged;
            Session.StateChanged -= OnSessionStateChanged;
            ScreenBuffer.Changed -= OnScreenBufferChanged;

            IFileDoManagedHost? managedHost;
            lock (_feedLock)
            {
                managedHost = _subscribedManagedHost;
                _subscribedManagedHost = null;
            }
            if (managedHost != null)
            {
                managedHost.MessageDelivered -= OnManagedHostMessageDelivered;
            }
        }

        private void EnsureManagedHostSubscribed()
        {
            if (_disposed)
            {
                return;
            }

            if (Session.ManagedHost is not IFileDoManagedHost managed)
            {
                return;
            }

            IFileDoManagedHost? previous = null;
            FileDoMessageDeliveryFeedback? initialDelivery = null;
            lock (_feedLock)
            {
                if (_disposed || ReferenceEquals(_subscribedManagedHost, managed))
                {
                    return;
                }
                previous = _subscribedManagedHost;
                _subscribedManagedHost = managed;
                initialDelivery = managed.LastMessageDelivery;
                if (initialDelivery != null)
                {
                    _lastMessageDelivery = initialDelivery;
                    _lastDeliveryFeedback = TerminalVoiceReplyController.FormatDeliveryFeedback(
                        initialDelivery.Ok,
                        initialDelivery.DeliveryMode,
                        initialDelivery.Reason,
                        initialDelivery.Error);
                }
            }

            if (previous != null)
            {
                previous.MessageDelivered -= OnManagedHostMessageDelivered;
            }
            managed.MessageDelivered += OnManagedHostMessageDelivered;
        }

        private void OnSessionStateChanged(object? sender, TerminalMirrorStateEvent e)
        {
            _ = e;
            EnsureManagedHostSubscribed();
        }

        private void OnSessionMetadataChanged(object? sender, TerminalSessionMetadata metadata)
        {
            if (_disposed || metadata == null)
            {
                return;
            }

            EnsureManagedHostSubscribed();
            string current = DisplayTitle;
            if (!string.Equals(current, _lastObservedTitle, StringComparison.Ordinal))
            {
                _lastObservedTitle = current;
                TitleChanged?.Invoke(this, current);
            }
            MetadataChanged?.Invoke(this, metadata);
        }

        private void OnManagedHostMessageDelivered(object? sender, FileDoMessageDeliveryFeedback feedback)
        {
            if (_disposed || feedback == null)
            {
                return;
            }

            lock (_feedLock)
            {
                _lastMessageDelivery = feedback;
                _lastDeliveryFeedback = TerminalVoiceReplyController.FormatDeliveryFeedback(
                    feedback.Ok,
                    feedback.DeliveryMode,
                    feedback.Reason,
                    feedback.Error);
            }
            HostMessageDelivered?.Invoke(this, feedback);
        }

        private void OnSessionOutputChunkReceived(object? sender, TerminalMirrorChunk chunk)
        {
            if (_disposed || chunk == null)
            {
                return;
            }
            lock (_feedLock)
            {
                if (_disposed)
                {
                    return;
                }
                FeedChunkLocked(chunk);
            }
        }

        private void FeedChunkLocked(TerminalMirrorChunk chunk)
        {
            if (chunk.Sequence <= _lastFedSequence)
            {
                return;
            }

            byte[] bytes = chunk.RawUtf8Bytes;
            if (bytes.Length > 0)
            {
                Parser.Feed(bytes);
            }
            else if (!string.IsNullOrEmpty(chunk.Text))
            {
                Parser.Feed(chunk.Text);
            }

            _lastFedSequence = chunk.Sequence;
        }

        private void OnSessionResized(object? sender, TerminalMirrorResizeEvent e)
        {
            if (_disposed || e == null)
            {
                return;
            }
            ScreenBuffer.Resize(e.Columns, e.Rows);
        }

        private void OnScreenBufferChanged(object? sender, TerminalBufferChangedEventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            string current = DisplayTitle;
            if (!string.Equals(current, _lastObservedTitle, StringComparison.Ordinal))
            {
                _lastObservedTitle = current;
                TitleChanged?.Invoke(this, current);
            }
        }
    }

    /// <summary>
    /// Named group of Session Deck tabs ordered by project key or session type.
    /// </summary>
    public sealed class DeckTabGroup
    {
        public DeckTabGroup(
            string groupKey,
            string displayName,
            DeckGroupMode groupMode,
            IReadOnlyList<SessionTabBinding> tabs)
        {
            GroupKey = groupKey;
            DisplayName = displayName;
            GroupMode = groupMode;
            Tabs = tabs ?? Array.Empty<SessionTabBinding>();
            int floating = 0;
            for (int i = 0; i < Tabs.Count; i++)
            {
                if (Tabs[i].IsFloating)
                {
                    floating++;
                }
            }
            TotalCount = Tabs.Count;
            FloatingCount = floating;
        }

        public string GroupKey { get; }
        public string DisplayName { get; }
        public DeckGroupMode GroupMode { get; }
        public IReadOnlyList<SessionTabBinding> Tabs { get; }
        public int TotalCount { get; }
        public int FloatingCount { get; }
    }

    /// <summary>
    /// Filter criteria applied to tabs displayed in the Session Deck.
    /// </summary>
    public sealed class DeckFilterCriteria
    {
        public string? ProjectKey { get; set; }
        public TerminalSessionType? SessionType { get; set; }
        public string? SearchText { get; set; }
        public bool IncludeFloating { get; set; } = true;

        public DeckFilterCriteria Clone()
        {
            return new DeckFilterCriteria
            {
                ProjectKey = ProjectKey,
                SessionType = SessionType,
                SearchText = SearchText,
                IncludeFloating = IncludeFloating
            };
        }

        public bool Matches(SessionTabBinding binding)
        {
            if (binding == null)
            {
                return false;
            }
            if (!IncludeFloating && binding.IsFloating)
            {
                return false;
            }
            if (!string.IsNullOrWhiteSpace(ProjectKey) &&
                !string.Equals(binding.ProjectKey, ProjectKey.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            if (SessionType.HasValue && binding.SessionType != SessionType.Value)
            {
                return false;
            }
            if (!string.IsNullOrWhiteSpace(SearchText))
            {
                string needle = SearchText.Trim();
                bool hit = binding.DisplayTitle.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.ProjectKey.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.SessionTypeLabel.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.Session.Metadata.Command.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.Session.Metadata.Profile.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.Session.Metadata.Model.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.Session.Metadata.HostSessionId.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.Session.Metadata.StartedBy.Contains(needle, StringComparison.OrdinalIgnoreCase)
                    || binding.SessionId.Contains(needle, StringComparison.OrdinalIgnoreCase);
                if (!hit)
                {
                    return false;
                }
            }
            return true;
        }
    }

    public sealed class SessionTabTearOffEventArgs : EventArgs
    {
        public SessionTabTearOffEventArgs(SessionTabBinding binding, FloatingWindowState floatingState)
        {
            Binding = binding;
            FloatingState = floatingState;
        }

        public SessionTabBinding Binding { get; }
        public FloatingWindowState FloatingState { get; }
    }

    public sealed class SessionTabRedockEventArgs : EventArgs
    {
        public SessionTabRedockEventArgs(SessionTabBinding binding, int targetSlotIndex)
        {
            Binding = binding;
            TargetSlotIndex = targetSlotIndex;
        }

        public SessionTabBinding Binding { get; }
        public int TargetSlotIndex { get; }
    }

    public sealed class SessionTabCloseEventArgs : EventArgs
    {
        public SessionTabCloseEventArgs(SessionTabBinding binding)
        {
            Binding = binding;
        }

        public SessionTabBinding Binding { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the grouped multi-tab, split-pane, and uninterrupted
    /// tear-off/redock Session Deck. Uses attach-before-detach transitions so live ConPTY
    /// sessions keep <c>AttachedUiCount &gt;= 1</c> and never lose output or scrollback.
    /// </summary>
    public sealed class SessionDeckController : IDisposable
    {
        private readonly object _syncRoot = new object();
        private readonly TerminalSessionManager _sessionManager;
        private readonly SplitPaneLayoutController _splitLayout = new SplitPaneLayoutController();
        private readonly Dictionary<string, SessionTabBinding> _bindings = new Dictionary<string, SessionTabBinding>(StringComparer.Ordinal);
        private readonly Dictionary<string, FloatingWindowState> _floatingStates = new Dictionary<string, FloatingWindowState>(StringComparer.Ordinal);
        private readonly string _deckViewId;
        private int _defaultScrollbackLines;
        private readonly int _defaultRawLogCapacityChars;
        private DeckGroupMode _groupMode = DeckGroupMode.BySessionType;
        private DeckFilterCriteria _filter = new DeckFilterCriteria();
        private int _nextDockOrder;
        private int _nextFloatingSeq;
        private bool _disposed;

        public SessionDeckController(
            TerminalSessionManager sessionManager,
            string deckViewId = "deck-main",
            int defaultScrollbackLines = TerminalScreenBuffer.DefaultScrollbackLines,
            int defaultRawLogCapacityChars = TerminalRawLogBuffer.DefaultMaxChars)
        {
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _deckViewId = string.IsNullOrWhiteSpace(deckViewId) ? "deck-main" : deckViewId.Trim();
            _defaultScrollbackLines = defaultScrollbackLines;
            _defaultRawLogCapacityChars = defaultRawLogCapacityChars;

            IReadOnlyList<TerminalSession> existing = _sessionManager.GetAllSessions();
            foreach (TerminalSession session in existing)
            {
                AdoptSession(session, raiseEvents: false);
            }

            _sessionManager.SessionAdded += OnSessionAdded;
            _sessionManager.SessionRemoved += OnSessionRemoved;
            _splitLayout.ActiveSlotChanged += OnSplitActiveSlotChanged;
        }

        public TerminalSessionManager SessionManager => _sessionManager;
        public SplitPaneLayoutController SplitLayout => _splitLayout;
        public string DeckViewId => _deckViewId;

        public int DefaultScrollbackLines
        {
            get { lock (_syncRoot) { return _defaultScrollbackLines; } }
        }

        public void SetDefaultScrollbackLines(int scrollbackLines, bool applyToExisting = true)
        {
            int clamped = Math.Clamp(
                scrollbackLines,
                TerminalScreenBuffer.MinScrollbackLines,
                TerminalScreenBuffer.MaxScrollbackLines);
            SessionTabBinding[]? existing = null;
            lock (_syncRoot)
            {
                _defaultScrollbackLines = clamped;
                if (applyToExisting)
                {
                    existing = _bindings.Values.ToArray();
                }
            }

            if (existing != null)
            {
                for (int i = 0; i < existing.Length; i++)
                {
                    existing[i].ScreenBuffer.SetScrollbackCapacity(clamped);
                }
            }
        }

        public DeckGroupMode GroupMode
        {
            get { lock (_syncRoot) { return _groupMode; } }
        }

        public DeckFilterCriteria Filter
        {
            get { lock (_syncRoot) { return _filter.Clone(); } }
        }

        public string? ActiveSessionId => _splitLayout.ActiveSessionId;

        public int TabCount
        {
            get { lock (_syncRoot) { return _bindings.Count; } }
        }

        public int DockedTabCount
        {
            get
            {
                lock (_syncRoot)
                {
                    int count = 0;
                    foreach (SessionTabBinding b in _bindings.Values)
                    {
                        if (!b.IsFloating) count++;
                    }
                    return count;
                }
            }
        }

        public int FloatingTabCount
        {
            get { lock (_syncRoot) { return _floatingStates.Count; } }
        }

        public event EventHandler? DeckChanged;
        public event EventHandler<string?>? ActiveSessionChanged;
        public event EventHandler<string>? FloatingTabFocusRequested;
        public event EventHandler<SessionTabTearOffEventArgs>? TabTornOff;
        public event EventHandler<SessionTabRedockEventArgs>? TabRedocked;
        public event EventHandler<SessionTabCloseEventArgs>? TabCloseRequested;

        public void SetGroupMode(DeckGroupMode mode)
        {
            bool changed;
            lock (_syncRoot)
            {
                changed = _groupMode != mode;
                _groupMode = mode;
            }
            if (changed)
            {
                DeckChanged?.Invoke(this, EventArgs.Empty);
            }
        }

        public void SetProjectFilter(string? projectKey)
        {
            string? normalized = string.IsNullOrWhiteSpace(projectKey) ? null : projectKey.Trim();
            lock (_syncRoot)
            {
                _filter.ProjectKey = normalized;
            }
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetSessionTypeFilter(TerminalSessionType? sessionType)
        {
            lock (_syncRoot)
            {
                _filter.SessionType = sessionType;
            }
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetSearchFilter(string? searchText)
        {
            lock (_syncRoot)
            {
                _filter.SearchText = string.IsNullOrWhiteSpace(searchText) ? null : searchText.Trim();
            }
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ClearFilters()
        {
            lock (_syncRoot)
            {
                _filter = new DeckFilterCriteria();
            }
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public IReadOnlyList<string> GetDistinctProjects()
        {
            var projects = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            lock (_syncRoot)
            {
                foreach (SessionTabBinding binding in _bindings.Values)
                {
                    projects.Add(binding.ProjectKey);
                }
            }
            return projects.OrderBy(p => p, StringComparer.OrdinalIgnoreCase).ToArray();
        }

        public IReadOnlyList<SessionTabBinding> GetAllTabs()
        {
            lock (_syncRoot)
            {
                return _bindings.Values.OrderBy(b => b.DockOrder).ToArray();
            }
        }

        public IReadOnlyList<SessionTabBinding> GetDockedTabs()
        {
            lock (_syncRoot)
            {
                return _bindings.Values
                    .Where(b => !b.IsFloating)
                    .OrderBy(b => b.DockOrder)
                    .ToArray();
            }
        }

        public IReadOnlyList<SessionTabBinding> GetFilteredTabs()
        {
            lock (_syncRoot)
            {
                return _bindings.Values
                    .Where(b => _filter.Matches(b))
                    .OrderBy(b => b.DockOrder)
                    .ToArray();
            }
        }

        public IReadOnlyList<DeckTabGroup> GetGroupedTabs()
        {
            DeckGroupMode mode;
            List<SessionTabBinding> filtered;
            lock (_syncRoot)
            {
                mode = _groupMode;
                filtered = _bindings.Values
                    .Where(b => _filter.Matches(b))
                    .OrderBy(b => b.DockOrder)
                    .ToList();
            }

            if (mode == DeckGroupMode.ByProject)
            {
                return filtered
                    .GroupBy(b => b.ProjectKey, StringComparer.OrdinalIgnoreCase)
                    .OrderBy(g => g.Key, StringComparer.OrdinalIgnoreCase)
                    .Select(g => new DeckTabGroup(g.Key, g.Key, DeckGroupMode.ByProject, g.ToArray()))
                    .ToArray();
            }

            return filtered
                .GroupBy(b => b.SessionType)
                .OrderBy(g => DeckSessionTypeLabels.GetSortOrder(g.Key))
                .Select(g => new DeckTabGroup(
                    g.Key.ToString(),
                    DeckSessionTypeLabels.GetLabel(g.Key),
                    DeckGroupMode.BySessionType,
                    g.ToArray()))
                .ToArray();
        }

        public bool TryGetBinding(string sessionId, out SessionTabBinding? binding)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                binding = null;
                return false;
            }
            lock (_syncRoot)
            {
                return _bindings.TryGetValue(sessionId.Trim(), out binding);
            }
        }

        public SessionTabBinding GetBinding(string sessionId)
        {
            if (TryGetBinding(sessionId, out SessionTabBinding? binding) && binding != null)
            {
                return binding;
            }
            throw new KeyNotFoundException($"Deck tab binding for session '{sessionId}' was not found.");
        }

        public void SetSplitLayout(SplitLayoutMode mode)
        {
            string[] dockedIds;
            lock (_syncRoot)
            {
                dockedIds = _bindings.Values
                    .Where(b => !b.IsFloating)
                    .OrderBy(b => b.DockOrder)
                    .Select(b => b.SessionId)
                    .ToArray();
            }

            _splitLayout.SetLayoutMode(mode, dockedIds);
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ActivateTab(string sessionId)
        {
            SessionTabBinding binding = GetBinding(sessionId);
            if (binding.IsFloating)
            {
                FloatingTabFocusRequested?.Invoke(this, binding.SessionId);
                return;
            }

            _splitLayout.FocusSession(binding.SessionId);
            ActiveSessionChanged?.Invoke(this, binding.SessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public void AssignTabToSplitSlot(string sessionId, int slotIndex)
        {
            SessionTabBinding binding = GetBinding(sessionId);
            if (binding.IsFloating)
            {
                RedockTab(binding.SessionId, slotIndex);
                return;
            }

            _splitLayout.AssignSessionToSlot(slotIndex, binding.SessionId);
            if (slotIndex < _splitLayout.VisibleSlotCount)
            {
                _splitLayout.FocusSlot(slotIndex);
            }
            ActiveSessionChanged?.Invoke(this, _splitLayout.ActiveSessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        public bool ReorderDockedTab(string sessionId, int targetIndex)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }

            bool moved = false;
            lock (_syncRoot)
            {
                List<SessionTabBinding> docked = _bindings.Values
                    .Where(b => !b.IsFloating)
                    .OrderBy(b => b.DockOrder)
                    .ToList();

                int currentIndex = docked.FindIndex(b => string.Equals(b.SessionId, sessionId.Trim(), StringComparison.Ordinal));
                if (currentIndex < 0)
                {
                    return false;
                }

                int clampedTarget = Math.Clamp(targetIndex, 0, docked.Count - 1);
                if (currentIndex == clampedTarget)
                {
                    return false;
                }

                SessionTabBinding item = docked[currentIndex];
                docked.RemoveAt(currentIndex);
                docked.Insert(clampedTarget, item);
                for (int i = 0; i < docked.Count; i++)
                {
                    docked[i].DockOrder = i;
                }
                _nextDockOrder = Math.Max(_nextDockOrder, docked.Count);
                moved = true;
            }

            if (moved)
            {
                DeckChanged?.Invoke(this, EventArgs.Empty);
            }
            return moved;
        }

        public void RequestCloseTab(string sessionId)
        {
            if (TryGetBinding(sessionId, out SessionTabBinding? binding) && binding != null)
            {
                TabCloseRequested?.Invoke(this, new SessionTabCloseEventArgs(binding));
            }
        }

        /// <summary>
        /// Tears a tab out into a floating window state clamped to visible monitor working areas.
        /// Preserves the exact <see cref="SessionTabBinding"/>, <see cref="TerminalSession"/>,
        /// and <see cref="TerminalScreenBuffer"/> via attach-before-detach so live output never stops.
        /// </summary>
        public FloatingWindowState TearOffTab(
            string sessionId,
            double dropScreenX,
            double dropScreenY,
            IReadOnlyList<ScreenRect>? visibleWorkAreas,
            double desiredWidth = FloatingWindowBoundsClamper.DefaultWidth,
            double desiredHeight = FloatingWindowBoundsClamper.DefaultHeight)
        {
            SessionTabBinding binding;
            FloatingWindowState? existing;
            string floatingWindowId;
            string floatingViewId;
            string? replacementSessionId;

            lock (_syncRoot)
            {
                if (!_bindings.TryGetValue(sessionId, out binding!))
                {
                    throw new KeyNotFoundException($"Deck tab binding for session '{sessionId}' was not found.");
                }

                if (_floatingStates.TryGetValue(binding.SessionId, out existing))
                {
                    ScreenRect updated = FloatingWindowBoundsClamper.ComputeTearOffBounds(
                        dropScreenX, dropScreenY, desiredWidth, desiredHeight, visibleWorkAreas);
                    existing.UpdateBounds(updated, visibleWorkAreas);
                    return existing;
                }

                int seq = ++_nextFloatingSeq;
                floatingWindowId = $"pqshell-float-{binding.SessionId}-{seq}";
                floatingViewId = $"float:{binding.SessionId}:{seq}";

                replacementSessionId = _bindings.Values
                    .Where(b => !b.IsFloating
                        && !string.Equals(b.SessionId, binding.SessionId, StringComparison.Ordinal)
                        && !_splitLayout.ContainsSession(b.SessionId))
                    .OrderBy(b => b.DockOrder)
                    .Select(b => b.SessionId)
                    .FirstOrDefault();
            }

            ScreenRect bounds = FloatingWindowBoundsClamper.ComputeTearOffBounds(
                dropScreenX, dropScreenY, desiredWidth, desiredHeight, visibleWorkAreas);
            var floatingState = new FloatingWindowState(floatingWindowId, binding.SessionId, floatingViewId, bounds);

            // Attach the floating view BEFORE detaching the deck view so AttachedUiCount never drops to 0.
            binding.Session.AttachUi(floatingViewId);
            binding.Session.DetachUi(_deckViewId);

            lock (_syncRoot)
            {
                binding.IsFloating = true;
                binding.FloatingWindowId = floatingWindowId;
                _floatingStates[binding.SessionId] = floatingState;
            }

            _splitLayout.RemoveSession(binding.SessionId, replacementSessionId);
            TabTornOff?.Invoke(this, new SessionTabTearOffEventArgs(binding, floatingState));
            ActiveSessionChanged?.Invoke(this, _splitLayout.ActiveSessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
            return floatingState;
        }

        /// <summary>
        /// Redocks a floating tab back into the deck (optionally targeting a specific split slot).
        /// Preserves the exact <see cref="SessionTabBinding"/>, <see cref="TerminalSession"/>,
        /// and <see cref="TerminalScreenBuffer"/> via attach-before-detach.
        /// </summary>
        public bool RedockTab(string sessionId, int? targetSlotIndex = null)
        {
            SessionTabBinding? binding;
            FloatingWindowState? floatingState;

            lock (_syncRoot)
            {
                if (!_bindings.TryGetValue(sessionId, out binding) || !_floatingStates.TryGetValue(sessionId, out floatingState))
                {
                    return false;
                }
            }

            // Attach the deck view BEFORE detaching the floating view so AttachedUiCount stays >= 1.
            binding.Session.AttachUi(_deckViewId);
            binding.Session.DetachUi(floatingState.ViewId);
            floatingState.IsOpen = false;

            int resolvedSlot;
            lock (_syncRoot)
            {
                _floatingStates.Remove(binding.SessionId);
                binding.IsFloating = false;
                binding.FloatingWindowId = null;
                resolvedSlot = targetSlotIndex.HasValue
                    ? Math.Clamp(targetSlotIndex.Value, 0, SplitPaneLayoutController.MaxSlots - 1)
                    : _splitLayout.ActiveSlotIndex;
            }

            _splitLayout.AssignSessionToSlot(resolvedSlot, binding.SessionId);
            if (resolvedSlot < _splitLayout.VisibleSlotCount)
            {
                _splitLayout.FocusSlot(resolvedSlot);
            }

            TabRedocked?.Invoke(this, new SessionTabRedockEventArgs(binding, resolvedSlot));
            ActiveSessionChanged?.Invoke(this, binding.SessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool TryRedockTabAtScreenPoint(
            string sessionId,
            double screenX,
            double screenY,
            ScreenRect deckDropBounds,
            double toleranceDip = FloatingWindowBoundsClamper.DefaultRedockToleranceDip,
            int? targetSlotIndex = null)
        {
            FloatingWindowState? floatingState = GetFloatingWindow(sessionId);
            if (floatingState == null)
            {
                return false;
            }

            if (!floatingState.TryRedockAt(screenX, screenY, deckDropBounds, toleranceDip))
            {
                return false;
            }

            return RedockTab(sessionId, targetSlotIndex);
        }

        public IReadOnlyList<FloatingWindowState> GetFloatingWindows()
        {
            lock (_syncRoot)
            {
                return _floatingStates.Values.ToArray();
            }
        }

        public FloatingWindowState? GetFloatingWindow(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return null;
            }
            lock (_syncRoot)
            {
                return _floatingStates.TryGetValue(sessionId.Trim(), out FloatingWindowState? state)
                    ? state
                    : null;
            }
        }

        /// <summary>
        /// Detaches one tab (including any floating window view) from the deck UI while leaving
        /// the underlying <see cref="TerminalSession"/> alive in the background.
        /// </summary>
        public bool DetachTabToBackground(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }

            string id = sessionId.Trim();
            SessionTabBinding? binding;
            FloatingWindowState? floating;
            string? replacementSessionId;

            lock (_syncRoot)
            {
                if (!_bindings.TryGetValue(id, out binding))
                {
                    return false;
                }

                _bindings.Remove(id);
                _floatingStates.TryGetValue(id, out floating);
                _floatingStates.Remove(id);

                replacementSessionId = _bindings.Values
                    .Where(b => !b.IsFloating && !_splitLayout.ContainsSession(b.SessionId))
                    .OrderBy(b => b.DockOrder)
                    .Select(b => b.SessionId)
                    .FirstOrDefault();
            }

            binding.TitleChanged -= OnBindingTitleChanged;
            binding.MetadataChanged -= OnBindingMetadataChanged;
            binding.Session.DetachUi(_deckViewId);
            if (floating != null)
            {
                binding.Session.DetachUi(floating.ViewId);
                floating.IsOpen = false;
            }
            binding.Dispose();

            _splitLayout.RemoveSession(id, replacementSessionId);
            ActiveSessionChanged?.Invoke(this, _splitLayout.ActiveSessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public void DetachAllDeckViews()
        {
            SessionTabBinding[] bindings;
            FloatingWindowState[] floating;
            lock (_syncRoot)
            {
                bindings = _bindings.Values.ToArray();
                floating = _floatingStates.Values.ToArray();
            }

            foreach (SessionTabBinding binding in bindings)
            {
                binding.Session.DetachUi(_deckViewId);
            }
            foreach (FloatingWindowState state in floating)
            {
                if (TryGetBinding(state.SessionId, out SessionTabBinding? binding) && binding != null)
                {
                    binding.Session.DetachUi(state.ViewId);
                }
            }
        }

        public void Dispose()
        {
            SessionTabBinding[] toDispose;
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
                toDispose = _bindings.Values.ToArray();
            }

            _sessionManager.SessionAdded -= OnSessionAdded;
            _sessionManager.SessionRemoved -= OnSessionRemoved;
            _splitLayout.ActiveSlotChanged -= OnSplitActiveSlotChanged;

            DetachAllDeckViews();

            lock (_syncRoot)
            {
                _bindings.Clear();
                _floatingStates.Clear();
            }

            foreach (SessionTabBinding binding in toDispose)
            {
                binding.TitleChanged -= OnBindingTitleChanged;
                binding.MetadataChanged -= OnBindingMetadataChanged;
                binding.Dispose();
            }
        }

        private void AdoptSession(TerminalSession session, bool raiseEvents)
        {
            SessionTabBinding binding;
            bool shouldAutoAssignSlot = false;
            int autoSlot = -1;

            lock (_syncRoot)
            {
                if (_disposed || _bindings.ContainsKey(session.SessionId))
                {
                    return;
                }

                binding = new SessionTabBinding(
                    session,
                    _defaultScrollbackLines,
                    _defaultRawLogCapacityChars,
                    _nextDockOrder++);
                _bindings[session.SessionId] = binding;
                binding.TitleChanged += OnBindingTitleChanged;
                binding.MetadataChanged += OnBindingMetadataChanged;
            }

            session.AttachUi(_deckViewId);

            IReadOnlyList<string?> visible = _splitLayout.VisibleSlotSessionIds;
            for (int i = 0; i < visible.Count; i++)
            {
                if (string.IsNullOrWhiteSpace(visible[i]))
                {
                    shouldAutoAssignSlot = true;
                    autoSlot = i;
                    break;
                }
            }

            if (shouldAutoAssignSlot && autoSlot >= 0)
            {
                _splitLayout.AssignSessionToSlot(autoSlot, session.SessionId);
            }

            if (raiseEvents)
            {
                DeckChanged?.Invoke(this, EventArgs.Empty);
            }
        }

        private void OnSessionAdded(object? sender, TerminalSession session)
        {
            AdoptSession(session, raiseEvents: true);
        }

        private void OnSessionRemoved(object? sender, string sessionId)
        {
            SessionTabBinding? removed;
            FloatingWindowState? floating;
            string? replacementSessionId;

            lock (_syncRoot)
            {
                if (!_bindings.TryGetValue(sessionId, out removed))
                {
                    return;
                }
                _bindings.Remove(sessionId);
                _floatingStates.TryGetValue(sessionId, out floating);
                _floatingStates.Remove(sessionId);

                replacementSessionId = _bindings.Values
                    .Where(b => !b.IsFloating && !_splitLayout.ContainsSession(b.SessionId))
                    .OrderBy(b => b.DockOrder)
                    .Select(b => b.SessionId)
                    .FirstOrDefault();
            }

            removed.TitleChanged -= OnBindingTitleChanged;
            removed.MetadataChanged -= OnBindingMetadataChanged;
            removed.Session.DetachUi(_deckViewId);
            if (floating != null)
            {
                removed.Session.DetachUi(floating.ViewId);
            }
            removed.Dispose();

            _splitLayout.RemoveSession(sessionId, replacementSessionId);
            ActiveSessionChanged?.Invoke(this, _splitLayout.ActiveSessionId);
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        private void OnBindingTitleChanged(object? sender, string title)
        {
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        private void OnBindingMetadataChanged(object? sender, TerminalSessionMetadata metadata)
        {
            DeckChanged?.Invoke(this, EventArgs.Empty);
        }

        private void OnSplitActiveSlotChanged(object? sender, int slotIndex)
        {
            ActiveSessionChanged?.Invoke(this, _splitLayout.ActiveSessionId);
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Grouped multi-tab, split-pane, and tear-off/redock Session Deck WPF control built from
    /// <c>Sza.UiKit</c> <c>KitCommandBar</c>/<c>KitTextBox</c>, <see cref="SplitPaneHost"/>, and a
    /// custom <see cref="TerminalThemePalette"/>-themed draggable tab strip.
    /// </summary>
    public sealed class SessionDeckControl : DockPanel, IDisposable
    {
        private sealed class TerminalPaneContainer : DockPanel, IDisposable
        {
            private readonly TerminalReferenceContext _referenceContext;

            public TerminalPaneContainer(
                SessionTabBinding binding,
                TerminalThemePalette palette,
                TerminalLinkDetector linkDetector,
                IVoiceInputProvider? voiceProvider)
            {
                Binding = binding;
                LinkDetector = linkDetector;
                _referenceContext = new TerminalReferenceContext
                {
                    SessionId = binding.SessionId,
                    ProjectKey = binding.ProjectKey,
                    WorkingDirectory = binding.Session.Metadata.WorkingDirectory
                };

                LastChildFill = true;
                ClipToBounds = true;
                UseLayoutRounding = true;
                SnapsToDevicePixels = true;

                Viewport = new TerminalViewportControl(binding.ScreenBuffer, palette, binding.Session)
                {
                    AccessibleName = $"{binding.DisplayTitle} terminal",
                    TerminalAutomationId = $"pqshell.terminal.viewport.{binding.SessionId}"
                };
                Viewport.Controller.LinkClickRequested += OnViewportLinkClickRequested;

                SearchBar = new TerminalSearchBar(palette, Viewport);
                VoiceReplyBar = new TerminalVoiceReplyBar(palette, binding.Session, voiceProvider);
                VoiceReplyBar.SetHostBackedMode(binding.IsHostBacked);
                if (binding.LastMessageDelivery != null)
                {
                    FileDoMessageDeliveryFeedback fb = binding.LastMessageDelivery;
                    VoiceReplyBar.ReportDeliveryFeedback(fb.Ok, fb.DeliveryMode, fb.Reason, fb.Error);
                }
                binding.HostMessageDelivered += OnHostMessageDelivered;

                DockPanel.SetDock(SearchBar, Dock.Top);
                DockPanel.SetDock(VoiceReplyBar, Dock.Bottom);
                Children.Add(SearchBar);
                Children.Add(VoiceReplyBar);
                Children.Add(Viewport);
            }

            public SessionTabBinding Binding { get; }
            public TerminalViewportControl Viewport { get; }
            public TerminalSearchBar SearchBar { get; }
            public TerminalVoiceReplyBar VoiceReplyBar { get; }
            public TerminalLinkDetector LinkDetector { get; }

            private void OnHostMessageDelivered(object? sender, FileDoMessageDeliveryFeedback fb)
            {
                VoiceReplyBar.ReportDeliveryFeedback(fb.Ok, fb.DeliveryMode, fb.Reason, fb.Error);
            }

            private void OnViewportLinkClickRequested(object? sender, TerminalLinkClickEventArgs e)
            {
                _referenceContext.WorkingDirectory = Binding.Session.Metadata.WorkingDirectory;
                _ = LinkDetector.HandleClick(e, _referenceContext);
            }

            public void Dispose()
            {
                Binding.HostMessageDelivered -= OnHostMessageDelivered;
                Viewport.Controller.LinkClickRequested -= OnViewportLinkClickRequested;
                VoiceReplyBar.Dispose();
                SearchBar.Dispose();
                Viewport.Dispose();
            }
        }

        private readonly SessionDeckController _controller;
        private readonly TerminalThemePalette _palette;
        private readonly PqKitHost? _host;
        private readonly SessionStateDetector _stateDetector;
        private readonly bool _ownsStateDetector;
        private readonly SessionAlertService _alertService;
        private readonly bool _ownsAlertService;
        private readonly SafeCloseSessionCoordinator _safeCloseCoordinator = new SafeCloseSessionCoordinator();
        private readonly ISafeClosePromptPresenter _safeClosePresenter;
        private readonly TerminalLinkDetector _linkDetector;
        private readonly ExternalTerminalLauncher _externalLauncher;
        private IVoiceInputProvider? _voiceInputProvider;
        private readonly DispatcherTimer _badgeTimer;
        private readonly DateTimeOffset _animationOriginUtc = DateTimeOffset.UtcNow;
        private readonly KitCommandBar _toolbar;
        private readonly KitTextBox _filterBox;
        private readonly DeckTabStripElement _tabStrip;
        private readonly SplitPaneHost _splitHost;
        private readonly Dictionary<string, TerminalPaneContainer> _paneContainers =
            new Dictionary<string, TerminalPaneContainer>(StringComparer.Ordinal);
        private readonly Dictionary<string, FloatingTabWindow> _floatingWindows =
            new Dictionary<string, FloatingTabWindow>(StringComparer.Ordinal);
        private Func<KitWindow?>? _deckWindowProvider;
        private bool _disposed;

        public SessionDeckControl(
            SessionDeckController controller,
            TerminalThemePalette palette,
            PqKitHost? host = null,
            SessionStateDetector? stateDetector = null,
            SessionAlertService? alertService = null,
            ISafeClosePromptPresenter? safeClosePresenter = null,
            ITerminalReferenceRouter? referenceRouter = null,
            ExternalTerminalLauncher? externalLauncher = null,
            IVoiceInputProvider? voiceInputProvider = null)
        {
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _host = host;
            _linkDetector = new TerminalLinkDetector(referenceRouter);
            _externalLauncher = externalLauncher ?? new ExternalTerminalLauncher();
            _voiceInputProvider = voiceInputProvider;

            if (stateDetector != null)
            {
                _stateDetector = stateDetector;
                _ownsStateDetector = false;
            }
            else
            {
                _stateDetector = new SessionStateDetector();
                _stateDetector.AttachManager(_controller.SessionManager);
                _ownsStateDetector = true;
            }

            _safeClosePresenter = safeClosePresenter
                ?? new SafeCloseSessionDialog(() => _deckWindowProvider?.Invoke());

            if (alertService != null)
            {
                _alertService = alertService;
                _ownsAlertService = false;
            }
            else
            {
                var navigator = new DeckWindowFocusNavigator(
                    _controller,
                    () => _deckWindowProvider?.Invoke(),
                    GetFloatingWindow,
                    FocusSessionViewport);
                _alertService = new SessionAlertService(
                    _stateDetector,
                    _controller,
                    new SessionAlertOptions(),
                    focusSnapshotProvider: null,
                    new Win32SubtleChimePlayer(),
                    new KitNoticeAlertSink(GetOwnerHwnd),
                    navigator);
                _ownsAlertService = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;

            AutomationProperties.SetName(this, "Terminal Session Deck");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.deck");

            _toolbar = new KitCommandBar(BuildToolbarCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_toolbar, "Session Deck commands");
            AutomationProperties.SetAutomationId(_toolbar, "pqshell.terminal.deck.toolbar");

            _filterBox = new KitTextBox
            {
                Placeholder = "Filter tabs by title, project, or type..",
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(_filterBox, "Filter Session Deck tabs");
            AutomationProperties.SetAutomationId(_filterBox, "pqshell.terminal.deck.filter");
            _filterBox.TextChanged += (_, _) => _controller.SetSearchFilter(_filterBox.Text);
            _filterBox.PreviewKeyDown += (_, e) =>
            {
                if (e.Key == Key.Escape)
                {
                    _filterBox.Text = string.Empty;
                    _filterBox.Visibility = Visibility.Collapsed;
                    e.Handled = true;
                }
            };

            _tabStrip = new DeckTabStripElement(
                _controller,
                _palette,
                _stateDetector,
                () => (DateTimeOffset.UtcNow - _animationOriginUtc).TotalSeconds,
                sessionId => _controller.ActivateTab(sessionId),
                (sessionId, screenPos) => TearOffToFloatingWindow(sessionId, screenPos.X, screenPos.Y),
                sessionId => _controller.RequestCloseTab(sessionId),
                () => TabBadgeTextProvider);

            _splitHost = new SplitPaneHost(_controller.SplitLayout, _palette, GetOrCreatePaneElement);

            DockPanel.SetDock(_toolbar, Dock.Top);
            DockPanel.SetDock(_filterBox, Dock.Top);
            DockPanel.SetDock(_tabStrip, Dock.Top);
            Children.Add(_toolbar);
            Children.Add(_filterBox);
            Children.Add(_tabStrip);
            Children.Add(_splitHost);

            _controller.DeckChanged += OnDeckChanged;
            _controller.TabTornOff += OnTabTornOff;
            _controller.TabRedocked += OnTabRedocked;
            _controller.FloatingTabFocusRequested += OnFloatingTabFocusRequested;
            _controller.TabCloseRequested += OnTabCloseRequested;
            _stateDetector.StateChanged += OnBadgeStateChanged;
            _palette.Changed += OnPaletteChanged;

            _badgeTimer = new DispatcherTimer(DispatcherPriority.Background, Dispatcher)
            {
                Interval = TimeSpan.FromMilliseconds(120)
            };
            _badgeTimer.Tick += OnBadgeTimerTick;
            _badgeTimer.Start();

            RefreshDeckVisuals();
        }

        public SessionDeckController Controller => _controller;
        public TerminalThemePalette Palette => _palette;
        public SplitPaneHost SplitHost => _splitHost;
        public SessionStateDetector StateDetector => _stateDetector;
        public SessionAlertService AlertService => _alertService;
        public SafeCloseSessionCoordinator SafeCloseCoordinator => _safeCloseCoordinator;
        public ISafeClosePromptPresenter SafeClosePresenter => _safeClosePresenter;
        public ITerminalReferenceRouter ReferenceRouter
        {
            get => _linkDetector.Router;
            set => _linkDetector.Router = value ?? throw new ArgumentNullException(nameof(value));
        }
        public TerminalLinkDetector LinkDetector => _linkDetector;
        public ExternalTerminalLauncher ExternalLauncher => _externalLauncher;
        public IVoiceInputProvider? VoiceInputProvider => _voiceInputProvider;

        public void RegisterVoiceInputProvider(IVoiceInputProvider? provider)
        {
            _voiceInputProvider = provider;
            foreach (TerminalPaneContainer pane in _paneContainers.Values)
            {
                pane.VoiceReplyBar.RegisterProvider(provider);
            }
        }

        public void ApplyAlertSettings(bool alertsEnabled, bool chimeEnabled)
        {
            _alertService.Options.AlertsEnabled = alertsEnabled;
            _alertService.Options.ChimeEnabled = chimeEnabled;
        }

        public ExternalTerminalLaunchResult PopOutActiveSessionToExternalTerminal()
        {
            string? activeId = _controller.ActiveSessionId;
            if (string.IsNullOrWhiteSpace(activeId) || !_controller.TryGetBinding(activeId, out SessionTabBinding? binding) || binding == null)
            {
                return ExternalTerminalLaunchResult.Failure("No active terminal session to pop out.");
            }
            return _externalLauncher.PopOut(ExternalTerminalPopOutRequest.FromBinding(binding));
        }

        /// <summary>
        /// Optional seam consumed by CANONR-0985 to render live status badge text next to tab titles.
        /// </summary>
        public Func<SessionTabBinding, string?>? TabBadgeTextProvider { get; set; }

        internal void SetDeckWindowProvider(Func<KitWindow?>? provider)
        {
            _deckWindowProvider = provider;
        }

        public FloatingTabWindow? GetFloatingWindow(string sessionId)
        {
            return _floatingWindows.TryGetValue(sessionId, out FloatingTabWindow? win) ? win : null;
        }

        public void FocusSessionViewport(string sessionId)
        {
            if (_paneContainers.TryGetValue(sessionId, out TerminalPaneContainer? pane))
            {
                pane.Viewport.Focus();
            }
        }

        public ScreenRect GetDeckScreenBounds()
        {
            if (!IsLoaded || ActualWidth <= 0.0 || ActualHeight <= 0.0)
            {
                return default;
            }
            try
            {
                Point topLeft = PointToScreen(new Point(0.0, 0.0));
                double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
                double scale = ppd <= 0.0 ? 1.0 : ppd;
                return new ScreenRect(topLeft.X / scale, topLeft.Y / scale, ActualWidth, ActualHeight);
            }
            catch
            {
                return default;
            }
        }

        public FloatingTabWindow? TearOffToFloatingWindow(string sessionId, double dropScreenX, double dropScreenY)
        {
            double ppd = IsLoaded ? VisualTreeHelper.GetDpi(this).PixelsPerDip : 1.0;
            IReadOnlyList<ScreenRect> workAreas = FloatingTabWindow.GetVisibleMonitorWorkAreas(ppd);
            FloatingWindowState state = _controller.TearOffTab(sessionId, dropScreenX, dropScreenY, workAreas);
            return EnsureFloatingWindowOpened(sessionId, state);
        }

        public void RedockFloatingWindow(string sessionId, int? targetSlotIndex = null)
        {
            _ = _controller.RedockTab(sessionId, targetSlotIndex);
        }

        public void RedockAllFloatingWindows()
        {
            foreach (FloatingWindowState state in _controller.GetFloatingWindows())
            {
                _ = _controller.RedockTab(state.SessionId);
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;

            _badgeTimer.Stop();
            _badgeTimer.Tick -= OnBadgeTimerTick;

            _controller.DeckChanged -= OnDeckChanged;
            _controller.TabTornOff -= OnTabTornOff;
            _controller.TabRedocked -= OnTabRedocked;
            _controller.FloatingTabFocusRequested -= OnFloatingTabFocusRequested;
            _controller.TabCloseRequested -= OnTabCloseRequested;
            _stateDetector.StateChanged -= OnBadgeStateChanged;
            _palette.Changed -= OnPaletteChanged;

            if (_ownsAlertService)
            {
                _alertService.Dispose();
            }
            if (_ownsStateDetector)
            {
                _stateDetector.Dispose();
            }

            foreach (FloatingTabWindow win in _floatingWindows.Values.ToArray())
            {
                win.CloseForRedock();
                win.Dispose();
            }
            _floatingWindows.Clear();

            _splitHost.Dispose();

            foreach (TerminalPaneContainer pane in _paneContainers.Values.ToArray())
            {
                if (pane.Parent is Panel parent)
                {
                    parent.Children.Remove(pane);
                }
                pane.Dispose();
            }
            _paneContainers.Clear();
        }

        private FrameworkElement? GetOrCreatePaneElement(string sessionId)
        {
            if (!_controller.TryGetBinding(sessionId, out SessionTabBinding? binding) || binding == null)
            {
                return null;
            }

            if (!_paneContainers.TryGetValue(sessionId, out TerminalPaneContainer? pane))
            {
                pane = new TerminalPaneContainer(binding, _palette, _linkDetector, _voiceInputProvider);
                _paneContainers[sessionId] = pane;
            }

            return pane;
        }

        private FloatingTabWindow? EnsureFloatingWindowOpened(string sessionId, FloatingWindowState state)
        {
            if (_host == null)
            {
                return null;
            }

            if (_floatingWindows.TryGetValue(sessionId, out FloatingTabWindow? existing))
            {
                existing.Window?.Activate();
                return existing;
            }

            if (!_controller.TryGetBinding(sessionId, out SessionTabBinding? binding) || binding == null)
            {
                return null;
            }

            var win = new FloatingTabWindow(
                _host,
                _palette,
                state,
                binding.DisplayTitle,
                () => GetOrCreatePaneElement(sessionId) ?? new SplitPaneEmptyPlaceholder(_palette, 0),
                (sid, slot) => _controller.RedockTab(sid, slot),
                GetDeckScreenBounds,
                sid => _controller.RedockTab(sid),
                monitorWorkAreaProvider: null,
                onFocusChanged: (sid, active) => _alertService.NotifyWindowFocusChanged(
                    isDeckWindowActive: false,
                    activeFloatingSessionId: active ? sid : null));

            _floatingWindows[sessionId] = win;
            _ = win.Open();
            return win;
        }

        private KitCommand[] BuildToolbarCommands()
        {
            return new[]
            {
                new KitCommand("deck.group", "Group", _ =>
                {
                    DeckGroupMode next = _controller.GroupMode == DeckGroupMode.BySessionType
                        ? DeckGroupMode.ByProject
                        : DeckGroupMode.BySessionType;
                    _controller.SetGroupMode(next);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.columns",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.GroupMode == DeckGroupMode.BySessionType ? "Group: Type" : "Group: Project",
                    Description = "Toggle tab grouping between session type and project."
                },
                new KitCommand("deck.filter.type", "Type", _ => Task.CompletedTask)
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    Submenu = BuildTypeFilterSubmenu,
                    Description = "Filter tabs by session type."
                },
                new KitCommand("deck.filter.project", "Project", _ => Task.CompletedTask)
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Submenu = BuildProjectFilterSubmenu,
                    Description = "Filter tabs by project."
                },
                new KitCommand("deck.filter.text", "Find tab", _ =>
                {
                    _filterBox.Visibility = _filterBox.Visibility == Visibility.Visible
                        ? Visibility.Collapsed
                        : Visibility.Visible;
                    if (_filterBox.Visibility == Visibility.Visible)
                    {
                        _filterBox.Focus();
                        _filterBox.SelectAll();
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    Description = "Show or hide the tab search filter bar."
                },
                new KitCommand("deck.split.1", "1 pane", _ =>
                {
                    _controller.SetSplitLayout(SplitLayoutMode.Single);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.fit",
                    Place = CommandPlace.Bar,
                    Checked = () => _controller.SplitLayout.LayoutMode == SplitLayoutMode.Single
                },
                new KitCommand("deck.split.h2", "Split H", _ =>
                {
                    _controller.SetSplitLayout(SplitLayoutMode.Horizontal2);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.view-split",
                    Place = CommandPlace.Bar,
                    Checked = () => _controller.SplitLayout.LayoutMode == SplitLayoutMode.Horizontal2,
                    Description = "Arrange two tabs side by side."
                },
                new KitCommand("deck.split.v2", "Split V", _ =>
                {
                    _controller.SetSplitLayout(SplitLayoutMode.Vertical2);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.view-split",
                    Place = CommandPlace.Bar,
                    Checked = () => _controller.SplitLayout.LayoutMode == SplitLayoutMode.Vertical2,
                    Description = "Arrange two tabs stacked vertically."
                },
                new KitCommand("deck.split.4", "2x2 grid", _ =>
                {
                    _controller.SetSplitLayout(SplitLayoutMode.Grid2x2);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.columns",
                    Place = CommandPlace.Bar,
                    Checked = () => _controller.SplitLayout.LayoutMode == SplitLayoutMode.Grid2x2,
                    Description = "Arrange four tabs in a 2x2 grid."
                },
                new KitCommand("deck.tearoff", "Tear off", ctx =>
                {
                    _ = ctx;
                    string? activeId = _controller.ActiveSessionId;
                    if (!string.IsNullOrWhiteSpace(activeId))
                    {
                        ScreenRect bounds = GetDeckScreenBounds();
                        double x = bounds.IsValid ? bounds.CenterX : 480.0;
                        double y = bounds.IsValid ? bounds.CenterY : 320.0;
                        _ = TearOffToFloatingWindow(activeId, x, y);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.tearoff",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.ActiveSessionId),
                    Description = "Pop the active tab out into its own floating window."
                },
                new KitCommand("deck.popout-external", "Pop out", ctx =>
                {
                    _ = ctx;
                    _ = PopOutActiveSessionToExternalTerminal();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.open-external",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.ActiveSessionId),
                    Description = "Pop out to external terminal (Windows Terminal with PowerShell fallback)."
                },
                new KitCommand("deck.close-tab", "Close tab", _ =>
                {
                    string? activeId = _controller.ActiveSessionId;
                    if (!string.IsNullOrWhiteSpace(activeId))
                    {
                        _controller.RequestCloseTab(activeId);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.More,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.ActiveSessionId),
                    Description = "Close the active tab with safe confirmation if a process is still running."
                },
                new KitCommand("deck.clear-filters", "Clear filters", _ =>
                {
                    _filterBox.Text = string.Empty;
                    _controller.ClearFilters();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.More
                }
            };
        }

        private KitCommand[] BuildTypeFilterSubmenu()
        {
            var items = new List<KitCommand>
            {
                new KitCommand("deck.type.all", "All types", _ =>
                {
                    _controller.SetSessionTypeFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => !_controller.Filter.SessionType.HasValue
                }
            };

            foreach (TerminalSessionType type in Enum.GetValues<TerminalSessionType>())
            {
                TerminalSessionType captured = type;
                items.Add(new KitCommand($"deck.type.{captured}", DeckSessionTypeLabels.GetLabel(captured), _ =>
                {
                    _controller.SetSessionTypeFilter(captured);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => _controller.Filter.SessionType == captured
                });
            }

            return items.ToArray();
        }

        private KitCommand[] BuildProjectFilterSubmenu()
        {
            var items = new List<KitCommand>
            {
                new KitCommand("deck.project.all", "All projects", _ =>
                {
                    _controller.SetProjectFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.IsNullOrWhiteSpace(_controller.Filter.ProjectKey)
                }
            };

            foreach (string project in _controller.GetDistinctProjects())
            {
                string captured = project;
                items.Add(new KitCommand($"deck.project.{captured}", captured, _ =>
                {
                    _controller.SetProjectFilter(captured);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_controller.Filter.ProjectKey, captured, StringComparison.OrdinalIgnoreCase)
                });
            }

            return items.ToArray();
        }

        private void OnDeckChanged(object? sender, EventArgs e)
        {
            RunOnUiThread(RefreshDeckVisuals);
        }

        private void OnPaletteChanged(object? sender, EventArgs e)
        {
            RunOnUiThread(RefreshDeckVisuals);
        }

        private void OnTabTornOff(object? sender, SessionTabTearOffEventArgs e)
        {
            RunOnUiThread(() => _ = EnsureFloatingWindowOpened(e.Binding.SessionId, e.FloatingState));
        }

        private void OnTabRedocked(object? sender, SessionTabRedockEventArgs e)
        {
            RunOnUiThread(() =>
            {
                if (_floatingWindows.TryGetValue(e.Binding.SessionId, out FloatingTabWindow? win))
                {
                    _floatingWindows.Remove(e.Binding.SessionId);
                    win.CloseForRedock();
                    win.Dispose();
                }
                _splitHost.RefreshLayout();
                RefreshDeckVisuals();
            });
        }

        private void OnFloatingTabFocusRequested(object? sender, string sessionId)
        {
            RunOnUiThread(() =>
            {
                if (_floatingWindows.TryGetValue(sessionId, out FloatingTabWindow? win))
                {
                    win.Window?.Activate();
                }
            });
        }

        private void OnBadgeStateChanged(object? sender, SessionBadgeStateChangedEventArgs e)
        {
            RunOnUiThread(() => _tabStrip.InvalidateVisual());
        }

        private void OnBadgeTimerTick(object? sender, EventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            _ = _stateDetector.EvaluateQuiescence();
            IReadOnlyList<SessionTabBinding> tabs = _controller.GetAllTabs();
            for (int i = 0; i < tabs.Count; i++)
            {
                if (_stateDetector.GetState(tabs[i].SessionId).Badge.IsAnimated)
                {
                    _tabStrip.InvalidateVisual();
                    break;
                }
            }
        }

        private void OnTabCloseRequested(object? sender, SessionTabCloseEventArgs e)
        {
            if (_disposed || e == null)
            {
                return;
            }
            _ = HandleCloseTabAsync(e.Binding.SessionId);
        }

        private async Task HandleCloseTabAsync(string sessionId)
        {
            try
            {
                _ = await _safeCloseCoordinator.GuardCloseTabAsync(_controller, sessionId, _safeClosePresenter);
            }
            catch
            {
                // Leave tab open if close confirmation faults.
            }
        }

        private IntPtr GetOwnerHwnd()
        {
            try
            {
                Window? owner = _deckWindowProvider?.Invoke() ?? Window.GetWindow(this);
                return owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;
            }
            catch
            {
                return IntPtr.Zero;
            }
        }

        private void RefreshDeckVisuals()
        {
            if (_disposed)
            {
                return;
            }
            _toolbar.Refresh();
            _tabStrip.InvalidateVisual();
            _splitHost.RefreshLayout();
        }

        private void RunOnUiThread(Action action)
        {
            if (_disposed)
            {
                return;
            }
            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }
    }

    /// <summary>
    /// Custom <see cref="FrameworkElement"/> tab strip rendering grouped tabs with
    /// <see cref="TerminalThemePalette"/> brushes and supporting drag-out tear-off.
    /// </summary>
    internal sealed class DeckTabStripElement : FrameworkElement
    {
        private readonly struct TabHitRegion
        {
            public TabHitRegion(string sessionId, Rect bounds)
            {
                SessionId = sessionId;
                Bounds = bounds;
            }

            public string SessionId { get; }
            public Rect Bounds { get; }
        }

        private readonly SessionDeckController _controller;
        private readonly TerminalThemePalette _palette;
        private readonly SessionStateDetector _stateDetector;
        private readonly Func<double> _elapsedSecondsProvider;
        private readonly Action<string> _onActivate;
        private readonly Action<string, Point> _onTearOff;
        private readonly Action<string> _onCloseTab;
        private readonly Func<Func<SessionTabBinding, string?>?> _badgeProviderAccessor;
        private readonly List<TabHitRegion> _hitRegions = new List<TabHitRegion>();
        private string? _dragSessionId;
        private Point _dragStartLocal;
        private bool _tearOffDispatched;

        public DeckTabStripElement(
            SessionDeckController controller,
            TerminalThemePalette palette,
            SessionStateDetector stateDetector,
            Func<double> elapsedSecondsProvider,
            Action<string> onActivate,
            Action<string, Point> onTearOff,
            Action<string> onCloseTab,
            Func<Func<SessionTabBinding, string?>?> badgeProviderAccessor)
        {
            _controller = controller;
            _palette = palette;
            _stateDetector = stateDetector;
            _elapsedSecondsProvider = elapsedSecondsProvider;
            _onActivate = onActivate;
            _onTearOff = onTearOff;
            _onCloseTab = onCloseTab;
            _badgeProviderAccessor = badgeProviderAccessor;

            Height = Math.Max(28.0, palette.Metrics.SearchBarHeight);
            ClipToBounds = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;

            AutomationProperties.SetName(this, "Session Deck tab strip");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.deck.tabs");
        }

        protected override void OnMouseDown(MouseButtonEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.ChangedButton == MouseButton.Middle)
            {
                string? hit = HitTestTab(e.GetPosition(this));
                if (!string.IsNullOrWhiteSpace(hit))
                {
                    _onCloseTab(hit);
                    e.Handled = true;
                }
            }
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            Point pos = e.GetPosition(this);
            string? hit = HitTestTab(pos);
            if (!string.IsNullOrWhiteSpace(hit))
            {
                _dragSessionId = hit;
                _dragStartLocal = pos;
                _tearOffDispatched = false;
                CaptureMouse();
                _onActivate(hit);
                e.Handled = true;
            }
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (_dragSessionId == null || _tearOffDispatched || e.LeftButton != MouseButtonState.Pressed)
            {
                return;
            }

            Point current = e.GetPosition(this);
            double dy = Math.Abs(current.Y - _dragStartLocal.Y);
            bool outsideStrip = current.Y < -12.0 || current.Y > ActualHeight + 12.0;
            if (dy >= 28.0 && outsideStrip)
            {
                _tearOffDispatched = true;
                string sessionId = _dragSessionId;
                _dragSessionId = null;
                ReleaseMouseCapture();

                Point screenPos = PointToScreen(current);
                double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
                double scale = ppd <= 0.0 ? 1.0 : ppd;
                _onTearOff(sessionId, new Point(screenPos.X / scale, screenPos.Y / scale));
                e.Handled = true;
            }
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (_dragSessionId != null)
            {
                _dragSessionId = null;
                _tearOffDispatched = false;
                ReleaseMouseCapture();
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            _hitRegions.Clear();
            if (w <= 1.0 || h <= 1.0)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Brush bg = _palette.GetChromeBrush(TerminalChromeToken.SearchBarBackground);
            Brush activeBg = _palette.GetChromeBrush(TerminalChromeToken.SelectionBackground);
            Brush activeFg = _palette.GetChromeBrush(TerminalChromeToken.SelectionForeground);
            Brush normalFg = _palette.GetChromeBrush(TerminalChromeToken.Foreground);
            Brush mutedFg = _palette.GetChromeBrush(TerminalChromeToken.MutedForeground);

            dc.DrawRectangle(bg, null, new Rect(0.0, 0.0, w, h));
            double bottomY = TerminalMetricsSnapshot.SnapToDevicePixels(h - 0.5, ppd);
            dc.DrawLine(_palette.SearchBarBorderPen, new Point(0.0, bottomY), new Point(w, bottomY));

            var normalTf = new Typeface(new FontFamily(_palette.Metrics.MonospaceFontFamily), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var boldTf = new Typeface(new FontFamily(_palette.Metrics.MonospaceFontFamily), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double fontSize = Math.Max(10.0, _palette.Metrics.FontSize - 1.0);
            string? activeId = _controller.ActiveSessionId;
            Func<SessionTabBinding, string?>? badgeProvider = _badgeProviderAccessor();
            double elapsedSeconds = _elapsedSecondsProvider();

            IReadOnlyList<DeckTabGroup> groups = _controller.GetGroupedTabs();
            double x = 8.0;

            for (int gi = 0; gi < groups.Count; gi++)
            {
                DeckTabGroup group = groups[gi];
                var groupLabel = new FormattedText(
                    group.DisplayName + ":",
                    CultureInfo.CurrentUICulture,
                    FlowDirection.LeftToRight,
                    boldTf,
                    fontSize,
                    mutedFg,
                    ppd);
                dc.DrawText(groupLabel, new Point(x, (h - groupLabel.Height) * 0.5));
                x += groupLabel.Width + 6.0;

                for (int ti = 0; ti < group.Tabs.Count; ti++)
                {
                    SessionTabBinding tab = group.Tabs[ti];
                    bool isActive = string.Equals(tab.SessionId, activeId, StringComparison.Ordinal) && !tab.IsFloating;
                    TerminalBadgeState badgeState = _stateDetector.GetState(tab.SessionId).BadgeState;
                    TerminalBadgeDescriptor badgeDesc = TerminalBadgeCatalog.GetDescriptor(badgeState);
                    string? customBadge = badgeProvider?.Invoke(tab);
                    string badgeTag = !string.IsNullOrWhiteSpace(customBadge) ? customBadge : badgeDesc.ShortTag;
                    string hostCue = tab.HostBadgeCue;
                    string caption = string.IsNullOrEmpty(hostCue)
                        ? $"[{badgeTag}] {tab.DisplayTitle}"
                        : $"[{badgeTag} {hostCue}] {tab.DisplayTitle}";
                    if (tab.IsFloating)
                    {
                        caption += " (floating)";
                    }

                    var tabText = new FormattedText(
                        caption,
                        CultureInfo.CurrentUICulture,
                        FlowDirection.LeftToRight,
                        isActive ? boldTf : normalTf,
                        fontSize,
                        isActive ? activeFg : tab.IsFloating ? mutedFg : normalFg,
                        ppd);

                    double dotSpace = SessionBadgeRenderer.BadgeSlotWidth + 2.0;
                    double tabW = dotSpace + tabText.Width + 16.0;
                    var tabRect = new Rect(x, 3.0, tabW, Math.Max(18.0, h - 6.0));
                    if (isActive)
                    {
                        dc.DrawRectangle(activeBg, null, tabRect);
                    }
                    _ = SessionBadgeRenderer.DrawBadge(dc, _palette, badgeState, x + 6.0, h * 0.5, elapsedSeconds, ppd);
                    dc.DrawText(tabText, new Point(x + 8.0 + dotSpace, (h - tabText.Height) * 0.5));
                    _hitRegions.Add(new TabHitRegion(tab.SessionId, tabRect));
                    x += tabW + 4.0;
                    if (x >= w - 8.0)
                    {
                        return;
                    }
                }

                x += 8.0;
            }
        }

        private string? HitTestTab(Point pos)
        {
            for (int i = 0; i < _hitRegions.Count; i++)
            {
                if (_hitRegions[i].Bounds.Contains(pos))
                {
                    return _hitRegions[i].SessionId;
                }
            }
            return null;
        }
    }
#endif
}
