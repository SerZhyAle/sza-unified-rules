#nullable enable
// CANONR-1041 (child 4/5 of CANONR-0939): Daily Watch Alert Feed pure-.NET view-models/controller
// and WPF + Sza.UiKit 0.19.1 controls featuring the amber Unreadable Source / Overdue Watch banner,
// filter chip bar (All, Critical only, New today, single-project selector, Snoozed (N)),
// structured grouped alert cards for all 6 sections, and separate Stuck External Waits strip.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
#if !PQSHELL_HEALTH_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Health
{
    public sealed class DailyWatchFeedActionEventArgs : EventArgs
    {
        public DailyWatchFeedActionEventArgs(string actionName, string dedupKey, bool succeeded, string message)
        {
            ActionName = actionName ?? string.Empty;
            DedupKey = dedupKey ?? string.Empty;
            Succeeded = succeeded;
            Message = message ?? string.Empty;
        }

        public string ActionName { get; }
        public string DedupKey { get; }
        public bool Succeeded { get; }
        public string Message { get; }
    }

    public sealed class UnreadableSourceEntryViewModel
    {
        public string SourceKey { get; init; } = string.Empty;
        public string SourceName { get; init; } = string.Empty;
        public HealthHubTone Tone { get; init; } = HealthHubThemeAdapter.ForUnreadableBanner();
        public string StatusBadge { get; init; } = string.Empty;
        public string Reason { get; init; } = string.Empty;
        public string LastReadText { get; init; } = string.Empty;
        public string DisplayLine { get; init; } = string.Empty;
    }

    /// <summary>Prominent amber warning banner model ensuring zero alerts is never confused with not checked.</summary>
    public sealed class UnreadableSourceBannerViewModel
    {
        public static readonly UnreadableSourceBannerViewModel Empty = new UnreadableSourceBannerViewModel();

        public bool IsVisible { get; init; }
        public HealthHubTone Tone { get; init; } = HealthHubThemeAdapter.ForUnreadableBanner();
        public string Headline { get; init; } = string.Empty;
        public string ReassuranceLine { get; init; } = string.Empty;
        public string OverdueLine { get; init; } = string.Empty;
        public IReadOnlyList<UnreadableSourceEntryViewModel> Entries { get; init; } = Array.Empty<UnreadableSourceEntryViewModel>();

        public static UnreadableSourceBannerViewModel Build(HealthHubSnapshot? snapshot)
        {
            if (snapshot == null)
            {
                return Empty;
            }

            IReadOnlyList<UnreadableSourceItem> sources = snapshot.UnreadableSources ?? Array.Empty<UnreadableSourceItem>();
            DailyWatchFreshness freshness = snapshot.Freshness ?? new DailyWatchFreshness();
            bool hasOverdue = freshness.IsOverdue;
            bool hasMissing = freshness.IsMissingRecord;

            if (sources.Count == 0 && !hasOverdue && !hasMissing)
            {
                return Empty;
            }

            string overdueLine = string.Empty;
            if (hasMissing)
            {
                overdueLine = "Daily Watch run record is missing; check scheduled routine before trusting zero alerts.";
            }
            else if (hasOverdue)
            {
                overdueLine = freshness.FinishedAt.HasValue
                    ? string.Format(
                        CultureInfo.InvariantCulture,
                        "Daily Watch routine is overdue ({0}h since last run at {1}).",
                        freshness.WholeHoursSinceFinished,
                        HealthFileIo.FormatLocalStamp(freshness.FinishedAt.Value))
                    : string.Format(
                        CultureInfo.InvariantCulture,
                        "Daily Watch routine is overdue ({0}h since last run).",
                        freshness.WholeHoursSinceFinished);
            }

            var entries = new List<UnreadableSourceEntryViewModel>(sources.Count);
            for (int i = 0; i < sources.Count; i++)
            {
                UnreadableSourceItem item = sources[i];
                if (item == null)
                {
                    continue;
                }

                HealthHubTone itemTone = HealthHubThemeAdapter.ForUnreadableStatus(item.Status);
                string sourceName = string.IsNullOrWhiteSpace(item.SourceName) ? item.SourceKey : item.SourceName;
                string lastReadText = item.LastReadAt.HasValue
                    ? "last read " + HealthFileIo.FormatLocalStamp(item.LastReadAt.Value)
                    : string.Empty;
                string reason = (item.Reason ?? string.Empty).Trim();

                string display = string.Concat(itemTone.Badge, " ", sourceName);
                if (reason.Length > 0)
                {
                    display = string.Concat(display, ": ", reason);
                }

                if (lastReadText.Length > 0)
                {
                    display = string.Concat(display, " (", lastReadText, ")");
                }

                entries.Add(new UnreadableSourceEntryViewModel
                {
                    SourceKey = item.SourceKey ?? string.Empty,
                    SourceName = sourceName,
                    Tone = itemTone,
                    StatusBadge = itemTone.Badge,
                    Reason = reason,
                    LastReadText = lastReadText,
                    DisplayLine = display,
                });
            }

            int gapCount = entries.Count;
            string headline;
            if (hasMissing && gapCount > 0)
            {
                headline = string.Format(CultureInfo.InvariantCulture, "Daily Watch Missing / {0} Unreadable Source(s)", gapCount);
            }
            else if (hasOverdue && gapCount > 0)
            {
                headline = string.Format(CultureInfo.InvariantCulture, "Overdue Watch / {0} Unreadable Source(s)", gapCount);
            }
            else if (hasOverdue)
            {
                headline = "Overdue Daily Watch";
            }
            else if (hasMissing)
            {
                headline = "Daily Watch Record Missing";
            }
            else
            {
                headline = string.Format(CultureInfo.InvariantCulture, "Unreadable Source Warning ({0})", gapCount);
            }

            return new UnreadableSourceBannerViewModel
            {
                IsVisible = true,
                Tone = HealthHubThemeAdapter.ForUnreadableBanner(),
                Headline = headline,
                ReassuranceLine = "Some sources could not be read - zero alerts below does not mean all channels are clear.",
                OverdueLine = overdueLine,
                Entries = entries.ToArray(),
            };
        }
    }

    public sealed class FilterChipViewModel
    {
        public string Id { get; init; } = string.Empty;
        public string Label { get; init; } = string.Empty;
        public HealthHubFilterMode Mode { get; init; } = HealthHubFilterMode.All;
        public string ProjectKey { get; init; } = string.Empty;
        public int Count { get; init; }
        public bool IsActive { get; init; }
        public bool IsProjectSelector { get; init; }
        public HealthHubTone Tone { get; init; } = HealthHubThemeAdapter.ForFilterChip(false);
    }

    /// <summary>Separate Section 7.3 summary strip for stuck external PRs and reviews excluded from primary badge.</summary>
    public sealed class StuckExternalWaitStripViewModel
    {
        public static readonly StuckExternalWaitStripViewModel Empty = new StuckExternalWaitStripViewModel();

        public bool IsVisible { get; init; }
        public int Count { get; init; }
        public HealthHubTone Tone { get; init; } = HealthHubThemeAdapter.ForStuckExternalWaitStrip();
        public string Headline { get; init; } = string.Empty;
        public string DetailLine { get; init; } = string.Empty;
        public IReadOnlyList<HealthAlertCard> Items { get; init; } = Array.Empty<HealthAlertCard>();

        public static StuckExternalWaitStripViewModel Build(IReadOnlyList<HealthAlertCard>? stuckItems)
        {
            if (stuckItems == null || stuckItems.Count == 0)
            {
                return Empty;
            }

            var labels = new List<string>(Math.Min(4, stuckItems.Count));
            for (int i = 0; i < stuckItems.Count && i < 4; i++)
            {
                HealthAlertCard card = stuckItems[i];
                string repo = string.IsNullOrWhiteSpace(card.RepoKey) ? card.Title : card.RepoKey;
                string channel = string.IsNullOrWhiteSpace(card.ProductChannel) ? string.Empty : " (" + card.ProductChannel + ")";
                labels.Add(string.Concat(repo, channel));
            }

            string extra = stuckItems.Count > 4
                ? string.Format(CultureInfo.InvariantCulture, " +{0} more", stuckItems.Count - 4)
                : string.Empty;

            return new StuckExternalWaitStripViewModel
            {
                IsVisible = true,
                Count = stuckItems.Count,
                Tone = HealthHubThemeAdapter.ForStuckExternalWaitStrip(),
                Headline = string.Format(
                    CultureInfo.InvariantCulture,
                    "Stuck External Waits ({0}) - excluded from primary badge",
                    stuckItems.Count),
                DetailLine = string.Join(", ", labels) + extra,
                Items = stuckItems,
            };
        }
    }

    public sealed class AlertCardViewModel
    {
        public HealthAlertCard Card { get; init; } = new HealthAlertCard();
        public string DedupKey { get; init; } = string.Empty;
        public HealthAlertCategory Category { get; init; }
        public string RepoKey { get; init; } = string.Empty;
        public string ProductChannel { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
        public string AgeText { get; init; } = string.Empty;
        public HealthHubTone SeverityTone { get; init; } = HealthHubThemeAdapter.ForAlertSeverity(HealthAlertSeverity.Info);
        public bool IsNewToday { get; init; }
        public string NewBadgeText { get; init; } = string.Empty;
        public bool IsSnoozed { get; init; }
        public string SnoozeButtonLabel { get; init; } = "Snooze until tomorrow";
        public string SnoozeExpiryText { get; init; } = string.Empty;
        public string ReplyDraft { get; init; } = string.Empty;
        public IReadOnlyList<HealthLinkedTicket> LinkedTickets { get; init; } = Array.Empty<HealthLinkedTicket>();
        public bool HasLinkedTicket { get; init; }
        public bool HasValidSourceUrl { get; init; }
        public bool ShowDraftBugTicket { get; init; }
        public bool ShowDraftReplySession { get; init; }
        public bool ShowOpenSourcePage { get; init; }
        public bool IsSelected { get; init; }
    }

    public sealed class AlertGroupViewModel
    {
        public HealthAlertCategory Category { get; init; }
        public string Title { get; init; } = string.Empty;
        public int Count { get; init; }
        public bool IsCollapsed { get; init; }
        public IReadOnlyList<AlertCardViewModel> Cards { get; init; } = Array.Empty<AlertCardViewModel>();
    }

    /// <summary>
    /// Pure-.NET controller for the Daily Watch Alert Feed, Unreadable Source banner,
    /// filter chip bar, snooze/unsnooze toggling, and safe Action Bridge commands.
    /// </summary>
    public sealed class DailyWatchFeedController
    {
        private readonly HealthHubCoordinator? coordinator;
        private readonly HealthActionBridgeService? actionBridge;
        private readonly HealthHubFilterEngine filterEngine;
        private readonly Func<DateTimeOffset> clock;
        private readonly HashSet<HealthAlertCategory> collapsedGroups = new HashSet<HealthAlertCategory>();

        private HealthHubSnapshot currentSnapshot = new HealthHubSnapshot();
        private HealthSnoozeState currentSnoozeState = HealthSnoozeState.Empty;
        private HealthHubFilterCriteria criteria;
        private HealthHubFilteredView filteredView;
        private UnreadableSourceBannerViewModel banner = UnreadableSourceBannerViewModel.Empty;
        private StuckExternalWaitStripViewModel stuckExternalWaitStrip = StuckExternalWaitStripViewModel.Empty;
        private IReadOnlyList<FilterChipViewModel> filterChips = Array.Empty<FilterChipViewModel>();
        private IReadOnlyList<AlertGroupViewModel> groups = Array.Empty<AlertGroupViewModel>();
        private IReadOnlyList<AlertCardViewModel> visibleCards = Array.Empty<AlertCardViewModel>();
        private string? selectedDedupKey;
        private string emptyStateMessage = "No alerts reported.";
        private string lastActionFeedback = string.Empty;

        public DailyWatchFeedController(
            HealthHubCoordinator? coordinator = null,
            HealthActionBridgeService? actionBridge = null,
            HealthHubFilterEngine? filterEngine = null,
            HealthHubFilterCriteria? initialCriteria = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.coordinator = coordinator;
            this.actionBridge = actionBridge;
            this.filterEngine = filterEngine ?? new HealthHubFilterEngine();
            this.clock = clock ?? (() => DateTimeOffset.Now);
            criteria = initialCriteria ?? HealthHubFilterCriteria.Default;
            filteredView = this.filterEngine.Apply(currentSnapshot, currentSnoozeState, criteria, this.clock());
            RebuildProjection(this.clock());
        }

        public event EventHandler? StateChanged;
        public event EventHandler<HealthHubFilterCriteria>? FilterCriteriaChanged;
        public event EventHandler<DailyWatchFeedActionEventArgs>? ActionCompleted;

        public HealthHubFilterCriteria Criteria => criteria;
        public HealthHubFilteredView FilteredView => filteredView;
        public UnreadableSourceBannerViewModel Banner => banner;
        public IReadOnlyList<FilterChipViewModel> FilterChips => filterChips;
        public StuckExternalWaitStripViewModel StuckExternalWaitStrip => stuckExternalWaitStrip;
        public IReadOnlyList<AlertGroupViewModel> Groups => groups;
        public IReadOnlyList<AlertCardViewModel> VisibleCards => visibleCards;
        public string? SelectedDedupKey => selectedDedupKey;

        public AlertCardViewModel? SelectedCard
        {
            get
            {
                if (string.IsNullOrWhiteSpace(selectedDedupKey))
                {
                    return null;
                }

                for (int i = 0; i < visibleCards.Count; i++)
                {
                    if (string.Equals(visibleCards[i].DedupKey, selectedDedupKey, StringComparison.OrdinalIgnoreCase))
                    {
                        return visibleCards[i];
                    }
                }

                return null;
            }
        }

        public IReadOnlyList<string> AvailableProjects => filteredView.AvailableProjects;
        public string EmptyStateMessage => emptyStateMessage;
        public string LastActionFeedback => lastActionFeedback;

        public void UpdateState(HealthHubSnapshot? snapshot, HealthSnoozeState? snoozeState, DateTimeOffset? now = null)
        {
            DateTimeOffset evaluatedAt = now ?? clock();
            currentSnapshot = snapshot ?? new HealthHubSnapshot();
            currentSnoozeState = snoozeState ?? HealthSnoozeState.Empty;
            RebuildProjection(evaluatedAt);
            RaiseStateChanged();
        }

        public void SetFilterMode(HealthHubFilterMode mode)
        {
            if (criteria.Mode == mode)
            {
                return;
            }

            SetCriteria(new HealthHubFilterCriteria
            {
                Mode = mode,
                ProjectKey = criteria.ProjectKey,
            });
        }

        public void SelectProject(string? projectKey)
        {
            string normalized = (projectKey ?? string.Empty).Trim();
            if (string.Equals(criteria.ProjectKey, normalized, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            SetCriteria(new HealthHubFilterCriteria
            {
                Mode = criteria.Mode,
                ProjectKey = normalized,
            });
        }

        public void CycleProjectFilter()
        {
            IReadOnlyList<string> projects = filteredView.AvailableProjects;
            if (projects.Count == 0)
            {
                SelectProject(string.Empty);
                return;
            }

            if (string.IsNullOrWhiteSpace(criteria.ProjectKey))
            {
                SelectProject(projects[0]);
                return;
            }

            int currentIndex = -1;
            for (int i = 0; i < projects.Count; i++)
            {
                if (string.Equals(projects[i], criteria.ProjectKey, StringComparison.OrdinalIgnoreCase))
                {
                    currentIndex = i;
                    break;
                }
            }

            if (currentIndex < 0 || currentIndex + 1 >= projects.Count)
            {
                SelectProject(string.Empty);
            }
            else
            {
                SelectProject(projects[currentIndex + 1]);
            }
        }

        public void ClearFilters()
        {
            SetCriteria(HealthHubFilterCriteria.Default);
        }

        public void SetCriteria(HealthHubFilterCriteria? nextCriteria)
        {
            HealthHubFilterCriteria safeNext = nextCriteria ?? HealthHubFilterCriteria.Default;
            string nextProject = (safeNext.ProjectKey ?? string.Empty).Trim();
            if (criteria.Mode == safeNext.Mode &&
                string.Equals(criteria.ProjectKey, nextProject, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            criteria = new HealthHubFilterCriteria
            {
                Mode = safeNext.Mode,
                ProjectKey = nextProject,
            };

            RebuildProjection(clock());
            FilterCriteriaChanged?.Invoke(this, criteria);
            RaiseStateChanged();
        }

        public bool ToggleGroupCollapsed(HealthAlertCategory category)
        {
            bool collapsed;
            if (collapsedGroups.Contains(category))
            {
                collapsedGroups.Remove(category);
                collapsed = false;
            }
            else
            {
                collapsedGroups.Add(category);
                collapsed = true;
            }

            RebuildProjection(clock());
            RaiseStateChanged();
            return collapsed;
        }

        public void SelectCard(string? dedupKey)
        {
            string? next = string.IsNullOrWhiteSpace(dedupKey) ? null : dedupKey.Trim();
            if (string.Equals(selectedDedupKey, next, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            if (next != null && !visibleCards.Any(c => string.Equals(c.DedupKey, next, StringComparison.OrdinalIgnoreCase)))
            {
                return;
            }

            selectedDedupKey = next;
            RebuildProjection(clock());
            RaiseStateChanged();
        }

        public void MoveSelection(int delta)
        {
            if (visibleCards.Count == 0)
            {
                return;
            }

            int idx = -1;
            for (int i = 0; i < visibleCards.Count; i++)
            {
                if (string.Equals(visibleCards[i].DedupKey, selectedDedupKey, StringComparison.OrdinalIgnoreCase))
                {
                    idx = i;
                    break;
                }
            }

            int nextIdx = idx < 0 ? 0 : Math.Clamp(idx + delta, 0, visibleCards.Count - 1);
            SelectCard(visibleCards[nextIdx].DedupKey);
        }

        public bool SnoozeCard(string dedupKey, DateTimeOffset? now = null)
        {
            if (string.IsNullOrWhiteSpace(dedupKey))
            {
                return RecordBoolAction("snooze", string.Empty, false, "Alert key is empty.");
            }

            DateTimeOffset evaluatedAt = now ?? clock();
            if (coordinator != null)
            {
                HealthHubFeedState updated = coordinator.SnoozeUntilTomorrow(dedupKey, evaluatedAt);
                currentSnapshot = updated.Snapshot;
                currentSnoozeState = updated.SnoozeState;
            }
            else
            {
                var copy = new Dictionary<string, HealthSnoozeEntry>(currentSnoozeState.Entries, StringComparer.OrdinalIgnoreCase)
                {
                    [dedupKey.Trim()] = new HealthSnoozeEntry
                    {
                        DedupKey = dedupKey.Trim(),
                        SnoozedAtLocal = evaluatedAt,
                        ExpiresAtLocal = HealthSnoozeStore.ComputeNextLocalMidnight(evaluatedAt),
                    },
                };
                currentSnoozeState = new HealthSnoozeState
                {
                    Entries = copy,
                    UpdatedAtLocal = evaluatedAt,
                };
            }

            RebuildProjection(evaluatedAt);
            return RecordBoolAction("snooze", dedupKey.Trim(), true, "Snoozed alert until tomorrow.");
        }

        public bool UnsnoozeCard(string dedupKey, DateTimeOffset? now = null)
        {
            if (string.IsNullOrWhiteSpace(dedupKey))
            {
                return RecordBoolAction("unsnooze", string.Empty, false, "Alert key is empty.");
            }

            DateTimeOffset evaluatedAt = now ?? clock();
            if (coordinator != null)
            {
                HealthHubFeedState updated = coordinator.Unsnooze(dedupKey, evaluatedAt);
                currentSnapshot = updated.Snapshot;
                currentSnoozeState = updated.SnoozeState;
            }
            else
            {
                var copy = new Dictionary<string, HealthSnoozeEntry>(currentSnoozeState.Entries, StringComparer.OrdinalIgnoreCase);
                copy.Remove(dedupKey.Trim());
                currentSnoozeState = new HealthSnoozeState
                {
                    Entries = copy,
                    UpdatedAtLocal = evaluatedAt,
                };
            }

            RebuildProjection(evaluatedAt);
            return RecordBoolAction("unsnooze", dedupKey.Trim(), true, "Alert returned to active feed.");
        }

        public HealthHookResult DraftBugTicket(string? dedupKey = null)
        {
            AlertCardViewModel? vm = ResolveCard(dedupKey);
            if (vm == null)
            {
                return RecordHookAction("draft-bug-ticket", string.Empty, HealthHookResult.Unavailable("No alert selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("draft-bug-ticket", vm.DedupKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            return RecordHookAction("draft-bug-ticket", vm.DedupKey, actionBridge.OpenDraftBugTicket(vm.Card));
        }

        public HealthHookResult DraftReplyInAiSession(string? dedupKey = null)
        {
            AlertCardViewModel? vm = ResolveCard(dedupKey);
            if (vm == null)
            {
                return RecordHookAction("draft-reply-session", string.Empty, HealthHookResult.Unavailable("No alert selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("draft-reply-session", vm.DedupKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            return RecordHookAction("draft-reply-session", vm.DedupKey, actionBridge.StartReplyDraftSession(vm.Card));
        }

        public HealthHookResult OpenSourcePage(string? dedupKey = null)
        {
            AlertCardViewModel? vm = ResolveCard(dedupKey);
            if (vm == null)
            {
                return RecordHookAction("open-source-page", string.Empty, HealthHookResult.Unavailable("No alert selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("open-source-page", vm.DedupKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            return RecordHookAction("open-source-page", vm.DedupKey, actionBridge.OpenSourceUrl(vm.Card.SourceUrl));
        }

        public HealthHookResult OpenLinkedTicket(string? dedupKey = null)
        {
            AlertCardViewModel? vm = ResolveCard(dedupKey);
            if (vm == null || !vm.HasLinkedTicket)
            {
                return RecordHookAction("open-linked-ticket", vm?.DedupKey ?? string.Empty, HealthHookResult.Unavailable("No linked ticket on this alert."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("open-linked-ticket", vm.DedupKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            return RecordHookAction("open-linked-ticket", vm.DedupKey, actionBridge.OpenLinkedTicket(vm.LinkedTickets[0]));
        }

        private AlertCardViewModel? ResolveCard(string? dedupKey)
        {
            if (string.IsNullOrWhiteSpace(dedupKey))
            {
                return SelectedCard;
            }

            string trimmed = dedupKey.Trim();
            for (int i = 0; i < visibleCards.Count; i++)
            {
                if (string.Equals(visibleCards[i].DedupKey, trimmed, StringComparison.OrdinalIgnoreCase))
                {
                    return visibleCards[i];
                }
            }

            return null;
        }

        private void RebuildProjection(DateTimeOffset evaluatedAt)
        {
            filteredView = filterEngine.Apply(currentSnapshot, currentSnoozeState, criteria, evaluatedAt);
            banner = UnreadableSourceBannerViewModel.Build(currentSnapshot);
            stuckExternalWaitStrip = StuckExternalWaitStripViewModel.Build(filteredView.StuckExternalWaitAlerts);

            HealthBadgeSummary badge = filteredView.Badge;
            string projectLabel = criteria.HasProjectFilter
                ? "Project: " + criteria.ProjectKey
                : "Project: All";

            filterChips = new[]
            {
                new FilterChipViewModel
                {
                    Id = "all",
                    Label = "All",
                    Mode = HealthHubFilterMode.All,
                    Count = badge.ActiveAlertCount,
                    IsActive = criteria.Mode == HealthHubFilterMode.All,
                    Tone = HealthHubThemeAdapter.ForFilterChip(criteria.Mode == HealthHubFilterMode.All),
                },
                new FilterChipViewModel
                {
                    Id = "critical",
                    Label = "Critical only",
                    Mode = HealthHubFilterMode.CriticalOnly,
                    Count = badge.CriticalAlertCount,
                    IsActive = criteria.Mode == HealthHubFilterMode.CriticalOnly,
                    Tone = HealthHubThemeAdapter.ForFilterChip(criteria.Mode == HealthHubFilterMode.CriticalOnly),
                },
                new FilterChipViewModel
                {
                    Id = "new-today",
                    Label = "New today",
                    Mode = HealthHubFilterMode.NewToday,
                    Count = badge.NewTodayAlertCount,
                    IsActive = criteria.Mode == HealthHubFilterMode.NewToday,
                    Tone = HealthHubThemeAdapter.ForFilterChip(criteria.Mode == HealthHubFilterMode.NewToday),
                },
                new FilterChipViewModel
                {
                    Id = "project",
                    Label = projectLabel,
                    Mode = criteria.Mode,
                    ProjectKey = criteria.ProjectKey,
                    Count = filteredView.AvailableProjects.Count,
                    IsActive = criteria.HasProjectFilter,
                    IsProjectSelector = true,
                    Tone = HealthHubThemeAdapter.ForFilterChip(criteria.HasProjectFilter),
                },
                new FilterChipViewModel
                {
                    Id = "snoozed",
                    Label = string.Format(CultureInfo.InvariantCulture, "Snoozed ({0})", badge.SnoozedCount),
                    Mode = HealthHubFilterMode.ShowSnoozed,
                    Count = badge.SnoozedCount,
                    IsActive = criteria.Mode == HealthHubFilterMode.ShowSnoozed,
                    Tone = HealthHubThemeAdapter.ForFilterChip(criteria.Mode == HealthHubFilterMode.ShowSnoozed),
                },
            };

            bool canDraft = actionBridge?.Hooks.CanOpenDraftSpecDialog ?? false;
            bool canReply = actionBridge?.Hooks.CanLaunchAiSession ?? false;
            bool canOpenUrl = actionBridge?.Hooks.CanOpenExternalUrl ?? false;

            var validKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (HealthAlertViewItem item in filteredView.VisibleAlertItems)
            {
                if (!string.IsNullOrWhiteSpace(item.Card.DedupKey))
                {
                    validKeys.Add(item.Card.DedupKey);
                }
            }

            if (validKeys.Count == 0)
            {
                selectedDedupKey = null;
            }
            else if (string.IsNullOrWhiteSpace(selectedDedupKey) || !validKeys.Contains(selectedDedupKey))
            {
                selectedDedupKey = filteredView.VisibleAlertItems[0].Card.DedupKey;
            }

            var flatCards = new List<AlertCardViewModel>(filteredView.VisibleAlertItems.Count);
            var builtGroups = new List<AlertGroupViewModel>(DailyWatchFeedSnapshot.AllCategories.Count);

            foreach (HealthAlertCategory category in DailyWatchFeedSnapshot.AllCategories)
            {
                IReadOnlyList<HealthAlertViewItem> rawItems = filteredView.VisibleAlertsByCategory.TryGetValue(category, out IReadOnlyList<HealthAlertViewItem>? found)
                    ? found
                    : Array.Empty<HealthAlertViewItem>();

                var cards = new AlertCardViewModel[rawItems.Count];
                for (int i = 0; i < rawItems.Count; i++)
                {
                    HealthAlertViewItem item = rawItems[i];
                    HealthAlertCard c = item.Card;
                    HealthHubTone sevTone = HealthHubThemeAdapter.ForAlertSeverity(c.Severity);
                    bool urlValid = HealthSourceUrlValidator.Validate(c.SourceUrl).IsValid;
                    bool isReplyCategory = category == HealthAlertCategory.UnrepliedUserReviews ||
                        category == HealthAlertCategory.ForumsDueForUpdate ||
                        category == HealthAlertCategory.CommunityMentions ||
                        !string.IsNullOrWhiteSpace(c.ReplyDraft);
                    bool isBugCategory = category == HealthAlertCategory.StoreCrashesAnrs ||
                        category == HealthAlertCategory.StuckReviews ||
                        category == HealthAlertCategory.UnrepliedUserReviews;

                    string snoozeExpiry = item.IsSnoozed && item.SnoozeExpiresAtLocal.HasValue
                        ? "until " + HealthFileIo.FormatLocalStamp(item.SnoozeExpiresAtLocal.Value)
                        : string.Empty;

                    var vm = new AlertCardViewModel
                    {
                        Card = c,
                        DedupKey = c.DedupKey ?? string.Empty,
                        Category = c.Category,
                        RepoKey = c.RepoKey ?? string.Empty,
                        ProductChannel = c.ProductChannel ?? string.Empty,
                        Title = c.Title ?? string.Empty,
                        Detail = c.Detail ?? string.Empty,
                        AgeText = HealthHubThemeAdapter.FormatAlertAge(c.AgeDays, c.FirstSeenDate, c.FirstSeenIso),
                        SeverityTone = sevTone,
                        IsNewToday = c.IsNewToday,
                        NewBadgeText = c.IsNewToday ? HealthHubThemeAdapter.ForNewBadge().Badge : string.Empty,
                        IsSnoozed = item.IsSnoozed,
                        SnoozeButtonLabel = item.IsSnoozed ? "Unsnooze" : "Snooze until tomorrow",
                        SnoozeExpiryText = snoozeExpiry,
                        ReplyDraft = c.ReplyDraft ?? string.Empty,
                        LinkedTickets = c.LinkedTickets ?? Array.Empty<HealthLinkedTicket>(),
                        HasLinkedTicket = c.LinkedTickets != null && c.LinkedTickets.Count > 0,
                        HasValidSourceUrl = urlValid,
                        ShowDraftBugTicket = isBugCategory && canDraft,
                        ShowDraftReplySession = isReplyCategory && canReply,
                        ShowOpenSourcePage = urlValid && canOpenUrl,
                        IsSelected = string.Equals(c.DedupKey, selectedDedupKey, StringComparison.OrdinalIgnoreCase),
                    };

                    cards[i] = vm;
                    flatCards.Add(vm);
                }

                builtGroups.Add(new AlertGroupViewModel
                {
                    Category = category,
                    Title = HealthHubThemeAdapter.CategoryTitle(category),
                    Count = cards.Length,
                    IsCollapsed = collapsedGroups.Contains(category),
                    Cards = cards,
                });
            }

            groups = builtGroups.ToArray();
            visibleCards = flatCards.ToArray();

            if (visibleCards.Count == 0)
            {
                if (criteria.Mode == HealthHubFilterMode.ShowSnoozed)
                {
                    emptyStateMessage = "No snoozed alerts right now.";
                }
                else if (banner.IsVisible)
                {
                    emptyStateMessage = "Zero alerts shown here, but some sources could not be read - see the amber banner above.";
                }
                else if (criteria.Mode != HealthHubFilterMode.All || criteria.HasProjectFilter)
                {
                    emptyStateMessage = "No Daily Watch alerts match the active filter chips.";
                }
                else if (badge.SnoozedCount > 0)
                {
                    emptyStateMessage = string.Format(
                        CultureInfo.InvariantCulture,
                        "No active alerts. {0} snoozed item(s) are tucked behind the Snoozed chip.",
                        badge.SnoozedCount);
                }
                else
                {
                    emptyStateMessage = "All readable Daily Watch channels are clear.";
                }
            }
            else
            {
                emptyStateMessage = string.Empty;
            }
        }

        private bool RecordBoolAction(string actionName, string dedupKey, bool succeeded, string message)
        {
            lastActionFeedback = message;
            ActionCompleted?.Invoke(this, new DailyWatchFeedActionEventArgs(actionName, dedupKey, succeeded, message));
            RaiseStateChanged();
            return succeeded;
        }

        private HealthHookResult RecordHookAction(string actionName, string dedupKey, HealthHookResult result)
        {
            string message = !string.IsNullOrWhiteSpace(result.Message)
                ? result.Message
                : (result.Handled ? $"{actionName} completed." : $"{actionName} unavailable.");
            lastActionFeedback = message;
            ActionCompleted?.Invoke(this, new DailyWatchFeedActionEventArgs(actionName, dedupKey, result.Handled, message));
            RaiseStateChanged();
            return result;
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_HEALTH_CORE_ONLY
    /// <summary>Prominent amber banner listing every unreadable console, watcher, store gap, or overdue routine.</summary>
    public sealed class UnreadableSourceBannerElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private UnreadableSourceBannerViewModel model = UnreadableSourceBannerViewModel.Empty;

        public UnreadableSourceBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Unreadable source and overdue watch warning banner");
            AutomationProperties.SetAutomationId(this, "pq.health.unreadable-banner");
        }

        public void Update(UnreadableSourceBannerViewModel? nextModel)
        {
            model = nextModel ?? UnreadableSourceBannerViewModel.Empty;
            Visibility = model.IsVisible ? Visibility.Visible : Visibility.Collapsed;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (!model.IsVisible)
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            int lineCount = 2; // headline + reassurance
            if (!string.IsNullOrWhiteSpace(model.OverdueLine))
            {
                lineCount++;
            }

            lineCount += Math.Min(6, model.Entries.Count);
            if (model.Entries.Count > 6)
            {
                lineCount++;
            }

            double height = m.Gap * 2 + lineCount * Math.Max(18.0, m.LineHeight);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (!model.IsVisible || ActualWidth <= 4 || ActualHeight <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? fill = resolver.ResolveBrush(this, model.Tone.FillRole);
            Brush? ink = resolver.ResolveBrush(this, model.Tone.InkRole);
            Pen? borderPen = resolver.CreatePen(this, model.Tone.BorderRole, Math.Max(1.0, m.BorderThickness));

            var rect = new Rect(0, 0, ActualWidth, ActualHeight);
            dc.DrawRectangle(fill, null, rect);
            if (borderPen != null)
            {
                dc.DrawRectangle(null, borderPen, new Rect(0.5, 0.5, Math.Max(0, ActualWidth - 1), Math.Max(0, ActualHeight - 1)));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            double lineH = Math.Max(18.0, m.LineHeight);
            double x = m.Gutter;
            double maxW = Math.Max(40.0, ActualWidth - x - m.Gutter);
            double y = m.Gap;

            string headerText = string.Concat(model.Tone.Badge, " ", model.Headline);
            var headFt = new FormattedText(headerText, host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, ink, ppd)
            {
                MaxTextWidth = maxW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(headFt, new Point(x, y + (lineH - headFt.Height) / 2.0));
            y += lineH;

            var reFt = new FormattedText(model.ReassuranceLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = maxW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(reFt, new Point(x, y + (lineH - reFt.Height) / 2.0));
            y += lineH;

            if (!string.IsNullOrWhiteSpace(model.OverdueLine))
            {
                var ovFt = new FormattedText("[OVERDUE] " + model.OverdueLine, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd)
                {
                    MaxTextWidth = maxW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(ovFt, new Point(x, y + (lineH - ovFt.Height) / 2.0));
                y += lineH;
            }

            int shown = Math.Min(6, model.Entries.Count);
            for (int i = 0; i < shown; i++)
            {
                var eFt = new FormattedText("- " + model.Entries[i].DisplayLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
                {
                    MaxTextWidth = maxW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(eFt, new Point(x, y + (lineH - eFt.Height) / 2.0));
                y += lineH;
            }

            if (model.Entries.Count > shown)
            {
                string moreText = string.Format(CultureInfo.InvariantCulture, "- +{0} more unreadable source(s)", model.Entries.Count - shown);
                var moreFt = new FormattedText(moreText, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd);
                dc.DrawText(moreFt, new Point(x, y + (lineH - moreFt.Height) / 2.0));
            }
        }
    }

    /// <summary>Filter chip bar hosting All, Critical only, New today, single-project selector, and Snoozed (N).</summary>
    public sealed class HealthFilterChipBarElement : FrameworkElement
    {
        private sealed class ChipHit
        {
            public ChipHit(Rect bounds, FilterChipViewModel chip)
            {
                Bounds = bounds;
                Chip = chip;
            }

            public Rect Bounds { get; }
            public FilterChipViewModel Chip { get; }
        }

        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly DailyWatchFeedController controller;
        private readonly List<ChipHit> chipHits = new List<ChipHit>();

        public HealthFilterChipBarElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            DailyWatchFeedController controller)
        {
            this.host = host;
            this.resolver = resolver;
            this.controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Daily Watch filter chips");
            AutomationProperties.SetAutomationId(this, "pq.health.filter-chips");

            MouseLeftButtonDown += OnMouseLeftButtonDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            double chipH = Math.Max(24.0, m.SmallTextSize + m.Gap * 3);
            return new Size(width, chipH + m.Gap * 2);
        }

        private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pt = e.GetPosition(this);
            for (int i = 0; i < chipHits.Count; i++)
            {
                if (!chipHits[i].Bounds.Contains(pt))
                {
                    continue;
                }

                FilterChipViewModel chip = chipHits[i].Chip;
                if (chip.IsProjectSelector)
                {
                    controller.CycleProjectFilter();
                }
                else
                {
                    controller.SetFilterMode(chip.Mode);
                }

                e.Handled = true;
                return;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            chipHits.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 4 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? bg = resolver.ResolveBrush(this, "SurfaceRaised");
            Pen? hairline = resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? focusPen = resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double chipH = Math.Max(22.0, height - m.Gap * 2);
            double x = m.Gutter;
            double y = (height - chipH) / 2.0;

            IReadOnlyList<FilterChipViewModel> chips = controller.FilterChips;
            for (int i = 0; i < chips.Count; i++)
            {
                FilterChipViewModel chip = chips[i];
                string text = chip.IsProjectSelector
                    ? (chip.IsActive ? chip.Label + " [x]" : chip.Label)
                    : chip.Id == "snoozed"
                        ? chip.Label
                        : string.Format(CultureInfo.InvariantCulture, "{0} ({1})", chip.Label, chip.Count);

                Brush? fill = resolver.ResolveBrush(this, chip.Tone.FillRole);
                Brush? ink = resolver.ResolveBrush(this, chip.Tone.InkRole);
                Pen? borderPen = resolver.CreatePen(this, chip.Tone.BorderRole, m.BorderThickness);
                var ft = new FormattedText(text, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
                double chipW = ft.Width + m.Gutter * 2;
                if (x + chipW > width - m.Gutter && i > 0)
                {
                    break;
                }

                var rect = new Rect(x, y, chipW, chipH);
                dc.DrawRoundedRectangle(fill, borderPen, rect, m.CornerRadius * 2, m.CornerRadius * 2);
                dc.DrawText(ft, new Point(x + m.Gutter, y + (chipH - ft.Height) / 2.0));
                chipHits.Add(new ChipHit(rect, chip));
                x += chipW + m.Gap;
            }

            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }
    }

    /// <summary>Separate Section 7.3 summary strip for stuck external PRs and reviews excluded from primary badge.</summary>
    public sealed class StuckExternalWaitStripElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private StuckExternalWaitStripViewModel model = StuckExternalWaitStripViewModel.Empty;

        public StuckExternalWaitStripElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host;
            this.resolver = resolver;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Stuck external waits summary strip");
            AutomationProperties.SetAutomationId(this, "pq.health.external-waits-strip");
        }

        public void Update(StuckExternalWaitStripViewModel? nextModel)
        {
            model = nextModel ?? StuckExternalWaitStripViewModel.Empty;
            Visibility = model.IsVisible ? Visibility.Visible : Visibility.Collapsed;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (!model.IsVisible)
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            return new Size(width, Math.Max(28.0, m.LineHeight + m.Gap * 2.5));
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (!model.IsVisible || ActualWidth <= 4 || ActualHeight <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? fill = resolver.ResolveBrush(this, model.Tone.FillRole);
            Brush? ink = resolver.ResolveBrush(this, model.Tone.InkRole);
            Brush? muted = resolver.ResolveBrush(this, "TextMuted");
            Pen? hairline = resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(fill, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, ActualHeight - 0.5), new Point(ActualWidth, ActualHeight - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double x = m.Gutter;
            string head = string.Concat(model.Tone.Badge, " ", model.Headline);
            var headFt = new FormattedText(head, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            dc.DrawText(headFt, new Point(x, (ActualHeight - headFt.Height) / 2.0));
            x += headFt.Width + m.Gutter;

            if (x < ActualWidth - 80 && !string.IsNullOrWhiteSpace(model.DetailLine))
            {
                var detFt = new FormattedText(model.DetailLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, muted, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, ActualWidth - x - m.Gutter),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(detFt, new Point(x, (ActualHeight - detFt.Height) / 2.0));
            }
        }
    }

    internal sealed class DailyWatchAlertListElement : FrameworkElement
    {
        private sealed class HitRegion
        {
            public HitRegion(Rect bounds, string key, string actionKind, HealthAlertCategory category = HealthAlertCategory.ReadyToPublish)
            {
                Bounds = bounds;
                Key = key;
                ActionKind = actionKind;
                Category = category;
            }

            public Rect Bounds { get; }
            public string Key { get; }
            public string ActionKind { get; }
            public HealthAlertCategory Category { get; }
        }

        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly DailyWatchFeedController controller;
        private readonly List<HitRegion> hitRegions = new List<HitRegion>();
        private double scrollOffset;
        private double totalContentHeight;

        public DailyWatchAlertListElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            DailyWatchFeedController controller)
        {
            this.host = host;
            this.resolver = resolver;
            this.controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Grouped Daily Watch alert cards");
            AutomationProperties.SetAutomationId(this, "pq.health.alert-feed.list");

            MouseLeftButtonDown += OnMouseLeftButtonDown;
            MouseWheel += OnMouseWheel;
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        private void OnMouseWheel(object sender, MouseWheelEventArgs e)
        {
            double maxScroll = Math.Max(0, totalContentHeight - ActualHeight);
            scrollOffset = Math.Clamp(scrollOffset + (e.Delta > 0 ? -48 : 48), 0, maxScroll);
            InvalidateVisual();
            e.Handled = true;
        }

        private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pt = e.GetPosition(this);
            for (int i = hitRegions.Count - 1; i >= 0; i--)
            {
                HitRegion region = hitRegions[i];
                if (!region.Bounds.Contains(pt))
                {
                    continue;
                }

                if (region.ActionKind == "group-toggle")
                {
                    controller.ToggleGroupCollapsed(region.Category);
                    e.Handled = true;
                    return;
                }

                controller.SelectCard(region.Key);
                switch (region.ActionKind)
                {
                    case "snooze":
                        _ = controller.SnoozeCard(region.Key);
                        break;
                    case "unsnooze":
                        _ = controller.UnsnoozeCard(region.Key);
                        break;
                    case "draft-bug":
                        _ = controller.DraftBugTicket(region.Key);
                        break;
                    case "draft-reply":
                        _ = controller.DraftReplyInAiSession(region.Key);
                        break;
                    case "open-source":
                        _ = controller.OpenSourcePage(region.Key);
                        break;
                    case "open-ticket":
                        _ = controller.OpenLinkedTicket(region.Key);
                        break;
                }

                e.Handled = true;
                return;
            }
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Down)
            {
                controller.MoveSelection(1);
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                controller.MoveSelection(-1);
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            hitRegions.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 4 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? bg = resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? band = resolver.ResolveBrush(this, "Band");
            Brush? raised = resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selected = resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(this, "TextMuted");
            Pen? hairline = resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? borderPen = resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? focusPen = resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double groupH = Math.Max(26.0, m.RowHeight);
            double lineH = Math.Max(18.0, m.LineHeight);
            double chipH = Math.Max(22.0, m.SmallTextSize + m.Gap * 2.5);

            IReadOnlyList<AlertGroupViewModel> groups = controller.Groups;
            double measured = 0;
            for (int g = 0; g < groups.Count; g++)
            {
                AlertGroupViewModel grp = groups[g];
                if (grp.Count == 0)
                {
                    continue;
                }

                measured += groupH;
                if (!grp.IsCollapsed)
                {
                    for (int c = 0; c < grp.Cards.Count; c++)
                    {
                        measured += EstimateCardHeight(grp.Cards[c], lineH, chipH, m.Gap) + m.Gap;
                    }
                }
            }

            totalContentHeight = measured + m.Gap;
            double maxScroll = Math.Max(0, totalContentHeight - height);
            scrollOffset = Math.Clamp(scrollOffset, 0, maxScroll);

            double y = -scrollOffset;
            for (int g = 0; g < groups.Count; g++)
            {
                AlertGroupViewModel grp = groups[g];
                if (grp.Count == 0)
                {
                    continue;
                }

                if (y + groupH >= 0 && y <= height)
                {
                    var grpRect = new Rect(0, y, width, groupH);
                    dc.DrawRectangle(band, null, grpRect);
                    string chev = grp.IsCollapsed ? ">" : "v";
                    string grpLabel = string.Format(CultureInfo.InvariantCulture, "{0}  {1} ({2})", chev, grp.Title, grp.Count);
                    var grpFt = new FormattedText(grpLabel, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textPrimary, ppd);
                    dc.DrawText(grpFt, new Point(m.Gutter, y + (groupH - grpFt.Height) / 2.0));
                    if (hairline != null)
                    {
                        dc.DrawLine(hairline, new Point(0, y + groupH - 0.5), new Point(width, y + groupH - 0.5));
                    }

                    hitRegions.Add(new HitRegion(grpRect, grp.Category.ToString(), "group-toggle", grp.Category));
                }

                y += groupH;
                if (grp.IsCollapsed)
                {
                    continue;
                }

                for (int c = 0; c < grp.Cards.Count; c++)
                {
                    AlertCardViewModel card = grp.Cards[c];
                    double cardH = EstimateCardHeight(card, lineH, chipH, m.Gap);
                    if (y + cardH >= 0 && y <= height)
                    {
                        DrawCard(dc, card, m.Gutter, y + m.Gap * 0.5, Math.Max(120.0, width - m.Gutter * 2), cardH - m.Gap * 0.5,
                            lineH, chipH, m, raised, selected, textPrimary, textMuted, borderPen, body, bold, ppd);
                    }

                    y += cardH + m.Gap * 0.5;
                }
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }

        private void DrawCard(
            DrawingContext dc,
            AlertCardViewModel card,
            double x,
            double y,
            double w,
            double h,
            double lineH,
            double chipH,
            RichSurfaceMetricsSnapshot m,
            Brush? raised,
            Brush? selected,
            Brush? textPrimary,
            Brush? textMuted,
            Pen? borderPen,
            Typeface body,
            Typeface bold,
            double ppd)
        {
            var cardRect = new Rect(x, y, w, h);
            Pen? accentBorder = resolver.CreatePen(this, card.SeverityTone.BorderRole, card.IsSelected ? 2.0 : m.BorderThickness);
            dc.DrawRoundedRectangle(card.IsSelected ? selected : raised, accentBorder ?? borderPen, cardRect, m.CornerRadius, m.CornerRadius);
            hitRegions.Add(new HitRegion(cardRect, card.DedupKey, "select"));

            double cx = x + m.Gutter;
            double cy = y + m.Gap;
            double innerW = Math.Max(60.0, w - m.Gutter * 2);

            // Row 1: severity badge, NEW badge, SNOOZED badge, product/channel, age.
            double bx = cx;
            bx = DrawBadge(dc, card.SeverityTone.Badge, card.SeverityTone, bx, cy, Math.Max(18.0, m.SmallTextSize + 5), m, bold, ppd);
            if (card.IsNewToday)
            {
                HealthHubTone newTone = HealthHubThemeAdapter.ForNewBadge();
                bx = DrawBadge(dc, newTone.Badge, newTone, bx, cy, Math.Max(18.0, m.SmallTextSize + 5), m, bold, ppd);
            }

            if (card.IsSnoozed)
            {
                HealthHubTone snzTone = HealthHubThemeAdapter.ForSnoozedBadge();
                bx = DrawBadge(dc, snzTone.Badge, snzTone, bx, cy, Math.Max(18.0, m.SmallTextSize + 5), m, bold, ppd);
            }

            string meta = string.Join(" - ", new[]
            {
                card.RepoKey,
                card.ProductChannel,
                card.AgeText,
                card.SnoozeExpiryText,
            }.Where(s => !string.IsNullOrWhiteSpace(s)));

            if (meta.Length > 0)
            {
                var metaFt = new FormattedText(meta, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, x + w - m.Gutter - bx),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(metaFt, new Point(bx, cy + (Math.Max(18.0, m.SmallTextSize + 5) - metaFt.Height) / 2.0));
            }

            cy += lineH + m.Gap * 0.5;

            // Row 2: title.
            var titleFt = new FormattedText(card.Title, host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd)
            {
                MaxTextWidth = innerW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(titleFt, new Point(cx, cy + (lineH - titleFt.Height) / 2.0));
            cy += lineH;

            // Row 3: detail (optional).
            if (!string.IsNullOrWhiteSpace(card.Detail))
            {
                var detFt = new FormattedText(card.Detail, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = innerW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(detFt, new Point(cx, cy + (lineH - detFt.Height) / 2.0));
                cy += lineH;
            }

            // Row 4: action buttons (snooze/unsnooze + Action Bridge).
            cy += m.Gap * 0.5;
            double ax = cx;
            ax = DrawButtonChip(dc, card.SnoozeButtonLabel, card.DedupKey, card.IsSnoozed ? "unsnooze" : "snooze", ax, cy, chipH, m, bold, borderPen, ppd);
            if (card.ShowDraftBugTicket)
            {
                ax = DrawButtonChip(dc, "Draft Bug Ticket", card.DedupKey, "draft-bug", ax, cy, chipH, m, bold, borderPen, ppd);
            }

            if (card.ShowDraftReplySession)
            {
                ax = DrawButtonChip(dc, "Draft Reply in AI Session", card.DedupKey, "draft-reply", ax, cy, chipH, m, bold, borderPen, ppd);
            }

            if (card.ShowOpenSourcePage)
            {
                ax = DrawButtonChip(dc, "Open Source Page", card.DedupKey, "open-source", ax, cy, chipH, m, bold, borderPen, ppd);
            }

            if (card.HasLinkedTicket)
            {
                _ = DrawButtonChip(dc, "Open Ticket", card.DedupKey, "open-ticket", ax, cy, chipH, m, bold, borderPen, ppd);
            }
        }

        private double DrawBadge(
            DrawingContext dc,
            string text,
            HealthHubTone tone,
            double x,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface bold,
            double ppd)
        {
            Brush? fill = resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = resolver.ResolveBrush(this, tone.InkRole);
            Pen? borderPen = resolver.CreatePen(this, tone.BorderRole, m.BorderThickness);
            var ft = new FormattedText(text, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            double w = ft.Width + m.Gap * 2;
            dc.DrawRoundedRectangle(fill, borderPen, new Rect(x, y, w, h), m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + m.Gap, y + (h - ft.Height) / 2.0));
            return x + w + m.Gap;
        }

        private double DrawButtonChip(
            DrawingContext dc,
            string caption,
            string dedupKey,
            string actionKind,
            double x,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface bold,
            Pen? borderPen,
            double ppd)
        {
            Brush? fill = resolver.ResolveBrush(this, "Control");
            Brush? ink = resolver.ResolveBrush(this, "TextPrimary");
            var ft = new FormattedText(caption, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            double w = ft.Width + m.Gutter * 2;
            var rect = new Rect(x, y, w, h);
            dc.DrawRoundedRectangle(fill, borderPen, rect, m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + m.Gutter, y + (h - ft.Height) / 2.0));
            hitRegions.Add(new HitRegion(rect, dedupKey, actionKind));
            return x + w + m.Gap;
        }

        private static double EstimateCardHeight(AlertCardViewModel card, double lineH, double chipH, double gap)
        {
            double h = gap + lineH + gap * 0.5 + lineH;
            if (!string.IsNullOrWhiteSpace(card.Detail))
            {
                h += lineH;
            }

            h += gap * 0.5 + chipH + gap * 1.5;
            return h;
        }
    }

    /// <summary>WPF + Sza.UiKit 0.19.1 composite Daily Watch Alert Feed control.</summary>
    public sealed class DailyWatchFeedControl : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly DailyWatchFeedController controller;
        private readonly UnreadableSourceBannerElement? bannerElement;
        private readonly HealthFilterChipBarElement chipBar;
        private readonly KitCommandBar commandBar;
        private readonly StuckExternalWaitStripElement externalWaitsStrip;
        private readonly DailyWatchAlertListElement alertList;
        private readonly KitEmptyState emptyState;
        private bool disposed;

        public DailyWatchFeedControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            DailyWatchFeedController controller,
            bool showUnreadableBanner = true)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.controller = controller ?? throw new ArgumentNullException(nameof(controller));

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Daily Watch alert feed");
            AutomationProperties.SetAutomationId(this, "pq.health.alert-feed");

            if (showUnreadableBanner)
            {
                bannerElement = new UnreadableSourceBannerElement(this.host, this.resolver);
                DockPanel.SetDock(bannerElement, Dock.Top);
                Children.Add(bannerElement);
            }

            chipBar = new HealthFilterChipBarElement(this.host, this.resolver, this.controller);
            DockPanel.SetDock(chipBar, Dock.Top);
            Children.Add(chipBar);

            var commands = new[]
            {
                new KitCommand("health.alert.snooze", "Snooze until tomorrow", ctx =>
                {
                    AlertCardViewModel? sel = this.controller.SelectedCard;
                    if (sel != null)
                    {
                        if (sel.IsSnoozed)
                        {
                            _ = this.controller.UnsnoozeCard(sel.DedupKey);
                        }
                        else
                        {
                            _ = this.controller.SnoozeCard(sel.DedupKey);
                        }
                    }

                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => this.controller.SelectedCard?.IsSnoozed == true ? "Unsnooze" : "Snooze until tomorrow",
                    CanRun = _ => this.controller.SelectedCard != null,
                    Description = "Temporarily hide the selected alert until next local midnight.",
                },
                new KitCommand("health.alert.draft-bug", "Draft Bug Ticket", ctx =>
                {
                    _ = this.controller.DraftBugTicket();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedCard?.ShowDraftBugTicket == true,
                    CanRun = _ => this.controller.SelectedCard?.ShowDraftBugTicket == true,
                    Description = "Open New Spec pre-filled with this alert's details.",
                },
                new KitCommand("health.alert.draft-reply", "Draft Reply in AI Session", ctx =>
                {
                    _ = this.controller.DraftReplyInAiSession();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.terminal",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedCard?.ShowDraftReplySession == true,
                    CanRun = _ => this.controller.SelectedCard?.ShowDraftReplySession == true,
                    Description = "Launch a draft-only AI reply session (no automatic public posting).",
                },
                new KitCommand("health.alert.open-source", "Open Source Page", ctx =>
                {
                    _ = this.controller.OpenSourcePage();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.open-external",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedCard?.ShowOpenSourcePage == true,
                    CanRun = _ => this.controller.SelectedCard?.ShowOpenSourcePage == true,
                    Description = "Open the validated http:// or https:// source page in the browser.",
                },
                new KitCommand("health.alert.clear-filters", "Clear Filters", ctx =>
                {
                    this.controller.ClearFilters();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.Criteria.Mode != HealthHubFilterMode.All || this.controller.Criteria.HasProjectFilter,
                    Description = "Reset filter chips back to All alerts.",
                },
            };

            commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(commandBar, "Selected alert actions");
            AutomationProperties.SetAutomationId(commandBar, "pq.health.alert-feed.commands");

            var cmdSurface = new KitBarSurface(hairlineAtTop: false) { Child = commandBar };
            DockPanel.SetDock(cmdSurface, Dock.Top);
            Children.Add(cmdSurface);

            externalWaitsStrip = new StuckExternalWaitStripElement(this.host, this.resolver);
            DockPanel.SetDock(externalWaitsStrip, Dock.Top);
            Children.Add(externalWaitsStrip);

            emptyState = new KitEmptyState
            {
                State = new EmptyState(this.controller.EmptyStateMessage),
                Visibility = Visibility.Collapsed,
            };
            AutomationProperties.SetAutomationId(emptyState, "pq.health.alert-feed.empty");

            alertList = new DailyWatchAlertListElement(this.host, this.resolver, this.controller);
            var body = new Grid();
            body.Children.Add(alertList);
            body.Children.Add(emptyState);
            Children.Add(body);

            this.controller.StateChanged += OnControllerStateChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public DailyWatchFeedController Controller => controller;

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                bannerElement?.InvalidateVisual();
                chipBar.InvalidateVisual();
                externalWaitsStrip.InvalidateVisual();
                alertList.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            bannerElement?.Update(controller.Banner);
            externalWaitsStrip.Update(controller.StuckExternalWaitStrip);
            chipBar.InvalidateVisual();

            bool hasCards = controller.VisibleCards.Count > 0;
            emptyState.State = new EmptyState(controller.EmptyStateMessage);
            emptyState.Visibility = hasCards ? Visibility.Collapsed : Visibility.Visible;
            alertList.Visibility = hasCards ? Visibility.Visible : Visibility.Collapsed;
            alertList.InvalidateVisual();
            commandBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (disposed)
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

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            controller.StateChanged -= OnControllerStateChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
        }
    }
#endif
}
