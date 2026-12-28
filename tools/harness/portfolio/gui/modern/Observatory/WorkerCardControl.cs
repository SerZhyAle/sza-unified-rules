#nullable enable
// CANONR-1012 (child 3/5 of CANONR-0936): the live worker card. Every brush and size comes from Sza.UiKit through
// RichSurfacePaletteResolver (ThemeResources and MetricResources); this file builds no color and holds no hex literal.
// State logic lives in the pure files beside it (ObservatoryThemeAdapter, StickyActivityFeedController).
using System;
using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;

namespace PQShell.Modern.Observatory
{
    /// <summary>One row of the card feed: text plus the ink brush of its tone.</summary>
    public sealed class WorkerFeedRowView
    {
        public long Sequence { get; init; }
        public string Text { get; init; } = "";
        public Brush? Ink { get; init; }
    }

    public sealed class WorkerCardControl : Border
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly IWorkerStopSink? stopSink;
        private readonly Func<WorkerStopRequest, bool> confirmHalt;
        private readonly StickyActivityFeedController feed = new StickyActivityFeedController();
        private readonly ObservableCollection<TextBlock> rows = new ObservableCollection<TextBlock>();

        private readonly Border header = new Border();
        private readonly TextBlock titleText = new TextBlock();
        private readonly WrapPanel pillPanel = new WrapPanel();
        private readonly TextBlock metaText = new TextBlock();
        private readonly ListBox feedList = new ListBox();
        private readonly TextBlock heartbeatBlock = new TextBlock();
        private readonly Button jumpButton = new Button();
        private readonly ToggleButton rawToggle = new ToggleButton();
        private readonly ComboBox categoryBox = new ComboBox();
        private readonly StackPanel actionPanel = new StackPanel();
        private readonly Grid bodyGrid = new Grid();
        private readonly DockPanel feedPanel = new DockPanel();
        private readonly System.Windows.Threading.DispatcherTimer flushTimer;

        private WorkerCardSnapshot? current;
        private ScrollViewer? scroller;
        private FeedVerbosity appliedVerbosity = FeedVerbosity.Detailed;
        private FeedCategory appliedCategory = FeedCategory.All;
        private bool forceRebuild;

