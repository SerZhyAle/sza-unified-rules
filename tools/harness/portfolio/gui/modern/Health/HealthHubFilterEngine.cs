#nullable enable
// CANONR-1038 (child 2/5 of CANONR-0939): pure read-only filter chip engine and actionable
// badge calculator over HealthHubSnapshot and HealthSnoozeState (Sections 3.5, 3.6, 7.2, 7.3).
// Zero file I/O, zero WPF, zero network calls, zero process launches.
using System;
using System.Collections.Generic;
using System.Linq;

namespace PQShell.Modern.Health
{
    public enum HealthHubFilterMode
    {
        All,
        CriticalOnly,
        NewToday,
        ShowSnoozed,
    }

    /// <summary>Filter chip selection for the Portfolio Health Hub.</summary>
    public sealed class HealthHubFilterCriteria
    {
        public static readonly HealthHubFilterCriteria Default = new HealthHubFilterCriteria();

        public HealthHubFilterMode Mode { get; init; } = HealthHubFilterMode.All;
        public string ProjectKey { get; init; } = string.Empty;

        public bool ShowSnoozed => Mode == HealthHubFilterMode.ShowSnoozed;
        public bool CriticalOnly => Mode == HealthHubFilterMode.CriticalOnly;
        public bool NewTodayOnly => Mode == HealthHubFilterMode.NewToday;
        public bool HasProjectFilter => !string.IsNullOrWhiteSpace(ProjectKey);

        public static string ToStateToken(HealthHubFilterMode mode)
        {
            return mode switch
            {
                HealthHubFilterMode.CriticalOnly => "critical",
                HealthHubFilterMode.NewToday => "new-today",
                HealthHubFilterMode.ShowSnoozed => "snoozed",
                _ => "all",
            };
        }

        public static HealthHubFilterMode ParseStateToken(string? token)
        {
            return (token ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "critical" or "criticalonly" or "critical-only" => HealthHubFilterMode.CriticalOnly,
                "new-today" or "newtoday" or "new" => HealthHubFilterMode.NewToday,
                "snoozed" or "showsnoozed" or "show-snoozed" => HealthHubFilterMode.ShowSnoozed,
                _ => HealthHubFilterMode.All,
            };
        }
    }

    /// <summary>Alert card paired with its evaluated local snooze state.</summary>
    public sealed class HealthAlertViewItem
    {
        public HealthAlertCard Card { get; init; } = new HealthAlertCard();
        public bool IsSnoozed { get; init; }
        public DateTimeOffset? SnoozedAtLocal { get; init; }
        public DateTimeOffset? SnoozeExpiresAtLocal { get; init; }
    }

    /// <summary>
    /// Actionable badge summary separating primary tray/dashboard count (Section 7.3)
    /// from stuck external waits and snoozed items (Section 7.2).
    /// </summary>
    public sealed class HealthBadgeSummary
    {
        public static readonly HealthBadgeSummary Empty = new HealthBadgeSummary();

        public int RedNightlyCount { get; init; }
        public int ActiveStoreCrashCount { get; init; }
        public int ActiveUnrepliedReviewCount { get; init; }
        public bool IsDailyWatchOverdue { get; init; }
        public int OverdueDailyWatchCount => IsDailyWatchOverdue ? 1 : 0;

        public int PrimaryActionableCount =>
            RedNightlyCount + ActiveStoreCrashCount + ActiveUnrepliedReviewCount + OverdueDailyWatchCount;

        public bool HasPrimaryActionable => PrimaryActionableCount > 0;

        public int StuckExternalWaitCount { get; init; }
        public int InReviewInfoCount { get; init; }
        public int SnoozedCount { get; init; }
        public int CriticalAlertCount { get; init; }
        public int NewTodayAlertCount { get; init; }
        public int ActiveAlertCount { get; init; }
        public int ReadyToPublishCount { get; init; }
        public int ForumsDueCount { get; init; }
        public int CommunityMentionsCount { get; init; }
        public int UnreadableSourceCount { get; init; }
    }

