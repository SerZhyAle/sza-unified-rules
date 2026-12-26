#nullable enable
// CANONR-1086 (child 4/5 of CANONR-0938): master-detail container of the Release Command Center.
// A pure-.NET controller composes the matrix and prep controllers and the status banner; the
// interface half lays out matrix, collapsible prep pane and banner and unsubscribes on disposal.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_RELEASES_CORE_ONLY
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Releases
{
    public sealed class ReleaseCenterBanner
    {
        public static ReleaseCenterBanner Hidden { get; } = new ReleaseCenterBanner(string.Empty, ReleaseCenterThemeAdapter.Plain);

        public ReleaseCenterBanner(string text, ReleaseTone tone)
        {
            Text = text;
            Tone = tone;
        }

        public string Text { get; }
        public ReleaseTone Tone { get; }
        public bool Visible => Text.Length > 0;
    }

    public sealed class ReleaseCommandCenterViewController : IDisposable
    {
        private readonly IReleaseCommandCenterFeed _feed;
        private string _loadFailure = string.Empty;
        private int _disposed;

        public ReleaseCommandCenterViewController(
            IReleaseCommandCenterFeed feed,
            Func<ReleaseCenterNavigationHooks>? hooks = null,
            Func<string, int, IReadOnlyList<ReleaseGoApprovalRecord>>? approvals = null,
            Action<string>? copyToClipboard = null)
        {
            _feed = feed ?? throw new ArgumentNullException(nameof(feed));
            Matrix = new ReleaseMatrixController(feed);
            Prep = new ProjectReleasePrepController(feed, hooks, approvals, copyToClipboard);
            Matrix.SelectionChanged += OnSelectionChanged;
            _feed.SnapshotUpdated += OnSnapshotUpdated;
        }

        public event EventHandler? StateChanged;

        public ReleaseMatrixController Matrix { get; }
        public ProjectReleasePrepController Prep { get; }
        public bool IsPaneVisible { get; private set; } = true;

        public ReleaseCenterBanner Banner
        {
            get
            {
                ReleaseTone error = ReleaseCenterThemeAdapter.ForLedgerError();
                ReleaseTone warning = ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Manual);
                if (_loadFailure.Length > 0)
                {
                    return new ReleaseCenterBanner(error.Compose("Release data could not be read: " + _loadFailure + " Press Retry."), error);
                }

                ReleaseCenterSnapshot snapshot = _feed.LatestSnapshot;
                int unreadable = snapshot.Repos.Count(r => ReleaseMatrixRowItem.LedgerProblem(r).Length > 0);
                if (unreadable > 0)
                {
                    return new ReleaseCenterBanner(error.Compose(string.Format(
                        CultureInfo.InvariantCulture,
                        "{0} project(s) have release records that cannot be read. Press Retry after fixing them.",
                        unreadable)), error);
                }

                if (snapshot.Warnings.Count > 0)
                {
                    string more = snapshot.Warnings.Count > 1
                        ? string.Format(CultureInfo.InvariantCulture, " (+{0} more)", snapshot.Warnings.Count - 1)
                        : string.Empty;
                    return new ReleaseCenterBanner(warning.Compose(snapshot.Warnings[0] + more), warning);
                }

                return ReleaseCenterBanner.Hidden;
            }
        }

        /// <summary>Passive reread from disk; a failure becomes the banner instead of an exception.</summary>
        public void Reload()
        {
            try
            {
                Matrix.Refresh();
                _loadFailure = string.Empty;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException ||
                                       ex is JsonException || ex is InvalidOperationException || ex is ArgumentException)
            {
                _loadFailure = ex.Message;
            }

            Raise();
        }

        public void TogglePane()
        {
            IsPaneVisible = !IsPaneVisible;
            Raise();
        }

        public void SetPaneVisible(bool visible)
        {
            if (IsPaneVisible == visible)
            {
                return;
            }

            IsPaneVisible = visible;
            Raise();
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            _feed.SnapshotUpdated -= OnSnapshotUpdated;
            Matrix.SelectionChanged -= OnSelectionChanged;
            Matrix.Dispose();
            Prep.Dispose();
        }

        private void OnSelectionChanged(object? sender, EventArgs e)
        {
            Prep.SetProject(Matrix.SelectedProjectKey);
        }

        private void OnSnapshotUpdated(object? sender, ReleaseSnapshotUpdatedEventArgs e)
        {
            _loadFailure = string.Empty;
            Raise();
        }

        private void Raise() => StateChanged?.Invoke(this, EventArgs.Empty);
    }

