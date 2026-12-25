#nullable enable
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Workbench
{
    /// <summary>
    /// Injectable seam allowing the dependency graph (and other surfaces) to open or focus a
    /// ticket inside the Ticket Workbench without taking a hard dependency on the workbench window.
    /// </summary>
    public interface ITicketWorkbenchOpener
    {
        bool OpenTicket(string repoKey, string ticketId, string? specPath = null);
    }

    public enum DependencyGraphHoldSeverity
    {
        None = 0,
        Warning = 1,
        Danger = 2
    }

    public sealed class DependencyGraphNode
    {
        public string Key { get; set; } = string.Empty;
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public string StatusNote { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;
        public IReadOnlyList<string> FormerIds { get; set; } = Array.Empty<string>();

        public bool IsOpen { get; set; }
        public bool IsArchived { get; set; }
        public bool IsUnreadable { get; set; }
        public bool IsPinned { get; set; }

        public bool IsHeld { get; set; }
        public bool IsHeldBlocker => IsHeld && UnblocksCount > 0;
        public bool IsHeldBlockingOtherProjects => IsHeld && CrossProjectUnblocksCount > 0;
        public string HoldReason { get; set; } = string.Empty;

        public DependencyGraphHoldSeverity HoldSeverity
        {
            get
            {
                if (IsHeldBlockingOtherProjects) return DependencyGraphHoldSeverity.Danger;
                if (IsHeldBlocker) return DependencyGraphHoldSeverity.Warning;
                return DependencyGraphHoldSeverity.None;
            }
        }

        public string HeldBadge =>
            IsHeldBlocker
                ? $"[HELD BLOCKING {UnblocksCount}]"
                : (IsHeld ? "[HELD]" : string.Empty);

        public int UnblocksCount { get; set; }
        public int CrossProjectUnblocksCount { get; set; }

        public IReadOnlyList<string> DirectBlockers { get; set; } = Array.Empty<string>();
        public IReadOnlyList<string> DirectDependents { get; set; } = Array.Empty<string>();

        public bool IsInCycle { get; set; }
        public string CycleBadge => IsInCycle ? "[CYCLE]" : string.Empty;
        public bool IsChainRoot { get; set; }

        public string DryRunState { get; set; } = string.Empty;
        public string DryRunStateText { get; set; } = string.Empty;

        public string DisplayBadgeSummary
        {
            get
            {
                var parts = new List<string>();
                if (IsInCycle) parts.Add(CycleBadge);
                if (HeldBadge.Length > 0) parts.Add(HeldBadge);
                if (IsPinned) parts.Add("[PIN]");
                if (UnblocksCount > 0) parts.Add($"[UNBLOCKS {UnblocksCount}]");
                return string.Join(" ", parts);
            }
        }

        /// <summary>
        /// Returns semantic <c>Sza.UiKit</c> palette role names for node fill, border, and accent ink.
        /// Never returns raw hex literals.
        /// </summary>
        public (string FillRole, string BorderRole, string InkRole) GetSurfaceToneRoles()
        {
            if (IsInCycle || IsHeldBlockingOtherProjects)
            {
                return ("DangerTint", "DangerFrame", "DangerInk");
            }
            if (IsHeldBlocker)
            {
                return ("WarningTint", "WarningInk", "WarningInk");
            }
            if (IsChainRoot)
            {
                return ("InfoTint", "Accent", "Accent");
            }
            return ("SurfaceRaised", "Border", "TextPrimary");
        }
    }

    public sealed class DependencyGraphEdge
    {
        public string BlockerKey { get; set; } = string.Empty;
        public string DependentKey { get; set; } = string.Empty;
        public bool IsCrossProject { get; set; }
        public bool IsCyclic { get; set; }
        public string SourceToken { get; set; } = string.Empty;
    }

    public sealed class DependencyGraphCycle
    {
        public IReadOnlyList<string> Members { get; set; } = Array.Empty<string>();
        public IReadOnlyList<string> Path { get; set; } = Array.Empty<string>();
        public string Summary => Path.Count > 0
            ? "[CYCLE] " + string.Join(" -> ", Path)
            : "[CYCLE] " + string.Join(" <-> ", Members);
    }

    public sealed class DependencyGraphRootSummary
    {
        public string Key { get; set; } = string.Empty;
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public int UnblocksCount { get; set; }
        public int CrossProjectUnblocksCount { get; set; }
        public bool IsHeldBlocker { get; set; }
        public bool IsHeldBlockingOtherProjects { get; set; }
        public string HoldReason { get; set; } = string.Empty;
        public string HeldBadge { get; set; } = string.Empty;
        public bool IsInCycle { get; set; }
    }

    public sealed class DependencyGraphFilter
    {
        public string ProjectKey { get; set; } = string.Empty;
        public string SearchQuery { get; set; } = string.Empty;
        public bool IncludeIsolatedOpenTickets { get; set; }
        public bool IncludeArchivedOrReleased { get; set; }
        public bool IncludeConnectedContext { get; set; } = true;
        public bool OnlyCrossProjectChains { get; set; }
        public bool OnlyHeldBlockers { get; set; }

        public DependencyGraphFilter Clone()
        {
            return new DependencyGraphFilter
            {
                ProjectKey = ProjectKey,
                SearchQuery = SearchQuery,
                IncludeIsolatedOpenTickets = IncludeIsolatedOpenTickets,
                IncludeArchivedOrReleased = IncludeArchivedOrReleased,
                IncludeConnectedContext = IncludeConnectedContext,
                OnlyCrossProjectChains = OnlyCrossProjectChains,
                OnlyHeldBlockers = OnlyHeldBlockers
            };
        }
    }

    public sealed class DependencyGraphEnrichment
    {
        public PQShell.Modern.Data.PortfolioDryRunSnapshot? DryRun { get; set; }
        public string? InboxJson { get; set; }
    }

    public sealed class DependencyGraphSnapshot
    {
        public DateTimeOffset CapturedAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public IReadOnlyList<DependencyGraphNode> Nodes { get; set; } = Array.Empty<DependencyGraphNode>();
        public IReadOnlyList<DependencyGraphEdge> Edges { get; set; } = Array.Empty<DependencyGraphEdge>();
        public IReadOnlyList<DependencyGraphRootSummary> TopRoots { get; set; } = Array.Empty<DependencyGraphRootSummary>();
        public IReadOnlyList<DependencyGraphNode> HeldBlockers { get; set; } = Array.Empty<DependencyGraphNode>();
        public IReadOnlyList<DependencyGraphCycle> Cycles { get; set; } = Array.Empty<DependencyGraphCycle>();
        public IReadOnlyList<string> AvailableProjects { get; set; } = Array.Empty<string>();
        public IReadOnlyList<string> SkippedRepos { get; set; } = Array.Empty<string>();
        public int TotalScannedTickets { get; set; }
        public int ExcludedCompletedCount { get; set; }

        public bool HasCycles => Cycles.Count > 0;
        public bool IsEmpty => Nodes.Count == 0;

        public DependencyGraphNode? FindNode(string? key)
        {
            if (string.IsNullOrWhiteSpace(key)) return null;
            for (int i = 0; i < Nodes.Count; i++)
            {
                if (string.Equals(Nodes[i].Key, key, StringComparison.Ordinal))
                {
                    return Nodes[i];
                }
            }
            return null;
        }
    }

    public sealed class DependencyGraphRepoInput
    {
        public string Key { get; set; } = string.Empty;
        public string Path { get; set; } = string.Empty;
        public bool Enabled { get; set; } = true;
        public bool RegistryHold { get; set; }
        public string TicketIdPattern { get; set; } = string.Empty;
        public IReadOnlyList<string> LegacyTicketIdPatterns { get; set; } = Array.Empty<string>();
    }

    public sealed class DependencyGraphTicketInput
    {
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public string StatusNote { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;
        public string SpecText { get; set; } = string.Empty;
        public IReadOnlyList<string> FormerIds { get; set; } = Array.Empty<string>();
        public bool HasPublishedShipment { get; set; }
        public int? TacticalPhasesDone { get; set; }
        public int? TacticalPhasesTotal { get; set; }
        public bool IsPinned { get; set; }
        public bool IsUnreadable { get; set; }
    }

    public sealed class DependencyGraphQueueHold
    {
        public string RepoKey { get; set; } = string.Empty;
        public string? TicketId { get; set; }
    }
}
