using System.Collections.Generic;

namespace PQShell.Modern.Modules
{
    public enum PqModuleHostMode
    {
        Tab = 0,
        TearOffWindow = 1,
        Both = 2
    }

    public static class PqSurfaceIds
    {
        public const string Dashboard = "dashboard";
        public const string ProjectWorkspace = "project-workspace";
        public const string TicketFlowBoard = "ticket-flow-board";
        public const string TicketWorkbench = "ticket-workbench";
        public const string WorkerObservatory = "worker-observatory";
        public const string TerminalDeck = "terminal-deck";
        public const string InboxQuiz = "inbox-quiz";
        public const string DependencyGraph = "dependency-graph";
        public const string Releases = "releases";
        public const string HealthHub = "health-hub";
        public const string LabManager = "lab-manager";
        public const string CodeChanges = "code-changes";
        public const string Telemetry = "telemetry";
        public const string Appearance = "appearance";
        public const string Providers = "providers";
    }

    /// <summary>
    /// Pure-.NET metadata descriptor for a modular PQShell surface, shared by the module registry
    /// and fast automated tests.
    /// </summary>
    public sealed class PqModuleDescriptor
    {
        public string Id { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string IconId { get; set; } = string.Empty;
        public string HelpTopicKey { get; set; } = string.Empty;
        public string SectionId { get; set; } = "workspace";
        public string SectionTitle { get; set; } = "Workspace";
        public string IdentityInk { get; set; } = "pq.shell";
        public string Purpose { get; set; } = string.Empty;
        public PqModuleHostMode SupportedHostModes { get; set; } = PqModuleHostMode.Both;
        public int Order { get; set; }
        public int DefaultTearOffWidth { get; set; } = 980;
        public int DefaultTearOffHeight { get; set; } = 660;
        public int MinTearOffWidth { get; set; } = 640;
        public int MinTearOffHeight { get; set; } = 420;

        public bool SupportsTabHost =>
            SupportedHostModes == PqModuleHostMode.Tab || SupportedHostModes == PqModuleHostMode.Both;

        public bool SupportsTearOffWindow =>
            SupportedHostModes == PqModuleHostMode.TearOffWindow || SupportedHostModes == PqModuleHostMode.Both;

        public static IReadOnlyList<PqModuleDescriptor> CreateDefaultWaveDescriptors()
        {
            return new[]
            {
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.Dashboard,
                    Title = "Dashboard",
                    IconId = "pq.dashboard",
                    HelpTopicKey = "module." + PqSurfaceIds.Dashboard,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.workspace",
                    Purpose = "Projects, queue, releases, workers, passes, and the command log on one screen.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 5,
                    DefaultTearOffWidth = 1440,
                    DefaultTearOffHeight = 860,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 520
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.ProjectWorkspace,
                    Title = "Project Workspace",
                    IconId = "pq.workspace",
                    HelpTopicKey = "module." + PqSurfaceIds.ProjectWorkspace,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.workspace",
                    Purpose = "Browse registered repositories, queue depth, holds, and run actions.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 10
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.TicketFlowBoard,
                    Title = "Ticket Flow",
                    IconId = "pq.flow",
                    HelpTopicKey = "module." + PqSurfaceIds.TicketFlowBoard,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.workspace",
                    Purpose = "Monitor and steer queued, active-robot, held, and recent ready tickets across all projects on one canvas.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 12,
                    DefaultTearOffWidth = 1280,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 480
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.TicketWorkbench,
                    Title = "Ticket Workbench",
                    IconId = "pq.workbench",
                    HelpTopicKey = "module." + PqSurfaceIds.TicketWorkbench,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.workspace",
                    Purpose = "Read, edit, attach evidence to, and inspect pass history for open tickets in tabs or floating windows.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 15,
                    DefaultTearOffWidth = 1080,
                    DefaultTearOffHeight = 740,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 520
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.WorkerObservatory,
                    Title = "Worker Observatory",
                    IconId = "pq.workers",
                    HelpTopicKey = "module." + PqSurfaceIds.WorkerObservatory,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.workers",
                    Purpose = "Monitor live robot worker slots, active tickets, heartbeats, and stop states.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 20
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.TerminalDeck,
                    Title = "Terminal Deck",
                    IconId = "pq.terminal",
                    HelpTopicKey = "module." + PqSurfaceIds.TerminalDeck,
                    SectionId = "workspace",
                    SectionTitle = "Workspace",
                    IdentityInk = "pq.shell",
                    Purpose = "Host interactive terminal panes and command streams for portfolio operations.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 30
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.InboxQuiz,
                    Title = "Inbox & Quiz",
                    IconId = "pq.inbox",
                    HelpTopicKey = "module." + PqSurfaceIds.InboxQuiz,
                    SectionId = "operations",
                    SectionTitle = "Operations",
                    IdentityInk = "pq.shell",
                    Purpose = "Review spec approvals, shared questions, owner actions, manual device tests, external/stalled tickets, and the Portfolio Queue.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 40,
                    DefaultTearOffWidth = 1180,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 500
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.DependencyGraph,
                    Title = "Dependency Graph",
                    IconId = "pq.graph",
                    HelpTopicKey = "module." + PqSurfaceIds.DependencyGraph,
                    SectionId = "operations",
                    SectionTitle = "Operations",
                    IdentityInk = "pq.workspace",
                    Purpose = "Inspect active cross-project blocker chains, held blockers, cycles, and chain roots.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 45,
                    DefaultTearOffWidth = 1120,
                    DefaultTearOffHeight = 720,
                    MinTearOffWidth = 720,
                    MinTearOffHeight = 460
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.Releases,
                    Title = "Releases",
                    IconId = "pq.releases",
                    HelpTopicKey = "module." + PqSurfaceIds.Releases,
                    SectionId = "operations",
                    SectionTitle = "Operations",
                    IdentityInk = "pq.releases",
                    Purpose = "Monitor multi-channel release status, unbuilt ticket backlogs, release prep, phone build delivery, safe store staging, and audited Go gates.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 50,
                    DefaultTearOffWidth = 1180,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 500
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.HealthHub,
                    Title = "Health Hub",
                    IconId = "pq.health",
                    HelpTopicKey = "module." + PqSurfaceIds.HealthHub,
                    SectionId = "operations",
                    SectionTitle = "Operations",
                    IdentityInk = "pq.health",
                    Purpose = "Inspect provider pools, usage limits, holds, and portfolio health checks.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 60
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.LabManager,
                    Title = "Lab Manager",
                    IconId = "pq.lab",
                    HelpTopicKey = "module." + PqSurfaceIds.LabManager,
                    SectionId = "diagnostics",
                    SectionTitle = "Diagnostics",
                    IdentityInk = "pq.workers",
                    Purpose = "Monitor Android devices, emulators, Windows stages, leases, resource tokens, Owner Hold, and live screenshot previews.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 70,
                    DefaultTearOffWidth = 1180,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 500
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.CodeChanges,
                    Title = "Code Changes",
                    IconId = "pq.changes",
                    HelpTopicKey = "module." + PqSurfaceIds.CodeChanges,
                    SectionId = "diagnostics",
                    SectionTitle = "Diagnostics",
                    IdentityInk = "pq.workspace",
                    Purpose = "Inspect live per-project code diffs, pass-scoped changes, Safety-Net backup health, and safe snapshot copy recovery.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 80,
                    DefaultTearOffWidth = 1180,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 500
                },
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.Telemetry,
                    Title = "Telemetry",
                    IconId = "pq.telemetry",
                    HelpTopicKey = "module." + PqSurfaceIds.Telemetry,
                    SectionId = "diagnostics",
                    SectionTitle = "Diagnostics",
                    IdentityInk = "pq.releases",
                    Purpose = "Explore live pass trends, estimated costs, version comparisons, route breakers, cross-model audits, agent chat, and recent passes.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 90,
                    DefaultTearOffWidth = 1180,
                    DefaultTearOffHeight = 760,
                    MinTearOffWidth = 760,
                    MinTearOffHeight = 500
                }
            };
        }
    }
}
