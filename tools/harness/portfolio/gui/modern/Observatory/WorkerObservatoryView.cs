#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): composite live multi-worker observatory view.
// Hosts header summary bar, responsive UniformGrid tile wall (reusing WorkerCardControl instances
// per slot to preserve manual scrollback), full-screen expanded inspector, calm empty state, and
// collapsible 10-minute Recently Finished strip. Strictly Sza.UiKit palette roles.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;

namespace PQShell.Modern.Observatory
{
    public sealed class WorkerObservatoryView : Border
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly IWorkerObservatoryFeed? feed;
        private readonly IWorkerStopSink? stopSink;
        private readonly Func<WorkerStopRequest, bool>? confirmHalt;
        private readonly Action<FeedVerbosity>? onDefaultVerbosityChanged;
        private readonly ObservatoryViewStateController viewController;
        private readonly Dictionary<int, WorkerCardControl> cardCache = new Dictionary<int, WorkerCardControl>();
        private bool updatingVerbosityToggle;

        private readonly Border headerBar = new Border();
        private readonly TextBlock summaryText = new TextBlock();
        private readonly ToggleButton globalRawToggle = new ToggleButton();
        private readonly Grid centerHost = new Grid();
        private readonly ScrollViewer tileWallScroller = new ScrollViewer();
        private readonly UniformGrid tileGrid = new UniformGrid();
        private readonly WorkerExpandedInspectorControl inspectorControl;
        private readonly ObservatoryEmptyStateControl emptyStateControl;
        private readonly RecentlyFinishedStripControl finishedStripControl;

        public WorkerObservatoryView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            IWorkerObservatoryFeed? feed = null,
            IWorkerStopSink? stopSink = null,
            ObservatoryNavigationHooks? navigationHooks = null,
            bool recentStripInitiallyCollapsed = false,
            Action<bool>? onRecentStripCollapsedChanged = null,
            FeedVerbosity defaultVerbosity = FeedVerbosity.Detailed,
            Func<WorkerStopRequest, bool>? confirmHalt = null,
            Action<FeedVerbosity>? onDefaultVerbosityChanged = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.feed = feed;
            this.stopSink = stopSink;
            this.confirmHalt = confirmHalt;
            this.onDefaultVerbosityChanged = onDefaultVerbosityChanged;

            viewController = new ObservatoryViewStateController(
                navigationHooks,
                recentStripInitiallyCollapsed,
                onRecentStripCollapsedChanged,
                defaultVerbosity);

            inspectorControl = new WorkerExpandedInspectorControl(
                host,
                resolver,
                viewController.Inspector,
                stopSink,
                navigationHooks,
                confirmHalt);
            emptyStateControl = new ObservatoryEmptyStateControl(
                host,
                resolver,
                viewController.EmptyState,
                navigationHooks);
            finishedStripControl = new RecentlyFinishedStripControl(
                host,
                resolver,
                viewController.RecentStrip,
                navigationHooks);

