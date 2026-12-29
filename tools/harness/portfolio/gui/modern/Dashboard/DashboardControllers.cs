using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Tables;

namespace PQShell.Modern.Dashboard
{
    public enum DashboardVisualTone
    {
        Neutral = 0,
        Ok = 1,
        Info = 2,
        Warning = 3,
        Danger = 4
    }

    public sealed class DashboardCue
    {
        public string Text { get; set; } = string.Empty;
        public string Badge { get; set; } = string.Empty;
        public string GlyphId { get; set; } = string.Empty;
        public DashboardVisualTone Tone { get; set; } = DashboardVisualTone.Neutral;
    }

    public static class PqDashboardTableIds
    {
        public const string Projects = "projects";
        public const string Queue = "queue";
        public const string Releases = "releases";
        public const string Workers = "workers";
        public const string RecentPasses = "recent-passes";

        public static readonly string[] All =
        {
            Projects,
            Queue,
            Releases,
            Workers,
            RecentPasses
        };
    }

    /// <summary>
    /// Shared pure-.NET column metadata factories for the five core dashboard tables so UI hosts
    /// and fast persistence tests share one schema.
    /// </summary>
    public static class PqDashboardColumns
    {
        public static PqTableColumnMeta[] GetProjectsColumns() => new[]
        {
            new PqTableColumnMeta { Id = "key", Header = "Project", Required = true, MinWidth = 90, MaxWidth = 280, DefaultWidth = 140, Priority = 1 },
            new PqTableColumnMeta { Id = "order", Header = "#", MinWidth = 42, MaxWidth = 80, DefaultWidth = 50, Priority = 2 },
            new PqTableColumnMeta { Id = "state", Header = "Status", MinWidth = 95, MaxWidth = 240, DefaultWidth = 140, Priority = 3 },
            new PqTableColumnMeta { Id = "queued", Header = "Queued", MinWidth = 65, MaxWidth = 120, DefaultWidth = 80, Priority = 4 },
            new PqTableColumnMeta { Id = "runnable", Header = "Ready", MinWidth = 65, MaxWidth = 120, DefaultWidth = 80, Priority = 5 },
            new PqTableColumnMeta { Id = "role", Header = "Role", MinWidth = 70, MaxWidth = 160, DefaultWidth = 95, DefaultVisible = false },
            new PqTableColumnMeta { Id = "path", Header = "Folder", MinWidth = 120, MaxWidth = 520, DefaultWidth = 260, DefaultVisible = false, LtrValue = true }
        };

        /// <summary>
        /// The Projects table of the Dashboard: the column set of the original control panel, all visible.
        /// Its state is kept under the Dashboard's own context, so Project Workspace keeps its short set.
        /// </summary>
        public static PqTableColumnMeta[] GetDashboardProjectsColumns() => new[]
        {
            new PqTableColumnMeta { Id = "order", Header = "#", MinWidth = 36, MaxWidth = 80, DefaultWidth = 42, Priority = 3 },
            new PqTableColumnMeta { Id = "key", Header = "Project", Required = true, MinWidth = 118, MaxWidth = 280, DefaultWidth = 130, Priority = 1 },
            new PqTableColumnMeta { Id = "release", Header = "Release", MinWidth = 55, MaxWidth = 110, DefaultWidth = 64, Priority = 9 },
            new PqTableColumnMeta { Id = "state", Header = "Status", MinWidth = 132, MaxWidth = 240, DefaultWidth = 140, Priority = 2 },
            new PqTableColumnMeta { Id = "queued", Header = "Queued", MinWidth = 58, MaxWidth = 120, DefaultWidth = 66, Priority = 4 },
            new PqTableColumnMeta { Id = "runnable", Header = "Ready", MinWidth = 52, MaxWidth = 120, DefaultWidth = 60, Priority = 5 },
            new PqTableColumnMeta { Id = "questions", Header = "Questions", MinWidth = 62, MaxWidth = 120, DefaultWidth = 74, Priority = 6 },
            new PqTableColumnMeta { Id = "manualTests", Header = "Manual test", MinWidth = 66, MaxWidth = 130, DefaultWidth = 82, Priority = 7 },
            new PqTableColumnMeta { Id = "external", Header = "External", MinWidth = 58, MaxWidth = 120, DefaultWidth = 68, Priority = 10 },
            new PqTableColumnMeta { Id = "blocked", Header = "Blocked", MinWidth = 56, MaxWidth = 120, DefaultWidth = 66, Priority = 11 },
            new PqTableColumnMeta { Id = "toVerify", Header = "To verify", MinWidth = 60, MaxWidth = 120, DefaultWidth = 70, Priority = 8 },
            new PqTableColumnMeta { Id = "lastBuild", Header = "Last build", MinWidth = 80, MaxWidth = 240, DefaultWidth = 110, Priority = 12 },
            new PqTableColumnMeta { Id = "github", Header = "GitHub", MinWidth = 75, MaxWidth = 240, DefaultWidth = 100, Priority = 13 },
            new PqTableColumnMeta { Id = "role", Header = "Role", MinWidth = 70, MaxWidth = 160, DefaultWidth = 95, DefaultVisible = false },
            new PqTableColumnMeta { Id = "path", Header = "Folder", MinWidth = 120, MaxWidth = 520, DefaultWidth = 260, DefaultVisible = false, LtrValue = true }
        };

