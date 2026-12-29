#nullable enable
// CANONR-1463: the original PQ Control Panel's single screen as one modern page. The module only owns
// the two hosts (tab and window); the screen itself is DashboardView.
using System;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Ui.Panels;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Dashboard
{
    public sealed class DashboardPanelModule : IPqPanelModule, IDisposable
    {
        public const string TabContextKey = "dashboard";
        public const string WindowContextKey = "module.dashboard";

        private readonly PqModuleDescriptor _descriptor;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public DashboardPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ICodeChangesNavigator? codeChangesNavigator = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            Host = host ?? throw new ArgumentNullException(nameof(host));
            Coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            ConsoleHost = consoleHost ?? throw new ArgumentNullException(nameof(consoleHost));
            WorkbenchOpener = workbenchOpener;
            CodeChangesNavigator = codeChangesNavigator;
            Resolver = new RichSurfacePaletteResolver(host);
            Projects = new ProjectsPanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener, codeChangesNavigator);
            Queue = new QueuePanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener);
            Releases = new ReleasesPanelModule(descriptor, host, coordinator, consoleHost);
            Workers = new ActiveWorkersPanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener, codeChangesNavigator);
        }

        public string Id => _descriptor.Id;
        public string Title => _descriptor.Title;
        public string IconId => _descriptor.IconId;
        public string HelpTopicKey => _descriptor.HelpTopicKey;
        public string SectionId => _descriptor.SectionId;
        public string SectionTitle => _descriptor.SectionTitle;
        public string IdentityInk => _descriptor.IdentityInk;
        public string Purpose => _descriptor.Purpose;
        public int Order => _descriptor.Order;
        public PqModuleHostMode SupportedHostModes => _descriptor.SupportedHostModes;
        public bool SupportsTabHost => _descriptor.SupportsTabHost;
        public bool SupportsTearOffWindow => _descriptor.SupportsTearOffWindow;
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public DashboardShellHooks Hooks { get; private set; } = DashboardShellHooks.Empty;

        internal PqKitHost Host { get; }
        internal DashboardActionCoordinator Coordinator { get; }
        internal CommandLogConsoleHost ConsoleHost { get; }
        internal ITicketWorkbenchOpener? WorkbenchOpener { get; }
        internal ICodeChangesNavigator? CodeChangesNavigator { get; }
        internal RichSurfacePaletteResolver Resolver { get; }
        internal DashboardProjectMetricsReader Metrics { get; } = new DashboardProjectMetricsReader();
        internal ProjectsPanelModule Projects { get; }
        internal QueuePanelModule Queue { get; }
        internal ReleasesPanelModule Releases { get; }
        internal ActiveWorkersPanelModule Workers { get; }

        public void SetShellHooks(DashboardShellHooks? hooks)
        {
            Hooks = hooks ?? DashboardShellHooks.Empty;
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                _tearOffContent ??= BuildPage(WindowContextKey);
                return _tearOffContent;
            }
            _tabContent ??= BuildPage(TabContextKey);
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            WindowSpec spec = new DelegatePqPanelModule(_descriptor, GetOrCreateContent).CreateTearOffWindowSpec(host);
            Func<StatusLine>? fallback = spec.StatusLine;
            spec.StatusLine = () => Hooks.StatusLine?.Invoke() ?? fallback?.Invoke() ?? new StatusLine { Text = Title };
            return spec;
        }

        public void ResetView()
        {
            _tabContent = null;
            _tearOffContent = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            Resolver.Dispose();
        }

        private CustomPage BuildPage(string contextKey)
        {
            return new CustomPage
            {
                Create = session => new DashboardView(this, contextKey, session)
            };
        }
    }
}
