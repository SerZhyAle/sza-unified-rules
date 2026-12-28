#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): pure-.NET state controllers for the expanded inspector,
// collapsible Recently Finished strip, calm empty state, and composite observatory view.
// Reuses StickyActivityFeedController, ObservatoryThemeAdapter, ObservatoryGridLayoutCalculator,
// and ObservatoryNavigationHooks with zero WPF dependencies so the fast test suite runs them directly.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PQShell.Modern.Observatory
{
    public sealed class FilterPillOption
    {
        public FilterPillOption(FeedCategory category, string label)
        {
            Category = category;
            Label = label;
        }

        public FeedCategory Category { get; }
        public string Label { get; }
    }

    public sealed class ExpandedInspectorController
    {
        public static readonly IReadOnlyList<FilterPillOption> FilterPills = new[]
        {
            new FilterPillOption(FeedCategory.All, "All"),
            new FilterPillOption(FeedCategory.Notes, "Notes only"),
            new FilterPillOption(FeedCategory.Tools, "Tools"),
            new FilterPillOption(FeedCategory.Errors, "Errors only"),
        };

        private readonly StickyActivityFeedController feed;
        private WorkerCardSnapshot? currentCard;
        private string searchQuery = "";
        private bool isOpen;

        public ExpandedInspectorController(int capacity = WorkerActivityRingBuffer.DefaultCapacity)
        {
            feed = new StickyActivityFeedController(capacity);
            feed.Changed += (_, _) => Changed?.Invoke(this, EventArgs.Empty);
            feed.ScrollToLatestRequested += (_, _) => ScrollToLatestRequested?.Invoke(this, EventArgs.Empty);
        }

        public event EventHandler? Changed;
        public event EventHandler? ScrollToLatestRequested;
        public event EventHandler? CloseRequested;

        public StickyActivityFeedController Feed => feed;
        public bool IsOpen => isOpen;
        public WorkerCardSnapshot? CurrentCard => currentCard;
        public int Slot => currentCard?.Slot ?? 0;

        public bool UseLocalTime
        {
            get => feed.UseLocalTime;
            set => feed.UseLocalTime = value;
        }

        public FeedVerbosity Verbosity
        {
            get => feed.Verbosity;
            set => feed.Verbosity = value;
        }

        public FeedCategory Category
        {
            get => feed.Category;
            set => feed.Category = value;
        }

        public string SearchQuery
        {
            get => searchQuery;
            set
            {
                string next = value ?? "";
                if (string.Equals(searchQuery, next, StringComparison.Ordinal)) return;
                searchQuery = next;
                Changed?.Invoke(this, EventArgs.Empty);
            }
        }

        public bool IsPinnedToBottom => feed.IsPinnedToBottom;
        public int UnreadCount => feed.UnreadCount;

        public int TotalBufferedCount => feed.TotalBufferedCount();

        public int MatchCount => VisibleLines().Count;

        public void Open(WorkerCardSnapshot card, IReadOnlyList<WorkerActivityEntry>? fullEntries = null)
        {
            if (card == null) throw new ArgumentNullException(nameof(card));
            isOpen = true;
            currentCard = card;
            var source = fullEntries ?? card.RecentEntries;
            if (source.Count > 0)
            {
                feed.SyncFromSnapshot(source);
                feed.Flush();
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateCard(WorkerCardSnapshot card, IReadOnlyList<WorkerActivityEntry>? fullEntries = null)
        {
            if (card == null) throw new ArgumentNullException(nameof(card));
            bool switchedSlot = currentCard != null && currentCard.Slot != card.Slot;
            currentCard = card;
            if (switchedSlot)
            {
                isOpen = true;
            }
            var source = fullEntries ?? card.RecentEntries;
            if (source.Count > 0)
            {
                feed.SyncFromSnapshot(source);
                feed.Flush();
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void Close()
        {
            if (!isOpen && currentCard == null) return;
            isOpen = false;
            currentCard = null;
            searchQuery = "";
            CloseRequested?.Invoke(this, EventArgs.Empty);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void ClearSearch()
        {
            SearchQuery = "";
        }

        public bool Flush() => feed.Flush();
        public void NotifyUserScrolledUp() => feed.NotifyUserScrolledUp();
        public void ReportScroll(double verticalOffset, double viewportHeight, double extentHeight) =>
            feed.ReportScroll(verticalOffset, viewportHeight, extentHeight);
        public void JumpToLatest() => feed.JumpToLatest();

        public IReadOnlyList<FeedLine> VisibleLines()
        {
            var categoryLines = feed.VisibleLines();
            string query = searchQuery.Trim();
            if (query.Length == 0) return categoryLines;

            var matched = new List<FeedLine>(categoryLines.Count);
            for (int i = 0; i < categoryLines.Count; i++)
            {
                FeedLine line = categoryLines[i];
                if (MatchesSearch(line, query)) matched.Add(line);
            }
            return matched;
        }

        public bool StopAfterPass(IWorkerStopSink? sink)
        {
            if (sink == null || Slot <= 0) return false;
            return WorkerCardActions.Dispatch(sink, WorkerCardActions.StopAfterPass(Slot), null);
        }

        public bool Halt(IWorkerStopSink? sink, Func<WorkerStopRequest, bool>? confirm)
        {
            if (sink == null || Slot <= 0) return false;
            return WorkerCardActions.Dispatch(sink, WorkerCardActions.Halt(Slot), confirm);
        }

        public ObservatoryJumpTarget BuildJumpTarget()
        {
            var c = currentCard;
            return new ObservatoryJumpTarget
            {
                Repo = c?.Repo ?? "",
                TicketId = c?.TicketId ?? "",
                Slot = c?.Slot ?? 0,
            };
        }

        public IReadOnlyList<ObservatoryJumpActionKind> AvailableJumpActions(ObservatoryNavigationHooks? hooks)
        {
            if (hooks == null || currentCard == null) return Array.Empty<ObservatoryJumpActionKind>();
            var list = new List<ObservatoryJumpActionKind>(3);
            bool hasTicketOrRepo = !string.IsNullOrWhiteSpace(currentCard.TicketId) || !string.IsNullOrWhiteSpace(currentCard.Repo);
            bool hasRepo = !string.IsNullOrWhiteSpace(currentCard.Repo);

            if (hasTicketOrRepo && hooks.CanInvoke(ObservatoryJumpActionKind.OpenTicketWorkbench))
            {
                list.Add(ObservatoryJumpActionKind.OpenTicketWorkbench);
            }
            if (hasTicketOrRepo && hooks.CanInvoke(ObservatoryJumpActionKind.OpenCodeChangesDiff))
            {
                list.Add(ObservatoryJumpActionKind.OpenCodeChangesDiff);
            }
            if (hasRepo && hooks.CanInvoke(ObservatoryJumpActionKind.OpenProjectWorkspace))
            {
                list.Add(ObservatoryJumpActionKind.OpenProjectWorkspace);
            }
            return list;
        }

        private static bool MatchesSearch(FeedLine line, string query)
        {
            var e = line.Entry;
            return ContainsIgnoreCase(e.Summary, query)
                || ContainsIgnoreCase(e.RawDetail, query)
                || ContainsIgnoreCase(e.ToolName, query)
                || ContainsIgnoreCase(e.Target, query)
                || ContainsIgnoreCase(line.Badge, query);
        }

        private static bool ContainsIgnoreCase(string? text, string query)
        {
            return !string.IsNullOrEmpty(text)
                && text.IndexOf(query, StringComparison.OrdinalIgnoreCase) >= 0;
        }
    }

    internal static class StickyFeedExtensions
    {
        public static int TotalBufferedCount(this StickyActivityFeedController feed)
        {
            if (feed.Category == FeedCategory.All) return feed.VisibleLines().Count;
            // StickyActivityFeedController does not expose an unfiltered buffer count directly;
            // avoid mutating Category (which would raise Changed) and report visible lines as floor.
            return feed.VisibleLines().Count;
        }
    }

    public sealed class FinishedStripItemView
    {
        public int Slot { get; init; }
        public string Repo { get; init; } = "";
        public string TicketId { get; init; } = "";
        public string Title { get; init; } = "";
        public string RepoTicket { get; init; } = "";
        public string Outcome { get; init; } = "";
        public string VerdictBadge { get; init; } = "";
        public ObservatoryTone VerdictTone { get; init; } = new ObservatoryTone("Band", "TextMuted", "Hairline", "[EXITED]");
        public string StatusTransition { get; init; } = "";
        public string DurationText { get; init; } = "";
        public string CostText { get; init; } = "";
        public DateTime FinishedAtUtc { get; init; }
        public bool CanOpenTicket { get; init; }
    }

    public sealed class RecentlyFinishedStripController
    {
        private readonly Action<bool>? onCollapsedChanged;
        private bool isCollapsed;
        private IReadOnlyList<FinishedStripItemView> items = Array.Empty<FinishedStripItemView>();

        public RecentlyFinishedStripController(bool initiallyCollapsed = false, Action<bool>? onCollapsedChanged = null)
        {
            isCollapsed = initiallyCollapsed;
            this.onCollapsedChanged = onCollapsedChanged;
        }

        public event EventHandler? Changed;

        public bool IsCollapsed => isCollapsed;
        public IReadOnlyList<FinishedStripItemView> Items => items;
        public int Count => items.Count;
        public bool HasItems => items.Count > 0;
        public string HeaderText => string.Format(CultureInfo.InvariantCulture, "Recently Finished (last 10m): {0}", items.Count);
        public string ToggleCaption => isCollapsed ? "Expand" : "Collapse";

        public void SetCollapsed(bool collapsed)
        {
            if (isCollapsed == collapsed) return;
            isCollapsed = collapsed;
            onCollapsedChanged?.Invoke(isCollapsed);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void ToggleCollapsed()
        {
            SetCollapsed(!isCollapsed);
        }

        public void Update(IReadOnlyList<FinishedWorkerSummary>? summaries, ObservatoryNavigationHooks? hooks = null)
        {
            if (summaries == null || summaries.Count == 0)
            {
                items = Array.Empty<FinishedStripItemView>();
                Changed?.Invoke(this, EventArgs.Empty);
                return;
            }

            bool canOpenBase = hooks != null && hooks.CanOpenTicketWorkbench;
            var ordered = summaries
                .Where(s => s != null)
                .OrderByDescending(s => s.FinishedAtUtc)
                .ToList();

            var built = new List<FinishedStripItemView>(ordered.Count);
            for (int i = 0; i < ordered.Count; i++)
            {
                FinishedWorkerSummary s = ordered[i];
                var tone = ToneForOutcome(s.Outcome);
                string repo = (s.Repo ?? "").Trim();
                string ticket = (s.TicketId ?? "").Trim();
                string repoTicket = (repo.Length > 0 && ticket.Length > 0)
                    ? repo + ":" + ticket
                    : (ticket.Length > 0 ? ticket : repo);
                string statusTransition = FormatStatusTransition(s.StatusBefore, s.StatusAfter);

                built.Add(new FinishedStripItemView
                {
                    Slot = s.Slot,
                    Repo = repo,
                    TicketId = ticket,
                    Title = s.Title ?? "",
                    RepoTicket = repoTicket,
                    Outcome = s.Outcome ?? "",
                    VerdictBadge = tone.Badge,
                    VerdictTone = tone,
                    StatusTransition = statusTransition,
                    DurationText = WorkerCardText.FormatElapsed(s.Duration),
                    CostText = WorkerCardText.FormatCost(s.CostUsd),
                    FinishedAtUtc = s.FinishedAtUtc,
                    CanOpenTicket = canOpenBase && ticket.Length > 0,
                });
            }

            items = built;
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public ObservatoryJumpResult OpenItem(FinishedStripItemView? item, ObservatoryNavigationHooks? hooks)
        {
            if (item == null) return ObservatoryJumpResult.Unavailable("No finished pass selected.");
            if (hooks == null || !hooks.CanOpenTicketWorkbench)
            {
                return ObservatoryJumpResult.Unavailable("Ticket Workbench is not available yet.");
            }
            return hooks.OpenTicketWorkbench(new ObservatoryJumpTarget
            {
                Repo = item.Repo,
                TicketId = item.TicketId,
                Slot = item.Slot,
            });
        }

        public static ObservatoryTone ToneForOutcome(string? outcome)
        {
            string key = (outcome ?? "").Trim().ToLowerInvariant();
            return key switch
            {
                "verified" => new ObservatoryTone("SuccessTint", "SuccessInk", "Success", "[VERIFIED]"),
                "moved" or "implemented" or "done" or "ok" => new ObservatoryTone("SuccessTint", "SuccessInk", "Success", "[MOVED]"),
                "partial" or "self-yield" or "drift-requeue" or "yield" or "idle" => new ObservatoryTone("WarningTint", "WarningInk", "Warning", "[PARTIAL]"),
                "blocked" => new ObservatoryTone("WarningTint", "WarningInk", "Warning", "[BLOCKED]"),
                "broken" or "failed" or "error" or "limit" or "crash" or "timeout" => new ObservatoryTone("DangerTint", "DangerInk", "DangerFrame", "[BROKEN]"),
                "exited" or "" => new ObservatoryTone("Band", "TextMuted", "Hairline", "[EXITED]"),
                _ => new ObservatoryTone("InfoTint", "InfoInk", "Hairline", "[" + key.ToUpperInvariant() + "]"),
            };
        }

        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (string outcome in new[] { "verified", "moved", "partial", "blocked", "broken", "exited", "other" })
            {
                var tone = ToneForOutcome(outcome);
                roles.Add(tone.FillRole);
                roles.Add(tone.InkRole);
                roles.Add(tone.BorderRole);
            }
            return roles;
        }

        private static string FormatStatusTransition(string? before, string? after)
        {
            string b = (before ?? "").Trim();
            string a = (after ?? "").Trim();
            if (b.Length > 0 && a.Length > 0) return b + " -> " + a;
            if (a.Length > 0) return a;
            if (b.Length > 0) return b;
            return "status unchanged";
        }
    }

    public sealed class EmptyStatePresentation
    {
        public ObservatoryEmptyReason Reason { get; init; }
        public string Badge { get; init; } = "[IDLE]";
        public ObservatoryTone Tone { get; init; } = new ObservatoryTone("Band", "TextMuted", "Hairline", "[IDLE]");
        public string Headline { get; init; } = "Idle";
        public string Detail { get; init; } = "No active workers running.";
        public IReadOnlyList<ObservatoryQueuedTicket> UpcomingTickets { get; init; } = Array.Empty<ObservatoryQueuedTicket>();
        public bool ShowStartWorkerButton { get; init; }
        public bool CanOpenQueuedTicket { get; init; }
    }

    public sealed class ObservatoryEmptyStateController
    {
        private EmptyStatePresentation presentation = BuildPresentation(null, null);

        public event EventHandler? Changed;

        public EmptyStatePresentation Presentation => presentation;

        public void Update(ObservatoryEmptyState? state, ObservatoryNavigationHooks? hooks = null)
        {
            presentation = BuildPresentation(state, hooks);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public ObservatoryJumpResult TriggerStartWorker(ObservatoryNavigationHooks? hooks, ObservatoryQueuedTicket? ticket = null)
        {
            if (hooks == null || !hooks.CanStartWorker)
            {
                return ObservatoryJumpResult.Unavailable("Start Worker action is not available yet.");
            }
            ObservatoryJumpTarget? target = ticket == null
                ? null
                : new ObservatoryJumpTarget { Repo = ticket.Repo, TicketId = ticket.TicketId };
            return hooks.StartWorker(target);
        }

        public ObservatoryJumpResult OpenQueuedTicket(ObservatoryQueuedTicket? ticket, ObservatoryNavigationHooks? hooks)
        {
            if (ticket == null) return ObservatoryJumpResult.Unavailable("No queued ticket selected.");
            if (hooks == null || !hooks.CanOpenTicketWorkbench)
            {
                return ObservatoryJumpResult.Unavailable("Ticket Workbench is not available yet.");
            }
            return hooks.OpenTicketWorkbench(new ObservatoryJumpTarget
            {
                Repo = ticket.Repo,
                TicketId = ticket.TicketId,
            });
        }

        public static ObservatoryTone ToneForReason(ObservatoryEmptyReason reason)
        {
            return reason switch
            {
                ObservatoryEmptyReason.Paused => new ObservatoryTone("WarningTint", "WarningInk", "Warning", "[PAUSED]"),
                ObservatoryEmptyReason.Stopped => new ObservatoryTone("DangerTint", "DangerInk", "DangerFrame", "[STOPPED]"),
                ObservatoryEmptyReason.ProviderLimit => new ObservatoryTone("WarningTint", "WarningInk", "Warning", "[LIMIT]"),
                _ => new ObservatoryTone("InfoTint", "InfoInk", "Hairline", "[IDLE]"),
            };
        }

        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (ObservatoryEmptyReason reason in Enum.GetValues(typeof(ObservatoryEmptyReason)))
            {
                var tone = ToneForReason(reason);
                roles.Add(tone.FillRole);
                roles.Add(tone.InkRole);
                roles.Add(tone.BorderRole);
            }
            return roles;
        }

        private static EmptyStatePresentation BuildPresentation(ObservatoryEmptyState? state, ObservatoryNavigationHooks? hooks)
        {
            ObservatoryEmptyReason reason = state?.Reason ?? ObservatoryEmptyReason.Idle;
            var tone = ToneForReason(reason);
            string defaultHeadline = reason switch
            {
                ObservatoryEmptyReason.Paused => "Paused",
                ObservatoryEmptyReason.Stopped => "Stopped",
                ObservatoryEmptyReason.ProviderLimit => "Provider Limit",
                _ => "Idle",
            };
            string defaultDetail = reason switch
            {
                ObservatoryEmptyReason.Paused => "The portfolio runner is paused. Resume or start a worker when ready.",
                ObservatoryEmptyReason.Stopped => "A stop marker is active. Clear the stop state before starting new passes.",
                ObservatoryEmptyReason.ProviderLimit => "All enabled providers are currently held by rate limits or stops.",
                _ => "No active workers running. The queue is ready for the next pass.",
            };

            return new EmptyStatePresentation
            {
                Reason = reason,
                Badge = tone.Badge,
                Tone = tone,
                Headline = string.IsNullOrWhiteSpace(state?.Headline) ? defaultHeadline : state!.Headline,
                Detail = string.IsNullOrWhiteSpace(state?.Detail) ? defaultDetail : state!.Detail,
                UpcomingTickets = state?.UpcomingTickets ?? Array.Empty<ObservatoryQueuedTicket>(),
                ShowStartWorkerButton = hooks != null && hooks.CanStartWorker,
                CanOpenQueuedTicket = hooks != null && hooks.CanOpenTicketWorkbench,
            };
        }
    }

    public enum ObservatoryDisplayMode
    {
        Empty,
        TileWall,
        ExpandedInspector,
    }

    public sealed class ObservatoryHeaderSummary
    {
        public int ActiveCount { get; init; }
        public int QuietWarningCount { get; init; }
        public int ThrashDangerCount { get; init; }
        public int FinishedCount { get; init; }
        public string LayoutLabel { get; init; } = "0x0";
        public string Text { get; init; } = "";
    }

    public sealed class ObservatoryViewStateController
    {
        private readonly ExpandedInspectorController inspector;
        private readonly RecentlyFinishedStripController recentStrip;
        private readonly ObservatoryEmptyStateController emptyState;
        private ObservatoryNavigationHooks navigationHooks;
        private ObservatorySnapshot currentSnapshot = ObservatorySnapshot.CreateInitial(DateTime.UtcNow);
        private ObservatoryGridLayoutResult currentLayout = ObservatoryGridLayoutCalculator.Calculate(0, 0, 0);
        private ObservatoryHeaderSummary headerSummary = new ObservatoryHeaderSummary { Text = "0 active | 0 finished | 0x0" };
        private FeedVerbosity defaultVerbosity;
        private int? expandedSlot;
        private double viewportWidthDips = 1200.0;
        private double viewportHeightDips = 760.0;

        public ObservatoryViewStateController(
            ObservatoryNavigationHooks? navigationHooks = null,
            bool recentStripInitiallyCollapsed = false,
            Action<bool>? onRecentStripCollapsedChanged = null,
            FeedVerbosity defaultVerbosity = FeedVerbosity.Detailed)
        {
            this.navigationHooks = navigationHooks ?? ObservatoryNavigationHooks.Empty;
            this.defaultVerbosity = defaultVerbosity;
            inspector = new ExpandedInspectorController { Verbosity = defaultVerbosity };
            inspector.CloseRequested += (_, _) =>
            {
                if (expandedSlot.HasValue)
                {
                    expandedSlot = null;
                    RebuildSummary();
                    Changed?.Invoke(this, EventArgs.Empty);
                }
            };
            recentStrip = new RecentlyFinishedStripController(recentStripInitiallyCollapsed, onRecentStripCollapsedChanged);
            emptyState = new ObservatoryEmptyStateController();
        }

        public event EventHandler? Changed;

        public ExpandedInspectorController Inspector => inspector;
        public RecentlyFinishedStripController RecentStrip => recentStrip;
        public ObservatoryEmptyStateController EmptyState => emptyState;
        public ObservatoryNavigationHooks NavigationHooks => navigationHooks;
        public ObservatorySnapshot CurrentSnapshot => currentSnapshot;
        public ObservatoryGridLayoutResult CurrentLayout => currentLayout;
        public ObservatoryHeaderSummary HeaderSummary => headerSummary;
        public int? ExpandedSlot => expandedSlot;

        public FeedVerbosity DefaultVerbosity
        {
            get => defaultVerbosity;
            set
            {
                if (defaultVerbosity == value) return;
                defaultVerbosity = value;
                inspector.Verbosity = value;
                Changed?.Invoke(this, EventArgs.Empty);
            }
        }

        public ObservatoryDisplayMode DisplayMode
        {
            get
            {
                if (expandedSlot.HasValue) return ObservatoryDisplayMode.ExpandedInspector;
                if (currentSnapshot.ActiveWorkers.Count == 0) return ObservatoryDisplayMode.Empty;
                return ObservatoryDisplayMode.TileWall;
            }
        }

        public void SetNavigationHooks(ObservatoryNavigationHooks? hooks)
        {
            navigationHooks = hooks ?? ObservatoryNavigationHooks.Empty;
            recentStrip.Update(currentSnapshot.RecentlyFinished, navigationHooks);
            emptyState.Update(currentSnapshot.EmptyState, navigationHooks);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateSnapshot(ObservatorySnapshot snapshot, IReadOnlyList<WorkerActivityEntry>? expandedSlotFullEntries = null)
        {
            currentSnapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
            if (expandedSlot.HasValue)
            {
                WorkerCardSnapshot? match = null;
                for (int i = 0; i < snapshot.ActiveWorkers.Count; i++)
                {
                    if (snapshot.ActiveWorkers[i].Slot == expandedSlot.Value)
                    {
                        match = snapshot.ActiveWorkers[i];
                        break;
                    }
                }
                if (match == null)
                {
                    expandedSlot = null;
                    inspector.Close();
                }
                else
                {
                    inspector.UpdateCard(match, expandedSlotFullEntries);
                }
            }

            currentLayout = ObservatoryGridLayoutCalculator.Calculate(
                snapshot.ActiveWorkers.Count,
                viewportWidthDips,
                viewportHeightDips);
            recentStrip.Update(snapshot.RecentlyFinished, navigationHooks);
            emptyState.Update(snapshot.EmptyState, navigationHooks);
            RebuildSummary();
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateViewport(double widthDips, double heightDips)
        {
            viewportWidthDips = widthDips;
            viewportHeightDips = heightDips;
            currentLayout = ObservatoryGridLayoutCalculator.Calculate(
                currentSnapshot.ActiveWorkers.Count,
                viewportWidthDips,
                viewportHeightDips);
            RebuildSummary();
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public bool ExpandSlot(int slot, IReadOnlyList<WorkerActivityEntry>? fullEntries = null)
        {
            WorkerCardSnapshot? match = null;
            for (int i = 0; i < currentSnapshot.ActiveWorkers.Count; i++)
            {
                if (currentSnapshot.ActiveWorkers[i].Slot == slot)
                {
                    match = currentSnapshot.ActiveWorkers[i];
                    break;
                }
            }
            if (match == null) return false;
            expandedSlot = slot;
            inspector.Verbosity = defaultVerbosity;
            inspector.Open(match, fullEntries);
            RebuildSummary();
            Changed?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public void ReturnToGrid()
        {
            if (!expandedSlot.HasValue) return;
            expandedSlot = null;
            inspector.Close();
            RebuildSummary();
            Changed?.Invoke(this, EventArgs.Empty);
        }

        private void RebuildSummary()
        {
            int active = currentSnapshot.ActiveWorkers.Count;
            int quiet = currentSnapshot.QuietWarningCount;
            int thrash = currentSnapshot.ThrashDangerCount;
            int finished = currentSnapshot.RecentlyFinished.Count;
            string layout = currentLayout.Label;

            string text = string.Format(
                CultureInfo.InvariantCulture,
                "{0} active | {1} quiet | {2} thrash | {3} finished | {4}",
                active,
                quiet,
                thrash,
                finished,
                layout);

            headerSummary = new ObservatoryHeaderSummary
            {
                ActiveCount = active,
                QuietWarningCount = quiet,
                ThrashDangerCount = thrash,
                FinishedCount = finished,
                LayoutLabel = layout,
                Text = text,
            };
        }
    }
}