        public WorkerCardControl(PqKitHost host, RichSurfacePaletteResolver resolver, IWorkerStopSink? stopSink, Func<WorkerStopRequest, bool>? confirmHalt = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.stopSink = stopSink;
            this.confirmHalt = confirmHalt ?? ConfirmHaltWithDialog;
            feed.UseLocalTime = true;

            BuildLayout();
            feed.Changed += (_, _) => Dispatcher.BeginInvoke(new Action(SyncFeedRows));
            feed.ScrollToLatestRequested += (_, _) => Dispatcher.BeginInvoke(new Action(ScrollToEnd));
            flushTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            flushTimer.Tick += (_, _) => feed.Flush();

            Loaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
                flushTimer.Start();
                ApplyTheme();
            };
            Unloaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
                flushTimer.Stop();
            };
            MouseLeftButtonDown += (s, e) => { if (e.ClickCount == 2) OnCardDoubleClick(s, e); };
        }

        /// <summary>Slot of the card, raised when the owner asks for the expanded view (double-click or Inspect).</summary>
        public event EventHandler<int>? ExpandRequested;

        public StickyActivityFeedController Feed => feed;

        public int Slot => current?.Slot ?? 0;

        /// <summary>Show a fresh snapshot of the worker. Cheap: queued feed entries are applied on the next 150 ms tick.</summary>
        public void Update(WorkerCardSnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException(nameof(snapshot));
            current = snapshot;
            feed.SyncFromSnapshot(snapshot.RecentEntries);
            ApplyContent();
            ApplyTheme();
        }

        private void BuildLayout()
        {
            Focusable = true;
            titleText.TextTrimming = TextTrimming.CharacterEllipsis;
            metaText.TextWrapping = TextWrapping.Wrap;
            heartbeatBlock.TextWrapping = TextWrapping.Wrap;
            heartbeatBlock.Visibility = Visibility.Collapsed;

            var headerStack = new StackPanel();
            headerStack.Children.Add(titleText);
            headerStack.Children.Add(pillPanel);
            headerStack.Children.Add(metaText);
            header.Child = headerStack;

            rawToggle.Content = "Raw details";
            rawToggle.Checked += (_, _) => feed.Verbosity = FeedVerbosity.RawDetails;
            rawToggle.Unchecked += (_, _) => feed.Verbosity = FeedVerbosity.Detailed;
            AutomationProperties.SetName(rawToggle, "Show raw details in the activity feed");

            foreach (FeedCategory c in Enum.GetValues(typeof(FeedCategory))) categoryBox.Items.Add(c);
            categoryBox.SelectedItem = FeedCategory.All;
            categoryBox.SelectionChanged += (_, _) =>
            {
                if (categoryBox.SelectedItem is FeedCategory c) feed.Category = c;
            };
            AutomationProperties.SetName(categoryBox, "Activity feed category");

            jumpButton.Content = "Jump to latest";
            jumpButton.Visibility = Visibility.Collapsed;
            jumpButton.Click += (_, _) => feed.JumpToLatest();
            AutomationProperties.SetName(jumpButton, "Jump to latest activity");

            var toolbar = new StackPanel { Orientation = Orientation.Horizontal };
            toolbar.Children.Add(rawToggle);
            toolbar.Children.Add(categoryBox);
            toolbar.Children.Add(jumpButton);
            DockPanel.SetDock(toolbar, Dock.Top);

            feedList.ItemsSource = rows;
            VirtualizingPanel.SetIsVirtualizing(feedList, true);
            VirtualizingPanel.SetVirtualizationMode(feedList, VirtualizationMode.Recycling);
            VirtualizingPanel.SetScrollUnit(feedList, ScrollUnit.Pixel);
            ScrollViewer.SetHorizontalScrollBarVisibility(feedList, ScrollBarVisibility.Disabled);
            feedList.PreviewMouseWheel += (_, e) =>
            {
                if (e.Delta > 0) feed.NotifyUserScrolledUp();
            };
            feedList.Loaded += (_, _) => HookScroller();
            AutomationProperties.SetName(feedList, "Worker activity feed");

            feedPanel.Children.Add(toolbar);
            feedPanel.Children.Add(feedList);

            bodyGrid.Children.Add(feedPanel);
            bodyGrid.Children.Add(heartbeatBlock);

            AddAction("Inspect", "Inspect worker", () => ExpandRequested?.Invoke(this, Slot));
            AddAction("Stop after pass", "Stop worker after the current pass", () =>
                WorkerCardActions.Dispatch(stopSink, WorkerCardActions.StopAfterPass(Slot), null));
            AddAction("Abort", "Abort worker now", () =>
                WorkerCardActions.Dispatch(stopSink, WorkerCardActions.Halt(Slot), confirmHalt));
            if (stopSink != null) ContextMenu = BuildContextMenu();
            actionPanel.Orientation = Orientation.Horizontal;
            actionPanel.Visibility = Visibility.Collapsed;

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(header, Dock.Top);
            DockPanel.SetDock(actionPanel, Dock.Bottom);
            root.Children.Add(header);
            root.Children.Add(actionPanel);
            root.Children.Add(bodyGrid);
            Child = root;
        }

        private ContextMenu BuildContextMenu()
        {
            var menu = new ContextMenu();
            AddMenuItem(menu, "Stop", "Finish the current ticket, then take no new one", () =>
                WorkerCardActions.Dispatch(stopSink, WorkerCardActions.Stop(Slot), null));
            AddMenuItem(menu, "Abort", "Cut off the running pass now", () =>
                WorkerCardActions.Dispatch(stopSink, WorkerCardActions.Halt(Slot), confirmHalt));
            return menu;
        }

        private static void AddMenuItem(ContextMenu menu, string caption, string hint, Action onClick)
        {
            var item = new MenuItem { Header = caption, ToolTip = hint };
            AutomationProperties.SetName(item, caption + " worker");
            item.Click += (_, _) => onClick();
            menu.Items.Add(item);
        }

        private void AddAction(string caption, string automationName, Action onClick)
        {
            var button = new Button { Content = caption };
            AutomationProperties.SetName(button, automationName);
            button.Click += (_, _) => onClick();
            actionPanel.Children.Add(button);
        }

        private bool ConfirmHaltWithDialog(WorkerStopRequest request)
        {
            string who = current == null ? WorkerCardText.FormatSlot(request.Slot) : WorkerCardText.FormatSlot(request.Slot) + " " + current.TicketId;
            var dialog = new QuestionDialog(
                "observatory.halt.confirm",
                "Abort worker",
                "Abort " + who + " now? The running pass is cut off without finishing.")
            {
                Severity = Tone.Warning,
                HelpSurface = "module.worker-observatory",
                HelpAnchor = "stall-warnings",
                Answers = new[]
                {
                    new DialogAnswer("halt", "Abort", AnswerRole.Destructive),
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true }
                }
            };
            Window? owner = Window.GetWindow(this);
            IntPtr ownerHandle = owner != null
                ? new System.Windows.Interop.WindowInteropHelper(owner).Handle
                : IntPtr.Zero;
            DialogOutcome outcome = KitDialogs.Show(ownerHandle, dialog);
            return string.Equals(outcome.AnswerId, "halt", StringComparison.Ordinal);
        }

        private void OnCardDoubleClick(object sender, MouseButtonEventArgs e)
        {
            for (var source = e.OriginalSource as DependencyObject; source != null; source = VisualTreeHelper.GetParent(source))
            {
                if (source is ButtonBase || source is ComboBox) return;
                if (ReferenceEquals(source, this)) break;
            }
            ExpandRequested?.Invoke(this, Slot);
        }

        private void HookScroller()
        {
            if (scroller != null) return;
            scroller = FindScroller(feedList);
            if (scroller != null) scroller.ScrollChanged += OnScrollChanged;
        }

        private static ScrollViewer? FindScroller(DependencyObject root)
        {
            int count = VisualTreeHelper.GetChildrenCount(root);
            for (int i = 0; i < count; i++)
            {
                var child = VisualTreeHelper.GetChild(root, i);
                if (child is ScrollViewer sv) return sv;
                var nested = FindScroller(child);
                if (nested != null) return nested;
            }
            return null;
        }

        private void OnScrollChanged(object sender, ScrollChangedEventArgs e)
        {
            if (scroller == null) return;
            // Growth of the content is not a user scroll: only a position change on a stable extent is.
            if (e.ExtentHeightChange != 0 || e.ViewportHeightChange != 0) return;
            if (e.VerticalChange < 0) feed.NotifyUserScrolledUp();
            feed.ReportScroll(scroller.VerticalOffset, scroller.ViewportHeight, scroller.ExtentHeight);
        }

        private void SyncFeedRows()
        {
            var lines = feed.VisibleLines();
            bool rebuild = forceRebuild || appliedVerbosity != feed.Verbosity || appliedCategory != feed.Category
                || rows.Count == 0 || lines.Count == 0 || RowSequence(rows[rows.Count - 1]) > lines[lines.Count - 1].Sequence;
            forceRebuild = false;
            appliedVerbosity = feed.Verbosity;
            appliedCategory = feed.Category;
            if (rebuild)
            {
                rows.Clear();
                foreach (var line in lines) rows.Add(ToRow(line));
            }
            else
            {
                while (rows.Count > 0 && lines.Count > 0 && RowSequence(rows[0]) < lines[0].Sequence) rows.RemoveAt(0);
                long last = rows.Count > 0 ? RowSequence(rows[rows.Count - 1]) : 0;
                foreach (var line in lines)
                {
                    if (line.Sequence > last) rows.Add(ToRow(line));
                }
            }
            int unread = feed.UnreadCount;
            jumpButton.Visibility = feed.IsPinnedToBottom ? Visibility.Collapsed : Visibility.Visible;
            jumpButton.Content = unread > 0 ? "Jump to latest (" + unread + " new)" : "Jump to latest";
            if (feed.IsPinnedToBottom) ScrollToEnd();
        }

        private static long RowSequence(TextBlock row) => row.Tag is long seq ? seq : 0;

        private TextBlock ToRow(FeedLine line)
        {
            var tone = ObservatoryThemeAdapter.ForActivity(line.Entry.Kind, line.Entry.IsError);
            return new TextBlock
            {
                Tag = line.Sequence,
                Text = line.Text,
                Foreground = resolver.ResolveBrush(this, tone.InkRole),
                TextWrapping = TextWrapping.Wrap
            };
        }

        private void ScrollToEnd()
        {
            HookScroller();
            scroller?.ScrollToEnd();
        }

        private void ApplyContent()
        {
            var c = current;
            if (c == null) return;
            titleText.Text = WorkerCardText.FormatSlot(c.Slot) + "  " + c.Repo + "  " + c.TicketId + "  " + c.Title;
            metaText.Text = c.Provider + " " + c.Model + "  " + WorkerCardText.FormatElapsed(c.Elapsed) + "  "
                + WorkerCardText.FormatAge("last activity", c.LastActivityAge) + "  " + WorkerCardText.FormatCost(c.EstimatedCostUsd);
            string pinLabel = PortfolioWorkerItem.FormatPinLabel(c.PinnedRepo, c.StrictRepo, c.WorkMode);
            AutomationProperties.SetName(this,
                titleText.Text + (pinLabel.Length > 0 ? " " + pinLabel : "") + " " + ObservatoryThemeAdapter.ForAlert(c.AlertLevel).Badge);

            pillPanel.Children.Clear();
            AddPill(string.IsNullOrEmpty(c.PhasePill) ? "phase unknown" : c.PhasePill, null);
            if (pinLabel.Length > 0) AddPill(pinLabel, null);
            var stream = ObservatoryThemeAdapter.ForStream(c.StreamMode);
            AddPill(stream.Badge, stream);
            var alert = ObservatoryThemeAdapter.ForAlert(c.AlertLevel);
            if (alert.Badge.Length > 0) AddPill(alert.Badge, alert);

            bool heartbeatOnly = c.StreamMode == WorkerStreamMode.HeartbeatOnly;
            heartbeatBlock.Text = heartbeatOnly ? WorkerCardText.FormatHeartbeatBlock(c) : "";
            heartbeatBlock.Visibility = heartbeatOnly ? Visibility.Visible : Visibility.Collapsed;
            feedPanel.Visibility = heartbeatOnly ? Visibility.Collapsed : Visibility.Visible;
            actionPanel.Visibility = WorkerCardActions.ShowsActions(c.AlertLevel) ? Visibility.Visible : Visibility.Collapsed;
        }

        private void AddPill(string text, ObservatoryTone? tone)
        {
            var label = new TextBlock { Text = text };
            var pill = new Border { Child = label };
            pill.Tag = tone;
            pillPanel.Children.Add(pill);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(() =>
            {
                ApplyTheme();
                forceRebuild = true;
                SyncFeedRows();
            }));
        }

        private void ApplyTheme()
        {
            double gap = resolver.ResolveMetric("Gap", 4.0);
            double gutter = resolver.ResolveMetric("Gutter", 8.0);
            double radius = resolver.ResolveMetric("Radius", 4.0);
            double border = resolver.ResolveMetric("Border", 1.0);
            double text = resolver.ResolveMetric("Text", 12.0);
            double small = resolver.ResolveMetric("TextSmall", 11.0);
            double title = resolver.ResolveMetric("TitleText", 14.0);
            var family = new FontFamily(host.FontFamilyName);

            var alert = ObservatoryThemeAdapter.ForAlert(current?.AlertLevel ?? ObservatoryAlertLevel.Normal);
            Brush? fill = resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? edge = resolver.ResolveBrush(this, alert.BorderRole);
            Brush? headFill = resolver.ResolveBrush(this, alert.FillRole);
            Brush? headInk = resolver.ResolveBrush(this, alert.InkRole);
            Brush? muted = resolver.ResolveBrush(this, "TextMuted");
            Brush? primary = resolver.ResolveBrush(this, "TextPrimary");

            Background = fill;
            BorderBrush = edge;
            BorderThickness = new Thickness(alert.Badge.Length > 0 ? border * 2 : border);
            CornerRadius = new CornerRadius(radius);
            Margin = new Thickness(gap);
            System.Windows.Documents.TextElement.SetFontFamily(this, family);
            System.Windows.Documents.TextElement.SetFontSize(this, text);

            header.Background = headFill;
            header.Padding = new Thickness(gutter, gap, gutter, gap);
            titleText.Foreground = headInk;
            titleText.FontSize = title;
            titleText.FontWeight = FontWeights.SemiBold;
            metaText.Foreground = headInk;
            metaText.FontSize = small;
            metaText.Margin = new Thickness(0, gap, 0, 0);

            foreach (var child in pillPanel.Children)
            {
                if (child is not Border pill || pill.Child is not TextBlock label) continue;
                var tone = pill.Tag as ObservatoryTone;
                pill.Background = resolver.ResolveBrush(this, tone?.FillRole ?? "Band");
                pill.BorderBrush = resolver.ResolveBrush(this, tone?.BorderRole ?? "Hairline");
                pill.BorderThickness = new Thickness(border);
                pill.CornerRadius = new CornerRadius(radius);
                pill.Padding = new Thickness(gap, 0, gap, 0);
                pill.Margin = new Thickness(0, gap, gap, 0);
                label.Foreground = resolver.ResolveBrush(this, tone?.InkRole ?? "TextPrimary");
                label.FontSize = small;
            }

            bodyGrid.Margin = new Thickness(gutter, gap, gutter, gap);
            feedList.Background = resolver.ResolveBrush(this, "SurfaceSunken");
            feedList.BorderBrush = resolver.ResolveBrush(this, "Hairline");
            feedList.Foreground = primary;
            feedList.FontSize = small;
            heartbeatBlock.Foreground = muted;
            heartbeatBlock.FontSize = text;

            actionPanel.Margin = new Thickness(gutter, gap, gutter, gutter);
            foreach (var child in actionPanel.Children)
            {
                if (child is Button b) b.Margin = new Thickness(0, 0, gap, 0);
            }
        }
    }
}
