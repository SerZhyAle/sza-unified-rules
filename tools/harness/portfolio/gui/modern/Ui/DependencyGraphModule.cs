#nullable enable
using System;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modular Cross-Project Dependency Graph panel (<see cref="IPqPanelModule"/>) supporting both
    /// docked tab hosting and independent tear-off <c>KitWindow</c> hosting.
    /// </summary>
    public sealed class DependencyGraphModule : IPqPanelModule, IDisposable
    {
        public const string ModuleId = PqSurfaceIds.DependencyGraph;

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly DependencyGraphController _controller;
        private readonly Action<string, bool>? _reportStatus;
        private DependencyGraphCanvas? _tabCanvas;
        private DependencyGraphCanvas? _tearOffCanvas;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public DependencyGraphModule(
            PqKitHost host,
            IPortfolioDataService dataService,
            DashboardActionCoordinator? coordinator = null,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ISelectiveSessionLauncher? sessionLauncher = null,
            PqModuleDescriptor? descriptor = null,
            Action<string, bool>? reportStatus = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _descriptor = descriptor ?? CreateDefaultDescriptor();
            _reportStatus = reportStatus;

            ITicketQueueActions? queueActions = coordinator != null
                ? new CoordinatorTicketQueueActions(coordinator)
                : new DataServiceTicketQueueActions(_dataService);

            _controller = new DependencyGraphController(
                new DependencyGraphService(),
                workbenchOpener,
                queueActions,
                sessionLauncher);
        }

        public static PqModuleDescriptor CreateDefaultDescriptor()
        {
            return new PqModuleDescriptor
            {
                Id = ModuleId,
                Title = "Dependency Graph",
                IconId = "pq.graph",
                HelpTopicKey = "module." + ModuleId,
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
            };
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

        public DependencyGraphController Controller => _controller;

        public void SetWorkbenchOpener(ITicketWorkbenchOpener? opener)
        {
            _controller.SetWorkbenchOpener(opener);
        }

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher) => _controller.SetSessionLauncher(launcher);

        public async Task RefreshAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            string root = _dataService.PortfolioRoot;
            DependencyGraphEnrichment? enrichment = null;
            try
            {
                PortfolioDryRunSnapshot dryRun = await _dataService.RunDryRunPreviewAsync(ct).ConfigureAwait(false);
                if (dryRun.Ok)
                {
                    enrichment = new DependencyGraphEnrichment { DryRun = dryRun };
                }
            }
            catch
            {
                // Dry-run enrichment is optional; direct non-locking file reads stay authoritative.
            }

            _controller.Reload(root, enrichment, fitAfterReload: true);
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (_tearOffContent == null)
                {
                    _tearOffCanvas = new DependencyGraphCanvas(_host, _controller, () => RefreshAsync(), _reportStatus);
                    _tearOffContent = _tearOffCanvas.BuildPage();
                    _controller.Reload(_dataService.PortfolioRoot, fitAfterReload: true);
                }
                return _tearOffContent;
            }

            if (_tabContent == null)
            {
                _tabCanvas = new DependencyGraphCanvas(_host, _controller, () => RefreshAsync(), _reportStatus);
                _tabContent = _tabCanvas.BuildPage();
                _controller.Reload(_dataService.PortfolioRoot, fitAfterReload: true);
            }
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            var delegateModule = new DelegatePqPanelModule(_descriptor, GetOrCreateContent);
            return delegateModule.CreateTearOffWindowSpec(host);
        }

        public void ResetView()
        {
            _tabCanvas?.Dispose();
            _tearOffCanvas?.Dispose();
            _tabCanvas = null;
            _tearOffCanvas = null;
            _tabContent = null;
            _tearOffContent = null;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            ResetView();
        }
    }
}