#if !PQSHELL_RELEASES_CORE_ONLY
    public sealed class ReleaseCommandCenterView : DockPanel, IDisposable
    {
        private readonly ReleaseCommandCenterViewController _controller;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ReleaseMatrixControl _matrix;
        private readonly ProjectReleasePrepPane _pane;
        private readonly ColumnDefinition _paneColumn = new ColumnDefinition();
        private readonly KitBarSurface _bannerSurface;
        private readonly ReleaseBannerElement _bannerText;
        private int _paneWidth = 420;
        private bool _disposed;

        public ReleaseCommandCenterView(
            PqKitHost host,
            ReleaseCommandCenterCoordinator coordinator,
            IPageSession session,
            string contextKey)
        {
            if (host == null) throw new ArgumentNullException(nameof(host));
            if (coordinator == null) throw new ArgumentNullException(nameof(coordinator));

            _resolver = new RichSurfacePaletteResolver(host);
            _controller = new ReleaseCommandCenterViewController(
                coordinator,
                () => coordinator.NavigationHooks,
                (project, count) => coordinator.ReadRecentApprovals(project, count),
                CopyToClipboard);

            LastChildFill = true;
            AutomationProperties.SetName(this, "Release command center");
            AutomationProperties.SetAutomationId(this, "pq.releases.center");

            var retry = new KitCommandBar(
                new[]
                {
                    new KitCommand("releases.retry", "Retry", _ =>
                    {
                        _controller.Reload();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.refresh",
                        Place = CommandPlace.Bar
                    }
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), session));
            _bannerText = new ReleaseBannerElement(host, _resolver, _controller);
            var banner = new DockPanel { LastChildFill = true };
            SetDock(retry, Dock.Right);
            banner.Children.Add(retry);
            banner.Children.Add(_bannerText);
            _bannerSurface = new KitBarSurface(hairlineAtTop: false) { Child = banner };
            SetDock(_bannerSurface, Dock.Top);
            Children.Add(_bannerSurface);

            var paneToggle = new KitCommand("releases.pane", "Release prep pane", _ =>
            {
                _controller.TogglePane();
                return Task.CompletedTask;
            })
            {
                Place = CommandPlace.Bar,
                Checked = () => _controller.IsPaneVisible,
                Description = "Show or hide the release preparation of the selected project."
            };
            var probeProject = new KitCommand("releases.probe-project", "Probe Project", async _ =>
            {
                await _controller.Prep.ProbeAsync().ConfigureAwait(true);
            })
            {
                Glyph = "action.preview",
                Place = CommandPlace.Bar,
                CanRun = _ => _controller.Prep.Row != null && !_controller.Prep.IsProbing,
                Description = "Read-only probe of the selected project."
            };

            _matrix = new ReleaseMatrixControl(host, _controller.Matrix, session, contextKey, new[] { probeProject, paneToggle });
            _pane = new ProjectReleasePrepPane(host, _resolver, _controller.Prep, session, OpenGoDialogAsync);

            var body = new Grid();
            body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 320 });
            body.ColumnDefinitions.Add(_paneColumn);
            Grid.SetColumn(_matrix, 0);
            Grid.SetColumn(_pane, 1);
            body.Children.Add(_matrix);
            body.Children.Add(_pane);
            Children.Add(body);

            _controller.StateChanged += OnStateChanged;
            _controller.Prep.StateChanged += OnStateChanged;
            Loaded += OnLoaded;
            SyncView();
        }

        public ReleaseCommandCenterViewController Controller => _controller;

        public void SetPaneWidth(int width)
        {
            int clamped = Math.Clamp(width, 280, 900);
            if (_paneWidth == clamped)
            {
                return;
            }

            _paneWidth = clamped;
            SyncView();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            Loaded -= OnLoaded;
            _controller.StateChanged -= OnStateChanged;
            _controller.Prep.StateChanged -= OnStateChanged;
            _matrix.Dispose();
            _pane.Dispose();
            _controller.Dispose();
            _resolver.Dispose();
        }

        private async void OnLoaded(object sender, RoutedEventArgs e)
        {
            // Disk reads of every registered project stay off the interface thread.
            await Task.Run(() =>
            {
                if (!_disposed)
                {
                    _controller.Reload();
                }
            }).ConfigureAwait(true);
        }

        private async Task OpenGoDialogAsync(string mode)
        {
            ReleaseProjectMatrixRow? row = _controller.Prep.Row;
            if (row == null)
            {
                return;
            }

            var dialog = new ReleaseGoDialogController(
                _controller.Prep.Feed,
                row,
                mode,
                _controller.Prep.Hooks.CanOpenGuidedReleaseSession,
                _controller.Prep.StagedVersion);
            ReleaseGoResult? result = await ReleaseGoConfirmationDialog.ShowAsync(Window.GetWindow(this), dialog).ConfigureAwait(true);
            if (result != null)
            {
                _controller.Prep.Report(result.Message);
            }
        }

        private void OnStateChanged(object? sender, EventArgs e)
        {
            if (!Dispatcher.CheckAccess())
            {
                _ = Dispatcher.BeginInvoke(new Action(() => OnStateChanged(sender, e)));
                return;
            }

            if (!_disposed)
            {
                SyncView();
            }
        }

        private void SyncView()
        {
            _bannerSurface.Visibility = _controller.Banner.Visible ? Visibility.Visible : Visibility.Collapsed;
            _bannerText.Reload();
            // "Probe Project" and the pane toggle depend on state the matrix does not raise itself.
            _matrix.RefreshCommands();
            bool pane = _controller.IsPaneVisible;
            _pane.Visibility = pane ? Visibility.Visible : Visibility.Collapsed;
            _paneColumn.MinWidth = pane ? 280 : 0;
            _paneColumn.Width = pane ? new GridLength(_paneWidth, GridUnitType.Pixel) : new GridLength(0);
        }

        private static void CopyToClipboard(string text)
        {
            try
            {
                Clipboard.SetText(text);
            }
            catch (ExternalException)
            {
                // The clipboard is temporarily held by another process.
            }
        }
    }

    internal sealed class ReleaseBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ReleaseCommandCenterViewController _controller;

        public ReleaseBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver, ReleaseCommandCenterViewController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetAutomationId(this, "pq.releases.banner");
        }

        public void Reload()
        {
            AutomationProperties.SetName(this, _controller.Banner.Text);
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            double width = double.IsInfinity(availableSize.Width) ? 480.0 : availableSize.Width;
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            return new Size(width, Compose(width).Height + (m.Gap * 2.0));
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (ActualWidth <= 24 || !_controller.Banner.Visible)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            dc.DrawRectangle(_resolver.ResolveBrush(this, _controller.Banner.Tone.FillRole), null, new Rect(0, 0, ActualWidth, ActualHeight));
            dc.DrawText(Compose(ActualWidth), new Point(m.Gutter, m.Gap));
        }

        private FormattedText Compose(double width)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            ReleaseCenterBanner banner = _controller.Banner;
            var face = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            return new FormattedText(banner.Text, _host.UiCulture, FlowDirection.LeftToRight, face, m.SmallTextSize,
                _resolver.ResolveBrush(this, banner.Tone.InkRole), VisualTreeHelper.GetDpi(this).PixelsPerDip)
            {
                MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0))
            };
        }
    }
#endif
}