        public static PqTableColumnMeta[] GetQueueColumns() => new[]
        {
            new PqTableColumnMeta { Id = "target", Header = "Target", Required = true, MinWidth = 120, MaxWidth = 360, DefaultWidth = 200, Priority = 1 },
            new PqTableColumnMeta { Id = "pos", Header = "#", MinWidth = 42, MaxWidth = 80, DefaultWidth = 52, Priority = 2 },
            new PqTableColumnMeta { Id = "package", Header = "Pkg", MinWidth = 55, MaxWidth = 110, DefaultWidth = 68, Priority = 3 },
            new PqTableColumnMeta { Id = "status", Header = "Status", MinWidth = 85, MaxWidth = 180, DefaultWidth = 115, Priority = 4 },
            new PqTableColumnMeta { Id = "state", Header = "State", MinWidth = 105, MaxWidth = 260, DefaultWidth = 155, Priority = 5 },
            new PqTableColumnMeta { Id = "title", Header = "Title", MinWidth = 120, MaxWidth = 480, DefaultWidth = 230, DefaultVisible = false },
            new PqTableColumnMeta { Id = "frees", Header = "Unblocks", MinWidth = 65, MaxWidth = 110, DefaultWidth = 78, DefaultVisible = false },
            new PqTableColumnMeta { Id = "line", Header = "Line", MinWidth = 50, MaxWidth = 90, DefaultWidth = 60, DefaultVisible = false }
        };

        public static PqTableColumnMeta[] GetReleasesColumns() => new[]
        {
            new PqTableColumnMeta { Id = "repo", Header = "Project", Required = true, MinWidth = 90, MaxWidth = 260, DefaultWidth = 135, Priority = 1 },
            new PqTableColumnMeta { Id = "release", Header = "Release", MinWidth = 60, MaxWidth = 110, DefaultWidth = 72, Priority = 2 },
            new PqTableColumnMeta { Id = "lastBuild", Header = "Last build", MinWidth = 95, MaxWidth = 240, DefaultWidth = 135, Priority = 3 },
            new PqTableColumnMeta { Id = "builtAt", Header = "Built", MinWidth = 80, MaxWidth = 130, DefaultWidth = 92, Priority = 4 },
            new PqTableColumnMeta { Id = "github", Header = "GitHub", MinWidth = 85, MaxWidth = 240, DefaultWidth = 115, Priority = 5 },
            new PqTableColumnMeta { Id = "winget", Header = "winget", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = true },
            new PqTableColumnMeta { Id = "msstore", Header = "MS Store", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = false },
            new PqTableColumnMeta { Id = "play", Header = "Play", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = false },
            new PqTableColumnMeta { Id = "chrome", Header = "Chrome", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = false },
            new PqTableColumnMeta { Id = "edge", Header = "Edge", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = false },
            new PqTableColumnMeta { Id = "vscode", Header = "VS Code", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, DefaultVisible = false },
            new PqTableColumnMeta { Id = "other", Header = "Other", MinWidth = 80, MaxWidth = 240, DefaultWidth = 115, DefaultVisible = false }
        };

        public static PqTableColumnMeta[] GetWorkersColumns() => new[]
        {
            new PqTableColumnMeta { Id = "slot", Header = "Slot", Required = true, MinWidth = 50, MaxWidth = 90, DefaultWidth = 60, Priority = 1 },
            new PqTableColumnMeta { Id = "state", Header = "State", MinWidth = 85, MaxWidth = 180, DefaultWidth = 115, Priority = 2 },
            new PqTableColumnMeta { Id = "target", Header = "Target", MinWidth = 110, MaxWidth = 280, DefaultWidth = 185, Priority = 3 },
            new PqTableColumnMeta { Id = "agent", Header = "Provider", MinWidth = 90, MaxWidth = 240, DefaultWidth = 145, Priority = 4 },
            new PqTableColumnMeta { Id = "elapsed", Header = "Running", MinWidth = 70, MaxWidth = 130, DefaultWidth = 88, Priority = 5 },
            new PqTableColumnMeta { Id = "seen", Header = "Last seen", MinWidth = 70, MaxWidth = 130, DefaultWidth = 88, DefaultVisible = false },
            new PqTableColumnMeta { Id = "title", Header = "Title", MinWidth = 110, MaxWidth = 420, DefaultWidth = 210, DefaultVisible = false },
            new PqTableColumnMeta { Id = "pid", Header = "PID", MinWidth = 55, MaxWidth = 110, DefaultWidth = 70, DefaultVisible = false }
        };

        public static PqTableColumnMeta[] GetRecentPassesColumns() => new[]
        {
            new PqTableColumnMeta { Id = "ticket", Header = "Ticket", Required = true, MinWidth = 110, MaxWidth = 280, DefaultWidth = 170, Priority = 1 },
            new PqTableColumnMeta { Id = "outcome", Header = "Outcome", MinWidth = 95, MaxWidth = 200, DefaultWidth = 130, Priority = 2 },
            new PqTableColumnMeta { Id = "move", Header = "Status move", MinWidth = 110, MaxWidth = 280, DefaultWidth = 165, Priority = 3 },
            new PqTableColumnMeta { Id = "agent", Header = "Model", MinWidth = 90, MaxWidth = 240, DefaultWidth = 150, Priority = 4 },
            new PqTableColumnMeta { Id = "seconds", Header = "Duration (s)", MinWidth = 75, MaxWidth = 130, DefaultWidth = 92, Priority = 5 },
            new PqTableColumnMeta { Id = "cost", Header = "Cost", MinWidth = 55, MaxWidth = 110, DefaultWidth = 68, DefaultVisible = false },
            new PqTableColumnMeta { Id = "exitCode", Header = "Exit", MinWidth = 48, MaxWidth = 90, DefaultWidth = 56, DefaultVisible = false },
            new PqTableColumnMeta { Id = "finished", Header = "Finished", MinWidth = 105, MaxWidth = 200, DefaultWidth = 140, DefaultVisible = false, LtrValue = true }
        };

