#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Sessions
{
    /// <summary>The session a hold marker stands for.</summary>
    public sealed class SessionHoldRequest
    {
        public string SessionId { get; set; } = string.Empty;
        public string RuntimeSessionId { get; set; } = string.Empty;
        public string RepoKey { get; set; } = string.Empty;
        public string RepoPath { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public SessionRuntimeKind Runtime { get; set; }
        public int ProcessId { get; set; }
        public bool HoldRobots { get; set; }

        /// <summary>The process goes on after the panel closes (external window, session host).</summary>
        public bool SurvivesPanel { get; set; }
    }

    /// <summary>
    /// Asks the robots of a project to yield while a manual session runs. The request is a marker file in
    /// <c>run/</c> of the portfolio root, read by <c>lib/occupancy.ps1</c> between two tickets; it counts only while
    /// the process it names is alive, so a crash never holds a project for good.
    /// </summary>
    public sealed class SessionRobotHold
    {
        public const int SchemaVersion = 1;
        public const string HoldPrefix = "session-hold-";
        public const string NoYieldPrefix = "session-noyield-";

        private const long StartToleranceTicks = 20000000L; // 2 seconds, as in occupancy.ps1

        private static readonly Regex InvalidToken = new Regex("[^A-Za-z0-9._-]+", RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private readonly object _gate = new object();
        private readonly Dictionary<string, SessionHoldRequest> _tracked = new Dictionary<string, SessionHoldRequest>(StringComparer.OrdinalIgnoreCase);
        private readonly string _portfolioRoot;

        public SessionRobotHold(string portfolioRoot)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                throw new ArgumentException("Portfolio root must not be empty.", nameof(portfolioRoot));
            }
            _portfolioRoot = portfolioRoot.Trim();
        }

        public string RunFolder => Path.Combine(_portfolioRoot, "run");

        /// <summary>Default of the checkbox: <c>yieldToOwner</c> of repos.json, on unless it is literally false.</summary>
        public static bool ReadDefault(string portfolioRoot)
        {
            using JsonDocument? doc = SessionFiles.TryReadJson(Path.Combine(portfolioRoot, "repos.json"));
            return doc == null
                || doc.RootElement.ValueKind != JsonValueKind.Object
                || !doc.RootElement.TryGetProperty("yieldToOwner", out JsonElement value)
                || value.ValueKind != JsonValueKind.False;
        }

        public static string FileToken(string? value)
        {
            string text = (value ?? string.Empty).Trim().Replace("..", "-", StringComparison.Ordinal);
            return InvalidToken.Replace(text, "-").Trim('.', '-');
        }

        public static long ProcessStartTicks(int processId)
        {
            if (processId <= 0)
            {
                return 0;
            }
            try
            {
                using Process process = Process.GetProcessById(processId);
                return process.HasExited ? 0 : process.StartTime.Ticks;
            }
            catch (Exception ex) when (ex is ArgumentException || ex is InvalidOperationException || ex is System.ComponentModel.Win32Exception)
            {
                return 0;
            }
        }

        public static bool IsProcessAlive(int processId, long startTicks)
        {
            if (processId <= 0)
            {
                return false;
            }
            try
            {
                using Process process = Process.GetProcessById(processId);
                return !process.HasExited
                    && (startTicks <= 0 || Math.Abs(process.StartTime.Ticks - startTicks) < StartToleranceTicks);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is InvalidOperationException || ex is System.ComponentModel.Win32Exception)
            {
                return false;
            }
        }

        public string HoldPath(string repoKey, string sessionId)
        {
            return Path.Combine(RunFolder, HoldPrefix + Token(repoKey, "Repository key") + "-" + Token(sessionId, "Session id") + ".json");
        }

        public string NoYieldPath(string sessionId)
        {
            return Path.Combine(RunFolder, NoYieldPrefix + Token(sessionId, "Session id") + ".json");
        }

        /// <summary>
        /// Writes the hold marker, or the opt-out marker when the owner switched the hold off. A robot pass gets
        /// neither. Returns the written path, or an empty string.
        /// </summary>
        public string Apply(SessionHoldRequest request)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            if (request.Runtime == SessionRuntimeKind.RobotPass)
            {
                return string.Empty;
            }

            string holdPath = HoldPath(request.RepoKey, request.SessionId);
            string noYieldPath = NoYieldPath(request.SessionId);
            string path = request.HoldRobots ? holdPath : noYieldPath;

            int ownerPid = Environment.ProcessId;
            long ownerStart = ProcessStartTicks(ownerPid);
            long start = ProcessStartTicks(request.ProcessId);
            bool ownProcess = start != 0 || IsProcessAlive(request.ProcessId, 0);
            var marker = new Dictionary<string, object>
            {
                ["schemaVersion"] = SchemaVersion,
                ["kind"] = request.HoldRobots ? "session-hold" : "session-noyield",
                ["repo"] = request.RepoKey.Trim(),
                ["repoPath"] = request.RepoPath.Trim(),
                ["sessionId"] = request.SessionId.Trim(),
                ["runtimeSessionId"] = request.RuntimeSessionId.Trim(),
                ["runtime"] = request.Runtime.ToString(),
                ["ticketId"] = request.TicketId.Trim(),
                ["pid"] = ownProcess ? request.ProcessId : ownerPid,
                ["procStart"] = ownProcess ? start : ownerStart,
                ["ownerPid"] = ownerPid,
                ["ownerProcStart"] = ownerStart,
                ["createdAtUtc"] = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            };

            lock (_gate)
            {
                Delete(request.HoldRobots ? noYieldPath : holdPath);
                SessionFiles.WriteText(path, JsonSerializer.Serialize(marker));
                _tracked[request.SessionId] = request;
            }
            return path;
        }

        /// <summary>Gives the project back: removes the markers of a session that has ended.</summary>
        public void Release(string sessionId)
        {
            lock (_gate)
            {
                if (_tracked.Remove((sessionId ?? string.Empty).Trim(), out SessionHoldRequest? request))
                {
                    Delete(HoldPath(request.RepoKey, request.SessionId));
                    Delete(NoYieldPath(request.SessionId));
                }
            }
        }

        /// <summary>The panel closes: sessions that end with it give their project back, the others keep their marker.</summary>
        public void ReleaseForShutdown()
        {
            string[] ending;
            lock (_gate)
            {
                ending = _tracked.Values.Where(r => !r.SurvivesPanel).Select(r => r.SessionId).ToArray();
            }
            foreach (string sessionId in ending)
            {
                Release(sessionId);
            }
        }

        /// <summary>Removes markers whose process is gone, left by a crash or by a session that outlived a panel.</summary>
        public int SweepDead()
        {
            int removed = 0;
            foreach (string file in SessionFiles.List(RunFolder, HoldPrefix + "*.json").Concat(SessionFiles.List(RunFolder, NoYieldPrefix + "*.json")))
            {
                bool dead;
                using (JsonDocument? doc = SessionFiles.TryReadJson(file))
                {
                    dead = doc != null
                        && SessionFiles.Long(doc.RootElement, "pid") > 0
                        && !IsProcessAlive((int)Math.Clamp(SessionFiles.Long(doc.RootElement, "pid"), 0, int.MaxValue), SessionFiles.Long(doc.RootElement, "procStart"));
                }
                if (dead && Delete(file))
                {
                    removed++;
                }
            }
            return removed;
        }

        private static string Token(string value, string name)
        {
            string token = FileToken(value);
            return token.Length > 0 ? token : throw new ArgumentException(name + " cannot be empty.");
        }

        private static bool Delete(string path)
        {
            try
            {
                if (!File.Exists(path))
                {
                    return false;
                }
                File.Delete(path);
                return true;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return false; // A marker that stays is harmless: readers check its process.
            }
        }
    }
}
