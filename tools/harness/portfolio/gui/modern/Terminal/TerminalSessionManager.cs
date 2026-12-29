#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Thread-safe, UI-independent registry of active and detached ConPTY terminal sessions.
    /// Supports project/type grouping, live resize, graceful/forced shutdown, and in-process mirroring
    /// with zero listening network ports.
    /// </summary>
    public sealed class TerminalSessionManager : IDisposable
    {
        private readonly object _syncRoot = new object();
        private readonly Func<IConPtyHost> _hostFactory;
        private readonly Dictionary<string, TerminalSession> _sessions = new Dictionary<string, TerminalSession>(StringComparer.Ordinal);
        private readonly List<GlobalMirrorSubscription> _globalMirrors = new List<GlobalMirrorSubscription>();
        private bool _disposed;

        public TerminalSessionManager(Func<IConPtyHost>? hostFactory = null)
        {
            _hostFactory = hostFactory ?? (static () => new ConPtyProcess());
        }

        public event EventHandler<TerminalSession>? SessionAdded;
        public event EventHandler<string>? SessionRemoved;
        public event EventHandler<TerminalMirrorStateEvent>? SessionStateChanged;

        public int Count
        {
            get { lock (_syncRoot) { return _sessions.Count; } }
        }

        public TerminalSession CreateSession(TerminalSessionStartRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            var session = new TerminalSession(request, request.HostFactory ?? _hostFactory);
            List<GlobalMirrorSubscription> mirrorsToAttach;

            lock (_syncRoot)
            {
                ThrowIfDisposed();
                if (_sessions.ContainsKey(session.SessionId))
                {
                    session.Dispose();
                    throw new InvalidOperationException($"A session with ID '{session.SessionId}' already exists.");
                }

                _sessions[session.SessionId] = session;
                session.StateChanged += OnSessionStateChanged;
                mirrorsToAttach = _globalMirrors.Count == 0
                    ? new List<GlobalMirrorSubscription>(0)
                    : new List<GlobalMirrorSubscription>(_globalMirrors);
            }

            foreach (GlobalMirrorSubscription globalMirror in mirrorsToAttach)
            {
                globalMirror.AttachSession(session);
            }

            SessionAdded?.Invoke(this, session);
            return session;
        }

        public TerminalSession CreateAndStartSession(TerminalSessionStartRequest request)
        {
            TerminalSession session = CreateSession(request);
            session.Start();
            return session;
        }

        public bool TryGetSession(string sessionId, out TerminalSession? session)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                session = null;
                return false;
            }

            lock (_syncRoot)
            {
                return _sessions.TryGetValue(sessionId, out session);
            }
        }

        public TerminalSession GetSession(string sessionId)
        {
            if (TryGetSession(sessionId, out TerminalSession? session) && session != null)
            {
                return session;
            }

            throw new KeyNotFoundException($"Terminal session '{sessionId}' was not found.");
        }

        public IReadOnlyList<TerminalSession> GetAllSessions()
        {
            lock (_syncRoot)
            {
                return new List<TerminalSession>(_sessions.Values);
            }
        }

        public IReadOnlyList<TerminalSession> GetActiveSessions()
        {
            var active = new List<TerminalSession>();
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    if (session.IsAlive)
                    {
                        active.Add(session);
                    }
                }
            }

            return active;
        }

        public IReadOnlyList<TerminalSession> GetDetachedSessions()
        {
            var detached = new List<TerminalSession>();
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    if (session.IsDetached)
                    {
                        detached.Add(session);
                    }
                }
            }

            return detached;
        }

        public IReadOnlyList<TerminalSession> GetSessionsByProject(string projectKey)
        {
            var matches = new List<TerminalSession>();
            if (string.IsNullOrWhiteSpace(projectKey))
            {
                return matches;
            }

            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    if (string.Equals(session.Metadata.ProjectKey, projectKey, StringComparison.OrdinalIgnoreCase))
                    {
                        matches.Add(session);
                    }
                }
            }

            return matches;
        }

        public IReadOnlyList<TerminalSession> GetSessionsByType(TerminalSessionType sessionType)
        {
            var matches = new List<TerminalSession>();
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    if (session.Metadata.SessionType == sessionType)
                    {
                        matches.Add(session);
                    }
                }
            }

            return matches;
        }

        public IReadOnlyDictionary<string, IReadOnlyList<TerminalSession>> GroupByProject()
        {
            var groups = new Dictionary<string, List<TerminalSession>>(StringComparer.OrdinalIgnoreCase);
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    string key = session.Metadata.ProjectKey;
                    if (!groups.TryGetValue(key, out List<TerminalSession>? list))
                    {
                        list = new List<TerminalSession>();
                        groups[key] = list;
                    }
                    list.Add(session);
                }
            }

            var result = new Dictionary<string, IReadOnlyList<TerminalSession>>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, List<TerminalSession>> pair in groups)
            {
                result[pair.Key] = pair.Value;
            }

            return result;
        }

        public IReadOnlyDictionary<TerminalSessionType, IReadOnlyList<TerminalSession>> GroupByType()
        {
            var groups = new Dictionary<TerminalSessionType, List<TerminalSession>>();
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    TerminalSessionType type = session.Metadata.SessionType;
                    if (!groups.TryGetValue(type, out List<TerminalSession>? list))
                    {
                        list = new List<TerminalSession>();
                        groups[type] = list;
                    }
                    list.Add(session);
                }
            }

            var result = new Dictionary<TerminalSessionType, IReadOnlyList<TerminalSession>>();
            foreach (KeyValuePair<TerminalSessionType, List<TerminalSession>> pair in groups)
            {
                result[pair.Key] = pair.Value;
            }

            return result;
        }

        public IReadOnlyList<TerminalSessionSnapshot> GetAllSnapshots()
        {
            IReadOnlyList<TerminalSession> sessions = GetAllSessions();
            var snapshots = new List<TerminalSessionSnapshot>(sessions.Count);
            foreach (TerminalSession session in sessions)
            {
                snapshots.Add(session.GetSnapshot());
            }

            return snapshots;
        }

        public void AttachUi(string sessionId, string viewId)
        {
            GetSession(sessionId).AttachUi(viewId);
        }

        public void DetachUi(string sessionId, string viewId)
        {
            if (TryGetSession(sessionId, out TerminalSession? session) && session != null)
            {
                session.DetachUi(viewId);
            }
        }

        /// <summary>
        /// Detaches a closing tab or floating window from every session it displayed
        /// while leaving all sessions alive in the background.
        /// </summary>
        public void DetachAllFromView(string viewId)
        {
            if (string.IsNullOrWhiteSpace(viewId))
            {
                return;
            }

            IReadOnlyList<TerminalSession> sessions = GetAllSessions();
            foreach (TerminalSession session in sessions)
            {
                session.DetachUi(viewId);
            }
        }

        public void ResizeSession(string sessionId, int columns, int rows)
        {
            GetSession(sessionId).Resize(columns, rows);
        }

        public Task<bool> StopSessionGracefullyAsync(
            string sessionId,
            TimeSpan timeout,
            bool forceOnTimeout = false,
            CancellationToken cancellationToken = default)
        {
            return GetSession(sessionId).StopGracefullyAsync(timeout, forceOnTimeout, cancellationToken);
        }

        public void TerminateSession(string sessionId, uint exitCode = 1, string? reason = null)
        {
            GetSession(sessionId).Terminate(exitCode, reason);
        }

        public bool TryGetSessionByHostId(string hostSessionId, out TerminalSession? session)
        {
            if (string.IsNullOrWhiteSpace(hostSessionId))
            {
                session = null;
                return false;
            }

            string target = hostSessionId.Trim();
            lock (_syncRoot)
            {
                foreach (TerminalSession candidate in _sessions.Values)
                {
                    if (candidate.IsHostBacked &&
                        string.Equals(candidate.Metadata.HostSessionId, target, StringComparison.Ordinal))
                    {
                        session = candidate;
                        return true;
                    }
                }
            }

            session = null;
            return false;
        }

        public IReadOnlyList<TerminalSession> GetHostBackedSessions()
        {
            var hostBacked = new List<TerminalSession>();
            lock (_syncRoot)
            {
                foreach (TerminalSession session in _sessions.Values)
                {
                    if (session.IsHostBacked)
                    {
                        hostBacked.Add(session);
                    }
                }
            }

            return hostBacked;
        }

        public bool RemoveSession(string sessionId, bool terminateIfRunning = false)
        {
            TerminalSession? session;
            lock (_syncRoot)
            {
                if (!_sessions.TryGetValue(sessionId, out session))
                {
                    return false;
                }

                if (session.IsAlive && !terminateIfRunning)
                {
                    throw new InvalidOperationException(
                        $"Session '{sessionId}' is still running. Stop it or pass terminateIfRunning: true.");
                }

                _sessions.Remove(sessionId);
                session.StateChanged -= OnSessionStateChanged;
            }

            if (terminateIfRunning && session.IsAlive)
            {
                session.Terminate(1, "removed");
            }

            session.Dispose();
            SessionRemoved?.Invoke(this, sessionId);
            return true;
        }

        /// <summary>
        /// Detaches a host-backed (or already exited) session from the manager without calling stop/terminate on the host.
        /// Throws <see cref="InvalidOperationException"/> if the session is live and not host-backed.
        /// </summary>
        public bool DetachSession(string sessionId)
        {
            TerminalSession? session;
            lock (_syncRoot)
            {
                if (!_sessions.TryGetValue(sessionId, out session))
                {
                    return false;
                }

                if (session.IsAlive && !session.IsHostBacked)
                {
                    throw new InvalidOperationException(
                        $"Session '{sessionId}' is a live local session. Stop it or use RemoveSession(terminateIfRunning: true).");
                }

                _sessions.Remove(sessionId);
                session.StateChanged -= OnSessionStateChanged;
            }

            session.Dispose();
            SessionRemoved?.Invoke(this, sessionId);
            return true;
        }

        public IDisposable SubscribeMirror(string sessionId, ITerminalSessionMirror mirror)
        {
            return GetSession(sessionId).SubscribeMirror(mirror);
        }

        /// <summary>
        /// Subscribes an <see cref="ITerminalSessionMirror"/> to every existing session (emitting
        /// initial snapshots) and automatically attaches it to every session created afterwards.
        /// </summary>
        public IDisposable SubscribeAllMirrors(ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }

            var subscription = new GlobalMirrorSubscription(this, mirror);
            IReadOnlyList<TerminalSession> existingSessions;

            lock (_syncRoot)
            {
                ThrowIfDisposed();
                _globalMirrors.Add(subscription);
                existingSessions = new List<TerminalSession>(_sessions.Values);
            }

            foreach (TerminalSession session in existingSessions)
            {
                subscription.AttachSession(session);
            }

            return subscription;
        }

        public async Task StopAllGracefullyAsync(
            TimeSpan timeout,
            bool forceOnTimeout = true,
            CancellationToken cancellationToken = default)
        {
            IReadOnlyList<TerminalSession> sessions = GetActiveSessions();
            if (sessions.Count == 0)
            {
                return;
            }

            var tasks = new List<Task<bool>>(sessions.Count);
            foreach (TerminalSession session in sessions)
            {
                tasks.Add(session.StopGracefullyAsync(timeout, forceOnTimeout, cancellationToken));
            }

            await Task.WhenAll(tasks).ConfigureAwait(false);
        }

        public void Dispose()
        {
            List<TerminalSession> sessionsToDispose;
            List<GlobalMirrorSubscription> mirrorsToDispose;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                _disposed = true;
                sessionsToDispose = new List<TerminalSession>(_sessions.Values);
                _sessions.Clear();
                mirrorsToDispose = new List<GlobalMirrorSubscription>(_globalMirrors);
                _globalMirrors.Clear();
            }

            foreach (GlobalMirrorSubscription globalMirror in mirrorsToDispose)
            {
                globalMirror.Dispose();
            }

            foreach (TerminalSession session in sessionsToDispose)
            {
                session.StateChanged -= OnSessionStateChanged;
                session.Dispose();
            }
        }

        private void OnSessionStateChanged(object? sender, TerminalMirrorStateEvent stateEvent)
        {
            SessionStateChanged?.Invoke(this, stateEvent);
        }

        private void RemoveGlobalMirror(GlobalMirrorSubscription subscription)
        {
            lock (_syncRoot)
            {
                _globalMirrors.Remove(subscription);
            }
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(TerminalSessionManager));
            }
        }

        private sealed class GlobalMirrorSubscription : IDisposable
        {
            private readonly object _subLock = new object();
            private readonly TerminalSessionManager _manager;
            private readonly ITerminalSessionMirror _mirror;
            private readonly Dictionary<string, IDisposable> _perSession = new Dictionary<string, IDisposable>(StringComparer.Ordinal);
            private bool _disposed;

            public GlobalMirrorSubscription(TerminalSessionManager manager, ITerminalSessionMirror mirror)
            {
                _manager = manager;
                _mirror = mirror;
            }

            public void AttachSession(TerminalSession session)
            {
                lock (_subLock)
                {
                    if (_disposed || _perSession.ContainsKey(session.SessionId))
                    {
                        return;
                    }
                }

                IDisposable sessionSub;
                try
                {
                    sessionSub = session.SubscribeMirror(_mirror);
                }
                catch (ObjectDisposedException)
                {
                    return;
                }

                bool shouldDispose = false;
                lock (_subLock)
                {
                    if (_disposed || _perSession.ContainsKey(session.SessionId))
                    {
                        shouldDispose = true;
                    }
                    else
                    {
                        _perSession[session.SessionId] = sessionSub;
                    }
                }

                if (shouldDispose)
                {
                    sessionSub.Dispose();
                }
            }

            public void Dispose()
            {
                List<IDisposable> toDispose;
                lock (_subLock)
                {
                    if (_disposed)
                    {
                        return;
                    }
                    _disposed = true;
                    toDispose = new List<IDisposable>(_perSession.Values);
                    _perSession.Clear();
                }

                _manager.RemoveGlobalMirror(this);

                foreach (IDisposable sub in toDispose)
                {
                    sub.Dispose();
                }
            }
        }
    }
}
