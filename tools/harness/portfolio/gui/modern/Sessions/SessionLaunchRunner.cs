#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Sessions
{
    /// <summary>A session that is running now, wherever it runs.</summary>
    public sealed class SessionStarted
    {
        public string SessionId { get; set; } = string.Empty;
        public int ProcessId { get; set; }
        public string Place { get; set; } = string.Empty;

        /// <summary>The process does not end with the panel.</summary>
        public bool SurvivesPanel { get; set; }

        /// <summary>The agent was started by a session host, which does not take a session id of ours.</summary>
        public bool HostBacked { get; set; }

        /// <summary>Registers the one call made when the session has ended; made at once if it already has.</summary>
        public Action<Action> WhenEnded { get; set; } = static _ => { };
    }

    public sealed class SessionLaunchOutcome
    {
        public bool Launched { get; set; }
        public string Message { get; set; } = string.Empty;
        public SessionStarted? Session { get; set; }
    }

    /// <summary>
    /// Starts an approved plan: the Session Deck first, an external window when the deck is absent or refuses. Asks
    /// the robots of the project to yield while the session runs and gives the project back when it ends.
    /// </summary>
    public sealed class SessionLaunchRunner
    {
        private readonly object _gate = new object();
        private readonly Dictionary<string, SessionLaunchPlan> _running = new Dictionary<string, SessionLaunchPlan>(StringComparer.Ordinal);
        private readonly SessionRobotHold _hold;
        private readonly Func<SessionLaunchPlan, SessionStarted?> _deck;
        private readonly Func<SessionLaunchPlan, SessionStarted> _external;
        private readonly Action<string> _report;

        public SessionLaunchRunner(
            SessionRobotHold hold,
            Func<SessionLaunchPlan, SessionStarted?> deck,
            Func<SessionLaunchPlan, SessionStarted> external,
            Action<string>? report = null)
        {
            _hold = hold ?? throw new ArgumentNullException(nameof(hold));
            _deck = deck ?? throw new ArgumentNullException(nameof(deck));
            _external = external ?? throw new ArgumentNullException(nameof(external));
            _report = report ?? (static _ => { });
        }

        public SessionLaunchOutcome Start(SessionLaunchPlan plan)
        {
            if (plan == null) throw new ArgumentNullException(nameof(plan));

            SessionStarted? started = null;
            try
            {
                started = _deck(plan);
            }
            catch (Exception ex)
            {
                _report("Session Deck could not start the session, an external terminal is used instead: " + ex.Message);
            }
            if (started == null)
            {
                try
                {
                    started = _external(plan);
                }
                catch (Exception ex)
                {
                    return new SessionLaunchOutcome { Message = "The session did not start: " + ex.Message };
                }
            }

            SessionStarted session = started;
            lock (_gate)
            {
                _running[session.SessionId] = plan;
            }
            string note = ApplyHold(plan, session);
            // Registered after the marker exists: a session that ended meanwhile calls back at once and removes it.
            session.WhenEnded(() => End(session.SessionId));
            return new SessionLaunchOutcome
            {
                Launched = true,
                Session = session,
                Message = $"Started {plan.Title} in {session.Place}.{note}"
            };
        }

        /// <summary>
        /// Starts the model's own choices without a window. What blocks the launch window blocks here too; other work
        /// in the project does not, because the click was the consent, and is named in the message.
        /// </summary>
        public async Task<SessionLaunchOutcome> StartDirectAsync(
            SessionLaunchModel model,
            Func<SessionLaunchRequest, CancellationToken, Task<SessionPreflightReport>> preflight,
            CancellationToken ct)
        {
            if (model == null) throw new ArgumentNullException(nameof(model));
            if (preflight == null) throw new ArgumentNullException(nameof(preflight));

            int revision = model.Revision;
            SessionPreflightReport report = await preflight(model.CreateRequest(), ct).ConfigureAwait(true);
            ct.ThrowIfCancellationRequested();
            model.AcceptReport(revision, report);
            model.ParallelAccepted = true;
            string reason = model.StartBlockedReason();
            if (reason.Length > 0)
            {
                return new SessionLaunchOutcome { Message = "The session did not start: " + reason };
            }

            SessionLaunchOutcome outcome = Start(model.CreatePlan());
            if (outcome.Launched && report.HasConflict)
            {
                outcome.Message += " Other work is active here: "
                    + string.Join("; ", report.Findings.Where(f => f.IsConflict).Select(f => f.Title).Distinct(StringComparer.Ordinal)) + ".";
            }
            return outcome;
        }

        /// <summary>The plan behind a running session, or null when it was not started here.</summary>
        public SessionLaunchPlan? FindRunning(string sessionId)
        {
            lock (_gate)
            {
                return _running.TryGetValue(sessionId ?? string.Empty, out SessionLaunchPlan? plan) ? plan : null;
            }
        }

        public void Shutdown()
        {
            _hold.ReleaseForShutdown();
        }

        private void End(string sessionId)
        {
            lock (_gate)
            {
                _running.Remove(sessionId);
            }
            _hold.Release(sessionId);
        }

        private string ApplyHold(SessionLaunchPlan plan, SessionStarted session)
        {
            if (plan.Runtime == SessionRuntimeKind.RobotPass)
            {
                return string.Empty;
            }
            try
            {
                _hold.Apply(new SessionHoldRequest
                {
                    SessionId = session.SessionId,
                    RuntimeSessionId = session.HostBacked ? string.Empty : plan.RuntimeSessionId,
                    RepoKey = plan.Target.RepoKey,
                    RepoPath = plan.Target.RepoPath,
                    TicketId = plan.Target.TicketId,
                    Runtime = plan.Runtime,
                    ProcessId = session.ProcessId,
                    HoldRobots = plan.HoldRobots,
                    SurvivesPanel = session.SurvivesPanel
                });
                return plan.HoldRobots ? " Robots take no new ticket in this project until it ends." : string.Empty;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
            {
                string problem = (plan.HoldRobots ? "The robots could not be asked to yield: " : "The robots could not be told to go on: ") + ex.Message;
                _report(problem);
                return " " + problem;
            }
        }
    }
}
