#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): full-screen expanded inspector control for one worker.
// All brushes and metrics come strictly from Sza.UiKit through RichSurfacePaletteResolver (zero
// raw hex literals, zero Color.From/Brushes). State logic lives in ExpandedInspectorController.
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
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
    public sealed class WorkerExpandedInspectorControl : Border
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly ExpandedInspectorController controller;
        private readonly IWorkerStopSink? stopSink;
        private readonly Func<WorkerStopRequest, bool> confirmHalt;
        private ObservatoryNavigationHooks navigationHooks;

        private readonly ObservableCollection<TextBlock> rows = new ObservableCollection<TextBlock>();
        private readonly Dictionary<FeedCategory, ToggleButton> filterButtons = new Dictionary<FeedCategory, ToggleButton>();

        private readonly Border headerBar = new Border();
        private readonly Button backButton = new Button();
        private readonly TextBlock titleText = new TextBlock();
        private readonly WrapPanel pillPanel = new WrapPanel();
        private readonly TextBlock metaText = new TextBlock();

        private readonly Border filterBar = new Border();
        private readonly TextBox searchBox = new TextBox();
        private readonly Button clearSearchButton = new Button();
        private readonly TextBlock matchCountText = new TextBlock();
        private readonly WrapPanel filterPillPanel = new WrapPanel();
        private readonly ToggleButton rawToggle = new ToggleButton();
        private readonly Button jumpLatestButton = new Button();

        private readonly Grid bodyGrid = new Grid();
        private readonly ListBox feedList = new ListBox();
        private readonly TextBlock heartbeatBlock = new TextBlock();

        private readonly Border footerBar = new Border();
        private readonly WrapPanel stopPanel = new WrapPanel();
        private readonly WrapPanel jumpPanel = new WrapPanel();
        private readonly Button workbenchButton = new Button();
        private readonly Button diffButton = new Button();
        private readonly Button workspaceButton = new Button();
        private readonly System.Windows.Threading.DispatcherTimer flushTimer;

        private ScrollViewer? scroller;
        private bool updatingSearch;
        private bool updatingFilter;

        public WorkerExpandedInspectorControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ExpandedInspectorController controller,
            IWorkerStopSink? stopSink = null,
            ObservatoryNavigationHooks? navigationHooks = null,
            Func<WorkerStopRequest, bool>? confirmHalt = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.controller = controller ?? throw new ArgumentNullException(nameof(controller));
            this.stopSink = stopSink;
            this.navigationHooks = navigationHooks ?? ObservatoryNavigationHooks.Empty;
            this.confirmHalt = confirmHalt ?? ConfirmHaltWithDialog;

            BuildLayout();
            this.controller.Changed += (_, _) => Dispatcher.BeginInvoke(new Action(RefreshAll));
            this.controller.ScrollToLatestRequested += (_, _) => Dispatcher.BeginInvoke(new Action(ScrollToEnd));

            flushTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            flushTimer.Tick += (_, _) => this.controller.Flush();

            Loaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
                flushTimer.Start();
                ApplyTheme();
                RefreshAll();
            };
            Unloaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
                flushTimer.Stop();
            };
            PreviewKeyDown += OnPreviewKeyDown;
        }

        public void SetNavigationHooks(ObservatoryNavigationHooks? hooks)
        {
            navigationHooks = hooks ?? ObservatoryNavigationHooks.Empty;
            RefreshJumpButtons();
        }

        private void BuildLayout()
        {
            Focusable = true;
            AutomationProperties.SetName(this, "Expanded worker inspector");

            backButton.Content = "Back to Grid";
            backButton.Click += (_, _) => controller.Close();
            AutomationProperties.SetName(backButton, "Back to worker grid");

            titleText.TextTrimming = TextTrimming.CharacterEllipsis;
            metaText.TextWrapping = TextWrapping.Wrap;

            var topRow = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(backButton, Dock.Left);
            topRow.Children.Add(backButton);
            topRow.Children.Add(titleText);

            var headerStack = new StackPanel();
            headerStack.Children.Add(topRow);
            headerStack.Children.Add(pillPanel);
            headerStack.Children.Add(metaText);
            headerBar.Child = headerStack;

            searchBox.MinWidth = 220;
            searchBox.TextChanged += (_, _) =>
            {
                if (updatingSearch) return;
                controller.SearchQuery = searchBox.Text ?? "";
            };
            AutomationProperties.SetName(searchBox, "Search buffered activity entries");

            clearSearchButton.Content = "Clear";
            clearSearchButton.Click += (_, _) => controller.ClearSearch();
            AutomationProperties.SetName(clearSearchButton, "Clear activity search");

            rawToggle.Content = "Raw details";
            rawToggle.Checked += (_, _) => controller.Verbosity = FeedVerbosity.RawDetails;
            rawToggle.Unchecked += (_, _) => controller.Verbosity = FeedVerbosity.Detailed;
            AutomationProperties.SetName(rawToggle, "Toggle raw details or concise lines");

            jumpLatestButton.Content = "Jump to latest";
            jumpLatestButton.Visibility = Visibility.Collapsed;
            jumpLatestButton.Click += (_, _) => controller.JumpToLatest();
            AutomationProperties.SetName(jumpLatestButton, "Jump to latest activity entry");

            for (int i = 0; i < ExpandedInspectorController.FilterPills.Count; i++)
            {
                var opt = ExpandedInspectorController.FilterPills[i];
                var btn = new ToggleButton { Content = opt.Label, Tag = opt.Category };
                AutomationProperties.SetName(btn, "Filter activity: " + opt.Label);
                FeedCategory captured = opt.Category;
                btn.Click += (_, _) =>
                {
                    if (updatingFilter) return;
                    controller.Category = captured;
                };
                filterButtons[opt.Category] = btn;
                filterPillPanel.Children.Add(btn);
            }

            var searchRow = new WrapPanel { Orientation = Orientation.Horizontal };
            searchRow.Children.Add(searchBox);
            searchRow.Children.Add(clearSearchButton);
            searchRow.Children.Add(matchCountText);
            searchRow.Children.Add(rawToggle);
            searchRow.Children.Add(jumpLatestButton);

            var filterStack = new StackPanel();
            filterStack.Children.Add(searchRow);
            filterStack.Children.Add(filterPillPanel);
            filterBar.Child = filterStack;

            feedList.ItemsSource = rows;
            VirtualizingPanel.SetIsVirtualizing(feedList, true);
            VirtualizingPanel.SetVirtualizationMode(feedList, VirtualizationMode.Recycling);
            VirtualizingPanel.SetScrollUnit(feedList, ScrollUnit.Pixel);
            ScrollViewer.SetHorizontalScrollBarVisibility(feedList, ScrollBarVisibility.Disabled);
            feedList.PreviewMouseWheel += (_, e) =>
            {
                if (e.Delta > 0) controller.NotifyUserScrolledUp();
            };
            feedList.Loaded += (_, _) => HookScroller();
            AutomationProperties.SetName(feedList, "Expanded worker activity feed");

            heartbeatBlock.TextWrapping = TextWrapping.Wrap;
            heartbeatBlock.Visibility = Visibility.Collapsed;

            bodyGrid.Children.Add(feedList);
            bodyGrid.Children.Add(heartbeatBlock);

            if (stopSink != null)
            {
                var stopPassBtn = new Button { Content = "Stop after pass" };
                AutomationProperties.SetName(stopPassBtn, "Stop worker after current pass");
                stopPassBtn.Click += (_, _) => controller.StopAfterPass(stopSink);
                stopPanel.Children.Add(stopPassBtn);

                var haltBtn = new Button { Content = "Halt" };
                AutomationProperties.SetName(haltBtn, "Halt worker immediately");
                haltBtn.Click += (_, _) => controller.Halt(stopSink, confirmHalt);
                stopPanel.Children.Add(haltBtn);
            }

            workbenchButton.Content = "Ticket Workbench";
            AutomationProperties.SetName(workbenchButton, "Open Ticket Workbench");
            workbenchButton.Click += (_, _) => navigationHooks.OpenTicketWorkbench(controller.BuildJumpTarget());

            diffButton.Content = "Code Changes Diff";
            AutomationProperties.SetName(diffButton, "Open Code Changes Diff");
            diffButton.Click += (_, _) => navigationHooks.OpenCodeChangesDiff(controller.BuildJumpTarget());

            workspaceButton.Content = "Project Workspace";
            AutomationProperties.SetName(workspaceButton, "Open Project Workspace");
            workspaceButton.Click += (_, _) => navigationHooks.OpenProjectWorkspace(controller.BuildJumpTarget());

            jumpPanel.Children.Add(workbenchButton);
            jumpPanel.Children.Add(diffButton);
            jumpPanel.Children.Add(workspaceButton);

            var footerDock = new DockPanel { LastChildFill = false };
            DockPanel.SetDock(stopPanel, Dock.Left);
            DockPanel.SetDock(jumpPanel, Dock.Right);
            footerDock.Children.Add(stopPanel);
            footerDock.Children.Add(jumpPanel);
            footerBar.Child = footerDock;

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(headerBar, Dock.Top);
            DockPanel.SetDock(filterBar, Dock.Top);
            DockPanel.SetDock(footerBar, Dock.Bottom);
            root.Children.Add(headerBar);
            root.Children.Add(filterBar);
            root.Children.Add(footerBar);
            root.Children.Add(bodyGrid);
            Child = root;
        }

        private void OnPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Escape)
            {
                controller.Close();
                e.Handled = true;
            }
        }

        private bool ConfirmHaltWithDialog(WorkerStopRequest request)
        {
            var c = controller.CurrentCard;
            string who = c == null
                ? WorkerCardText.FormatSlot(request.Slot)
                : WorkerCardText.FormatSlot(request.Slot) + " " + c.TicketId;
            var dialog = new QuestionDialog(
                "observatory.halt.confirm",
                "Halt worker",
                "Halt " + who + " now? The running pass is cut off without finishing.")
            {
                Severity = Tone.Warning,
                HelpSurface = "module.worker-observatory",
                HelpAnchor = "stall-warnings",
                Answers = new[]
                {
                    new DialogAnswer("halt", "Halt worker", AnswerRole.Destructive),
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
            if (e.ExtentHeightChange != 0 || e.ViewportHeightChange != 0) return;
            if (e.VerticalChange < 0) controller.NotifyUserScrolledUp();
            controller.ReportScroll(scroller.VerticalOffset, scroller.ViewportHeight, scroller.ExtentHeight);
        }

        private void ScrollToEnd()
        {
            HookScroller();
            scroller?.ScrollToEnd();
        }

        private void RefreshAll()
        {
            var c = controller.CurrentCard;
            if (c != null)
            {
                titleText.Text = WorkerCardText.FormatSlot(c.Slot) + "  " + c.Repo + "  " + c.TicketId + "  " + c.Title;
                metaText.Text = c.Provider + " " + c.Model + "  " + WorkerCardText.FormatElapsed(c.Elapsed) + "  "
                    + WorkerCardText.FormatAge("last activity", c.LastActivityAge) + "  " + WorkerCardText.FormatCost(c.EstimatedCostUsd);

                pillPanel.Children.Clear();
                AddPill(string.IsNullOrEmpty(c.PhasePill) ? "phase unknown" : c.PhasePill, null);
                string pinLabel = PortfolioWorkerItem.FormatPinLabel(c.PinnedRepo, c.StrictRepo, c.WorkMode);
                if (pinLabel.Length > 0) AddPill(pinLabel, null);
                var streamTone = ObservatoryThemeAdapter.ForStream(c.StreamMode);
                AddPill(streamTone.Badge, streamTone);
                var alertTone = ObservatoryThemeAdapter.ForAlert(c.AlertLevel);
                if (alertTone.Badge.Length > 0) AddPill(alertTone.Badge, alertTone);

                bool hbOnly = c.StreamMode == WorkerStreamMode.HeartbeatOnly;
                heartbeatBlock.Text = hbOnly ? WorkerCardText.FormatHeartbeatBlock(c) : "";
                heartbeatBlock.Visibility = hbOnly ? Visibility.Visible : Visibility.Collapsed;
                feedList.Visibility = hbOnly ? Visibility.Collapsed : Visibility.Visible;
            }

            updatingSearch = true;
            if (!string.Equals(searchBox.Text, controller.SearchQuery, StringComparison.Ordinal))
            {
                searchBox.Text = controller.SearchQuery;
            }
            updatingSearch = false;

            updatingFilter = true;
            foreach (var kv in filterButtons)
            {
                kv.Value.IsChecked = kv.Key == controller.Category;
            }
            updatingFilter = false;

            rawToggle.IsChecked = controller.Verbosity == FeedVerbosity.RawDetails;
            rawToggle.Content = controller.Verbosity == FeedVerbosity.RawDetails ? "Raw details" : "Detailed";

            var lines = controller.VisibleLines();
            rows.Clear();
            for (int i = 0; i < lines.Count; i++)
            {
                var line = lines[i];
                var tone = ObservatoryThemeAdapter.ForActivity(line.Entry.Kind, line.Entry.IsError);
                rows.Add(new TextBlock
                {
                    Tag = line.Sequence,
                    Text = line.Text,
                    Foreground = resolver.ResolveBrush(this, tone.InkRole),
                    TextWrapping = TextWrapping.Wrap
                });
            }

            int total = controller.TotalBufferedCount;
            matchCountText.Text = string.Format(CultureInfo.InvariantCulture, "{0} / {1}", lines.Count, total);

            int unread = controller.UnreadCount;
            jumpLatestButton.Visibility = controller.IsPinnedToBottom ? Visibility.Collapsed : Visibility.Visible;
            jumpLatestButton.Content = unread > 0 ? "Jump to latest (" + unread + " new)" : "Jump to latest";

            RefreshJumpButtons();
            ApplyTheme();

            if (controller.IsPinnedToBottom) ScrollToEnd();
        }

        private void RefreshJumpButtons()
        {
            var avail = new HashSet<ObservatoryJumpActionKind>(controller.AvailableJumpActions(navigationHooks));
            workbenchButton.Visibility = avail.Contains(ObservatoryJumpActionKind.OpenTicketWorkbench) ? Visibility.Visible : Visibility.Collapsed;
            diffButton.Visibility = avail.Contains(ObservatoryJumpActionKind.OpenCodeChangesDiff) ? Visibility.Visible : Visibility.Collapsed;
            workspaceButton.Visibility = avail.Contains(ObservatoryJumpActionKind.OpenProjectWorkspace) ? Visibility.Visible : Visibility.Collapsed;
            footerBar.Visibility = (stopPanel.Children.Count > 0 || avail.Count > 0) ? Visibility.Visible : Visibility.Collapsed;
        }

        private void AddPill(string text, ObservatoryTone? tone)
        {
            var label = new TextBlock { Text = text };
            var pill = new Border { Child = label, Tag = tone };
            pillPanel.Children.Add(pill);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(RefreshAll));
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

            var alert = ObservatoryThemeAdapter.ForAlert(controller.CurrentCard?.AlertLevel ?? ObservatoryAlertLevel.Normal);
            Background = resolver.ResolveBrush(this, "SurfaceWindow");
            BorderBrush = resolver.ResolveBrush(this, alert.BorderRole);
            BorderThickness = new Thickness(alert.Badge.Length > 0 ? border * 2 : border);
            CornerRadius = new CornerRadius(radius);
            System.Windows.Documents.TextElement.SetFontFamily(this, family);
            System.Windows.Documents.TextElement.SetFontSize(this, text);

            headerBar.Background = resolver.ResolveBrush(this, alert.FillRole);
            headerBar.BorderBrush = resolver.ResolveBrush(this, "Hairline");
            headerBar.BorderThickness = new Thickness(0, 0, 0, border);
            headerBar.Padding = new Thickness(gutter, gap, gutter, gap);

            backButton.Margin = new Thickness(0, 0, gutter, 0);
            titleText.Foreground = resolver.ResolveBrush(this, alert.InkRole);
            titleText.FontSize = title;
            titleText.FontWeight = FontWeights.SemiBold;
            metaText.Foreground = resolver.ResolveBrush(this, alert.InkRole);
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

            filterBar.Background = resolver.ResolveBrush(this, "SurfaceRaised");
            filterBar.BorderBrush = resolver.ResolveBrush(this, "Hairline");
            filterBar.BorderThickness = new Thickness(0, 0, 0, border);
            filterBar.Padding = new Thickness(gutter, gap, gutter, gap);

            searchBox.Margin = new Thickness(0, 0, gap, gap);
            clearSearchButton.Margin = new Thickness(0, 0, gap, gap);
            matchCountText.Foreground = resolver.ResolveBrush(this, "TextMuted");
            matchCountText.FontSize = small;
            matchCountText.VerticalAlignment = VerticalAlignment.Center;
            matchCountText.Margin = new Thickness(0, 0, gutter, gap);
            rawToggle.Margin = new Thickness(0, 0, gap, gap);
            jumpLatestButton.Margin = new Thickness(0, 0, gap, gap);

            foreach (var kv in filterButtons)
            {
                kv.Value.Margin = new Thickness(0, 0, gap, 0);
            }

            bodyGrid.Margin = new Thickness(gutter, gap, gutter, gap);
            feedList.Background = resolver.ResolveBrush(this, "SurfaceSunken");
            feedList.BorderBrush = resolver.ResolveBrush(this, "Hairline");
            feedList.Foreground = resolver.ResolveBrush(this, "TextPrimary");
            feedList.FontSize = small;
            heartbeatBlock.Foreground = resolver.ResolveBrush(this, "TextMuted");
            heartbeatBlock.FontSize = text;

            footerBar.Background = resolver.ResolveBrush(this, "SurfaceRaised");
            footerBar.BorderBrush = resolver.ResolveBrush(this, "Hairline");
            footerBar.BorderThickness = new Thickness(0, border, 0, 0);
            footerBar.Padding = new Thickness(gutter, gap, gutter, gap);

            foreach (var child in stopPanel.Children)
            {
                if (child is FrameworkElement fe) fe.Margin = new Thickness(0, 0, gap, 0);
            }
            foreach (var child in jumpPanel.Children)
            {
                if (child is FrameworkElement fe) fe.Margin = new Thickness(gap, 0, 0, 0);
            }
        }
    }
}
