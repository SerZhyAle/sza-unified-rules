using System;
using System.Collections.Generic;
using System.Linq;

namespace PQShell.Modern.Data
{
    public sealed class PortfolioRepoItem
    {
        public string Key { get; set; } = string.Empty;
        public string Path { get; set; } = string.Empty;
        public bool Enabled { get; set; }
        public string Role { get; set; } = "product";
        public string PermissionMode { get; set; } = string.Empty;
        public int MaxWorkers { get; set; } = 1;
        public bool Concurrent { get; set; }
        public bool RegistryHold { get; set; }
        public bool QueueHold { get; set; }
        public bool IsHeld => RegistryHold || QueueHold;
        public long Rank { get; set; } = 100;
        public int Index { get; set; }
        public int QueuedRows { get; set; }
        public int RunnableRows { get; set; }
    }

    public sealed class PortfolioQueueRow
    {
        public const long Unscheduled = long.MaxValue;

        private static readonly HashSet<string> RunnableStatuses = new HashSet<string>(
            new[] { "Draft", "Approved", "Tactical", "In Progress", "Partial", "Broken" },
            StringComparer.Ordinal);

        public long Package { get; set; }
        public string Repo { get; set; } = string.Empty;
        public string? Id { get; set; }
        public int Line { get; set; }
        public string Status { get; set; } = string.Empty;
        public bool IsHeld { get; set; }
        public bool IsPinned { get; set; }

        public string Target => Id == null ? Repo : string.Concat(Repo, ":", Id);

        public bool IsRunnable =>
            Id != null && (string.IsNullOrEmpty(Status) || RunnableStatuses.Contains(Status));
    }

    public sealed class PortfolioQueueSnapshot
    {
        public bool Present { get; set; }
        public string Stamp { get; set; } = string.Empty;
        public List<PortfolioQueueRow> Rows { get; set; } = new List<PortfolioQueueRow>();
        public List<PortfolioQueueRow> Held { get; set; } = new List<PortfolioQueueRow>();
    }