    /// <summary>Filtered projection of a HealthHubSnapshot with full-snapshot badge math.</summary>
    public sealed class HealthHubFilteredView
    {
        public HealthHubFilterCriteria Criteria { get; init; } = HealthHubFilterCriteria.Default;
        public HealthBadgeSummary Badge { get; init; } = HealthBadgeSummary.Empty;
        public IReadOnlyList<NightlyProjectRow> VisibleNightlyRows { get; init; } = Array.Empty<NightlyProjectRow>();
        public IReadOnlyList<HealthAlertViewItem> VisibleAlertItems { get; init; } = Array.Empty<HealthAlertViewItem>();
        public IReadOnlyList<HealthAlertCard> VisibleAlerts { get; init; } = Array.Empty<HealthAlertCard>();
        public IReadOnlyDictionary<HealthAlertCategory, IReadOnlyList<HealthAlertViewItem>> VisibleAlertsByCategory { get; init; } =
            HealthHubFilterEngine.BuildEmptyCategoryMap();
        public IReadOnlyList<HealthAlertViewItem> SnoozedAlerts { get; init; } = Array.Empty<HealthAlertViewItem>();
        public IReadOnlyList<HealthAlertCard> StuckExternalWaitAlerts { get; init; } = Array.Empty<HealthAlertCard>();
        public IReadOnlyList<string> AvailableProjects { get; init; } = Array.Empty<string>();
        public int TotalSnoozedCount => Badge.SnoozedCount;
    }

    public sealed class HealthHubFilterEngine
    {
        public HealthBadgeSummary ComputeBadge(
            HealthHubSnapshot? snapshot,
            HealthSnoozeState? snoozeState,
            DateTimeOffset? now = null)
        {
            if (snapshot == null)
            {
                return HealthBadgeSummary.Empty;
            }

            DateTimeOffset evaluatedAt = now ?? snapshot.CapturedAt;
            HealthSnoozeState safeSnooze = snoozeState ?? HealthSnoozeState.Empty;

            int redNightlyCount = 0;
            foreach (NightlyProjectRow row in snapshot.NightlyRows)
            {
                if (row != null && (row.State == NightlyRunState.Red || row.IsLastResultRed))
                {
                    redNightlyCount++;
                }
            }

            int activeCrashes = 0;
            int activeReviews = 0;
            int stuckExternalWaits = 0;
            int inReviewInfo = 0;
            int snoozedCount = 0;
            int criticalCount = 0;
            int newTodayCount = 0;
            int activeAlertCount = 0;
            int readyToPublishCount = 0;
            int forumsDueCount = 0;
            int communityMentionsCount = 0;

            foreach (HealthAlertCard card in snapshot.Alerts)
            {
                if (card == null)
                {
                    continue;
                }

                if (safeSnooze.IsSnoozed(card.DedupKey, evaluatedAt))
                {
                    snoozedCount++;
                    continue;
                }

                activeAlertCount++;
                if (card.Severity == HealthAlertSeverity.Critical)
                {
                    criticalCount++;
                }

                if (card.IsNewToday)
                {
                    newTodayCount++;
                }

                switch (card.Category)
                {
                    case HealthAlertCategory.StoreCrashesAnrs:
                        activeCrashes++;
                        break;
                    case HealthAlertCategory.UnrepliedUserReviews:
                        activeReviews++;
                        break;
                    case HealthAlertCategory.StuckReviews:
                        if (card.Severity == HealthAlertSeverity.Info)
                        {
                            inReviewInfo++;
                        }
                        else
                        {
                            stuckExternalWaits++;
                        }
                        break;
                    case HealthAlertCategory.ReadyToPublish:
                        readyToPublishCount++;
                        break;
                    case HealthAlertCategory.ForumsDueForUpdate:
                        forumsDueCount++;
                        break;
                    case HealthAlertCategory.CommunityMentions:
                        communityMentionsCount++;
                        break;
                }
            }

            return new HealthBadgeSummary
            {
                RedNightlyCount = redNightlyCount,
                ActiveStoreCrashCount = activeCrashes,
                ActiveUnrepliedReviewCount = activeReviews,
                IsDailyWatchOverdue = snapshot.Freshness.IsOverdue,
                StuckExternalWaitCount = stuckExternalWaits,
                InReviewInfoCount = inReviewInfo,
                SnoozedCount = snoozedCount,
                CriticalAlertCount = criticalCount,
                NewTodayAlertCount = newTodayCount,
                ActiveAlertCount = activeAlertCount,
                ReadyToPublishCount = readyToPublishCount,
                ForumsDueCount = forumsDueCount,
                CommunityMentionsCount = communityMentionsCount,
                UnreadableSourceCount = snapshot.UnreadableSources.Count,
            };
        }