        /// <summary>Turns optional columns on by default for a host with room for them.</summary>
        public static void ShowByDefault(PqTableColumnMeta[] columns, params string[] ids)
        {
            foreach (PqTableColumnMeta column in columns)
            {
                if (Array.IndexOf(ids, column.Id) >= 0)
                {
                    column.DefaultVisible = true;
                    column.Priority = columns.Length;
                }
            }
        }

        public static PqTableColumnMeta[] GetColumnsForTable(string tableId)
        {
            return tableId switch
            {
                PqDashboardTableIds.Projects => GetProjectsColumns(),
                PqDashboardTableIds.Queue => GetQueueColumns(),
                PqDashboardTableIds.Releases => GetReleasesColumns(),
                PqDashboardTableIds.Workers => GetWorkersColumns(),
                PqDashboardTableIds.RecentPasses => GetRecentPassesColumns(),
                _ => throw new ArgumentException($"Unknown dashboard table id '{tableId}'.", nameof(tableId))
            };
        }
    }

    public static class PqDashboardFormatters
    {
        public static DashboardCue FormatProjectStatus(PortfolioRepoItem repo)
        {
            if (repo == null)
            {
                return new DashboardCue { Text = "-", GlyphId = "status.info", Tone = DashboardVisualTone.Neutral };
            }

            if (repo.IsHeld)
            {
                return new DashboardCue
                {
                    Badge = "[HELD]",
                    Text = repo.RegistryHold ? "[HELD] Held (reg)" : "[HELD] Held",
                    GlyphId = "status.locked",
                    Tone = DashboardVisualTone.Warning
                };
            }
            if (!repo.Enabled)
            {
                return new DashboardCue
                {
                    Badge = "[OFF]",
                    Text = "[OFF] Disabled",
                    GlyphId = "status.info",
                    Tone = DashboardVisualTone.Neutral
                };
            }
            if (string.IsNullOrWhiteSpace(repo.PermissionMode))
            {
                return new DashboardCue
                {
                    Badge = "[ERR]",
                    Text = "[ERR] No permissionMode",
                    GlyphId = "status.error",
                    Tone = DashboardVisualTone.Danger
                };
            }
            return new DashboardCue
            {
                Badge = "[ON]",
                Text = "Active",
                GlyphId = "status.ok",
                Tone = DashboardVisualTone.Ok
            };
        }

        public static DashboardCue FormatQueueRowState(PortfolioQueueRow row, PortfolioWalkRow? walkRow, bool repoHeld)
        {
            bool isHeld = row.IsHeld || repoHeld || (walkRow != null && walkRow.Held);
            if (isHeld)
            {
                return new DashboardCue
                {
                    Badge = "[HELD]",
                    Text = row.IsHeld ? "[HELD] Held (row)" : (repoHeld ? "[HELD] Held (project)" : "[HELD] Held"),
                    GlyphId = "status.locked",
                    Tone = DashboardVisualTone.Warning
                };
            }

            bool isPinned = row.IsPinned || (walkRow != null && walkRow.Pinned);
            if (isPinned)
            {
                string detail = walkRow != null && !string.IsNullOrEmpty(walkRow.StateText) ? walkRow.StateText : "Pinned";
                return new DashboardCue
                {
                    Badge = "[PIN]",
                    Text = $"[PIN] {detail}",
                    GlyphId = "action.pin",
                    Tone = DashboardVisualTone.Info
                };
            }

            if (walkRow != null)
            {
                if (string.Equals(walkRow.State, "planned", StringComparison.OrdinalIgnoreCase))
                {
                    return new DashboardCue
                    {
                        Badge = "[NEXT]",
                        Text = $"[NEXT] {(string.IsNullOrEmpty(walkRow.StateText) ? "Planned" : walkRow.StateText)}",
                        GlyphId = "status.ok",
                        Tone = DashboardVisualTone.Ok
                    };
                }
                return new DashboardCue
                {
                    Badge = "[WAIT]",
                    Text = string.IsNullOrEmpty(walkRow.StateText) ? "[WAIT] Waiting" : $"[WAIT] {walkRow.StateText}",
                    GlyphId = "status.info",
                    Tone = DashboardVisualTone.Neutral
                };
            }

            if (row.IsRunnable)
            {
                return new DashboardCue
                {
                    Badge = "[NEXT]",
                    Text = "[NEXT] Ready",
                    GlyphId = "status.ok",
                    Tone = DashboardVisualTone.Ok
                };
            }

            return new DashboardCue
            {
                Badge = "[WAIT]",
                Text = "[WAIT] Waiting",
                GlyphId = "status.info",
                Tone = DashboardVisualTone.Neutral
            };
        }

        public static DashboardCue FormatReleaseCell(PortfolioReleaseChannelCell? cell)
        {
            if (cell == null || string.IsNullOrWhiteSpace(cell.Text))
            {
                return new DashboardCue { Text = "-", GlyphId = "status.info", Tone = DashboardVisualTone.Neutral };
            }

            string badge = string.IsNullOrEmpty(cell.StatusBadge)
                ? PortfolioReleaseChannelCell.BadgeForSeverity(cell.Severity)
                : cell.StatusBadge;

            return cell.Severity switch
            {
                1 => new DashboardCue { Badge = badge, Text = $"{badge} {cell.Text}".Trim(), GlyphId = "status.ok", Tone = DashboardVisualTone.Ok },
                2 => new DashboardCue { Badge = badge, Text = $"{badge} {cell.Text}".Trim(), GlyphId = "status.warning", Tone = DashboardVisualTone.Warning },
                3 => new DashboardCue { Badge = badge, Text = $"{badge} {cell.Text}".Trim(), GlyphId = "status.warning", Tone = DashboardVisualTone.Warning },
                >= 4 => new DashboardCue { Badge = badge, Text = $"{badge} {cell.Text}".Trim(), GlyphId = "status.error", Tone = DashboardVisualTone.Danger },
                _ => new DashboardCue { Badge = string.Empty, Text = cell.Text, GlyphId = "status.info", Tone = DashboardVisualTone.Neutral }
            };
        }

