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
        public const string ProjectWorkspace = "project-workspace";
        public const string WorkerObservatory = "worker-observatory";
        public const string TerminalDeck = "terminal-deck";
        public const string InboxQuiz = "inbox-quiz";
        public const string Releases = "releases";
        public const string HealthHub = "health-hub";
        public const string LabManager = "lab-manager";
        public const string CodeChanges = "code-changes";
        public const string Telemetry = "telemetry";
        public const string Appearance = "appearance";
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
                    Purpose = "Review queued tickets, held rows, and pending owner questions.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 40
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
                    Purpose = "Track release queues, repository readiness, and channel status.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 50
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
                    Purpose = "Coordinate staging VMs, emulators, phones, and device leases.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 70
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
                    Purpose = "Inspect diffs, changed files, and pass artifacts inside PQShell.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 80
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
                    Purpose = "Explore recent pass outcomes, durations, costs, and throughput trends.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 90
                }
            };
        }
    }
}