        public HealthHubFilteredView Apply(
            HealthHubSnapshot? snapshot,
            HealthSnoozeState? snoozeState,
            HealthHubFilterCriteria? criteria = null,
            DateTimeOffset? now = null)
        {
            HealthHubFilterCriteria safeCriteria = criteria ?? HealthHubFilterCriteria.Default;
            if (snapshot == null)
            {
                return new HealthHubFilteredView
                {
                    Criteria = safeCriteria,
                    Badge = HealthBadgeSummary.Empty,
                    VisibleAlertsByCategory = BuildEmptyCategoryMap(),
                };
            }

            DateTimeOffset evaluatedAt = now ?? snapshot.CapturedAt;
            DateOnly today = DateOnly.FromDateTime(evaluatedAt.LocalDateTime);
            HealthSnoozeState safeSnooze = snoozeState ?? HealthSnoozeState.Empty;
            string projectFilter = (safeCriteria.ProjectKey ?? string.Empty).Trim();
            bool hasProjectFilter = projectFilter.Length > 0;

            HealthBadgeSummary badge = ComputeBadge(snapshot, safeSnooze, evaluatedAt);

            var projectSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var visibleNightly = new List<NightlyProjectRow>();
            foreach (NightlyProjectRow row in snapshot.NightlyRows)
            {
                if (row == null)
                {
                    continue;
                }

                if (!string.IsNullOrWhiteSpace(row.RepoKey))
                {
                    projectSet.Add(row.RepoKey.Trim());
                }

                if (hasProjectFilter && !string.Equals(row.RepoKey?.Trim(), projectFilter, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (MatchesNightlyMode(row, safeCriteria.Mode, today))
                {
                    visibleNightly.Add(row);
                }
            }

            var visibleItems = new List<HealthAlertViewItem>();
            var visibleCards = new List<HealthAlertCard>();
            var snoozedItems = new List<HealthAlertViewItem>();
            var stuckExternalWaits = new List<HealthAlertCard>();
            var categoryBuckets = BuildEmptyCategoryLists();

            foreach (HealthAlertCard card in snapshot.Alerts)
            {
                if (card == null)
                {
                    continue;
                }

                if (!string.IsNullOrWhiteSpace(card.RepoKey))
                {
                    projectSet.Add(card.RepoKey.Trim());
                }

                bool matchesProject = !hasProjectFilter ||
                    string.Equals(card.RepoKey?.Trim(), projectFilter, StringComparison.OrdinalIgnoreCase);

                bool isSnoozed = safeSnooze.TryGetActiveEntry(card.DedupKey, evaluatedAt, out HealthSnoozeEntry? snoozeEntry);
                var item = new HealthAlertViewItem
                {
                    Card = card,
                    IsSnoozed = isSnoozed,
                    SnoozedAtLocal = isSnoozed ? snoozeEntry?.SnoozedAtLocal : null,
                    SnoozeExpiresAtLocal = isSnoozed ? snoozeEntry?.ExpiresAtLocal : null,
                };

                if (!matchesProject)
                {
                    continue;
                }

                if (isSnoozed)
                {
                    snoozedItems.Add(item);
                    if (safeCriteria.Mode == HealthHubFilterMode.ShowSnoozed)
                    {
                        visibleItems.Add(item);
                        visibleCards.Add(card);
                        categoryBuckets[card.Category].Add(item);
                    }
                    continue;
                }

                if (card.Category == HealthAlertCategory.StuckReviews && card.Severity != HealthAlertSeverity.Info)
                {
                    stuckExternalWaits.Add(card);
                }

                if (MatchesAlertMode(card, safeCriteria.Mode))
                {
                    visibleItems.Add(item);
                    visibleCards.Add(card);
                    categoryBuckets[card.Category].Add(item);
                }
            }

            var categoryMap = new Dictionary<HealthAlertCategory, IReadOnlyList<HealthAlertViewItem>>(
                DailyWatchFeedSnapshot.AllCategories.Count);
            foreach (HealthAlertCategory category in DailyWatchFeedSnapshot.AllCategories)
            {
                categoryMap[category] = categoryBuckets[category].ToArray();
            }

            string[] availableProjects = projectSet
                .OrderBy(p => p, StringComparer.OrdinalIgnoreCase)
                .ThenBy(p => p, StringComparer.Ordinal)
                .ToArray();

            return new HealthHubFilteredView
            {
                Criteria = safeCriteria,
                Badge = badge,
                VisibleNightlyRows = visibleNightly.ToArray(),
                VisibleAlertItems = visibleItems.ToArray(),
                VisibleAlerts = visibleCards.ToArray(),
                VisibleAlertsByCategory = categoryMap,
                SnoozedAlerts = snoozedItems.ToArray(),
                StuckExternalWaitAlerts = stuckExternalWaits.ToArray(),
                AvailableProjects = availableProjects,
            };
        }

        internal static IReadOnlyDictionary<HealthAlertCategory, IReadOnlyList<HealthAlertViewItem>> BuildEmptyCategoryMap()
        {
            var map = new Dictionary<HealthAlertCategory, IReadOnlyList<HealthAlertViewItem>>(
                DailyWatchFeedSnapshot.AllCategories.Count);
            foreach (HealthAlertCategory category in DailyWatchFeedSnapshot.AllCategories)
            {
                map[category] = Array.Empty<HealthAlertViewItem>();
            }

            return map;
        }

        private static Dictionary<HealthAlertCategory, List<HealthAlertViewItem>> BuildEmptyCategoryLists()
        {
            var map = new Dictionary<HealthAlertCategory, List<HealthAlertViewItem>>(
                DailyWatchFeedSnapshot.AllCategories.Count);
            foreach (HealthAlertCategory category in DailyWatchFeedSnapshot.AllCategories)
            {
                map[category] = new List<HealthAlertViewItem>();
            }

            return map;
        }

        private static bool MatchesAlertMode(HealthAlertCard card, HealthHubFilterMode mode)
        {
            return mode switch
            {
                HealthHubFilterMode.All => true,
                HealthHubFilterMode.CriticalOnly => card.Severity == HealthAlertSeverity.Critical,
                HealthHubFilterMode.NewToday => card.IsNewToday,
                HealthHubFilterMode.ShowSnoozed => false,
                _ => true,
            };
        }

        private static bool MatchesNightlyMode(NightlyProjectRow row, HealthHubFilterMode mode, DateOnly today)
        {
            return mode switch
            {
                HealthHubFilterMode.CriticalOnly =>
                    row.State == NightlyRunState.Red ||
                    row.State == NightlyRunState.StuckRunning ||
                    row.State == NightlyRunState.Unreadable ||
                    row.IsLastResultRed,
                HealthHubFilterMode.NewToday =>
                    (row.LastRunAt.HasValue && DateOnly.FromDateTime(row.LastRunAt.Value.LocalDateTime) == today) ||
                    (row.RedSince.HasValue && DateOnly.FromDateTime(row.RedSince.Value.LocalDateTime) == today),
                _ => true,
            };
        }
    }
}