        public static DashboardCue FormatWorkerState(PortfolioWorkerItem worker, PortfolioStopState? stopState)
        {
            PortfolioTargetStop? applicable = PqStopGrammar.GetApplicableStop(
                stopState,
                slot: worker.Slot,
                repo: worker.Repository,
                agent: worker.Agent,
                ticket: worker.Target);

            if (applicable != null)
            {
                string level = PqStopGrammar.NormalizeStopLevel(applicable.Level);
                DashboardVisualTone tone = level == "halt" || level == "kill"
                    ? DashboardVisualTone.Danger
                    : DashboardVisualTone.Warning;
                return new DashboardCue
                {
                    Badge = $"[STOP:{level}]",
                    Text = $"[STOP:{level}] Stopping",
                    GlyphId = "action.stop",
                    Tone = tone
                };
            }

            if (!worker.Alive)
            {
                return new DashboardCue
                {
                    Badge = "[DEAD]",
                    Text = "[DEAD] Dead",
                    GlyphId = "status.error",
                    Tone = DashboardVisualTone.Neutral
                };
            }

            bool isIdle = string.IsNullOrEmpty(worker.Repository) && string.IsNullOrEmpty(worker.DrainCarry);
            if (isIdle)
            {
                return new DashboardCue
                {
                    Badge = "[IDLE]",
                    Text = "[IDLE] Idle",
                    GlyphId = "status.info",
                    Tone = DashboardVisualTone.Neutral
                };
            }

            return new DashboardCue
            {
                Badge = "[RUN]",
                Text = "[RUN] Alive",
                GlyphId = "status.ok",
                Tone = DashboardVisualTone.Ok
            };
        }

        public static DashboardCue FormatWorkerBanner(PortfolioStopState? stopState, IReadOnlyList<PortfolioWorkerItem>? workers)
        {
            int liveCount = workers == null ? 0 : workers.Count(w => w.Alive);
            bool paused = stopState != null && stopState.Paused;
            bool globalStop = stopState != null && stopState.GlobalStopPresent;
            int targetStops = stopState == null ? 0 : stopState.TargetStops.Count;
            string pauseTag = paused ? " [PAUSED]" : string.Empty;
            string targetTag = targetStops > 0 ? $" [+{targetStops} target stop]" : string.Empty;

            if (globalStop)
            {
                string level = string.IsNullOrEmpty(stopState!.GlobalStopLevel) ? "pass" : stopState.GlobalStopLevel;
                string text = liveCount > 0
                    ? $"[STOP] STOP ({level}) - draining {liveCount} worker(s)..{pauseTag}{targetTag}"
                    : $"[STOP] STOPPED ({level}) - next start clears it{pauseTag}{targetTag}";
                return new DashboardCue
                {
                    Badge = "[STOP]",
                    Text = text,
                    GlyphId = "action.stop",
                    Tone = DashboardVisualTone.Danger
                };
            }

            if (paused)
            {
                string detail = liveCount > 0
                    ? $"{liveCount} worker(s) finishing pass (Resume to continue)"
                    : "Resume to continue";
                return new DashboardCue
                {
                    Badge = "[PAUSED]",
                    Text = $"[PAUSED] {detail}{targetTag}",
                    GlyphId = "action.pause",
                    Tone = DashboardVisualTone.Warning
                };
            }

            if (liveCount > 0)
            {
                return new DashboardCue
                {
                    Badge = "[ACTIVE]",
                    Text = $"[ACTIVE] {liveCount} worker(s) running{targetTag}",
                    GlyphId = "status.ok",
                    Tone = DashboardVisualTone.Ok
                };
            }

            return new DashboardCue
            {
                Badge = "[READY]",
                Text = $"[READY] No workers running{targetTag}",
                GlyphId = "status.info",
                Tone = DashboardVisualTone.Neutral
            };
        }

        public static string FormatAgentModel(string? agent, string? model)
        {
            string a = agent ?? string.Empty;
            string m = model ?? string.Empty;
            if (a.Length > 0 && m.StartsWith(a + "-", StringComparison.OrdinalIgnoreCase))
            {
                m = m.Substring(a.Length + 1);
            }
            if (a.Length > 0 && m.Length > 0)
            {
                return $"{a}/{m}";
            }
            return m.Length > 0 ? m : a;
        }

        public static string ClassifyPassOutcome(string? outcome, bool moved)
        {
            string norm = (outcome ?? string.Empty).Trim().ToLowerInvariant();
            if (norm == "ok" || norm == "moved" || norm == "cross-audit-pass" || (norm.Length == 0 && moved))
            {
                return "success";
            }
            if (norm == "self-yield" || norm == "drift-requeue" || norm == "cross-audit-bounce" || norm == "ceiling-hit"
                || norm == "limit-hit" || norm == "idle-stall" || norm == "drained")
            {
                return "warning";
            }
            if (norm == "no-op" || norm == "skipped" || norm == "neutral")
            {
                return "neutral";
            }
            return "danger";
        }

