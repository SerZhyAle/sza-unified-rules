#nullable enable
// CANONR-1038 (child 2/5 of CANONR-0939): strictly read-only in-process feed seam for
// Health Hub views and future Remote Bridge consumers (CANONR-0943/CANONR-0944).
// Zero mutation methods, zero listening network ports (invariant 11).
using System;

namespace PQShell.Modern.Health
{
    /// <summary>Atomic snapshot state published by an <see cref="IHealthHubFeed"/>.</summary>
    public sealed class HealthHubFeedState
    {
        public long Sequence { get; init; }
        public DateTimeOffset UpdatedAt { get; init; }
        public HealthHubSnapshot Snapshot { get; init; } = new HealthHubSnapshot();
        public HealthSnoozeState SnoozeState { get; init; } = HealthSnoozeState.Empty;
        public HealthBadgeSummary Badge { get; init; } = HealthBadgeSummary.Empty;
        public string LastChangeReason { get; init; } = string.Empty;

        public static HealthHubFeedState CreateEmpty(string portfolioRoot, DateTimeOffset updatedAt)
        {
            return new HealthHubFeedState
            {
                Sequence = 0,
                UpdatedAt = updatedAt,
                Snapshot = new HealthHubSnapshot
                {
                    CapturedAt = updatedAt,
                    PortfolioRoot = portfolioRoot ?? string.Empty,
                },
                SnoozeState = HealthSnoozeState.Empty,
                Badge = HealthBadgeSummary.Empty,
                LastChangeReason = "uninitialized",
            };
        }
    }

    public sealed class HealthHubSnapshotChangedEventArgs : EventArgs
    {
        public HealthHubSnapshotChangedEventArgs(HealthHubFeedState state, string reason)
        {
            State = state ?? throw new ArgumentNullException(nameof(state));
            Reason = reason ?? string.Empty;
        }

        public HealthHubFeedState State { get; }
        public HealthHubSnapshot Snapshot => State.Snapshot;
        public HealthSnoozeState SnoozeState => State.SnoozeState;
        public HealthBadgeSummary Badge => State.Badge;
        public string Reason { get; }
    }

    /// <summary>
    /// Strictly read-only in-process seam exposing Portfolio Health Hub snapshots,
    /// actionable badge summary, and filter projections.
    /// </summary>
    public interface IHealthHubFeed
    {
        string PortfolioRoot { get; }
        HealthHubFeedState CurrentState { get; }
        HealthHubSnapshot CurrentSnapshot { get; }
        HealthSnoozeState CurrentSnoozeState { get; }
        HealthBadgeSummary CurrentBadge { get; }

        HealthHubFilteredView GetFilteredView(HealthHubFilterCriteria? criteria = null, DateTimeOffset? now = null);

        event EventHandler<HealthHubSnapshotChangedEventArgs>? SnapshotChanged;
    }
}