            BuildLayout();
            viewController.Changed += (_, _) => Dispatcher.BeginInvoke(new Action(RenderView));

            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
            SizeChanged += OnViewportSizeChanged;
        }

        public ObservatoryViewStateController ViewController => viewController;

        public void SetNavigationHooks(ObservatoryNavigationHooks? hooks)
        {
            viewController.SetNavigationHooks(hooks);
            inspectorControl.SetNavigationHooks(hooks);
            emptyStateControl.SetNavigationHooks(hooks);
            finishedStripControl.SetNavigationHooks(hooks);
        }

        public void ApplySnapshot(ObservatorySnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException(nameof(snapshot));
            IReadOnlyList<WorkerActivityEntry>? expandedEntries = null;
            if (viewController.ExpandedSlot.HasValue && feed != null)
            {
                expandedEntries = feed.GetWorkerEntries(viewController.ExpandedSlot.Value);
            }
            viewController.UpdateSnapshot(snapshot, expandedEntries);
        }

        private void BuildLayout()
        {
            AutomationProperties.SetName(this, "Live worker observatory view");

            summaryText.VerticalAlignment = VerticalAlignment.Center;
            summaryText.FontWeight = FontWeights.SemiBold;

            globalRawToggle.Content = "Raw details";
            globalRawToggle.IsChecked = viewController.DefaultVerbosity == FeedVerbosity.RawDetails;
            globalRawToggle.Checked += (_, _) => ApplyDefaultVerbosity(FeedVerbosity.RawDetails);
            globalRawToggle.Unchecked += (_, _) => ApplyDefaultVerbosity(FeedVerbosity.Detailed);
            AutomationProperties.SetName(globalRawToggle, "Default raw details verbosity for cards");

            var headerDock = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(globalRawToggle, Dock.Right);
            headerDock.Children.Add(globalRawToggle);
            headerDock.Children.Add(summaryText);
            headerBar.Child = headerDock;

            tileWallScroller.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
            tileWallScroller.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            tileWallScroller.Content = tileGrid;

            centerHost.Children.Add(emptyStateControl);
            centerHost.Children.Add(tileWallScroller);
            centerHost.Children.Add(inspectorControl);

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(headerBar, Dock.Top);
            DockPanel.SetDock(finishedStripControl, Dock.Bottom);
            root.Children.Add(headerBar);
            root.Children.Add(finishedStripControl);
            root.Children.Add(centerHost);
            Child = root;
        }

        private void ApplyDefaultVerbosity(FeedVerbosity verbosity)
        {
            if (updatingVerbosityToggle)
            {
                return;
            }
            bool changed = viewController.DefaultVerbosity != verbosity;
            viewController.DefaultVerbosity = verbosity;
            foreach (var card in cardCache.Values)
            {
                card.Feed.Verbosity = verbosity;
            }
            if (changed)
            {
                onDefaultVerbosityChanged?.Invoke(verbosity);
            }
        }

        public void SetDefaultVerbosity(FeedVerbosity verbosity)
        {
            viewController.DefaultVerbosity = verbosity;
            updatingVerbosityToggle = true;
            try
            {
                globalRawToggle.IsChecked = verbosity == FeedVerbosity.RawDetails;
            }
            finally
            {
                updatingVerbosityToggle = false;
            }
            foreach (var card in cardCache.Values)
            {
                card.Feed.Verbosity = verbosity;
            }
        }

        private void OnLoaded(object sender, RoutedEventArgs e)
        {
            resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            if (feed != null)
            {
                feed.SnapshotUpdated += OnFeedSnapshotUpdated;
                ApplySnapshot(feed.CurrentSnapshot);
            }
            ApplyTheme();
            RenderView();
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            if (feed != null)
            {
                feed.SnapshotUpdated -= OnFeedSnapshotUpdated;
            }
        }

        private void OnFeedSnapshotUpdated(object? sender, ObservatorySnapshotEventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(() => ApplySnapshot(e.Snapshot)));
        }

        private void OnViewportSizeChanged(object sender, SizeChangedEventArgs e)
        {
            double w = centerHost.ActualWidth > 0 ? centerHost.ActualWidth : e.NewSize.Width;
            double h = centerHost.ActualHeight > 0 ? centerHost.ActualHeight : e.NewSize.Height;
            viewController.UpdateViewport(w, h);
        }

        private void RenderView()
        {
            summaryText.Text = viewController.HeaderSummary.Text;
            var mode = viewController.DisplayMode;

            emptyStateControl.Visibility = mode == ObservatoryDisplayMode.Empty ? Visibility.Visible : Visibility.Collapsed;
            tileWallScroller.Visibility = mode == ObservatoryDisplayMode.TileWall ? Visibility.Visible : Visibility.Collapsed;
            inspectorControl.Visibility = mode == ObservatoryDisplayMode.ExpandedInspector ? Visibility.Visible : Visibility.Collapsed;

            SyncTileWall();
            ApplyTheme();
        }

        private void SyncTileWall()
        {
            var workers = viewController.CurrentSnapshot.ActiveWorkers;
            var layout = viewController.CurrentLayout;

            tileGrid.Columns = Math.Max(1, layout.Columns);
            tileGrid.Rows = Math.Max(1, layout.Rows);

            var activeSlots = new HashSet<int>();
            var ordered = workers.OrderBy(w => w.Slot).ToList();
            for (int i = 0; i < ordered.Count; i++)
            {
                var snap = ordered[i];
                activeSlots.Add(snap.Slot);
                if (!cardCache.TryGetValue(snap.Slot, out WorkerCardControl? card))
                {
                    card = new WorkerCardControl(host, resolver, stopSink, confirmHalt);
                    card.Feed.Verbosity = viewController.DefaultVerbosity;
                    card.ExpandRequested += OnCardExpandRequested;
                    cardCache[snap.Slot] = card;
                }
                card.Update(snap);
            }

            var staleSlots = cardCache.Keys.Where(s => !activeSlots.Contains(s)).ToList();
            for (int i = 0; i < staleSlots.Count; i++)
            {
                cardCache[staleSlots[i]].ExpandRequested -= OnCardExpandRequested;
                cardCache.Remove(staleSlots[i]);
            }

            tileGrid.Children.Clear();
            for (int i = 0; i < ordered.Count; i++)
            {
                tileGrid.Children.Add(cardCache[ordered[i].Slot]);
            }
        }

        private void OnCardExpandRequested(object? sender, int slot)
        {
            IReadOnlyList<WorkerActivityEntry>? fullEntries = feed?.GetWorkerEntries(slot);
            viewController.ExpandSlot(slot, fullEntries);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(ApplyTheme));
        }

        private void ApplyTheme()
        {
            double gap = resolver.ResolveMetric("Gap", 4.0);
            double gutter = resolver.ResolveMetric("Gutter", 8.0);
            double border = resolver.ResolveMetric("Border", 1.0);
            double text = resolver.ResolveMetric("Text", 12.0);
            double small = resolver.ResolveMetric("TextSmall", 11.0);

            Background = resolver.ResolveBrush(this, "SurfaceWindow");
            System.Windows.Documents.TextElement.SetFontFamily(this, new FontFamily(host.FontFamilyName));
            System.Windows.Documents.TextElement.SetFontSize(this, text);

            headerBar.Background = resolver.ResolveBrush(this, "SurfaceRaised");
            headerBar.BorderBrush = resolver.ResolveBrush(this, "Border");
            headerBar.BorderThickness = new Thickness(0, 0, 0, border);
            headerBar.Padding = new Thickness(gutter, gap, gutter, gap);

            summaryText.Foreground = resolver.ResolveBrush(this, "TextPrimary");
            summaryText.FontSize = small;

            tileGrid.Margin = new Thickness(gap);
        }
    }
}