        public static DashboardCue FormatPassOutcome(string? outcome, bool moved)
        {
            string label = string.IsNullOrWhiteSpace(outcome) ? (moved ? "moved" : "unmoved") : outcome.Trim();
            return ClassifyPassOutcome(outcome, moved) switch
            {
                "success" => new DashboardCue { Badge = "[OK]", Text = $"[OK] {label}", GlyphId = "status.ok", Tone = DashboardVisualTone.Ok },
                "warning" => new DashboardCue { Badge = "[WARN]", Text = $"[WARN] {label}", GlyphId = "status.warning", Tone = DashboardVisualTone.Warning },
                "neutral" => new DashboardCue { Badge = "[INFO]", Text = $"[INFO] {label}", GlyphId = "status.info", Tone = DashboardVisualTone.Neutral },
                _ => new DashboardCue { Badge = "[FAIL]", Text = $"[FAIL] {label}", GlyphId = "status.error", Tone = DashboardVisualTone.Danger }
            };
        }

        public static string BuildPinRankNotice(string? target, string? queueOrder, IEnumerable<string>? higherRankedActiveProjects)
        {
            if (string.IsNullOrWhiteSpace(target))
            {
                return string.Empty;
            }
            if (string.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase))
            {
                return string.Empty;
            }
            int colon = target.IndexOf(':');
            if (colon <= 0)
            {
                return string.Empty;
            }
            string repoKey = target.Substring(0, colon);
            string[] higher = (higherRankedActiveProjects ?? Array.Empty<string>())
                .Where(k => !string.IsNullOrWhiteSpace(k))
                .ToArray();
            if (higher.Length == 0)
            {
                return string.Empty;
            }
            return $"Pinned {target} at the top of '{repoKey}'. Because the portfolio runs in project-rank order, higher-ranked project(s) ({string.Join(", ", higher)}) still run first. Use Run now for an immediate pass, move '{repoKey}' up, or switch to list order ('pq order list').";
        }