    public sealed class PortfolioWorkerItem
    {
        public int Slot { get; set; }
        public int Pid { get; set; }
        public string StartedAt { get; set; } = string.Empty;
        public string Repository { get; set; } = string.Empty;
        public string Ticket { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string Agent { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string DrainCarry { get; set; } = string.Empty;
        public string PinnedRepo { get; set; } = string.Empty;
        public bool StrictRepo { get; set; }
        public string WorkMode { get; set; } = string.Empty;
        public string Since { get; set; } = string.Empty;
        public string Seen { get; set; } = string.Empty;
        public string Phase { get; set; } = string.Empty;
        public string StepLine { get; set; } = string.Empty;
        public string AlertLevel { get; set; } = string.Empty;
        public string AlertReason { get; set; } = string.Empty;
        public int? SeenMinutes { get; set; }
        public bool Alive { get; set; }
        public string Elapsed { get; set; } = string.Empty;

        public string FormatPinModeLabel() => FormatPinModeLabel(PinnedRepo, StrictRepo, WorkMode);

        public string FormatPinLabel() => FormatPinLabel(PinnedRepo, StrictRepo, WorkMode);

        public static string FormatPinModeLabel(string? pinnedRepo, bool strictRepo, string? workMode)
        {
            string pinned = (pinnedRepo ?? string.Empty).Trim();
            if (pinned.Length == 0)
            {
                return string.Empty;
            }
            string mode = workMode ?? string.Empty;
            if (!string.Equals(mode, "pinned", StringComparison.Ordinal)
                && !string.Equals(mode, "fallback", StringComparison.Ordinal)
                && !string.Equals(mode, "idle", StringComparison.Ordinal))
            {
                return string.Empty;
            }
            if (strictRepo && string.Equals(mode, "fallback", StringComparison.Ordinal))
            {
                return string.Empty;
            }
            if (strictRepo)
            {
                return string.Equals(mode, "idle", StringComparison.Ordinal) ? "strict, idle" : "strict, pinned";
            }
            if (string.Equals(mode, "fallback", StringComparison.Ordinal))
            {
                return "general fallback";
            }
            return mode;
        }

        public static string FormatPinLabel(string? pinnedRepo, bool strictRepo, string? workMode)
        {
            string modeLabel = FormatPinModeLabel(pinnedRepo, strictRepo, workMode);
            if (modeLabel.Length == 0)
            {
                return string.Empty;
            }
            return $"pinned={(pinnedRepo ?? string.Empty).Trim()} [{modeLabel}]";
        }

        public string Target
        {
            get
            {
                if (!string.IsNullOrEmpty(Repository) && !string.IsNullOrEmpty(Ticket))
                {
                    return string.Concat(Repository, ":", Ticket);
                }
                if (!string.IsNullOrEmpty(DrainCarry))
                {
                    return DrainCarry;
                }
                return $"slot {Slot}";
            }
        }
    }

    public sealed class PortfolioPassItem
    {
        public string Run { get; set; } = string.Empty;
        public string Pass { get; set; } = string.Empty;
        public string Repo { get; set; } = string.Empty;
        public string Id { get; set; } = string.Empty;
        public string Agent { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Complexity { get; set; } = string.Empty;
        public string StatusBefore { get; set; } = string.Empty;
        public string StatusAfter { get; set; } = string.Empty;
        public bool Moved { get; set; }
        public bool Progressed { get; set; }
        public string Outcome { get; set; } = string.Empty;
        public int ExitCode { get; set; } = -1;
        public double Seconds { get; set; }
        public double? CostUsd { get; set; }
        public string FinishedAt { get; set; } = string.Empty;
    }

    public sealed class PortfolioProviderItem
    {
        public string ProviderId { get; set; } = string.Empty;
        public string ProviderLabel { get; set; } = string.Empty;
        public string Agent { get; set; } = string.Empty;
        public int OrderPosition { get; set; }
        public bool HasRecord { get; set; }
        public string CostTier { get; set; } = string.Empty;
        public int MaxParallel { get; set; } = 1;
        public int LiveWorkers { get; set; }
        public int LimitPollMinutes { get; set; } = 30;
        public int Ceiling { get; set; } = 100;
        public bool NoOpus { get; set; }
        public int ReservePercent { get; set; }
        public bool Stopped { get; set; }
        public string StopLevel { get; set; } = string.Empty;
        public bool Held { get; set; }
        public DateTimeOffset? HoldUntil { get; set; }
        public string HoldKind { get; set; } = string.Empty;
        public string ResetSource { get; set; } = string.Empty;
        public string HoldPass { get; set; } = string.Empty;
    }

    public sealed class PortfolioTargetStop
    {
        public string Kind { get; set; } = string.Empty;
        public string Target { get; set; } = string.Empty;
        public string Level { get; set; } = "pass";
        public string By { get; set; } = string.Empty;
        public string At { get; set; } = string.Empty;
        public string Reason { get; set; } = string.Empty;
    }

    public sealed class PortfolioStopState
    {
        public bool Paused { get; set; }
        public bool GlobalStopPresent { get; set; }
        public string GlobalStopLevel { get; set; } = string.Empty;
        public List<PortfolioTargetStop> TargetStops { get; set; } = new List<PortfolioTargetStop>();

        public bool HasAnyStop => Paused || GlobalStopPresent || TargetStops.Count > 0;

        public string SummaryText
        {
            get
            {
                var parts = new List<string>();
                if (Paused)
                {
                    parts.Add("Paused");
                }
                if (GlobalStopPresent)
                {
                    string level = string.IsNullOrEmpty(GlobalStopLevel) ? "pass" : GlobalStopLevel;
                    parts.Add($"STOP ({level})");
                }
                if (TargetStops.Count > 0)
                {
                    parts.Add(string.Join(", ", TargetStops.Select(t => $"{t.Kind} {t.Target} ({t.Level})")));
                }
                return parts.Count == 0 ? "Running" : string.Join(" | ", parts);
            }
        }
    }

    public sealed class PortfolioSnapshot
    {
        public string PortfolioRoot { get; set; } = string.Empty;
        public string DataSourceName { get; set; } = string.Empty;
        public DateTimeOffset CapturedAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public string QueueOrder { get; set; } = "rank";
        public IReadOnlyList<PortfolioRepoItem> Repositories { get; set; } = Array.Empty<PortfolioRepoItem>();
        public PortfolioQueueSnapshot Queue { get; set; } = new PortfolioQueueSnapshot();
        public IReadOnlyList<PortfolioWorkerItem> Workers { get; set; } = Array.Empty<PortfolioWorkerItem>();
        public IReadOnlyList<PortfolioPassItem> RecentPasses { get; set; } = Array.Empty<PortfolioPassItem>();
        public IReadOnlyList<PortfolioProviderItem> Providers { get; set; } = Array.Empty<PortfolioProviderItem>();
        public PortfolioStopState StopState { get; set; } = new PortfolioStopState();
    }

    public sealed class PortfolioCliResult
    {
        public int ExitCode { get; set; }
        public string Output { get; set; } = string.Empty;
        public string ErrorOutput { get; set; } = string.Empty;
        public string CommandPreview { get; set; } = string.Empty;

        public bool Success => ExitCode == 0;

        public string Message =>
            (!string.IsNullOrWhiteSpace(ErrorOutput) ? ErrorOutput : Output).Trim();
    }

    public sealed class DraftSpecRequest
    {
        public string ProjectKey { get; set; } = string.Empty;
        public string Slug { get; set; } = string.Empty;
        public string TextContent { get; set; } = string.Empty;
        public string? Complexity { get; set; }
        public bool Pin { get; set; }
        public bool AllowClosedDuplicate { get; set; }
        public IReadOnlyList<string>? Attachments { get; set; }
    }

    public sealed class PortfolioReleaseChannelCell
    {
        public string Kind { get; set; } = string.Empty;
        public string Text { get; set; } = string.Empty;
        public string Tip { get; set; } = string.Empty;
        // 0 none, 1 live, 2 pending or submitted, 3 withdrawn, 4 blocked or rejected.
        public int Severity { get; set; }
        public string StatusBadge { get; set; } = string.Empty;

        public static string BadgeForSeverity(int severity)
        {
            return severity switch
            {
                1 => "[LIVE]",
                2 => "[WAIT]",
                3 => "[OFF]",
                >= 4 => "[ERR]",
                _ => string.Empty
            };
        }
    }

    public sealed class PortfolioReleaseRepoItem
    {
        public string Key { get; set; } = string.Empty;
        public string Path { get; set; } = string.Empty;
        public string Dir { get; set; } = string.Empty;
        public string CurrentRelease { get; set; } = string.Empty;
        public bool HasLedger { get; set; }
        public string ErrorText { get; set; } = string.Empty;
        public string LastBuild { get; set; } = string.Empty;
        public string LastBuildAt { get; set; } = string.Empty;
        public string BuildsTip { get; set; } = string.Empty;
        public List<string> Unpublished { get; set; } = new List<string>();
        public List<string> Warnings { get; set; } = new List<string>();
        public Dictionary<string, PortfolioReleaseChannelCell> Channels { get; set; } =
            new Dictionary<string, PortfolioReleaseChannelCell>(StringComparer.Ordinal);
    }

    public sealed class PortfolioReleasesSnapshot
    {
        public static readonly (string Kind, string Header)[] ChannelColumns =
        {
            ("github", "GitHub"),
            ("winget", "winget"),
            ("msstore", "MS Store"),
            ("play", "Play"),
            ("chrome", "Chrome"),
            ("edge", "Edge"),
            ("vscode", "VS Code"),
            ("other", "Other")
        };

        public bool Ok { get; set; }
        public string ErrorText { get; set; } = string.Empty;
        public DateTimeOffset ReadAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public bool Probed { get; set; }
        public List<PortfolioReleaseRepoItem> Repos { get; set; } = new List<PortfolioReleaseRepoItem>();

        public string BuildProbeSummary()
        {
            if (!Ok)
            {
                return string.IsNullOrWhiteSpace(ErrorText)
                    ? "[ERR] Release ledger unavailable"
                    : $"[ERR] {ErrorText}";
            }

            int withLedger = 0;
            int liveChannels = 0;
            int inFlightChannels = 0;
            int blockedChannels = 0;
            int warnings = 0;
            int errors = 0;
            int unpublished = 0;

            foreach (PortfolioReleaseRepoItem r in Repos)
            {
                if (!string.IsNullOrEmpty(r.ErrorText))
                {
                    errors++;
                }
                if (r.HasLedger)
                {
                    withLedger++;
                }
                warnings += r.Warnings.Count;
                unpublished += r.Unpublished.Count;
                foreach (PortfolioReleaseChannelCell c in r.Channels.Values)
                {
                    if (c.Severity == 1)
                    {
                        liveChannels++;
                    }
                    else if (c.Severity == 2)
                    {
                        inFlightChannels++;
                    }
                    else if (c.Severity >= 4)
                    {
                        blockedChannels++;
                    }
                }
            }

            string mode = Probed ? "Probed" : "Cached";
            var parts = new List<string>
            {
                $"{mode}: {withLedger}/{Repos.Count} ledger(s)",
                $"[LIVE] {liveChannels}"
            };
            if (inFlightChannels > 0)
            {
                parts.Add($"[WAIT] {inFlightChannels}");
            }
            if (blockedChannels > 0)
            {
                parts.Add($"[ERR] {blockedChannels} blocked");
            }
            if (unpublished > 0)
            {
                parts.Add($"[WARN] {unpublished} unpublished");
            }
            if (warnings > 0)
            {
                parts.Add($"{warnings} warning(s)");
            }
            if (errors > 0)
            {
                parts.Add($"{errors} error(s)");
            }
            return string.Join(" | ", parts);
        }
    }

    public sealed class PortfolioWalkRow
    {
        public int N { get; set; }
        public string Repo { get; set; } = string.Empty;
        public string Id { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public string Kind { get; set; } = string.Empty;
        public string State { get; set; } = string.Empty;
        public string StateText { get; set; } = string.Empty;
        public int Frees { get; set; }
        public bool Muted { get; set; }
        public bool Held { get; set; }
        public bool Pinned { get; set; }

        public string Target => string.IsNullOrEmpty(Id) ? Repo : string.Concat(Repo, ":", Id);
    }

    public sealed class PortfolioDryRunSnapshot
    {
        public bool Ok { get; set; }
        public string Order { get; set; } = "rank";
        public string ErrorText { get; set; } = string.Empty;
        public string RawText { get; set; } = string.Empty;
        public DateTimeOffset CapturedAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public List<PortfolioWalkRow> Rows { get; set; } = new List<PortfolioWalkRow>();
    }

    /// <summary>
    /// Stop file naming and precedence rules matching <c>tools/harness/portfolio/lib/stop.ps1</c>.
    /// </summary>
    public static class PqStopGrammar
    {
        public static int GetStopLevelRank(string? level)
        {
            return (level ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "drain" => 1,
                "pass" => 2,
                "halt" => 3,
                "kill" => 4,
                _ => 2
            };
        }

        public static string NormalizeStopLevel(string? level)
        {
            string norm = (level ?? string.Empty).Trim().ToLowerInvariant();
            return norm switch
            {
                "drain" or "pass" or "halt" or "kill" => norm,
                _ => "pass"
            };
        }

        public static PortfolioTargetStop? GetApplicableStop(
            PortfolioStopState? state,
            int slot = 0,
            string? repo = null,
            string? agent = null,
            string? ticket = null)
        {
            if (state == null)
            {
                return null;
            }

            PortfolioTargetStop? best = null;
            int bestRank = -1;

            if (state.GlobalStopPresent)
            {
                string gLevel = NormalizeStopLevel(state.GlobalStopLevel);
                best = new PortfolioTargetStop
                {
                    Kind = "all",
                    Target = string.Empty,
                    Level = gLevel
                };
                bestRank = GetStopLevelRank(gLevel);
            }

            string slotText = slot > 0 ? slot.ToString(System.Globalization.CultureInfo.InvariantCulture) : string.Empty;
            foreach (PortfolioTargetStop s in state.TargetStops)
            {
                bool hit = s.Kind switch
                {
                    "all" => true,
                    "worker" => slot > 0 && string.Equals(slotText, s.Target, StringComparison.Ordinal),
                    "repo" => !string.IsNullOrEmpty(repo) && string.Equals(repo, s.Target, StringComparison.Ordinal),
                    "agent" => !string.IsNullOrEmpty(agent) && string.Equals(agent, s.Target, StringComparison.Ordinal),
                    "ticket" => !string.IsNullOrEmpty(ticket) && string.Equals(ticket, s.Target, StringComparison.Ordinal),
                    _ => false
                };

                if (!hit)
                {
                    continue;
                }

                int rank = GetStopLevelRank(s.Level);
                if (best == null || rank > bestRank)
                {
                    best = s;
                    bestRank = rank;
                }
            }

            return best;
        }

        public static string FormatStopFileName(string? targetKind, string? target)
        {
            string kind = (targetKind ?? string.Empty).Trim().ToLowerInvariant();
            string cleanTarget = (target ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(kind) || kind == "all" || string.IsNullOrEmpty(cleanTarget))
            {
                return "STOP";
            }

            if (kind == "ticket")
            {
                int colon = cleanTarget.IndexOf(':');
                if (colon > 0 && colon < cleanTarget.Length - 1)
                {
                    return $"STOP-ticket__{cleanTarget.Substring(0, colon)}__{cleanTarget.Substring(colon + 1)}";
                }
                return "STOP-ticket__" + cleanTarget;
            }

            return kind switch
            {
                "worker" => "STOP-worker__" + cleanTarget,
                "repo" => "STOP-repo__" + cleanTarget,
                "agent" => "STOP-agent__" + cleanTarget,
                _ => "STOP"
            };
        }
    }
}
