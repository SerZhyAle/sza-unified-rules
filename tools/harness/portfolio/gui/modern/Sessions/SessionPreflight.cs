#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Sessions
{
    public enum SessionFindingSeverity
    {
        Info = 0,
        Warning = 1,
        Blocking = 2
    }

    public enum SessionFindingKind
    {
        InvalidRequest = 0,
        CliUnavailable = 1,
        ProviderLimit = 2,
        TicketLease = 3,
        Worker = 4,
        ActiveSession = 5,
        LocalOccupancy = 6,
        OneWayConfirmation = 7
    }

    public sealed class SessionFinding
    {
        public SessionFinding(SessionFindingKind kind, SessionFindingSeverity severity, string title, string detail)
        {
            Kind = kind;
            Severity = severity;
            Title = title;
            Detail = detail;
        }

        public SessionFindingKind Kind { get; }
        public SessionFindingSeverity Severity { get; }
        public string Title { get; }
        public string Detail { get; }

        public bool IsConflict => Kind == SessionFindingKind.TicketLease
            || Kind == SessionFindingKind.Worker
            || Kind == SessionFindingKind.ActiveSession
            || Kind == SessionFindingKind.LocalOccupancy;
    }

    /// <summary>State of one provider pool, in the order robots use them (1 is first, 0 is not in the order).</summary>
    public sealed class SessionProviderState
    {
        public string Agent { get; set; } = string.Empty;
        public string Label { get; set; } = string.Empty;
        public int Position { get; set; }
        public bool Held { get; set; }
        public DateTimeOffset? HoldUntil { get; set; }
        public bool ReserveBlocked { get; set; }
        public int ReserveMark { get; set; } = 100;
        public double? WeeklyUsed { get; set; }
        public DateTimeOffset? WeeklyUntil { get; set; }
        public bool Stopped { get; set; }
        public string StopLevel { get; set; } = string.Empty;

        public bool Unavailable => Held || ReserveBlocked || Stopped;
    }

    public sealed class SessionWorkerState
    {
        public int Slot { get; set; }
        public int ProcessId { get; set; }
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Agent { get; set; } = string.Empty;
    }

    public sealed class SessionActiveState
    {
        public string SessionId { get; set; } = string.Empty;
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;

        /// <summary>The agent's own session id, when the panel chose it; its transcript is then not reported twice.</summary>
        public string RuntimeSessionId { get; set; } = string.Empty;
    }

    /// <summary>Everything the preflight looks at besides the request. Tests replace any part of it.</summary>
    public sealed class SessionPreflightInputs
    {
        public string PortfolioRoot { get; set; } = string.Empty;
        public string UserProfile { get; set; } = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        public DateTimeOffset NowUtc { get; set; } = DateTimeOffset.UtcNow;
        public IReadOnlyList<SessionProviderState> Providers { get; set; } = Array.Empty<SessionProviderState>();
        public IReadOnlyList<SessionWorkerState> Workers { get; set; } = Array.Empty<SessionWorkerState>();
        public IReadOnlyList<SessionActiveState> ActiveSessions { get; set; } = Array.Empty<SessionActiveState>();
        public Func<string, string?> FindProgram { get; set; } = SessionCliProbe.Find;
        public Func<int, long, bool> IsProcessAlive { get; set; } = SessionRobotHold.IsProcessAlive;
    }

    public sealed class SessionPreflightReport
    {
        public IReadOnlyList<SessionFinding> Findings { get; set; } = Array.Empty<SessionFinding>();
        public string AgentProgram { get; set; } = string.Empty;
        public string ShellProgram { get; set; } = string.Empty;
        public bool AllowsParallel { get; set; } = true;
        public SessionRuntimeKind? SuggestedRuntime { get; set; }

        public bool HasBlocking => Findings.Any(f => f.Severity == SessionFindingSeverity.Blocking);
        public bool HasConflict => Findings.Any(f => f.IsConflict);
        public bool HasProviderIssue => Findings.Any(f => f.Kind == SessionFindingKind.ProviderLimit && f.Severity != SessionFindingSeverity.Info);
        public bool NeedsConfirmation => Findings.Any(f => f.Kind == SessionFindingKind.OneWayConfirmation);

        /// <summary>Identity of the named conflicts: a consent given for one set does not cover another.</summary>
        public string ConflictSignature => string.Join("\n", Findings.Where(f => f.IsConflict).Select(f => f.Title).OrderBy(t => t, StringComparer.Ordinal));

        /// <summary>Why Start is off, or an empty string when it may run.</summary>
        public string BlockReason(bool parallelAccepted, bool confirmed)
        {
            SessionFinding? blocking = Findings.FirstOrDefault(f => f.Severity == SessionFindingSeverity.Blocking);
            if (blocking != null)
            {
                return blocking.Title + ". " + blocking.Detail;
            }
            if (HasConflict && !AllowsParallel)
            {
                SessionFinding conflict = Findings.First(f => f.IsConflict);
                return conflict.Title + ". " + conflict.Detail;
            }
            if (HasConflict && !parallelAccepted)
            {
                return "Other work is active in this project. Turn on 'Proceed in parallel' to start anyway.";
            }
            return NeedsConfirmation && !confirmed
                ? "Confirm the one-way or continuous action first."
                : string.Empty;
        }

        public string Summary()
        {
            var parts = new List<string>();
            if (Findings.Any(f => f.Kind == SessionFindingKind.InvalidRequest)) parts.Add("request invalid");
            if (Findings.Any(f => f.Kind == SessionFindingKind.CliUnavailable)) parts.Add("CLI unavailable");
            if (HasProviderIssue) parts.Add("provider limit or hold active");
            if (HasConflict) parts.Add(AllowsParallel ? "active work detected (parallel allowed)" : "conflict blocks parallel launch");
            if (NeedsConfirmation) parts.Add("one-way confirmation required");
            if (parts.Count == 0)
            {
                return "Ready to launch.";
            }
            string text = string.Join("; ", parts) + ".";
            text = char.ToUpperInvariant(text[0]) + text.Substring(1);
            return SuggestedRuntime == null ? text : text + " Suggested fallback: " + SessionRuntimes.DisplayName(SuggestedRuntime.Value) + ".";
        }
    }

    /// <summary>
    /// Read-only check before a launch: provider limits, the agent program, ticket leases, robot workers, open
    /// sessions, repository locks, recent manual sessions, and one-way intent of the prompt.
    /// </summary>
    public static class SessionPreflight
    {
        public const int LeaseStaleMinutes = 480;
        public const int OccupancyMinutes = 3;

        private static readonly Regex PassLeaseReason = new Regex(@"^run-spec-queue pq\d+", RegexOptions.Compiled | RegexOptions.CultureInvariant);
        private static readonly Regex NonPathCharacter = new Regex("[^A-Za-z0-9]", RegexOptions.Compiled | RegexOptions.CultureInvariant);
        private static readonly Regex OneWayIntent = new Regex(
            @"(?i)(?:(?:^|\s)/(?:sza:)?(?:release|store-publish|publish)\b|\b(?:publish|upload|submit)\s+(?:(?:to|a|the|this|new)\s+)*(?:app|package|build|release|version|winget|msstore|google\s+play|play\s+store|microsoft\s+store|github\s+release|store|pr)\b|\bpush\s+(?:(?:a|the|new|release)\s+)*tag\b|\bgit\s+tag\s+v?\d|\b(?:run|execute|invoke|call)\s+(?:[^\r\n]{0,60}\s)?deploy\.ps1\b(?!\s+-dryrun\b)|\bcut\s+(?:a\s+|the\s+)?release\b|\brelease\s+v\d)",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private static readonly SessionRuntimeKind[] FallbackOrder =
        {
            SessionRuntimeKind.Claude, SessionRuntimeKind.Codex, SessionRuntimeKind.Antigravity, SessionRuntimeKind.Gemini
        };

        public static SessionPreflightReport Evaluate(SessionLaunchRequest request, SessionPreflightInputs inputs)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            if (inputs == null) throw new ArgumentNullException(nameof(inputs));

            var findings = new List<SessionFinding>();
            var report = new SessionPreflightReport { Findings = findings };
            string repo = request.RepoKey.Trim();
            string ticket = request.Scope == SessionScopeKind.Ticket ? request.TicketId.Trim() : string.Empty;

            if (repo.Length == 0 || string.IsNullOrWhiteSpace(request.RepoPath) || !Directory.Exists(request.RepoPath))
            {
                findings.Add(Block(SessionFindingKind.InvalidRequest, "Repository is missing",
                    repo.Length == 0 ? "Select a project repository before starting a session." : $"The folder of '{repo}' was not found: {request.RepoPath}"));
            }
            if (request.Scope == SessionScopeKind.Ticket && ticket.Length == 0)
            {
                findings.Add(Block(SessionFindingKind.InvalidRequest, "Ticket id is missing", "Select a ticket before starting a ticket-scoped session."));
            }

            AddProviderFindings(request.Runtime, inputs, findings);
            ProbePrograms(request, inputs, findings, report);
            if (request.Runtime != SessionRuntimeKind.RobotPass && (report.HasProviderIssue || report.AgentProgram.Length == 0))
            {
                report.SuggestedRuntime = SuggestRuntime(request.Runtime, inputs);
            }

            bool sameTicket = false;
            bool workerInRepo = false;
            if (repo.Length > 0)
            {
                HashSet<string> passSessions = ReadPassSessions(inputs.PortfolioRoot);
                sameTicket |= AddLeaseFindings(request, ticket, inputs, passSessions, findings);
                sameTicket |= AddWorkerFindings(repo, ticket, inputs, findings, out workerInRepo);
                sameTicket |= AddActiveSessionFindings(repo, ticket, inputs, findings);
                AddOccupancyFindings(request, repo, inputs, passSessions, findings);
            }
            bool secondWorker = workerInRepo && request.Scope == SessionScopeKind.Project && request.Runtime == SessionRuntimeKind.RobotPass;
            report.AllowsParallel = !sameTicket && !secondWorker;

            string prompt = SessionCommandBuilder.RenderPrompt(request);
            if (request.Preset.Safety == SessionSafetyKind.ConfirmRequired)
            {
                findings.Add(Warn(SessionFindingKind.OneWayConfirmation, "Confirmation required",
                    $"Preset '{request.Preset.Name}' is marked ConfirmRequired and may trigger a one-way or continuous action."));
            }
            else if (HasOneWayIntent(request.Preset.SlashCommand) || HasOneWayIntent(prompt))
            {
                findings.Add(Warn(SessionFindingKind.OneWayConfirmation, "Confirmation required",
                    "The prompt asks for a release, a publication or another step that cannot be taken back."));
            }
            return report;
        }

        public static bool HasOneWayIntent(string? text)
        {
            return !string.IsNullOrWhiteSpace(text) && OneWayIntent.IsMatch(text);
        }

        private static void AddProviderFindings(SessionRuntimeKind runtime, SessionPreflightInputs inputs, List<SessionFinding> findings)
        {
            if (runtime == SessionRuntimeKind.RobotPass)
            {
                SessionProviderState[] ordered = inputs.Providers.Where(p => p.Position > 0).OrderBy(p => p.Position).ToArray();
                if (ordered.Length > 0 && ordered.All(p => p.Unavailable))
                {
                    findings.Add(Warn(SessionFindingKind.ProviderLimit, "All configured providers are unavailable",
                        "The robot pass waits until a provider is free again."));
                }
                else if (ordered.Length > 0 && ordered[0].Unavailable)
                {
                    findings.Add(new SessionFinding(SessionFindingKind.ProviderLimit, SessionFindingSeverity.Info,
                        $"Primary provider '{ordered[0].Agent}' is unavailable",
                        "Robot pass will automatically fall back to another available pool in agentOrder."));
                }
                return;
            }

            SessionProviderState? pool = FindPool(runtime, inputs.Providers);
            if (pool == null)
            {
                return;
            }
            string label = pool.Label.Length > 0 ? pool.Label : pool.Agent;
            if (pool.Stopped)
            {
                findings.Add(Warn(SessionFindingKind.ProviderLimit, label + " is stopped",
                    $"Provider '{pool.Agent}' has an active stop signal (level: {(pool.StopLevel.Length > 0 ? pool.StopLevel : "pass")})."));
            }
            if (pool.Held)
            {
                findings.Add(Warn(SessionFindingKind.ProviderLimit, label + " is rate-limited",
                    $"Provider '{pool.Agent}' is currently on a rate-limit hold{Until(" until ", pool.HoldUntil)}."));
            }
            if (pool.ReserveBlocked)
            {
                string used = (pool.WeeklyUsed ?? 0).ToString("0.#", CultureInfo.InvariantCulture);
                findings.Add(Warn(SessionFindingKind.ProviderLimit, label + " reached weekly reserve",
                    $"Provider '{pool.Agent}' weekly usage is {used}%, at or above the {pool.ReserveMark}% reserve mark{Until(", resets ", pool.WeeklyUntil)}."));
            }
        }

        private static void ProbePrograms(SessionLaunchRequest request, SessionPreflightInputs inputs, List<SessionFinding> findings, SessionPreflightReport report)
        {
            report.ShellProgram = inputs.FindProgram("pwsh") ?? string.Empty;
            string name = SessionRuntimes.ProgramName(request.Runtime);
            report.AgentProgram = request.Runtime == SessionRuntimeKind.RobotPass ? report.ShellProgram : inputs.FindProgram(name) ?? string.Empty;
            if (report.AgentProgram.Length == 0)
            {
                findings.Add(Block(SessionFindingKind.CliUnavailable, SessionRuntimes.DisplayName(request.Runtime) + " CLI unavailable",
                    $"Executable '{name}' was not found on PATH."));
            }
            else if (report.ShellProgram.Length == 0)
            {
                findings.Add(Block(SessionFindingKind.CliUnavailable, "PowerShell 7 unavailable", "Executable 'pwsh' was not found on PATH."));
            }
        }

        private static SessionRuntimeKind? SuggestRuntime(SessionRuntimeKind current, SessionPreflightInputs inputs)
        {
            var order = new List<SessionRuntimeKind>();
            foreach (SessionProviderState pool in inputs.Providers.Where(p => p.Position > 0).OrderBy(p => p.Position))
            {
                if (SessionRuntimes.TryMapProvider(pool.Agent, out SessionRuntimeKind mapped))
                {
                    order.Add(mapped);
                }
            }
            foreach (SessionRuntimeKind candidate in order.Concat(FallbackOrder).Distinct())
            {
                if (candidate != current
                    && FindPool(candidate, inputs.Providers)?.Unavailable != true
                    && !string.IsNullOrEmpty(inputs.FindProgram(SessionRuntimes.ProgramName(candidate))))
                {
                    return candidate;
                }
            }
            return null;
        }

        private static SessionProviderState? FindPool(SessionRuntimeKind runtime, IReadOnlyList<SessionProviderState> pools)
        {
            string key = SessionRuntimes.ProviderKey(runtime);
            SessionProviderState? found = pools.FirstOrDefault(p => string.Equals(p.Agent, key, StringComparison.OrdinalIgnoreCase));
            return found ?? (runtime == SessionRuntimeKind.Gemini
                ? pools.FirstOrDefault(p => string.Equals(p.Agent, "gemini", StringComparison.OrdinalIgnoreCase))
                : null);
        }

        private static bool AddLeaseFindings(
            SessionLaunchRequest request,
            string ticket,
            SessionPreflightInputs inputs,
            HashSet<string> passSessions,
            List<SessionFinding> findings)
        {
            string folder = RepoFolder(request.RepoPath, "leasesDir", "temp/SPEC-TICKET.LEASES");
            IReadOnlyList<string> files = request.Scope == SessionScopeKind.Project ? SessionFiles.List(folder, "*.json")
                : ticket.Length > 0 && folder.Length > 0 ? new[] { Path.Combine(folder, ticket + ".json") }
                : Array.Empty<string>();
            bool sameTicket = false;
            foreach (string file in files)
            {
                using JsonDocument? doc = SessionFiles.TryReadJson(file);
                if (doc == null || doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }
                JsonElement lease = doc.RootElement;
                long seen = Math.Max(SessionFiles.Long(lease, "lastSeenAt"), SessionFiles.Long(lease, "claimedAt"));
                double age = seen <= 0 ? 0 : Math.Max(0, (inputs.NowUtc - DateTimeOffset.FromUnixTimeMilliseconds(seen)).TotalMinutes);
                if (age > LeaseStaleMinutes)
                {
                    continue;
                }
                string id = SessionFiles.Str(lease, "id");
                id = id.Length > 0 ? id : Path.GetFileNameWithoutExtension(file);
                string session = SessionFiles.Str(lease, "sessionId");
                string reason = SessionFiles.Str(lease, "reason");
                string host = SessionFiles.Str(lease, "host");
                bool same = ticket.Length > 0 && string.Equals(id, ticket, StringComparison.OrdinalIgnoreCase);
                sameTicket |= same;
                string holder = PassLeaseReason.IsMatch(reason) || passSessions.Contains(session) ? "robot pass" : "session";
                findings.Add(Warn(SessionFindingKind.TicketLease, same ? $"Ticket {id} is leased" : $"Active lease on {id}",
                    $"Held by {holder} '{session}'{(host.Length > 0 ? " on " + host : string.Empty)}{(reason.Length > 0 ? " (" + reason + ")" : string.Empty)}, last seen {age.ToString("0.#", CultureInfo.InvariantCulture)} min ago."));
            }
            return sameTicket;
        }

        private static bool AddWorkerFindings(string repo, string ticket, SessionPreflightInputs inputs, List<SessionFinding> findings, out bool inRepo)
        {
            bool sameTicket = false;
            inRepo = false;
            foreach (SessionWorkerState worker in inputs.Workers.Where(w => Same(w.RepoKey, repo)))
            {
                inRepo = true;
                bool same = ticket.Length > 0 && Same(worker.TicketId, ticket);
                sameTicket |= same;
                string target = worker.TicketId.Trim().Length > 0 ? worker.RepoKey + ":" + worker.TicketId : worker.RepoKey;
                findings.Add(Warn(SessionFindingKind.Worker, same ? "Robot worker running on " + ticket : "Robot worker active in " + repo,
                    $"Slot {worker.Slot} ({(worker.Agent.Length > 0 ? worker.Agent : "robot")}, pid {worker.ProcessId}) is running {target}."));
            }
            return sameTicket;
        }

        private static bool AddActiveSessionFindings(string repo, string ticket, SessionPreflightInputs inputs, List<SessionFinding> findings)
        {
            bool sameTicket = false;
            foreach (SessionActiveState session in inputs.ActiveSessions.Where(s => Same(s.RepoKey, repo)))
            {
                bool same = ticket.Length > 0 && Same(session.TicketId, ticket);
                sameTicket |= same;
                findings.Add(Warn(SessionFindingKind.ActiveSession, same ? "Active session already open on " + ticket : "Active session running in " + repo,
                    $"Session Deck tab '{session.Title}' is active{(session.TicketId.Length > 0 ? " on " + session.TicketId : string.Empty)}."));
            }
            return sameTicket;
        }

        private static void AddOccupancyFindings(
            SessionLaunchRequest request,
            string repo,
            SessionPreflightInputs inputs,
            HashSet<string> passSessions,
            List<SessionFinding> findings)
        {
            foreach (string file in SessionFiles.List(RepoFolder(request.RepoPath, "locksDir", "temp"), "*.LOCK"))
            {
                using JsonDocument? doc = SessionFiles.TryReadJson(file);
                if (doc == null)
                {
                    continue;
                }
                long acquired = SessionFiles.Long(doc.RootElement, "acquiredAt");
                if (acquired <= 0)
                {
                    continue;
                }
                double age = Math.Max(0, (inputs.NowUtc - DateTimeOffset.FromUnixTimeMilliseconds(acquired)).TotalMinutes);
                int pid = (int)Math.Clamp(SessionFiles.Long(doc.RootElement, "pid"), 0, int.MaxValue);
                if (age >= OccupancyMinutes && !inputs.IsProcessAlive(pid, 0))
                {
                    continue;
                }
                string reason = SessionFiles.Str(doc.RootElement, "reason");
                findings.Add(Warn(SessionFindingKind.LocalOccupancy, $"Repository lock held ({Path.GetFileName(file)})",
                    reason.Length > 0 ? $"Lock reason: {reason}." : $"Active lock acquired {age.ToString("0.#", CultureInfo.InvariantCulture)} min ago."));
            }

            string runFolder = inputs.PortfolioRoot.Length > 0 ? Path.Combine(inputs.PortfolioRoot, "run") : string.Empty;
            foreach (string file in SessionFiles.List(runFolder, SessionRobotHold.HoldPrefix + SessionRobotHold.FileToken(repo) + "-*.json"))
            {
                using JsonDocument? doc = SessionFiles.TryReadJson(file);
                if (doc == null || !Same(SessionFiles.Str(doc.RootElement, "repo"), repo))
                {
                    continue;
                }
                string session = SessionFiles.Str(doc.RootElement, "sessionId");
                int pid = (int)Math.Clamp(SessionFiles.Long(doc.RootElement, "pid"), 0, int.MaxValue);
                if (!inputs.IsProcessAlive(pid, SessionFiles.Long(doc.RootElement, "procStart"))
                    || inputs.ActiveSessions.Any(s => Same(s.SessionId, session)))
                {
                    continue; // A dead holder holds nothing; an open tab is already named above.
                }
                findings.Add(Warn(SessionFindingKind.LocalOccupancy, "Session hold active for " + repo, $"Manual session '{session}' is holding robots on {repo}."));
            }

            AddRecentTranscripts(request.RepoPath, repo, inputs, passSessions, findings);
        }

        private static void AddRecentTranscripts(string repoPath, string repo, SessionPreflightInputs inputs, HashSet<string> passSessions, List<SessionFinding> findings)
        {
            if (string.IsNullOrWhiteSpace(repoPath) || inputs.UserProfile.Length == 0)
            {
                return;
            }
            string folderName = NonPathCharacter.Replace(repoPath.Trim().TrimEnd('\\', '/'), "-");
            DateTime cutoff = inputs.NowUtc.UtcDateTime.AddMinutes(-OccupancyMinutes);
            foreach (string file in SessionFiles.List(Path.Combine(inputs.UserProfile, ".claude", "projects", folderName), "*.jsonl"))
            {
                string session = Path.GetFileNameWithoutExtension(file);
                if (IsRecent(file, cutoff) && !passSessions.Contains(session) && !IsRobotTranscript(file)
                    && !inputs.ActiveSessions.Any(s => Same(s.RuntimeSessionId, session)))
                {
                    findings.Add(Warn(SessionFindingKind.LocalOccupancy, "Recent manual Claude session detected",
                        $"Transcript '{session}' was active within the last {OccupancyMinutes} min in {repo}."));
                    break;
                }
            }

            foreach (string file in SessionFiles.List(Path.Combine(inputs.UserProfile, ".gemini", "sza-occupancy", folderName.ToLowerInvariant()), "*.json"))
            {
                string session = Path.GetFileNameWithoutExtension(file);
                if (passSessions.Contains(session))
                {
                    continue;
                }
                string transcript;
                using (JsonDocument? doc = SessionFiles.TryReadJson(file))
                {
                    transcript = doc == null ? string.Empty : SessionFiles.Str(doc.RootElement, "transcript");
                }
                bool hasTranscript = transcript.Length > 0 && File.Exists(transcript);
                if (IsRecent(hasTranscript ? transcript : file, cutoff) && !(hasTranscript && IsRobotTranscript(transcript)))
                {
                    findings.Add(Warn(SessionFindingKind.LocalOccupancy, "Recent manual Antigravity session detected",
                        $"Occupancy marker '{session}' was active within the last {OccupancyMinutes} min in {repo}."));
                    break;
                }
            }
        }

        private static bool IsRecent(string file, DateTime cutoffUtc)
        {
            try
            {
                return File.GetLastWriteTimeUtc(file) >= cutoffUtc;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return false;
            }
        }

        private static bool IsRobotTranscript(string file)
        {
            try
            {
                using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var head = new byte[1024];
                int read = stream.Read(head, 0, head.Length);
                return Encoding.UTF8.GetString(head, 0, read).Contains("an unattended queue pass", StringComparison.Ordinal);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return false;
            }
        }

        private static HashSet<string> ReadPassSessions(string portfolioRoot)
        {
            var result = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (portfolioRoot.Length == 0)
            {
                return result;
            }
            using JsonDocument? doc = SessionFiles.TryReadJson(Path.Combine(portfolioRoot, "run", "pass-sessions.json"));
            if (doc == null || doc.RootElement.ValueKind != JsonValueKind.Array)
            {
                return result;
            }
            foreach (JsonElement item in doc.RootElement.EnumerateArray().Where(i => i.ValueKind == JsonValueKind.String))
            {
                result.UnionWith((item.GetString() ?? string.Empty).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
            }
            return result;
        }

        private static string RepoFolder(string repoPath, string profileKey, string fallback)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return string.Empty;
            }
            string relative = fallback;
            using (JsonDocument? profile = SessionFiles.TryReadJson(Path.Combine(repoPath, ".sza-profile.json")))
            {
                if (profile != null && profile.RootElement.ValueKind == JsonValueKind.Object
                    && profile.RootElement.TryGetProperty("paths", out JsonElement paths))
                {
                    string configured = SessionFiles.Str(paths, profileKey);
                    relative = configured.Length > 0 ? configured : fallback;
                }
            }
            return Path.Combine(repoPath, relative.Replace('/', Path.DirectorySeparatorChar));
        }

        private static string Until(string lead, DateTimeOffset? moment)
        {
            return moment == null ? string.Empty : lead + moment.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
        }

        private static bool Same(string? left, string? right)
        {
            return string.Equals((left ?? string.Empty).Trim(), (right ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase);
        }

        private static SessionFinding Block(SessionFindingKind kind, string title, string detail)
        {
            return new SessionFinding(kind, SessionFindingSeverity.Blocking, title, detail);
        }

        private static SessionFinding Warn(SessionFindingKind kind, string title, string detail)
        {
            return new SessionFinding(kind, SessionFindingSeverity.Warning, title, detail);
        }
    }
}
