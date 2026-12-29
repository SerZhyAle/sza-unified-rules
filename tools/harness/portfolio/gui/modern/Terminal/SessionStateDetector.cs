#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Media;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Live user-facing status badge state displayed on Session Deck tabs.
    /// </summary>
    public enum TerminalBadgeState
    {
        Working = 0,
        WaitingForInput = 1,
        Finished = 2,
        Failed = 3
    }

    /// <summary>
    /// Non-color geometric cue rendered alongside each tab status dot.
    /// </summary>
    public enum TerminalBadgeCueShape
    {
        SpinningArc = 0,
        PulsingDot = 1,
        SolidCheckDot = 2,
        SolidCrossDot = 3
    }

    /// <summary>
    /// Metadata defining semantic token, shape, animation, and accessible non-color cues for a badge state.
    /// </summary>
    public sealed class TerminalBadgeDescriptor
    {
        public TerminalBadgeDescriptor(
            TerminalBadgeState state,
            TerminalSemanticPaletteSlot semanticSlot,
            TerminalBadgeCueShape shape,
            string shortTag,
            string accessibleLabel,
            bool isAnimated,
            string kitGlyphId)
        {
            State = state;
            SemanticSlot = semanticSlot;
            Shape = shape;
            ShortTag = shortTag ?? throw new ArgumentNullException(nameof(shortTag));
            AccessibleLabel = accessibleLabel ?? throw new ArgumentNullException(nameof(accessibleLabel));
            IsAnimated = isAnimated;
            KitGlyphId = kitGlyphId ?? throw new ArgumentNullException(nameof(kitGlyphId));
        }

        public TerminalBadgeState State { get; }
        public TerminalSemanticPaletteSlot SemanticSlot { get; }
        public TerminalBadgeCueShape Shape { get; }
        public string ShortTag { get; }
        public string AccessibleLabel { get; }
        public bool IsAnimated { get; }
        public string KitGlyphId { get; }
    }

    /// <summary>
    /// Canonical catalog mapping each <see cref="TerminalBadgeState"/> onto a
    /// <c>Sza.UiKit</c> semantic slot and accessible non-color label.
    /// </summary>
    public static class TerminalBadgeCatalog
    {
        private static readonly TerminalBadgeDescriptor WorkingDescriptor = new TerminalBadgeDescriptor(
            TerminalBadgeState.Working,
            TerminalSemanticPaletteSlot.Accent,
            TerminalBadgeCueShape.SpinningArc,
            "RUN",
            "Working",
            isAnimated: true,
            "status.info");

        private static readonly TerminalBadgeDescriptor WaitingDescriptor = new TerminalBadgeDescriptor(
            TerminalBadgeState.WaitingForInput,
            TerminalSemanticPaletteSlot.Warning,
            TerminalBadgeCueShape.PulsingDot,
            "INPUT",
            "Waiting for input",
            isAnimated: true,
            "status.warning");

        private static readonly TerminalBadgeDescriptor FinishedDescriptor = new TerminalBadgeDescriptor(
            TerminalBadgeState.Finished,
            TerminalSemanticPaletteSlot.Success,
            TerminalBadgeCueShape.SolidCheckDot,
            "OK",
            "Finished",
            isAnimated: false,
            "status.ok");

        private static readonly TerminalBadgeDescriptor FailedDescriptor = new TerminalBadgeDescriptor(
            TerminalBadgeState.Failed,
            TerminalSemanticPaletteSlot.Danger,
            TerminalBadgeCueShape.SolidCrossDot,
            "FAIL",
            "Failed",
            isAnimated: false,
            "status.error");

        public static TerminalBadgeDescriptor GetDescriptor(TerminalBadgeState state)
        {
            return state switch
            {
                TerminalBadgeState.Working => WorkingDescriptor,
                TerminalBadgeState.WaitingForInput => WaitingDescriptor,
                TerminalBadgeState.Finished => FinishedDescriptor,
                TerminalBadgeState.Failed => FailedDescriptor,
                _ => WorkingDescriptor
            };
        }

        public static string BuildNonColorBadgeCue(TerminalBadgeState state)
        {
            TerminalBadgeDescriptor desc = GetDescriptor(state);
            return $"[{desc.ShortTag}] {desc.AccessibleLabel}";
        }

        public static string BuildAccessibleTabName(string title, TerminalBadgeState state, bool isFloating = false)
        {
            TerminalBadgeDescriptor desc = GetDescriptor(state);
            string safeTitle = string.IsNullOrWhiteSpace(title) ? "Terminal" : title.Trim();
            return isFloating
                ? $"{safeTitle} - {desc.AccessibleLabel} ({desc.ShortTag}), floating window"
                : $"{safeTitle} - {desc.AccessibleLabel} ({desc.ShortTag})";
        }
    }

    /// <summary>
    /// Immutable snapshot of a session's detected badge state and transition context.
    /// </summary>
    public sealed class SessionDetectedState
    {
        public SessionDetectedState(
            string sessionId,
            TerminalBadgeState badgeState,
            TerminalSessionState lifecycleState,
            int? exitCode,
            string reason,
            string? promptSnippet,
            DateTimeOffset? lastOutputUtc,
            DateTimeOffset? lastInputUtc,
            DateTimeOffset transitionedAtUtc,
            long transitionSequence)
            : this(
                sessionId,
                badgeState,
                lifecycleState,
                exitCode,
                reason,
                promptSnippet,
                lastOutputUtc,
                lastInputUtc,
                transitionedAtUtc,
                transitionSequence,
                isAuthoritative: false)
        {
        }

        public SessionDetectedState(
            string sessionId,
            TerminalBadgeState badgeState,
            TerminalSessionState lifecycleState,
            int? exitCode,
            string reason,
            string? promptSnippet,
            DateTimeOffset? lastOutputUtc,
            DateTimeOffset? lastInputUtc,
            DateTimeOffset transitionedAtUtc,
            long transitionSequence,
            bool isAuthoritative)
        {
            SessionId = sessionId;
            BadgeState = badgeState;
            LifecycleState = lifecycleState;
            ExitCode = exitCode;
            Reason = reason ?? string.Empty;
            PromptSnippet = promptSnippet;
            LastOutputUtc = lastOutputUtc;
            LastInputUtc = lastInputUtc;
            TransitionedAtUtc = transitionedAtUtc;
            TransitionSequence = transitionSequence;
            IsAuthoritative = isAuthoritative;
            Badge = TerminalBadgeCatalog.GetDescriptor(badgeState);
        }

        public string SessionId { get; }
        public TerminalBadgeState BadgeState { get; }
        public TerminalSessionState LifecycleState { get; }
        public int? ExitCode { get; }
        public string Reason { get; }
        public string? PromptSnippet { get; }
        public DateTimeOffset? LastOutputUtc { get; }
        public DateTimeOffset? LastInputUtc { get; }
        public DateTimeOffset TransitionedAtUtc { get; }
        public long TransitionSequence { get; }
        public bool IsAuthoritative { get; }
        public TerminalBadgeDescriptor Badge { get; }
    }

    public sealed class SessionBadgeStateChangedEventArgs : EventArgs
    {
        public SessionBadgeStateChangedEventArgs(
            string sessionId,
            TerminalBadgeState previousState,
            TerminalBadgeState currentState,
            SessionDetectedState snapshot)
        {
            SessionId = sessionId;
            PreviousState = previousState;
            CurrentState = currentState;
            Snapshot = snapshot;
        }

        public string SessionId { get; }
        public TerminalBadgeState PreviousState { get; }
        public TerminalBadgeState CurrentState { get; }
        public SessionDetectedState Snapshot { get; }
    }

    /// <summary>
    /// Tunable thresholds for waiting-for-input prompt detection.
    /// </summary>
    public sealed class SessionStateDetectorOptions
    {
        public TimeSpan PromptQuiescenceThreshold { get; set; } = TimeSpan.FromMilliseconds(1200);
        public int MaxTailBufferChars { get; set; } = 2048;
    }

    /// <summary>
    /// Deterministic pure-.NET animation phase math for spinning and pulsing tab badges.
    /// </summary>
    public static class SessionBadgeAnimationMath
    {
        public static double ComputeSpinnerAngleDegrees(double elapsedSeconds, double rotationsPerSecond = 1.0)
        {
            if (double.IsNaN(elapsedSeconds) || double.IsInfinity(elapsedSeconds) || elapsedSeconds < 0.0)
            {
                return 0.0;
            }
            double rps = rotationsPerSecond <= 0.0 || double.IsNaN(rotationsPerSecond) ? 1.0 : rotationsPerSecond;
            double angle = (elapsedSeconds * rps * 360.0) % 360.0;
            return angle < 0.0 ? angle + 360.0 : angle;
        }

        public static double ComputePulseOpacity(
            double elapsedSeconds,
            double cyclesPerSecond = 0.8,
            double minOpacity = 0.35,
            double maxOpacity = 1.0)
        {
            double lo = Math.Clamp(minOpacity, 0.0, 1.0);
            double hi = Math.Clamp(maxOpacity, lo, 1.0);
            if (double.IsNaN(elapsedSeconds) || double.IsInfinity(elapsedSeconds) || elapsedSeconds < 0.0)
            {
                return hi;
            }
            double cps = cyclesPerSecond <= 0.0 || double.IsNaN(cyclesPerSecond) ? 0.8 : cyclesPerSecond;
            double wave = 0.5 + (0.5 * Math.Sin(elapsedSeconds * cps * 2.0 * Math.PI));
            return lo + ((hi - lo) * wave);
        }

        public static double ComputePulseRadiusScale(double elapsedSeconds, double cyclesPerSecond = 0.8)
        {
            if (double.IsNaN(elapsedSeconds) || double.IsInfinity(elapsedSeconds) || elapsedSeconds < 0.0)
            {
                return 1.0;
            }
            double cps = cyclesPerSecond <= 0.0 || double.IsNaN(cyclesPerSecond) ? 0.8 : cyclesPerSecond;
            double wave = 0.5 + (0.5 * Math.Sin(elapsedSeconds * cps * 2.0 * Math.PI));
            return 0.85 + (0.30 * wave);
        }
    }

    /// <summary>
    /// Thread-safe live terminal session state detector implementing <see cref="ITerminalSessionMirror"/>.
    /// Classifies sessions into <see cref="TerminalBadgeState.Working"/>,
    /// <see cref="TerminalBadgeState.WaitingForInput"/>, <see cref="TerminalBadgeState.Finished"/>,
    /// or <see cref="TerminalBadgeState.Failed"/> from lifecycle transitions, output prompt heuristics,
    /// and input activity.
    /// </summary>
    public sealed class SessionStateDetector : ITerminalSessionMirror, IDisposable
    {
        private static readonly Regex OscRegex = new Regex(
            @"\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)",
            RegexOptions.Compiled);

        private static readonly Regex CsiRegex = new Regex(
            @"\x1B\[[0-?]*[ -/]*[@-~]",
            RegexOptions.Compiled);

        private static readonly Regex EscRegex = new Regex(
            @"\x1B[@-Z\\-_]",
            RegexOptions.Compiled);

        private static readonly Regex ImmediatePromptRegex = new Regex(
            @"(\[\s*y\s*/\s*n\s*\]|\(\s*y\s*/\s*n\s*\)|\(\s*yes\s*/\s*no\s*\)|\[\s*yes\s*/\s*no\s*\]|do you want to|would you like to|proceed\?|continue\?|press enter|press any key|enter your choice|select an option|choose an option|waiting for input|waiting for user|awaiting confirmation|input required|password:|passphrase:|your answer:|reply:|ответ:|відповідь:|подтвердить|продолжить|выбрать|підтвердити|продовжити|вибрати)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex MenuSelectorRegex = new Regex(
            @"^\s*[❯›]\s+\S",
            RegexOptions.Compiled);

        private static readonly Regex QuiescentPromptRegex = new Regex(
            @"(?:^|\s)(?:PS\s+[^>]+>|>>>|[❯›>#$])\s*$",
            RegexOptions.Compiled);

        private static readonly Regex TrailingQuestionLineRegex = new Regex(
            @"[A-Za-zА-Яа-яІіЇїЄєҐґЁё].*\?\s*$",
            RegexOptions.Compiled);

        private static readonly Regex TrailingColonPromptRegex = new Regex(
            @"[A-Za-zА-Яа-яІіЇїЄєҐґЁё][^\n]{0,100}:\s*$",
            RegexOptions.Compiled);

        private sealed class SessionEntry
        {
            public readonly string SessionId;
            public readonly StringBuilder Tail = new StringBuilder();
            public TerminalBadgeState BadgeState = TerminalBadgeState.Working;
            public TerminalSessionState LifecycleState = TerminalSessionState.Running;
            public int? ExitCode;
            public string Reason = "active";
            public string? PromptSnippet;
            public DateTimeOffset? LastOutputUtc;
            public DateTimeOffset? LastInputUtc;
            public DateTimeOffset TransitionedAtUtc;
            public long TransitionSequence;
            public string? PendingQuiescentReason;
            public string? PendingQuiescentSnippet;
            public bool IsAuthoritative;

            public SessionEntry(string sessionId, DateTimeOffset nowUtc)
            {
                SessionId = sessionId;
                TransitionedAtUtc = nowUtc;
            }

            public SessionDetectedState ToSnapshot()
            {
                return new SessionDetectedState(
                    SessionId,
                    BadgeState,
                    LifecycleState,
                    ExitCode,
                    Reason,
                    PromptSnippet,
                    LastOutputUtc,
                    LastInputUtc,
                    TransitionedAtUtc,
                    TransitionSequence,
                    IsAuthoritative);
            }
        }

        private readonly object _syncRoot = new object();
        private readonly SessionStateDetectorOptions _options;
        private readonly Func<DateTimeOffset> _clock;
        private readonly Dictionary<string, SessionEntry> _entries = new Dictionary<string, SessionEntry>(StringComparer.Ordinal);
        private readonly Dictionary<string, IDisposable> _sessionSubscriptions = new Dictionary<string, IDisposable>(StringComparer.Ordinal);
        private IDisposable? _managerSubscription;
        private bool _disposed;

        public SessionStateDetector(
            SessionStateDetectorOptions? options = null,
            Func<DateTimeOffset>? clock = null)
        {
            _options = options ?? new SessionStateDetectorOptions();
            if (_options.MaxTailBufferChars < 64)
            {
                _options.MaxTailBufferChars = 64;
            }
            if (_options.PromptQuiescenceThreshold < TimeSpan.Zero)
            {
                _options.PromptQuiescenceThreshold = TimeSpan.Zero;
            }
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public SessionStateDetectorOptions Options => _options;

        public event EventHandler<SessionBadgeStateChangedEventArgs>? StateChanged;

        public IDisposable AttachManager(TerminalSessionManager manager)
        {
            if (manager == null)
            {
                throw new ArgumentNullException(nameof(manager));
            }

            IDisposable? oldSub;
            IDisposable newSub = manager.SubscribeAllMirrors(this);
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    newSub.Dispose();
                    throw new ObjectDisposedException(nameof(SessionStateDetector));
                }
                oldSub = _managerSubscription;
                _managerSubscription = newSub;
            }

            oldSub?.Dispose();
            return newSub;
        }

        public IDisposable AttachSession(TerminalSession session)
        {
            if (session == null)
            {
                throw new ArgumentNullException(nameof(session));
            }

            IDisposable? oldSub;
            IDisposable newSub = session.SubscribeMirror(this);
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    newSub.Dispose();
                    throw new ObjectDisposedException(nameof(SessionStateDetector));
                }
                _sessionSubscriptions.TryGetValue(session.SessionId, out oldSub);
                _sessionSubscriptions[session.SessionId] = newSub;
            }

            oldSub?.Dispose();
            return newSub;
        }

        public void RemoveSession(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            IDisposable? sub;
            lock (_syncRoot)
            {
                string key = sessionId.Trim();
                _entries.Remove(key);
                if (_sessionSubscriptions.TryGetValue(key, out sub))
                {
                    _sessionSubscriptions.Remove(key);
                }
            }

            sub?.Dispose();
        }

        public static string StripAnsi(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }

            string cleaned = OscRegex.Replace(text, string.Empty);
            cleaned = CsiRegex.Replace(cleaned, string.Empty);
            cleaned = EscRegex.Replace(cleaned, string.Empty);

            var sb = new StringBuilder(cleaned.Length);
            for (int i = 0; i < cleaned.Length; i++)
            {
                char ch = cleaned[i];
                if (ch == '\r')
                {
                    if (i + 1 < cleaned.Length && cleaned[i + 1] == '\n')
                    {
                        continue;
                    }
                    sb.Append('\n');
                    continue;
                }
                if (ch == '\n' || ch == '\t' || !char.IsControl(ch))
                {
                    sb.Append(ch);
                }
            }

            return sb.ToString();
        }

        public static bool TryMatchWaitingPrompt(
            string plainTail,
            out string reason,
            out string snippet,
            out bool immediate)
        {
            reason = string.Empty;
            snippet = string.Empty;
            immediate = false;

            if (string.IsNullOrWhiteSpace(plainTail))
            {
                return false;
            }

            string[] lines = plainTail.Split('\n');
            var nonEmpty = new List<string>();
            for (int i = 0; i < lines.Length; i++)
            {
                string raw = lines[i];
                if (!string.IsNullOrWhiteSpace(raw))
                {
                    nonEmpty.Add(raw);
                }
            }

            if (nonEmpty.Count == 0)
            {
                return false;
            }

            int startIdx = Math.Max(0, nonEmpty.Count - 4);
            for (int i = nonEmpty.Count - 1; i >= startIdx; i--)
            {
                string line = nonEmpty[i];
                Match m = ImmediatePromptRegex.Match(line);
                if (m.Success)
                {
                    reason = "prompt-pattern";
                    snippet = TrimSnippet(line);
                    immediate = true;
                    return true;
                }
                if (MenuSelectorRegex.IsMatch(line))
                {
                    reason = "interactive-menu";
                    snippet = TrimSnippet(line);
                    immediate = true;
                    return true;
                }
            }

            string lastNonEmpty = nonEmpty[nonEmpty.Count - 1];
            if (lastNonEmpty.Length <= 160 && TrailingQuestionLineRegex.IsMatch(lastNonEmpty) && !lastNonEmpty.Contains("://", StringComparison.Ordinal))
            {
                reason = "question-prompt";
                snippet = TrimSnippet(lastNonEmpty);
                immediate = true;
                return true;
            }

            string rawLastLine = lines[lines.Length - 1];
            if (!string.IsNullOrWhiteSpace(rawLastLine) && rawLastLine.Length <= 160)
            {
                if (QuiescentPromptRegex.IsMatch(rawLastLine))
                {
                    reason = "prompt-quiescent";
                    snippet = TrimSnippet(rawLastLine);
                    immediate = false;
                    return true;
                }

                if (TrailingColonPromptRegex.IsMatch(rawLastLine) && !rawLastLine.Contains("://", StringComparison.Ordinal))
                {
                    reason = "colon-prompt-quiescent";
                    snippet = TrimSnippet(rawLastLine);
                    immediate = false;
                    return true;
                }
            }

            return false;
        }

        /// <summary>
        /// Applies an authoritative badge and lifecycle state reported by an external session host
        /// (such as FileDO). Marks the session authoritative so output/input prompt heuristics and
        /// quiescence checks never override it.
        /// </summary>
        public void ApplyAuthoritativeState(
            string sessionId,
            TerminalBadgeState badgeState,
            TerminalSessionState lifecycleState,
            int? exitCode = null,
            string? reason = null,
            string? promptSnippet = null,
            DateTimeOffset? utcNow = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            DateTimeOffset now = utcNow ?? _clock();
            SessionBadgeStateChangedEventArgs? changed = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                SessionEntry entry = GetOrCreateEntryLocked(sessionId, now);
                entry.IsAuthoritative = true;
                entry.LifecycleState = lifecycleState;
                if (exitCode.HasValue)
                {
                    entry.ExitCode = exitCode;
                }
                else if (!IsTerminalLifecycle(lifecycleState))
                {
                    entry.ExitCode = null;
                }

                entry.PendingQuiescentReason = null;
                entry.PendingQuiescentSnippet = null;
                entry.Tail.Clear();

                string effectiveReason = string.IsNullOrWhiteSpace(reason)
                    ? $"host-{badgeState.ToString().ToLowerInvariant()}"
                    : reason.Trim();
                string? effectiveSnippet = badgeState == TerminalBadgeState.WaitingForInput && !string.IsNullOrWhiteSpace(promptSnippet)
                    ? TrimSnippet(promptSnippet)
                    : null;

                changed = SetBadgeStateLocked(entry, badgeState, effectiveReason, effectiveSnippet, now);
            }

            RaiseStateChanged(changed);
        }

        public void ObserveOutput(string sessionId, string text, DateTimeOffset? utcNow = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId) || string.IsNullOrEmpty(text))
            {
                return;
            }

            string plain = StripAnsi(text);
            if (plain.Length == 0)
            {
                return;
            }

            DateTimeOffset now = utcNow ?? _clock();
            SessionBadgeStateChangedEventArgs? changed = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                SessionEntry entry = GetOrCreateEntryLocked(sessionId, now);
                if (IsTerminalLifecycle(entry.LifecycleState))
                {
                    return;
                }

                entry.LastOutputUtc = now;
                if (entry.IsAuthoritative)
                {
                    return;
                }

                if (entry.BadgeState == TerminalBadgeState.WaitingForInput)
                {
                    if (TryMatchWaitingPrompt(plain, out string newReason, out string newSnippet, out bool newImmediate) && newImmediate)
                    {
                        entry.Tail.Append(plain);
                        TrimTailLocked(entry.Tail);
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                        changed = SetBadgeStateLocked(entry, TerminalBadgeState.WaitingForInput, newReason, newSnippet, now);
                    }
                    else if (!string.IsNullOrWhiteSpace(plain))
                    {
                        // Non-prompt output resumed after a pause: drop the stale prompt from the tail buffer.
                        entry.Tail.Clear();
                        entry.Tail.Append(plain);
                        TrimTailLocked(entry.Tail);
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                        changed = SetBadgeStateLocked(entry, TerminalBadgeState.Working, "output-resumed", null, now);
                    }
                }
                else
                {
                    entry.Tail.Append(plain);
                    TrimTailLocked(entry.Tail);

                    string tailText = entry.Tail.ToString();
                    if (TryMatchWaitingPrompt(tailText, out string reason, out string snippet, out bool immediate))
                    {
                        if (immediate)
                        {
                            entry.PendingQuiescentReason = null;
                            entry.PendingQuiescentSnippet = null;
                            changed = SetBadgeStateLocked(entry, TerminalBadgeState.WaitingForInput, reason, snippet, now);
                        }
                        else
                        {
                            entry.PendingQuiescentReason = reason;
                            entry.PendingQuiescentSnippet = snippet;
                        }
                    }
                    else
                    {
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                    }
                }
            }

            RaiseStateChanged(changed);
        }

        public void ObserveInput(string sessionId, DateTimeOffset? utcNow = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            DateTimeOffset now = utcNow ?? _clock();
            SessionBadgeStateChangedEventArgs? changed = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                SessionEntry entry = GetOrCreateEntryLocked(sessionId, now);
                entry.LastInputUtc = now;
                entry.Tail.Clear();
                entry.PendingQuiescentReason = null;
                entry.PendingQuiescentSnippet = null;

                if (entry.IsAuthoritative)
                {
                    return;
                }

                if (!IsTerminalLifecycle(entry.LifecycleState) && entry.BadgeState == TerminalBadgeState.WaitingForInput)
                {
                    changed = SetBadgeStateLocked(entry, TerminalBadgeState.Working, "input-received", null, now);
                }
            }

            RaiseStateChanged(changed);
        }

        public void ObserveLifecycleState(
            string sessionId,
            TerminalSessionState lifecycleState,
            int? exitCode = null,
            DateTimeOffset? utcNow = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            DateTimeOffset now = utcNow ?? _clock();
            SessionBadgeStateChangedEventArgs? changed = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                SessionEntry entry = GetOrCreateEntryLocked(sessionId, now);
                if (entry.IsAuthoritative)
                {
                    if (!IsTerminalLifecycle(lifecycleState))
                    {
                        entry.LifecycleState = lifecycleState;
                        if (exitCode.HasValue)
                        {
                            entry.ExitCode = exitCode;
                        }
                        return;
                    }

                    // Preserve an authoritative Failed state from being downgraded to Exited(0).
                    if (entry.LifecycleState == TerminalSessionState.Failed && lifecycleState == TerminalSessionState.Exited)
                    {
                        if (exitCode.HasValue)
                        {
                            entry.ExitCode = exitCode;
                        }
                        return;
                    }
                }

                entry.LifecycleState = lifecycleState;
                if (exitCode.HasValue)
                {
                    entry.ExitCode = exitCode;
                }

                TerminalBadgeState target;
                string reason;
                switch (lifecycleState)
                {
                    case TerminalSessionState.Exited:
                        if (!entry.ExitCode.HasValue || entry.ExitCode.Value == 0)
                        {
                            target = TerminalBadgeState.Finished;
                            reason = "exited-ok";
                        }
                        else
                        {
                            target = TerminalBadgeState.Failed;
                            reason = $"exited-{entry.ExitCode.Value}";
                        }
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                        entry.Tail.Clear();
                        break;

                    case TerminalSessionState.Failed:
                        target = TerminalBadgeState.Failed;
                        reason = "session-failed";
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                        entry.Tail.Clear();
                        break;

                    case TerminalSessionState.Terminated:
                        target = TerminalBadgeState.Failed;
                        reason = "session-terminated";
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;
                        entry.Tail.Clear();
                        break;

                    default:
                        target = TerminalBadgeState.Working;
                        reason = lifecycleState.ToString().ToLowerInvariant();
                        break;
                }

                changed = SetBadgeStateLocked(entry, target, reason, target == TerminalBadgeState.WaitingForInput ? entry.PromptSnippet : null, now);
            }

            RaiseStateChanged(changed);
        }

        public int EvaluateQuiescence(DateTimeOffset? utcNow = null)
        {
            DateTimeOffset now = utcNow ?? _clock();
            List<SessionBadgeStateChangedEventArgs>? notifications = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return 0;
                }

                foreach (SessionEntry entry in _entries.Values)
                {
                    if (entry.IsAuthoritative
                        || IsTerminalLifecycle(entry.LifecycleState)
                        || entry.BadgeState != TerminalBadgeState.Working
                        || string.IsNullOrEmpty(entry.PendingQuiescentReason)
                        || !entry.LastOutputUtc.HasValue)
                    {
                        continue;
                    }

                    if ((now - entry.LastOutputUtc.Value) >= _options.PromptQuiescenceThreshold)
                    {
                        string reason = entry.PendingQuiescentReason;
                        string? snippet = entry.PendingQuiescentSnippet;
                        entry.PendingQuiescentReason = null;
                        entry.PendingQuiescentSnippet = null;

                        SessionBadgeStateChangedEventArgs? ev = SetBadgeStateLocked(
                            entry,
                            TerminalBadgeState.WaitingForInput,
                            reason,
                            snippet,
                            now);
                        if (ev != null)
                        {
                            notifications ??= new List<SessionBadgeStateChangedEventArgs>();
                            notifications.Add(ev);
                        }
                    }
                }
            }

            if (notifications == null)
            {
                return 0;
            }

            for (int i = 0; i < notifications.Count; i++)
            {
                RaiseStateChanged(notifications[i]);
            }
            return notifications.Count;
        }

        public bool TryGetState(string sessionId, out SessionDetectedState? state)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                state = null;
                return false;
            }

            lock (_syncRoot)
            {
                if (_entries.TryGetValue(sessionId.Trim(), out SessionEntry? entry))
                {
                    state = entry.ToSnapshot();
                    return true;
                }
                state = null;
                return false;
            }
        }

        public SessionDetectedState GetState(string sessionId)
        {
            if (TryGetState(sessionId, out SessionDetectedState? state) && state != null)
            {
                return state;
            }
            return new SessionDetectedState(
                sessionId,
                TerminalBadgeState.Working,
                TerminalSessionState.Created,
                exitCode: null,
                reason: "unknown",
                promptSnippet: null,
                lastOutputUtc: null,
                lastInputUtc: null,
                transitionedAtUtc: _clock(),
                transitionSequence: 0);
        }

        public IReadOnlyList<SessionDetectedState> GetAllStates()
        {
            lock (_syncRoot)
            {
                var list = new List<SessionDetectedState>(_entries.Count);
                foreach (SessionEntry entry in _entries.Values)
                {
                    list.Add(entry.ToSnapshot());
                }
                return list;
            }
        }

        public void OnSnapshot(TerminalSessionSnapshot snapshot)
        {
            if (snapshot == null)
            {
                return;
            }

            string id = snapshot.Metadata.SessionId;
            if (snapshot.Metadata.IsHostBacked)
            {
                // Mark authoritative before replaying scrollback chunks so historical prompts do not raise false alerts.
                lock (_syncRoot)
                {
                    if (!_disposed)
                    {
                        SessionEntry entry = GetOrCreateEntryLocked(id, snapshot.SnapshotAtUtc);
                        entry.IsAuthoritative = true;
                    }
                }
            }

            ObserveLifecycleState(id, snapshot.State, snapshot.ExitCode, snapshot.SnapshotAtUtc);
            IReadOnlyList<TerminalMirrorChunk> recent = snapshot.RecentChunks;
            for (int i = 0; i < recent.Count; i++)
            {
                TerminalMirrorChunk chunk = recent[i];
                if (!string.IsNullOrEmpty(chunk.Text))
                {
                    ObserveOutput(id, chunk.Text, chunk.TimestampUtc);
                }
            }
        }

        public void OnOutputChunk(TerminalMirrorChunk chunk)
        {
            if (chunk == null || string.IsNullOrEmpty(chunk.Text))
            {
                return;
            }
            ObserveOutput(chunk.SessionId, chunk.Text, chunk.TimestampUtc);
        }

        public void OnResized(TerminalMirrorResizeEvent resizeEvent)
        {
            // Resize does not alter badge state.
        }

        public void OnInput(TerminalMirrorInputEvent inputEvent)
        {
            if (inputEvent == null)
            {
                return;
            }
            ObserveInput(inputEvent.SessionId, inputEvent.TimestampUtc);
        }

        public void OnStateChanged(TerminalMirrorStateEvent stateEvent)
        {
            if (stateEvent == null)
            {
                return;
            }
            ObserveLifecycleState(
                stateEvent.SessionId,
                stateEvent.CurrentState,
                stateEvent.ExitCode,
                stateEvent.TimestampUtc);
        }

        public void Dispose()
        {
            IDisposable? mgrSub;
            List<IDisposable> sessSubs;
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
                mgrSub = _managerSubscription;
                _managerSubscription = null;
                sessSubs = new List<IDisposable>(_sessionSubscriptions.Values);
                _sessionSubscriptions.Clear();
                _entries.Clear();
            }

            mgrSub?.Dispose();
            for (int i = 0; i < sessSubs.Count; i++)
            {
                sessSubs[i].Dispose();
            }
        }

        private SessionEntry GetOrCreateEntryLocked(string sessionId, DateTimeOffset nowUtc)
        {
            string key = sessionId.Trim();
            if (!_entries.TryGetValue(key, out SessionEntry? entry))
            {
                entry = new SessionEntry(key, nowUtc);
                _entries[key] = entry;
            }
            return entry;
        }

        private static SessionBadgeStateChangedEventArgs? SetBadgeStateLocked(
            SessionEntry entry,
            TerminalBadgeState nextState,
            string reason,
            string? promptSnippet,
            DateTimeOffset nowUtc)
        {
            TerminalBadgeState previous = entry.BadgeState;
            bool changed = previous != nextState;
            entry.Reason = reason;
            entry.PromptSnippet = promptSnippet;

            if (!changed)
            {
                return null;
            }

            entry.BadgeState = nextState;
            entry.TransitionedAtUtc = nowUtc;
            entry.TransitionSequence++;
            return new SessionBadgeStateChangedEventArgs(entry.SessionId, previous, nextState, entry.ToSnapshot());
        }

        private void RaiseStateChanged(SessionBadgeStateChangedEventArgs? args)
        {
            if (args != null)
            {
                StateChanged?.Invoke(this, args);
            }
        }

        private void TrimTailLocked(StringBuilder tail)
        {
            if (tail.Length > _options.MaxTailBufferChars)
            {
                tail.Remove(0, tail.Length - _options.MaxTailBufferChars);
            }
        }

        private static bool IsTerminalLifecycle(TerminalSessionState state)
        {
            return state == TerminalSessionState.Exited
                || state == TerminalSessionState.Failed
                || state == TerminalSessionState.Terminated;
        }

        private static string TrimSnippet(string line)
        {
            string trimmed = line.Trim();
            if (trimmed.Length <= 120)
            {
                return trimmed;
            }
            return trimmed.Substring(0, 118) + "..";
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// WPF vector renderer drawing crisp <see cref="TerminalBadgeState"/> indicator dots and
    /// non-color shapes strictly from frozen <see cref="TerminalThemePalette"/> semantic brushes.
    /// </summary>
    public static class SessionBadgeRenderer
    {
        public const double BadgeSlotWidth = 14.0;

        public static double DrawBadge(
            DrawingContext dc,
            TerminalThemePalette palette,
            TerminalBadgeState state,
            double x,
            double centerY,
            double elapsedSeconds,
            double pixelsPerDip)
        {
            if (dc == null || palette == null)
            {
                return 0.0;
            }

            TerminalBadgeDescriptor desc = TerminalBadgeCatalog.GetDescriptor(state);
            Brush brush = palette.GetSlotBrush(desc.SemanticSlot, isBackground: false);
            double cx = TerminalMetricsSnapshot.SnapToDevicePixels(x + 5.0, pixelsPerDip);
            double cy = TerminalMetricsSnapshot.SnapToDevicePixels(centerY, pixelsPerDip);
            const double radius = 4.2;

            switch (desc.Shape)
            {
                case TerminalBadgeCueShape.SpinningArc:
                {
                    double angleDeg = SessionBadgeAnimationMath.ComputeSpinnerAngleDegrees(elapsedSeconds);
                    double startRad = angleDeg * Math.PI / 180.0;
                    double endRad = (angleDeg + 240.0) * Math.PI / 180.0;
                    var pStart = new Point(cx + (Math.Cos(startRad) * radius), cy + (Math.Sin(startRad) * radius));
                    var pEnd = new Point(cx + (Math.Cos(endRad) * radius), cy + (Math.Sin(endRad) * radius));

                    var arcGeo = new StreamGeometry();
                    using (StreamGeometryContext ctx = arcGeo.Open())
                    {
                        ctx.BeginFigure(pStart, isFilled: false, isClosed: false);
                        ctx.ArcTo(pEnd, new Size(radius, radius), 0.0, isLargeArc: true, SweepDirection.Clockwise, isStroked: true, isSmoothJoin: false);
                    }
                    arcGeo.Freeze();

                    var pen = new Pen(brush, palette.IsHighContrast ? 2.0 : 1.7)
                    {
                        StartLineCap = PenLineCap.Round,
                        EndLineCap = PenLineCap.Round
                    };
                    pen.Freeze();
                    dc.DrawGeometry(null, pen, arcGeo);
                    break;
                }

                case TerminalBadgeCueShape.PulsingDot:
                {
                    double opacity = SessionBadgeAnimationMath.ComputePulseOpacity(elapsedSeconds);
                    double scale = SessionBadgeAnimationMath.ComputePulseRadiusScale(elapsedSeconds);
                    dc.PushOpacity(opacity);
                    dc.DrawEllipse(brush, null, new Point(cx, cy), radius * 0.72 * scale, radius * 0.72 * scale);
                    dc.Pop();

                    var ringPen = new Pen(brush, palette.IsHighContrast ? 1.5 : 1.0);
                    ringPen.Freeze();
                    dc.DrawEllipse(null, ringPen, new Point(cx, cy), radius * scale, radius * scale);
                    break;
                }

                case TerminalBadgeCueShape.SolidCheckDot:
                {
                    dc.DrawEllipse(brush, null, new Point(cx, cy), radius, radius);
                    if (palette.IsHighContrast)
                    {
                        var outlinePen = new Pen(palette.GetChromeBrush(TerminalChromeToken.Foreground), 1.0);
                        outlinePen.Freeze();
                        dc.DrawEllipse(null, outlinePen, new Point(cx, cy), radius + 1.0, radius + 1.0);
                    }
                    break;
                }

                case TerminalBadgeCueShape.SolidCrossDot:
                {
                    if (palette.IsHighContrast)
                    {
                        var diamond = new StreamGeometry();
                        double d = radius + 0.8;
                        using (StreamGeometryContext ctx = diamond.Open())
                        {
                            ctx.BeginFigure(new Point(cx, cy - d), isFilled: true, isClosed: true);
                            ctx.LineTo(new Point(cx + d, cy), isStroked: true, isSmoothJoin: false);
                            ctx.LineTo(new Point(cx, cy + d), isStroked: true, isSmoothJoin: false);
                            ctx.LineTo(new Point(cx - d, cy), isStroked: true, isSmoothJoin: false);
                        }
                        diamond.Freeze();
                        dc.DrawGeometry(brush, null, diamond);
                    }
                    else
                    {
                        dc.DrawEllipse(brush, null, new Point(cx, cy), radius, radius);
                    }
                    break;
                }
            }

            return BadgeSlotWidth;
        }
    }
#endif
}
