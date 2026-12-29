#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// User decision returned by the safe-close confirmation guard.
    /// </summary>
    public enum SafeCloseAction
    {
        Cancel = 0,
        KeepRunningInBackground = 1,
        StopGracefully = 2,
        Terminate = 3,
        DetachFromHost = 4,
        StopHostSession = 5
    }

    /// <summary>
    /// Surface being closed when the safe-close guard evaluates running sessions.
    /// </summary>
    public enum SafeCloseTargetKind
    {
        SingleTab = 0,
        DeckWindow = 1,
        FloatingWindow = 2
    }

    /// <summary>
    /// Choice descriptor presented in the safe-close confirmation dialog.
    /// </summary>
    public sealed class SafeCloseChoiceSpec
    {
        public SafeCloseChoiceSpec(
            SafeCloseAction action,
            string id,
            string caption,
            string description,
            bool isDestructive = false,
            bool isDefault = false,
            bool isCancel = false)
        {
            Action = action;
            Id = id;
            Caption = caption;
            Description = description;
            IsDestructive = isDestructive;
            IsDefault = isDefault;
            IsCancel = isCancel;
        }

        public SafeCloseAction Action { get; }
        public string Id { get; }
        public string Caption { get; }
        public string Description { get; }
        public bool IsDestructive { get; }
        public bool IsDefault { get; }
        public bool IsCancel { get; }
    }

    /// <summary>
    /// Immutable prompt payload describing running sessions threatened by a close action.
    /// </summary>
    public sealed class SafeClosePromptRequest
    {
        public SafeClosePromptRequest(
            SafeCloseTargetKind targetKind,
            IReadOnlyList<TerminalSession> runningSessions,
            string title,
            string message,
            string detail,
            IReadOnlyList<SafeCloseChoiceSpec> choices)
        {
            TargetKind = targetKind;
            RunningSessions = runningSessions;
            Title = title;
            Message = message;
            Detail = detail;
            Choices = choices;
        }

        public SafeCloseTargetKind TargetKind { get; }
        public IReadOnlyList<TerminalSession> RunningSessions { get; }
        public string Title { get; }
        public string Message { get; }
        public string Detail { get; }
        public IReadOnlyList<SafeCloseChoiceSpec> Choices { get; }
    }

    /// <summary>
    /// Outcome of guarding and executing a tab or deck-window close request.
    /// </summary>
    public sealed class SafeCloseExecutionResult
    {
        public SafeCloseExecutionResult(
            bool requiresPrompt,
            SafeCloseAction chosenAction,
            bool allowCloseUi,
            int affectedSessionCount,
            int detachedCount,
            int stoppedGracefullyCount,
            int terminatedCount,
            IReadOnlyList<string> stillRunningSessionIds)
        {
            RequiresPrompt = requiresPrompt;
            ChosenAction = chosenAction;
            AllowCloseUi = allowCloseUi;
            AffectedSessionCount = affectedSessionCount;
            DetachedCount = detachedCount;
            StoppedGracefullyCount = stoppedGracefullyCount;
            TerminatedCount = terminatedCount;
            StillRunningSessionIds = stillRunningSessionIds;
        }

        public bool RequiresPrompt { get; }
        public SafeCloseAction ChosenAction { get; }
        public bool AllowCloseUi { get; }
        public int AffectedSessionCount { get; }
        public int DetachedCount { get; }
        public int StoppedGracefullyCount { get; }
        public int TerminatedCount { get; }
        public IReadOnlyList<string> StillRunningSessionIds { get; }
    }

    public interface ISafeClosePromptPresenter
    {
        Task<SafeCloseAction> ShowPromptAsync(SafeClosePromptRequest request, CancellationToken cancellationToken = default);
    }

    /// <summary>
    /// Fail-closed coordinator protecting tabs and deck windows with running ConPTY processes.
    /// Offers Keep running in background, Stop gracefully, Terminate, and Cancel.
    /// </summary>
    public sealed class SafeCloseSessionCoordinator
    {
        public const string KeepBackgroundId = "keep-background";
        public const string StopGracefullyId = "stop-gracefully";
        public const string TerminateId = "terminate";
        public const string CancelId = "cancel";
        public const string DetachHostId = "detach-host";
        public const string StopHostSessionId = "stop-host-session";

        public static readonly TimeSpan DefaultGracefulStopTimeout = TimeSpan.FromSeconds(4);

        public static readonly IReadOnlyList<SafeCloseChoiceSpec> StandardChoices = new[]
        {
            new SafeCloseChoiceSpec(
                SafeCloseAction.KeepRunningInBackground,
                KeepBackgroundId,
                "Keep running in background",
                "Close the tab or window while leaving the running process alive.",
                isDefault: true),
            new SafeCloseChoiceSpec(
                SafeCloseAction.StopGracefully,
                StopGracefullyId,
                "Stop gracefully",
                "Send Ctrl+C and wait briefly for the process to exit cleanly."),
            new SafeCloseChoiceSpec(
                SafeCloseAction.Terminate,
                TerminateId,
                "Terminate",
                "Force-stop the running process immediately.",
                isDestructive: true),
            new SafeCloseChoiceSpec(
                SafeCloseAction.Cancel,
                CancelId,
                "Cancel",
                "Leave the tab or window open.",
                isCancel: true)
        };

        public static readonly IReadOnlyList<SafeCloseChoiceSpec> HostSessionChoices = new[]
        {
            new SafeCloseChoiceSpec(
                SafeCloseAction.DetachFromHost,
                DetachHostId,
                "Detach (leave running in FileDO host)",
                "Close this tab while keeping the session running in the FileDO host.",
                isDefault: true),
            new SafeCloseChoiceSpec(
                SafeCloseAction.StopHostSession,
                StopHostSessionId,
                "Stop this session",
                "Stop only this session in the FileDO host.",
                isDestructive: true),
            new SafeCloseChoiceSpec(
                SafeCloseAction.Cancel,
                CancelId,
                "Cancel",
                "Leave the tab open.",
                isCancel: true)
        };

        public IReadOnlyList<TerminalSession> GetRunningSessionsForTab(SessionDeckController deck, string sessionId)
        {
            if (deck == null || string.IsNullOrWhiteSpace(sessionId))
            {
                return Array.Empty<TerminalSession>();
            }

            if (deck.TryGetBinding(sessionId, out SessionTabBinding? binding) && binding != null && binding.Session.IsAlive)
            {
                return new[] { binding.Session };
            }

            return Array.Empty<TerminalSession>();
        }

        public IReadOnlyList<TerminalSession> GetRunningSessionsForDeck(SessionDeckController deck)
        {
            if (deck == null)
            {
                return Array.Empty<TerminalSession>();
            }

            IReadOnlyList<SessionTabBinding> tabs = deck.GetAllTabs();
            var running = new List<TerminalSession>();
            for (int i = 0; i < tabs.Count; i++)
            {
                if (tabs[i].Session.IsAlive)
                {
                    running.Add(tabs[i].Session);
                }
            }
            return running;
        }

        public IReadOnlyList<TerminalSession> GetRunningLocalSessionsForDeck(SessionDeckController deck)
        {
            if (deck == null)
            {
                return Array.Empty<TerminalSession>();
            }

            IReadOnlyList<SessionTabBinding> tabs = deck.GetAllTabs();
            var running = new List<TerminalSession>();
            for (int i = 0; i < tabs.Count; i++)
            {
                TerminalSession s = tabs[i].Session;
                if (s.IsAlive && !s.IsHostBacked)
                {
                    running.Add(s);
                }
            }
            return running;
        }

        public IReadOnlyList<TerminalSession> GetRunningHostSessionsForDeck(SessionDeckController deck)
        {
            if (deck == null)
            {
                return Array.Empty<TerminalSession>();
            }

            IReadOnlyList<SessionTabBinding> tabs = deck.GetAllTabs();
            var running = new List<TerminalSession>();
            for (int i = 0; i < tabs.Count; i++)
            {
                TerminalSession s = tabs[i].Session;
                if (s.IsAlive && s.IsHostBacked)
                {
                    running.Add(s);
                }
            }
            return running;
        }

        public int DetachHostSessionsForWindowClose(SessionDeckController deck)
        {
            if (deck == null)
            {
                return 0;
            }

            IReadOnlyList<TerminalSession> hostRunning = GetRunningHostSessionsForDeck(deck);
            if (hostRunning.Count == 0)
            {
                return 0;
            }

            IReadOnlyList<TerminalSession> localRunning = GetRunningLocalSessionsForDeck(deck);
            if (localRunning.Count == 0)
            {
                deck.DetachAllDeckViews();
                return hostRunning.Count;
            }

            int detached = 0;
            for (int i = 0; i < hostRunning.Count; i++)
            {
                if (deck.DetachTabToBackground(hostRunning[i].SessionId))
                {
                    detached++;
                }
            }
            return detached;
        }

        public bool RequiresConfirmationForTab(SessionDeckController deck, string sessionId)
        {
            return GetRunningSessionsForTab(deck, sessionId).Count > 0;
        }

        public bool RequiresConfirmationForDeck(SessionDeckController deck)
        {
            return GetRunningLocalSessionsForDeck(deck).Count > 0;
        }

        public SafeClosePromptRequest BuildPromptRequest(
            SafeCloseTargetKind targetKind,
            IReadOnlyList<TerminalSession> runningSessions)
        {
            if (runningSessions == null)
            {
                throw new ArgumentNullException(nameof(runningSessions));
            }

            if ((targetKind == SafeCloseTargetKind.SingleTab || targetKind == SafeCloseTargetKind.FloatingWindow)
                && runningSessions.Count == 1
                && runningSessions[0].IsHostBacked)
            {
                TerminalSession hostSession = runningSessions[0];
                string hostTitle = targetKind == SafeCloseTargetKind.FloatingWindow
                    ? "Detach or stop floating FileDO host session?"
                    : "Detach or stop FileDO host session?";
                string hostMessage = $"'{hostSession.Metadata.Title}' is running in the FileDO session host.";
                var hostDetail = new StringBuilder();
                hostDetail.Append("- ");
                hostDetail.Append(hostSession.Metadata.Title);
                if (!string.IsNullOrWhiteSpace(hostSession.Metadata.ProjectKey))
                {
                    hostDetail.Append(" (");
                    hostDetail.Append(hostSession.Metadata.ProjectKey);
                    hostDetail.Append(')');
                }
                if (!string.IsNullOrWhiteSpace(hostSession.Metadata.HostSessionId))
                {
                    hostDetail.AppendLine();
                    hostDetail.Append("Host session: ");
                    hostDetail.Append(hostSession.Metadata.HostSessionId);
                }
                if (!string.IsNullOrWhiteSpace(hostSession.Metadata.Profile))
                {
                    hostDetail.AppendLine();
                    hostDetail.Append("Profile: ");
                    hostDetail.Append(hostSession.Metadata.Profile);
                }
                hostDetail.AppendLine();
                hostDetail.Append("Detach keeps the session running for reattach on restart. Stop ends only this session.");

                return new SafeClosePromptRequest(
                    targetKind,
                    runningSessions,
                    hostTitle,
                    hostMessage,
                    hostDetail.ToString(),
                    HostSessionChoices);
            }

            int count = runningSessions.Count;
            string title = targetKind switch
            {
                SafeCloseTargetKind.DeckWindow => "Close Session Deck with running sessions?",
                SafeCloseTargetKind.FloatingWindow => "Close floating tab with running process?",
                _ => "Close tab with running process?"
            };

            string message = count == 1
                ? $"'{runningSessions[0].Metadata.Title}' is still running."
                : $"{count} terminal sessions are still running.";

            var sb = new StringBuilder();
            int shown = Math.Min(count, 8);
            for (int i = 0; i < shown; i++)
            {
                TerminalSession s = runningSessions[i];
                if (i > 0)
                {
                    sb.AppendLine();
                }
                sb.Append("- ");
                sb.Append(s.Metadata.Title);
                if (!string.IsNullOrWhiteSpace(s.Metadata.ProjectKey))
                {
                    sb.Append(" (");
                    sb.Append(s.Metadata.ProjectKey);
                    sb.Append(')');
                }
            }
            if (count > shown)
            {
                sb.AppendLine();
                sb.Append($".. and {count - shown} more session(s).");
            }

            return new SafeClosePromptRequest(
                targetKind,
                runningSessions,
                title,
                message,
                sb.ToString(),
                StandardChoices);
        }

        public async Task<SafeCloseExecutionResult> GuardCloseTabAsync(
            SessionDeckController deck,
            string sessionId,
            ISafeClosePromptPresenter? presenter,
            TimeSpan? gracefulStopTimeout = null,
            bool forceOnGracefulTimeout = false,
            CancellationToken cancellationToken = default)
        {
            if (deck == null)
            {
                throw new ArgumentNullException(nameof(deck));
            }

            IReadOnlyList<TerminalSession> running = GetRunningSessionsForTab(deck, sessionId);
            if (running.Count == 0)
            {
                if (deck.SessionManager.TryGetSession(sessionId, out TerminalSession? dead) && dead != null && !dead.IsAlive)
                {
                    _ = deck.SessionManager.RemoveSession(sessionId, terminateIfRunning: false);
                }
                return new SafeCloseExecutionResult(
                    requiresPrompt: false,
                    SafeCloseAction.KeepRunningInBackground,
                    allowCloseUi: true,
                    affectedSessionCount: 0,
                    detachedCount: 0,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 0,
                    stillRunningSessionIds: Array.Empty<string>());
            }

            // Fail closed when a running process has no interactive presenter.
            if (presenter == null)
            {
                return BuildCancelResult(running.Count);
            }

            SafeClosePromptRequest request = BuildPromptRequest(SafeCloseTargetKind.SingleTab, running);
            SafeCloseAction chosen = await presenter.ShowPromptAsync(request, cancellationToken).ConfigureAwait(false);
            if (chosen == SafeCloseAction.Cancel)
            {
                return BuildCancelResult(running.Count);
            }

            TerminalSession session = running[0];
            if (chosen == SafeCloseAction.DetachFromHost || chosen == SafeCloseAction.KeepRunningInBackground)
            {
                bool detached = deck.DetachTabToBackground(session.SessionId);
                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: 1,
                    detachedCount: detached ? 1 : 0,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 0,
                    stillRunningSessionIds: new[] { session.SessionId });
            }

            if (chosen == SafeCloseAction.StopHostSession || chosen == SafeCloseAction.StopGracefully)
            {
                TimeSpan timeout = gracefulStopTimeout ?? DefaultGracefulStopTimeout;
                bool stopped = await session.StopGracefullyAsync(timeout, forceOnGracefulTimeout, cancellationToken)
                    .ConfigureAwait(false);
                var stillRunning = new List<string>();
                int stoppedCount = 0;
                int terminatedCount = 0;
                if (!session.IsAlive)
                {
                    if (stopped)
                    {
                        stoppedCount = 1;
                    }
                    else
                    {
                        terminatedCount = 1;
                    }
                    _ = deck.SessionManager.RemoveSession(session.SessionId, terminateIfRunning: false);
                }
                else
                {
                    stillRunning.Add(session.SessionId);
                }

                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: 1,
                    detachedCount: 0,
                    stoppedGracefullyCount: stoppedCount,
                    terminatedCount: terminatedCount,
                    stillRunningSessionIds: stillRunning);
            }

            if (chosen == SafeCloseAction.Terminate)
            {
                session.Terminate(1, "user-terminated");
                _ = deck.SessionManager.RemoveSession(session.SessionId, terminateIfRunning: true);
                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: 1,
                    detachedCount: 0,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 1,
                    stillRunningSessionIds: Array.Empty<string>());
            }

            return BuildCancelResult(running.Count);
        }

        public async Task<SafeCloseExecutionResult> GuardCloseDeckWindowAsync(
            SessionDeckController deck,
            ISafeClosePromptPresenter? presenter,
            TimeSpan? gracefulStopTimeout = null,
            bool forceOnGracefulTimeout = false,
            CancellationToken cancellationToken = default)
        {
            if (deck == null)
            {
                throw new ArgumentNullException(nameof(deck));
            }

            IReadOnlyList<TerminalSession> running = GetRunningSessionsForDeck(deck);
            if (running.Count == 0)
            {
                return new SafeCloseExecutionResult(
                    requiresPrompt: false,
                    SafeCloseAction.KeepRunningInBackground,
                    allowCloseUi: true,
                    affectedSessionCount: 0,
                    detachedCount: 0,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 0,
                    stillRunningSessionIds: Array.Empty<string>());
            }

            var localRunning = new List<TerminalSession>();
            var hostRunning = new List<TerminalSession>();
            for (int i = 0; i < running.Count; i++)
            {
                if (running[i].IsHostBacked)
                {
                    hostRunning.Add(running[i]);
                }
                else
                {
                    localRunning.Add(running[i]);
                }
            }

            if (localRunning.Count == 0 && hostRunning.Count > 0)
            {
                deck.DetachAllDeckViews();
                var hostIds = new string[hostRunning.Count];
                for (int i = 0; i < hostRunning.Count; i++)
                {
                    hostIds[i] = hostRunning[i].SessionId;
                }
                return new SafeCloseExecutionResult(
                    requiresPrompt: false,
                    SafeCloseAction.DetachFromHost,
                    allowCloseUi: true,
                    affectedSessionCount: hostRunning.Count,
                    detachedCount: hostRunning.Count,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 0,
                    stillRunningSessionIds: hostIds);
            }

            // Fail closed when running local sessions exist without an interactive presenter.
            if (presenter == null)
            {
                return BuildCancelResult(localRunning.Count);
            }

            SafeClosePromptRequest request = BuildPromptRequest(SafeCloseTargetKind.DeckWindow, localRunning);
            if (hostRunning.Count > 0)
            {
                string extra = hostRunning.Count == 1
                    ? $"{Environment.NewLine}1 FileDO host session will detach and stay running."
                    : $"{Environment.NewLine}{hostRunning.Count} FileDO host sessions will detach and stay running.";
                request = new SafeClosePromptRequest(
                    request.TargetKind,
                    request.RunningSessions,
                    request.Title,
                    request.Message,
                    request.Detail + extra,
                    request.Choices);
            }

            SafeCloseAction chosen = await presenter.ShowPromptAsync(request, cancellationToken).ConfigureAwait(false);
            if (chosen == SafeCloseAction.Cancel)
            {
                return BuildCancelResult(localRunning.Count);
            }

            if (chosen == SafeCloseAction.KeepRunningInBackground || chosen == SafeCloseAction.DetachFromHost)
            {
                deck.DetachAllDeckViews();
                var aliveIds = new string[running.Count];
                for (int i = 0; i < running.Count; i++)
                {
                    aliveIds[i] = running[i].SessionId;
                }
                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: running.Count,
                    detachedCount: running.Count,
                    stoppedGracefullyCount: 0,
                    terminatedCount: 0,
                    stillRunningSessionIds: aliveIds);
            }

            if (chosen == SafeCloseAction.StopGracefully)
            {
                TimeSpan timeout = gracefulStopTimeout ?? DefaultGracefulStopTimeout;
                var tasks = new Task<bool>[localRunning.Count];
                for (int i = 0; i < localRunning.Count; i++)
                {
                    tasks[i] = localRunning[i].StopGracefullyAsync(timeout, forceOnGracefulTimeout, cancellationToken);
                }
                bool[] results = await Task.WhenAll(tasks).ConfigureAwait(false);

                int stoppedCount = 0;
                int terminatedCount = 0;
                int detachedCount = 0;
                var stillRunning = new List<string>();
                for (int i = 0; i < localRunning.Count; i++)
                {
                    TerminalSession s = localRunning[i];
                    if (!s.IsAlive)
                    {
                        if (results[i])
                        {
                            stoppedCount++;
                        }
                        else
                        {
                            terminatedCount++;
                        }
                        _ = deck.SessionManager.RemoveSession(s.SessionId, terminateIfRunning: false);
                    }
                    else
                    {
                        stillRunning.Add(s.SessionId);
                    }
                }

                for (int i = 0; i < hostRunning.Count; i++)
                {
                    TerminalSession h = hostRunning[i];
                    if (deck.DetachTabToBackground(h.SessionId))
                    {
                        detachedCount++;
                    }
                    stillRunning.Add(h.SessionId);
                }

                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: running.Count,
                    detachedCount: detachedCount,
                    stoppedGracefullyCount: stoppedCount,
                    terminatedCount: terminatedCount,
                    stillRunningSessionIds: stillRunning);
            }

            if (chosen == SafeCloseAction.Terminate)
            {
                for (int i = 0; i < localRunning.Count; i++)
                {
                    TerminalSession s = localRunning[i];
                    s.Terminate(1, "user-terminated");
                    _ = deck.SessionManager.RemoveSession(s.SessionId, terminateIfRunning: true);
                }

                int detachedCount = 0;
                var stillRunning = new List<string>(hostRunning.Count);
                for (int i = 0; i < hostRunning.Count; i++)
                {
                    TerminalSession h = hostRunning[i];
                    if (deck.DetachTabToBackground(h.SessionId))
                    {
                        detachedCount++;
                    }
                    stillRunning.Add(h.SessionId);
                }

                return new SafeCloseExecutionResult(
                    requiresPrompt: true,
                    chosen,
                    allowCloseUi: true,
                    affectedSessionCount: running.Count,
                    detachedCount: detachedCount,
                    stoppedGracefullyCount: 0,
                    terminatedCount: localRunning.Count,
                    stillRunningSessionIds: stillRunning);
            }

            return BuildCancelResult(localRunning.Count);
        }

        private static SafeCloseExecutionResult BuildCancelResult(int affectedCount)
        {
            return new SafeCloseExecutionResult(
                requiresPrompt: true,
                SafeCloseAction.Cancel,
                allowCloseUi: false,
                affectedSessionCount: affectedCount,
                detachedCount: 0,
                stoppedGracefullyCount: 0,
                terminatedCount: 0,
                stillRunningSessionIds: Array.Empty<string>());
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// <c>Sza.UiKit</c> <see cref="QuestionDialog"/> presenter for safe-close confirmation.
    /// </summary>
    public sealed class SafeCloseSessionDialog : ISafeClosePromptPresenter
    {
        private readonly Func<Window?>? _ownerProvider;

        public SafeCloseSessionDialog(Func<Window?>? ownerProvider = null)
        {
            _ownerProvider = ownerProvider;
        }

        public static QuestionDialog CreateQuestionDialog(SafeClosePromptRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            var answers = new DialogAnswer[request.Choices.Count];
            for (int i = 0; i < request.Choices.Count; i++)
            {
                SafeCloseChoiceSpec choice = request.Choices[i];
                AnswerRole role = choice.Action switch
                {
                    SafeCloseAction.KeepRunningInBackground => AnswerRole.Affirmative,
                    SafeCloseAction.DetachFromHost => AnswerRole.Affirmative,
                    SafeCloseAction.StopGracefully => AnswerRole.Other,
                    SafeCloseAction.StopHostSession => AnswerRole.Destructive,
                    SafeCloseAction.Terminate => AnswerRole.Destructive,
                    SafeCloseAction.Cancel => AnswerRole.Cancel,
                    _ => AnswerRole.Cancel
                };
                string glyph = choice.Action switch
                {
                    SafeCloseAction.KeepRunningInBackground => "action.hold",
                    SafeCloseAction.DetachFromHost => "action.hold",
                    SafeCloseAction.StopGracefully => "action.stop",
                    SafeCloseAction.StopHostSession => "action.stop",
                    SafeCloseAction.Terminate => "action.delete",
                    SafeCloseAction.Cancel => "nav.close",
                    _ => "nav.close"
                };

                answers[i] = new DialogAnswer(choice.Id, choice.Caption, role)
                {
                    Glyph = glyph,
                    IsDefault = choice.IsDefault
                };
            }

            return new QuestionDialog("pqshell-terminal-safe-close", request.Title, request.Message)
            {
                Detail = request.Detail,
                Severity = Tone.Warning,
                Modal = true,
                Width = DialogWidth.Medium,
                Answers = answers
            };
        }

        public static SafeCloseAction MapOutcome(DialogOutcome? outcome)
        {
            if (outcome == null || string.IsNullOrWhiteSpace(outcome.AnswerId))
            {
                return SafeCloseAction.Cancel;
            }

            return outcome.AnswerId switch
            {
                SafeCloseSessionCoordinator.KeepBackgroundId => SafeCloseAction.KeepRunningInBackground,
                SafeCloseSessionCoordinator.DetachHostId => SafeCloseAction.DetachFromHost,
                SafeCloseSessionCoordinator.StopGracefullyId => SafeCloseAction.StopGracefully,
                SafeCloseSessionCoordinator.StopHostSessionId => SafeCloseAction.StopHostSession,
                SafeCloseSessionCoordinator.TerminateId => SafeCloseAction.Terminate,
                SafeCloseSessionCoordinator.CancelId => SafeCloseAction.Cancel,
                _ => SafeCloseAction.Cancel
            };
        }

        public SafeCloseAction ShowPrompt(IntPtr ownerHandle, SafeClosePromptRequest request)
        {
            QuestionDialog dialog = CreateQuestionDialog(request);
            DialogOutcome outcome = KitDialogs.Show(ownerHandle, dialog);
            return MapOutcome(outcome);
        }

        public async Task<SafeCloseAction> ShowPromptAsync(
            SafeClosePromptRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            QuestionDialog dialog = CreateQuestionDialog(request);
            Window? owner = _ownerProvider?.Invoke();
            DialogOutcome outcome = await KitDialogs.ShowAsync(owner, dialog).ConfigureAwait(false);
            return MapOutcome(outcome);
        }
    }
#endif
}
