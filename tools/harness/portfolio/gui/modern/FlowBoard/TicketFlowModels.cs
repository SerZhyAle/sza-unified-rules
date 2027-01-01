#nullable enable
using System;
using System.Collections.Generic;
using PQShell.Modern.Data;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Six-step primary ticket lifecycle track shown on the Ticket Flow Board.
    /// </summary>
    public enum TicketFlowStage
    {
        Draft = 0,
        Approved = 1,
        Tactical = 2,
        InProgress = 3,
        Implemented = 4,
        Verified = 5
    }

    /// <summary>
    /// Secondary off-track or operational overlay state rendered alongside the primary stage.
    /// </summary>
    public enum TicketFlowOverlayState
    {
        None = 0,
        Partial = 1,
        Broken = 2,
        BlockQuestions = 3,
        BlockByOtherTask = 4,
        BlockExternal = 5,
        BlockNeedUserTest = 6,
        Held = 7,
        IdleStalled = 8,
        Quarantined = 9
    }

    /// <summary>
    /// Structured reason why the picker or portfolio currently holds a ticket from running.
    /// </summary>
    public enum TicketFlowRunHoldKind
    {
        None = 0,
        NotBefore = 1,
        LiveLease = 2,
        OpenBlockers = 3,
        TicketHold = 4,
        ProjectHold = 5,
        StopFile = 6,
        PickerSkipped = 7
    }

    /// <summary>
    /// Source identifiers for stage-entry timestamp resolution precedence.
    /// </summary>
    public static class TicketFlowTimestampSources
    {
        public const string LedgerWatch = "ledger-watch";
        public const string Events = "events";
        public const string Runs = "runs";
        public const string CatalogUpdated = "catalog-updated";
        public const string CatalogCreated = "catalog-created";
        public const string None = "";
    }

    /// <summary>
    /// Live worker details correlated onto a ticket flow card.
    /// </summary>
    public sealed class TicketFlowActiveRobotInfo
    {
        public int Slot { get; set; }
        public int Pid { get; set; }
        public string Agent { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Elapsed { get; set; } = string.Empty;
        public double? ElapsedSeconds { get; set; }
        public int? SeenMinutes { get; set; }
        public bool IsQuiet { get; set; }
        public string PendingStopLevel { get; set; } = string.Empty;
        public string PendingStopKind { get; set; } = string.Empty;
        public bool IsStopping => !string.IsNullOrEmpty(PendingStopLevel);
        public bool IsAlive { get; set; }
        public string StartedAt { get; set; } = string.Empty;
        public string Since { get; set; } = string.Empty;
        public string Seen { get; set; } = string.Empty;
    }

    /// <summary>
    /// Single cross-project ticket row rendered on the Ticket Flow Board.
    /// </summary>
    public sealed class TicketFlowItem
    {
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Target => string.IsNullOrEmpty(RepoKey)
            ? TicketId
            : string.Concat(RepoKey, ":", TicketId);
        public string Title { get; set; } = string.Empty;
        public int QueuePosition { get; set; }
        public long Package { get; set; }
        public bool IsPinned { get; set; }
        public bool IsHeld { get; set; }
        public bool TicketHeld { get; set; }
        public bool RepoHeld { get; set; }
        public bool IsInActiveQueue { get; set; }
        public bool IsRecentReady { get; set; }

        public string RawStatus { get; set; } = string.Empty;
        public TicketFlowStage PrimaryStage { get; set; }
        public int StageStepIndex { get; set; }
        public TicketFlowOverlayState OverlayState { get; set; }
        public string OverlayBadgeText { get; set; } = string.Empty;
        public string StatusNote { get; set; } = string.Empty;

        public DateTimeOffset? StageEnteredAt { get; set; }
        public string StageEnteredAtText { get; set; } = string.Empty;
        public string StageEnteredSource { get; set; } = TicketFlowTimestampSources.None;
        public string StageAgeText { get; set; } = string.Empty;

        public bool IsRobotActive { get; set; }
        public TicketFlowActiveRobotInfo? ActiveRobot { get; set; }

        public int FreesCount { get; set; }
        public int Priority { get; set; }
        public string Complexity { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;
        public string LastPassOutcome { get; set; } = string.Empty;
        public IReadOnlyList<string> FormerIds { get; set; } = Array.Empty<string>();
        public bool IsIdleStalled { get; set; }
        public bool IsQuarantined { get; set; }

        public TicketFlowRunHoldKind RunHoldKind { get; set; }
        public string RunHoldReason { get; set; } = string.Empty;
        public string RunHoldNotBefore { get; set; } = string.Empty;
        public string RunHoldLeaseHolder { get; set; } = string.Empty;
        public double? RunHoldLeaseLastSeenMinutes { get; set; }
        public bool RunHoldLeaseIsSilent { get; set; }
        public int RunHoldOpenBlockerCount { get; set; }
        public IReadOnlyList<string> RunHoldOpenBlockers { get; set; } = Array.Empty<string>();
        public bool HasRunHold => RunHoldKind != TicketFlowRunHoldKind.None && !string.IsNullOrWhiteSpace(RunHoldReason);
    }

    /// <summary>
    /// Filter settings applied when loading or re-filtering a <see cref="TicketFlowBoardSnapshot"/>.
    /// </summary>
    public sealed class TicketFlowFilterOptions
    {
        public string? RepoKey { get; set; }
        public TicketFlowStage? Stage { get; set; }
        public IReadOnlyList<TicketFlowStage>? Stages { get; set; }
        public TicketFlowOverlayState? OverlayState { get; set; }
        public bool ActiveRobotsOnly { get; set; }
        public bool IncludeRecentReady { get; set; } = true;
        public TimeSpan RecentReadyWindow { get; set; } = TimeSpan.FromHours(24);
        public bool IncludeHeld { get; set; } = true;
        public string? SearchText { get; set; }
    }

    /// <summary>
    /// Aggregated cross-project Ticket Flow Board snapshot and derived summary counters.
    /// </summary>
    public sealed class TicketFlowBoardSnapshot
    {
        public string PortfolioRoot { get; set; } = string.Empty;
        public DateTimeOffset CapturedAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public string QueueOrder { get; set; } = "rank";
        public bool IsPaused { get; set; }
        public bool GlobalStopPresent { get; set; }
        public string GlobalStopLevel { get; set; } = string.Empty;
        public PortfolioStopState StopState { get; set; } = new PortfolioStopState();
        public IReadOnlyList<string> AvailableRepos { get; set; } = Array.Empty<string>();
        public IReadOnlyList<string> SkippedRepos { get; set; } = Array.Empty<string>();
        public IReadOnlyList<TicketFlowItem> Items { get; set; } = Array.Empty<TicketFlowItem>();
        public IReadOnlyList<TicketFlowItem> AllItems { get; set; } = Array.Empty<TicketFlowItem>();

        public int TotalCount { get; set; }
        public int QueuedCount { get; set; }
        public int ActiveRobotsCount { get; set; }
        public int RecentReadyCount { get; set; }
        public int BlockedOrHeldCount { get; set; }
        public int PartialOrBrokenCount { get; set; }
        public IReadOnlyDictionary<TicketFlowStage, int> StageCounts { get; set; } =
            new Dictionary<TicketFlowStage, int>();
        public TicketFlowFilterOptions AppliedFilter { get; set; } = new TicketFlowFilterOptions();
    }
}