        public static string BuildMoveRankNotice(string? target, string? queueOrder)
        {
            if (string.IsNullOrWhiteSpace(target))
            {
                return string.Empty;
            }
            if (string.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase))
            {
                return string.Empty;
            }
            string cleanTarget = target.Trim();
            return $"Reordered {cleanTarget} in the queue file. Because the portfolio runs in project-rank order ('order=rank'), cross-project reordering only affects order within each project until list order ('pq order list') is enabled.";
        }

        public static string FormatSteerConsoleOutput(string? verb, string? target, string? rawOutput)
        {
            string text = FilePortfolioDataService.StripAnsi(rawOutput).Trim();
            if (string.Equals(verb, "release", StringComparison.OrdinalIgnoreCase)
                && !string.IsNullOrWhiteSpace(target)
                && !target.Contains(':'))
            {
                if (text.IndexOf("is not held", StringComparison.OrdinalIgnoreCase) >= 0
                    || text.IndexOf("no change", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return text;
                }
                return $"Released hold on project '{target}'. Workers can pick its tickets again; queue synced.";
            }
            return string.IsNullOrEmpty(text) ? $"pq {verb} {target}: done" : text;
        }
    }

    public sealed class DashboardSteeringState
    {
        public string SelectedTarget { get; set; } = string.Empty;
        public string SelectedRepoKey { get; set; } = string.Empty;
        public string SelectedTicketId { get; set; } = string.Empty;
        public string LastPinRankNotice { get; set; } = string.Empty;
        public PortfolioDryRunSnapshot? LastDryRun { get; set; }
        public PortfolioReleasesSnapshot? LastReleases { get; set; }

        public event EventHandler? Changed;

        public void SelectProject(string? repoKey)
        {
            string clean = (repoKey ?? string.Empty).Trim();
            SelectedRepoKey = clean;
            SelectedTicketId = string.Empty;
            SelectedTarget = clean;
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void SelectTicket(string? repoKey, string? ticketId)
        {
            string repo = (repoKey ?? string.Empty).Trim();
            string ticket = (ticketId ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(repo))
            {
                return;
            }
            SelectedRepoKey = repo;
            SelectedTicketId = ticket;
            SelectedTarget = string.IsNullOrEmpty(ticket) ? repo : string.Concat(repo, ":", ticket);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void SelectFromQueueRow(PortfolioQueueRow? row)
        {
            if (row == null)
            {
                return;
            }
            SelectTicket(row.Repo, row.Id);
        }

        public void DismissPinNotice()
        {
            if (string.IsNullOrEmpty(LastPinRankNotice))
            {
                return;
            }
            LastPinRankNotice = string.Empty;
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void SetPinNotice(string? message)
        {
            LastPinRankNotice = message ?? string.Empty;
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public bool ResolveTarget(
            string? rawTarget,
            IReadOnlyList<PortfolioRepoItem>? repos,
            bool requireTicket,
            out string resolvedTarget,
            out string errorMessage)
        {
            resolvedTarget = string.Empty;
            errorMessage = string.Empty;
            string input = string.IsNullOrWhiteSpace(rawTarget) ? SelectedTarget.Trim() : rawTarget.Trim();

            if (input.Length == 0)
            {
                errorMessage = requireTicket
                    ? "Enter a ticket ('repo:ticket') or select a queued ticket row first."
                    : "Enter a target ('repo' or 'repo:ticket') or select a row first.";
                return false;
            }

            if (!input.Contains(':'))
            {
                bool isProject = repos != null && repos.Any(r => string.Equals(r.Key, input, StringComparison.Ordinal));
                if (isProject)
                {
                    if (requireTicket)
                    {
                        errorMessage = $"This action requires a single ticket ('repo:ticket'); '{input}' names a whole project.";
                        return false;
                    }
                    resolvedTarget = input;
                    return true;
                }

                if (string.IsNullOrEmpty(SelectedRepoKey))
                {
                    errorMessage = $"'{input}' is not a registered project key - use 'repo:ticket', or select a project first.";
                    return false;
                }
                input = string.Concat(SelectedRepoKey, ":", input);
            }

            int colon = input.IndexOf(':');
            if (colon <= 0 || colon == input.Length - 1 || input.IndexOf(':', colon + 1) >= 0 || input.Contains(' '))
            {
                errorMessage = $"'{input}' is not a valid target - use 'repo:ticket'.";
                return false;
            }

            resolvedTarget = input;
            SelectedRepoKey = input.Substring(0, colon);
            SelectedTicketId = input.Substring(colon + 1);
            SelectedTarget = input;
            return true;
        }
    }

    /// <summary>
    /// Coordinates dashboard steering mutations and owner worker controls over
    /// <see cref="IPortfolioDataService"/>, logging every ANSI-stripped outcome to
    /// <see cref="CommandLogConsoleController"/>. Owner controls (pause/resume/stop) bypass
    /// <see cref="IsCliBusy"/> so a slow read never blocks stopping workers.
    /// </summary>
    public enum OpenPortfolioQueueOutcome
    {
        Opened = 0,
        Initialized = 1,
        Cancelled = 2,
        Failed = 3
    }

    public sealed class OpenPortfolioQueueResult
    {
        public OpenPortfolioQueueOutcome Outcome { get; set; }
        public string QueuePath { get; set; } = string.Empty;
        public bool FileExisted { get; set; }
        public bool UsedInit { get; set; }
        public PortfolioCliResult? CliResult { get; set; }
        public string Message { get; set; } = string.Empty;
        public bool Succeeded => Outcome == OpenPortfolioQueueOutcome.Opened || Outcome == OpenPortfolioQueueOutcome.Initialized;
    }

    public sealed class DashboardActionCoordinator
    {
        private readonly IPortfolioDataService _dataService;
        private readonly CommandLogConsoleController _console;
        private readonly DashboardSteeringState _steering;
        private int _cliBusyFlag;

        public DashboardActionCoordinator(
            IPortfolioDataService dataService,
            CommandLogConsoleController console,
            DashboardSteeringState steering)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _console = console ?? throw new ArgumentNullException(nameof(console));
            _steering = steering ?? throw new ArgumentNullException(nameof(steering));
        }

        public IPortfolioDataService DataService => _dataService;
        public CommandLogConsoleController Console => _console;
        public DashboardSteeringState Steering => _steering;
        public bool IsCliBusy => Volatile.Read(ref _cliBusyFlag) != 0;

        public async Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default)
        {
            _console.Append("Pausing: no worker launches a new pass, passes in flight finish ('pq pause')..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.PauseAsync(ct).ConfigureAwait(false);
            _console.AppendCliResult("pq pause", res);
            return res;
        }

        public async Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default)
        {
            _console.Append("Resuming ('pq resume')..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.ResumeAsync(ct).ConfigureAwait(false);
            _console.AppendCliResult("pq resume", res);
            return res;
        }

        public async Task<PortfolioCliResult> StopPortfolioAsync(string level = "pass", CancellationToken ct = default)
        {
            string norm = PqStopGrammar.NormalizeStopLevel(level);
            _console.Append($"Requesting portfolio stop ('pq stop -Level {norm}')..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.StopAsync(norm, null, null, ct).ConfigureAwait(false);
            _console.AppendCliResult($"pq stop -Level {norm}", res);
            return res;
        }

        public async Task<PortfolioCliResult> StopTargetAsync(string level, string targetKind, string target, CancellationToken ct = default)
        {
            string norm = PqStopGrammar.NormalizeStopLevel(level);
            string stopFile = PqStopGrammar.FormatStopFileName(targetKind, target);
            _console.Append($"Requesting target stop {stopFile} ('pq stop -Level {norm} -{targetKind} {target}')..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.StopAsync(norm, targetKind, target, ct).ConfigureAwait(false);
            _console.AppendCliResult($"pq stop {stopFile}", res);
            return res;
        }

        public async Task<PortfolioCliResult> CancelTargetStopAsync(string targetKind, string target, CancellationToken ct = default)
        {
            string stopFile = PqStopGrammar.FormatStopFileName(targetKind, target);
            _console.Append($"Cancelling target stop {stopFile} ('pq stop -Cancel -{targetKind} {target}')..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.CancelStopAsync(targetKind, target, ct).ConfigureAwait(false);
            _console.AppendCliResult($"pq stop -Cancel {stopFile}", res);
            return res;
        }

        public Task<PortfolioCliResult> HoldOrReleaseRepoAsync(string repoKey, bool hold, CancellationToken ct = default)
        {
            string verb = hold ? "hold" : "release";
            return RunCliGuardedAsync($"pq {verb} {repoKey}", async () =>
            {
                PortfolioCliResult res = await _dataService.HoldTargetAsync(repoKey, hold, ct).ConfigureAwait(false);
                if (res.Success)
                {
                    _console.Append(PqDashboardFormatters.FormatSteerConsoleOutput(verb, repoKey, res.Output), CommandLogTone.Success);
                }
                else
                {
                    _console.AppendCliResult($"pq {verb} {repoKey}", res);
                }
                return res;
            }, logResultAutomatically: false);
        }

        public async Task<PortfolioCliResult> SteerPinTopAsync(
            string? rawTarget,
            IReadOnlyList<PortfolioRepoItem>? repos,
            string? queueOrder,
            CancellationToken ct = default)
        {
            if (!_steering.ResolveTarget(rawTarget, repos, requireTicket: true, out string target, out string err))
            {
                _console.Append(err, CommandLogTone.Warning);
                return new PortfolioCliResult { ExitCode = 2, ErrorOutput = err };
            }

            int colon = target.IndexOf(':');
            string repoKey = target.Substring(0, colon);
            string ticketId = target.Substring(colon + 1);

            PortfolioCliResult res = await RunCliGuardedAsync($"pq pin {target}", async () =>
            {
                PortfolioCliResult r = await _dataService.PinTicketAsync(repoKey, ticketId, pin: true, ct).ConfigureAwait(false);
                return r;
            }).ConfigureAwait(false);

            if (res.Success)
            {
                var higher = new List<string>();
                if (repos != null)
                {
                    foreach (PortfolioRepoItem item in repos)
                    {
                        if (string.Equals(item.Key, repoKey, StringComparison.Ordinal))
                        {
                            break;
                        }
                        if (item.Enabled && !item.IsHeld)
                        {
                            higher.Add(item.Key);
                        }
                    }
                }
                string notice = PqDashboardFormatters.BuildPinRankNotice(target, queueOrder, higher);
                _steering.SetPinNotice(notice);
                if (!string.IsNullOrEmpty(notice))
                {
                    _console.Append("Note: " + notice, CommandLogTone.Warning);
                }
            }
            return res;
        }

        public Task<PortfolioCliResult> SteerUnpinAsync(string repoKey, string ticketId, CancellationToken ct = default)
        {
            string target = $"{repoKey}:{ticketId}";
            return RunCliGuardedAsync($"pq unpin {target}", () => _dataService.PinTicketAsync(repoKey, ticketId, pin: false, ct));
        }

        public async Task<PortfolioCliResult> SteerMoveRowAsync(
            string target,
            string mode,
            string? anchorTarget = null,
            string? queueOrder = null,
            CancellationToken ct = default)
        {
            string label = string.IsNullOrWhiteSpace(anchorTarget)
                ? $"pq move {target} -{mode}"
                : $"pq move {target} -{mode} {anchorTarget}";
            PortfolioCliResult res = await RunCliGuardedAsync(
                label,
                () => _dataService.MoveQueueRowAsync(target, mode, anchorTarget, ct)).ConfigureAwait(false);
            if (res.Success)
            {
                string notice = PqDashboardFormatters.BuildMoveRankNotice(target, queueOrder);
                if (!string.IsNullOrEmpty(notice))
                {
                    _steering.SetPinNotice(notice);
                    _console.Append("Note: " + notice, CommandLogTone.Warning);
                }
            }
            return res;
        }

        public Task<PortfolioCliResult> SteerHoldAsync(string? rawTarget, IReadOnlyList<PortfolioRepoItem>? repos, CancellationToken ct = default)
        {
            return SteerHoldOrReleaseAsync(rawTarget, repos, hold: true, ct);
        }

        public Task<PortfolioCliResult> SteerReleaseAsync(string? rawTarget, IReadOnlyList<PortfolioRepoItem>? repos, CancellationToken ct = default)
        {
            return SteerHoldOrReleaseAsync(rawTarget, repos, hold: false, ct);
        }

        private async Task<PortfolioCliResult> SteerHoldOrReleaseAsync(
            string? rawTarget,
            IReadOnlyList<PortfolioRepoItem>? repos,
            bool hold,
            CancellationToken ct)
        {
            if (!_steering.ResolveTarget(rawTarget, repos, requireTicket: false, out string target, out string err))
            {
                _console.Append(err, CommandLogTone.Warning);
                return new PortfolioCliResult { ExitCode = 2, ErrorOutput = err };
            }

            string verb = hold ? "hold" : "release";
            return await RunCliGuardedAsync($"pq {verb} {target}", async () =>
            {
                PortfolioCliResult res = await _dataService.HoldTargetAsync(target, hold, ct).ConfigureAwait(false);
                if (res.Success)
                {
                    _console.Append(PqDashboardFormatters.FormatSteerConsoleOutput(verb, target, res.Output), CommandLogTone.Success);
                }
                else
                {
                    _console.AppendCliResult($"pq {verb} {target}", res);
                }
                return res;
            }, logResultAutomatically: false).ConfigureAwait(false);
        }

        public async Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default)
        {
            _console.Append("Running execution plan preview ('pq dry-run -All -Json')..", CommandLogTone.Command);
            PortfolioDryRunSnapshot snap = await _dataService.RunDryRunPreviewAsync(ct).ConfigureAwait(false);
            _steering.LastDryRun = snap;
            if (snap.Ok)
            {
                _console.Append($"Dry-run preview complete: order={snap.Order}, {snap.Rows.Count} row(s).", CommandLogTone.Success);
            }
            else
            {
                _console.Append(snap.ErrorText, CommandLogTone.Error);
            }
            return snap;
        }

        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default)
        {
            return RunCliGuardedAsync("pq arrange", () => _dataService.ArrangeQueueAsync(ct));
        }

        public async Task<OpenPortfolioQueueResult> OpenPortfolioQueueAsync(
            Func<string, Task<bool>>? confirmInitAsync = null,
            CancellationToken ct = default)
        {
            string queuePath = _dataService.GetPortfolioQueuePath();
            bool exists = !string.IsNullOrWhiteSpace(queuePath) && File.Exists(queuePath);

            if (!exists)
            {
                if (confirmInitAsync != null)
                {
                    bool confirmed = await confirmInitAsync(queuePath).ConfigureAwait(false);
                    if (!confirmed)
                    {
                        const string cancelMsg = "Cancelled creating PORTFOLIO_QUEUE.md.";
                        _console.Append(cancelMsg, CommandLogTone.Info);
                        return new OpenPortfolioQueueResult
                        {
                            Outcome = OpenPortfolioQueueOutcome.Cancelled,
                            QueuePath = queuePath,
                            FileExisted = false,
                            UsedInit = false,
                            Message = cancelMsg
                        };
                    }
                }

                PortfolioCliResult initRes = await RunCliGuardedAsync(
                    "pq queue -Init",
                    () => _dataService.OpenPortfolioQueueAsync(init: true, ct)).ConfigureAwait(false);

                string initMsg = initRes.Success
                    ? "Created and opened PORTFOLIO_QUEUE.md ('pq queue -Init')."
                    : $"Could not create PORTFOLIO_QUEUE.md: {FilePortfolioDataService.StripAnsi(initRes.Message)}";

                return new OpenPortfolioQueueResult
                {
                    Outcome = initRes.Success ? OpenPortfolioQueueOutcome.Initialized : OpenPortfolioQueueOutcome.Failed,
                    QueuePath = queuePath,
                    FileExisted = false,
                    UsedInit = true,
                    CliResult = initRes,
                    Message = initMsg
                };
            }

            PortfolioCliResult openRes = await RunCliGuardedAsync(
                "pq queue",
                () => _dataService.OpenPortfolioQueueAsync(init: false, ct)).ConfigureAwait(false);

            string openMsg = openRes.Success
                ? "Synced and opened PORTFOLIO_QUEUE.md ('pq queue')."
                : $"Could not open PORTFOLIO_QUEUE.md: {FilePortfolioDataService.StripAnsi(openRes.Message)}";

            return new OpenPortfolioQueueResult
            {
                Outcome = openRes.Success ? OpenPortfolioQueueOutcome.Opened : OpenPortfolioQueueOutcome.Failed,
                QueuePath = queuePath,
                FileExisted = true,
                UsedInit = false,
                CliResult = openRes,
                Message = openMsg
            };
        }

        public Task<PortfolioCliResult> MoveProjectRankAsync(
            IReadOnlyList<PortfolioRepoItem> repos,
            string repoKey,
            int delta,
            CancellationToken ct = default)
        {
            var keys = repos.Select(r => r.Key).ToList();
            int from = keys.FindIndex(k => string.Equals(k, repoKey, StringComparison.Ordinal));
            int to = from + delta;
            if (from < 0 || to < 0 || to >= keys.Count)
            {
                return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "No rank change." });
            }

            string moved = keys[from];
            keys.RemoveAt(from);
            keys.Insert(to, moved);

            return RunCliGuardedAsync($"pq rank {moved} -> #{to + 1}", async () =>
            {
                PortfolioCliResult res = await _dataService.RankProjectsAsync(keys, ct).ConfigureAwait(false);
                if (res.Success)
                {
                    _steering.DismissPinNotice();
                }
                return res;
            });
        }

        public async Task<PortfolioCliResult> RunTicketNowAsync(
            string? rawTarget,
            IReadOnlyList<PortfolioRepoItem>? repos,
            CancellationToken ct = default)
        {
            if (!_steering.ResolveTarget(rawTarget, repos, requireTicket: true, out string target, out string err))
            {
                _console.Append(err, CommandLogTone.Warning);
                return new PortfolioCliResult { ExitCode = 2, ErrorOutput = err };
            }

            // Run now bypasses IsCliBusy just like legacy MainForm.RunNowAsync so Stop/steering remain responsive.
            _console.Append($"Run now: 'pq start -Ticket {target}'..", CommandLogTone.Command);
            PortfolioCliResult res = await _dataService.RunTicketNowAsync(target, ct).ConfigureAwait(false);
            if (res.ExitCode == 3)
            {
                _console.Append($"Run now {target}: not run (exit 3) - {FilePortfolioDataService.StripAnsi(res.Message)}", CommandLogTone.Warning);
            }
            else
            {
                _console.AppendCliResult($"pq start -Ticket {target}", res);
            }
            return res;
        }

        public Task<PortfolioCliResult> SyncAsync(CancellationToken ct = default)
        {
            return RunCliGuardedAsync("pq sync", () => _dataService.SyncQueueAsync(ct));
        }

        public async Task<PortfolioReleasesSnapshot> RefreshReleasesAsync(bool probe = false, CancellationToken ct = default)
        {
            string cmd = probe ? "pq releases -Probe -Json" : "pq releases -Json";
            _console.Append($"Loading releases ('{cmd}')..", CommandLogTone.Command);
            PortfolioReleasesSnapshot snap = await _dataService.GetReleasesAsync(probe, ct).ConfigureAwait(false);
            _steering.LastReleases = snap;
            string summary = snap.BuildProbeSummary();
            const string badge = "[ERR] "; // the log adds its own
            _console.Append(!snap.Ok && summary.StartsWith(badge, StringComparison.Ordinal) ? summary.Substring(badge.Length) : summary, snap.Ok ? CommandLogTone.Success : CommandLogTone.Error);
            return snap;
        }

        private async Task<PortfolioCliResult> RunCliGuardedAsync(
            string label,
            Func<Task<PortfolioCliResult>> action,
            bool logResultAutomatically = true)
        {
            if (Interlocked.CompareExchange(ref _cliBusyFlag, 1, 0) != 0)
            {
                const string busyMsg = "A CLI command is already running; please wait..";
                _console.Append(busyMsg, CommandLogTone.Warning);
                return new PortfolioCliResult { ExitCode = -1, ErrorOutput = busyMsg };
            }

            try
            {
                _console.Append($"Running '{label}'..", CommandLogTone.Command);
                PortfolioCliResult res = await action().ConfigureAwait(false);
                if (logResultAutomatically)
                {
                    _console.AppendCliResult(label, res);
                }
                return res;
            }
            catch (Exception ex)
            {
                _console.Append($"{label} error: {ex.Message}", CommandLogTone.Error);
                return new PortfolioCliResult { ExitCode = -1, ErrorOutput = ex.Message };
            }
            finally
            {
                Volatile.Write(ref _cliBusyFlag, 0);
            }
        }
    }
}
