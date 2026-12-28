#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Terminal;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Coordinates all secondary operational PQShell windows and dialogs built on <c>Sza.UiKit</c>
    /// <see cref="KitWindow"/> and <see cref="KitDialogs"/>, preventing duplicate modeless instances
    /// and cleaning up owned resources on shutdown.
    /// </summary>
    public sealed class OperationalDialogCoordinator : IDisposable
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly IVoiceInputProvider? _voiceProvider;
        private readonly Dictionary<string, KitWindow> _openWindows = new Dictionary<string, KitWindow>(StringComparer.Ordinal);
        private readonly List<IDisposable> _disposables = new List<IDisposable>();
        private bool _disposed;

        public OperationalDialogCoordinator(
            PqKitHost host,
            IPortfolioDataService dataService,
            IVoiceInputProvider? voiceInputProvider = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _voiceProvider = voiceInputProvider;
        }

        public event EventHandler<string>? PortfolioMutated;

        public IReadOnlyList<WindowSpec> CreateAllWindowSpecs()
        {
            var limits = new ProviderLimitsWindow(_host, _dataService, () => OpenProviders());
            var providers = new ProvidersWindow(_host, _dataService, () => OpenProviderRoutes());
            var routes = new ProviderRoutesWindow(_host, _dataService);
            var newSpec = new NewSpecDialog(_dataService, voiceInputProvider: _voiceProvider);
            var register = new RegisterProjectDialog(_dataService);
            var doctor = new DoctorWindow(_host, _dataService);
            var daily = new ReportsWindow(_host, _dataService, ReportViewKind.DailyReport);
            var problems = new ReportsWindow(_host, _dataService, ReportViewKind.OpenProblems);
            var dryRun = new ReportsWindow(_host, _dataService, ReportViewKind.DryRunPreview);

            _disposables.Add(newSpec);
            _disposables.Add(doctor);
            _disposables.Add(daily);
            _disposables.Add(problems);
            _disposables.Add(dryRun);

            return new[]
            {
                limits.CreateWindowSpec(),
                providers.CreateWindowSpec(),
                routes.CreateWindowSpec(),
                newSpec.CreateWindowSpec(),
                register.CreateWindowSpec(),
                doctor.CreateWindowSpec(),
                daily.CreateWindowSpec(),
                problems.CreateWindowSpec(),
                dryRun.CreateWindowSpec(),
                AboutDialog.CreateWindowSpec()
            };
        }

        public KitWindow OpenProviderLimits(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.ProviderLimits,
                () => new ProviderLimitsWindow(_host, _dataService, () => OpenProviders(ownerHandle)).CreateWindowSpec(),
                ownerHandle);
        }

        public KitWindow OpenProviders(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.Providers,
                () =>
                {
                    var win = new ProvidersWindow(_host, _dataService, () => OpenProviderRoutes(ownerHandle), () => OpenProviderLimits(ownerHandle));
                    win.ProvidersSaved += (_, msg) => PortfolioMutated?.Invoke(this, msg);
                    return win.CreateWindowSpec();
                },
                ownerHandle);
        }

        /// <summary>The provider list as a navigation page of the shell.</summary>
        public ListPage CreateProvidersPage()
        {
            var page = new ProvidersWindow(_host, _dataService, () => OpenProviderRoutes(), () => OpenProviderLimits());
            page.ProvidersSaved += (_, msg) => PortfolioMutated?.Invoke(this, msg);
            return page.BuildPageContent();
        }

        public KitWindow OpenProviderRoutes(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.ProviderRoutes,
                () =>
                {
                    var win = new ProviderRoutesWindow(_host, _dataService);
                    win.RoutesSaved += (_, msg) => PortfolioMutated?.Invoke(this, msg);
                    return win.CreateWindowSpec();
                },
                ownerHandle);
        }

        public KitWindow OpenNewSpec(string defaultProjectKey = "", IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.NewSpec,
                () =>
                {
                    var dlg = new NewSpecDialog(_dataService, defaultProjectKey, _voiceProvider);
                    dlg.SpecDrafted += (_, msg) => PortfolioMutated?.Invoke(this, msg);
                    _disposables.Add(dlg);
                    return dlg.CreateWindowSpec();
                },
                ownerHandle);
        }

        public KitWindow OpenNewSpec(DraftSpecRequest prefill, IntPtr ownerHandle = default)
        {
            if (prefill == null)
            {
                return OpenNewSpec(string.Empty, ownerHandle);
            }

            if (_openWindows.TryGetValue(OperationalDialogIds.NewSpec, out KitWindow? existing))
            {
                try
                {
                    existing.Close();
                }
                catch
                {
                    // Ignore already-closing window when reopening with a fresh prefill.
                }
                _openWindows.Remove(OperationalDialogIds.NewSpec);
            }

            return OpenSingletonWindow(
                OperationalDialogIds.NewSpec,
                () =>
                {
                    var dlg = new NewSpecDialog(_dataService, prefill.ProjectKey, _voiceProvider, prefill);
                    dlg.SpecDrafted += (_, msg) => PortfolioMutated?.Invoke(this, msg);
                    _disposables.Add(dlg);
                    return dlg.CreateWindowSpec();
                },
                ownerHandle);
        }

        public async Task<DialogOutcome> OpenNewSpecDialogAsync(Window? owner = null, string defaultProjectKey = "")
        {
            IReadOnlyList<PortfolioRepoItem> repos = await _dataService.GetRepositoriesAsync().ConfigureAwait(true);
            string[] keys = repos.Select(r => r.Key).ToArray();
            using var dlg = new NewSpecDialog(_dataService, defaultProjectKey, _voiceProvider);
            dlg.SpecDrafted += (_, msg) => PortfolioMutated?.Invoke(this, msg);
            return await KitDialogs.ShowAsync(owner, dlg.CreateEditorDialog(keys)).ConfigureAwait(true);
        }

        public KitWindow OpenRegisterProject(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.RegisterProject,
                () =>
                {
                    var dlg = new RegisterProjectDialog(_dataService);
                    dlg.RepositoryRegistered += (_, msg) => PortfolioMutated?.Invoke(this, msg);
                    return dlg.CreateWindowSpec();
                },
                ownerHandle);
        }

        public async Task<DialogOutcome> OpenRegisterProjectDialogAsync(Window? owner = null)
        {
            var dlg = new RegisterProjectDialog(_dataService);
            dlg.RepositoryRegistered += (_, msg) => PortfolioMutated?.Invoke(this, msg);
            return await KitDialogs.ShowAsync(owner, dlg.CreateEditorDialog()).ConfigureAwait(true);
        }

        public KitWindow OpenDoctor(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.Doctor,
                () =>
                {
                    var win = new DoctorWindow(_host, _dataService);
                    _disposables.Add(win);
                    return win.CreateWindowSpec();
                },
                ownerHandle);
        }

        public async Task<DialogOutcome> OpenDoctorDialogAsync(Window? owner = null)
        {
            using var win = new DoctorWindow(_host, _dataService);
            return await KitDialogs.ShowAsync(owner, win.CreateReportDialog()).ConfigureAwait(true);
        }

        public KitWindow OpenReport(ReportViewKind kind, IntPtr ownerHandle = default)
        {
            string id = ReportsController.GetWindowId(kind);
            return OpenSingletonWindow(
                id,
                () =>
                {
                    var win = new ReportsWindow(_host, _dataService, kind);
                    _disposables.Add(win);
                    return win.CreateWindowSpec();
                },
                ownerHandle);
        }

        public async Task<DialogOutcome> OpenReportDialogAsync(ReportViewKind kind, Window? owner = null)
        {
            using var win = new ReportsWindow(_host, _dataService, kind);
            return await KitDialogs.ShowAsync(owner, win.CreateReportDialog()).ConfigureAwait(true);
        }

        public KitWindow OpenAbout(IntPtr ownerHandle = default)
        {
            return OpenSingletonWindow(
                OperationalDialogIds.About,
                () => AboutDialog.CreateWindowSpec(),
                ownerHandle);
        }

        public Task<DialogOutcome> OpenAboutDialogAsync(Window? owner = null)
        {
            return KitDialogs.ShowAsync(owner, AboutDialog.CreateReportDialog());
        }

        public void CloseAll()
        {
            foreach (KitWindow window in _openWindows.Values.ToArray())
            {
                try
                {
                    window.Close();
                }
                catch
                {
                    // Ignore already-closing window during shutdown.
                }
            }
            _openWindows.Clear();
        }

        private KitWindow OpenSingletonWindow(string windowId, Func<WindowSpec> specFactory, IntPtr ownerHandle)
        {
            if (_openWindows.TryGetValue(windowId, out KitWindow? existing))
            {
                existing.Activate();
                return existing;
            }

            WindowSpec spec = specFactory();
            KitWindow window = KitApp.OpenWindow(spec, ownerHandle);
            _openWindows[windowId] = window;
            window.Closed += (_, _) => _openWindows.Remove(windowId);
            return window;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            CloseAll();
            foreach (IDisposable item in _disposables)
            {
                item.Dispose();
            }
            _disposables.Clear();
        }
    }
}
