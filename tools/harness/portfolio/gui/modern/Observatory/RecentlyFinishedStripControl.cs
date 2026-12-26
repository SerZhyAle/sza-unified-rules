#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): collapsible Recently Finished bottom strip retaining
// passes completed in the last 10 minutes with verdict badge, repo:ticket, status transition,
// duration, cost, and click-to-open-ticket when wired. Strictly Sza.UiKit palette roles.
using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;

namespace PQShell.Modern.Observatory
{
    public sealed class RecentlyFinishedStripControl : Border
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly RecentlyFinishedStripController controller;
        private ObservatoryNavigationHooks navigationHooks;

        private readonly Border headerBar = new Border();
        private readonly TextBlock headerText = new TextBlock();
        private readonly Button toggleButton = new Button();
        private readonly ScrollViewer stripScroller = new ScrollViewer();
        private readonly StackPanel itemsPanel = new StackPanel { Orientation = Orientation.Horizontal };
        private readonly TextBlock emptyNote = new TextBlock();

        public RecentlyFinishedStripControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            RecentlyFinishedStripController controller,
            ObservatoryNavigationHooks? navigationHooks = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.controller = controller ?? throw new ArgumentNullException(nameof(controller));
            this.navigationHooks = navigationHooks ?? ObservatoryNavigationHooks.Empty;

            BuildLayout();
            this.controller.Changed += (_, _) => Dispatcher.BeginInvoke(new Action(Refresh));

            Loaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
                Refresh();
            };
            Unloaded += (_, _) =>
            {
                resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            };
        }

        public void SetNavigationHooks(ObservatoryNavigationHooks? hooks)
        {
            navigationHooks = hooks ?? ObservatoryNavigationHooks.Empty;
            Refresh();
        }

        private void BuildLayout()
        {
            AutomationProperties.SetName(this, "Recently finished passes strip");

            headerText.VerticalAlignment = VerticalAlignment.Center;
            headerText.FontWeight = FontWeights.SemiBold;

            toggleButton.Click += (_, _) => controller.ToggleCollapsed();
            AutomationProperties.SetName(toggleButton, "Collapse or expand recently finished strip");

            var headerDock = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(toggleButton, Dock.Right);
            headerDock.Children.Add(toggleButton);
            headerDock.Children.Add(headerText);
            headerBar.Child = headerDock;

            emptyNote.Text = "No passes finished in the last 10 minutes.";
            emptyNote.Visibility = Visibility.Collapsed;

            stripScroller.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
            stripScroller.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
            var bodyStack = new StackPanel { Orientation = Orientation.Horizontal };
            bodyStack.Children.Add(itemsPanel);
            bodyStack.Children.Add(emptyNote);
            stripScroller.Content = bodyStack;

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(headerBar, Dock.Top);
            root.Children.Add(headerBar);
            root.Children.Add(stripScroller);
            Child = root;
        }

        private void Refresh()
        {
            headerText.Text = controller.HeaderText;
            toggleButton.Content = controller.ToggleCaption;
            stripScroller.Visibility = controller.IsCollapsed ? Visibility.Collapsed : Visibility.Visible;

            itemsPanel.Children.Clear();
            var items = controller.Items;
            emptyNote.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

            for (int i = 0; i < items.Count; i++)
            {
                itemsPanel.Children.Add(BuildChip(items[i]));
            }

            ApplyTheme();
        }

        private UIElement BuildChip(FinishedStripItemView item)
        {
            double gap = resolver.ResolveMetric("Gap", 4.0);
            double gutter = resolver.ResolveMetric("Gutter", 8.0);
            double radius = resolver.ResolveMetric("Radius", 4.0);
            double border = resolver.ResolveMetric("Border", 1.0);
            double small = resolver.ResolveMetric("TextSmall", 11.0);

            var badgeLabel = new TextBlock
            {
                Text = item.VerdictBadge,
                FontSize = small,
                FontWeight = FontWeights.SemiBold,
                Foreground = resolver.ResolveBrush(this, item.VerdictTone.InkRole),
                Margin = new Thickness(0, 0, gap, 0),
            };
            var ticketLabel = new TextBlock
            {
                Text = item.RepoTicket,
                FontSize = small,
                FontWeight = FontWeights.SemiBold,
                Foreground = resolver.ResolveBrush(this, "TextPrimary"),
                Margin = new Thickness(0, 0, gap, 0),
            };
            var transitionLabel = new TextBlock
            {
                Text = item.StatusTransition,
                FontSize = small,
                Foreground = resolver.ResolveBrush(this, "TextMuted"),
                Margin = new Thickness(0, 0, gap, 0),
            };
            var statsLabel = new TextBlock
            {
                Text = item.DurationText + " | " + item.CostText,
                FontSize = small,
                Foreground = resolver.ResolveBrush(this, "TextMuted"),
            };

            var row = new StackPanel { Orientation = Orientation.Horizontal };
            row.Children.Add(badgeLabel);
            row.Children.Add(ticketLabel);
            row.Children.Add(transitionLabel);
            row.Children.Add(statsLabel);

            if (item.CanOpenTicket && navigationHooks.CanOpenTicketWorkbench)
            {
                var button = new Button
                {
                    Content = row,
                    Background = resolver.ResolveBrush(this, item.VerdictTone.FillRole),
                    BorderBrush = resolver.ResolveBrush(this, item.VerdictTone.BorderRole),
                    BorderThickness = new Thickness(border),
                    Padding = new Thickness(gutter, gap, gutter, gap),
                    Margin = new Thickness(0, 0, gap, 0),
                };
                AutomationProperties.SetName(button, item.VerdictBadge + " " + item.RepoTicket + " " + item.StatusTransition);
                FinishedStripItemView captured = item;
                button.Click += (_, _) => controller.OpenItem(captured, navigationHooks);
                return button;
            }

            var chip = new Border
            {
                Child = row,
                Background = resolver.ResolveBrush(this, item.VerdictTone.FillRole),
                BorderBrush = resolver.ResolveBrush(this, item.VerdictTone.BorderRole),
                BorderThickness = new Thickness(border),
                CornerRadius = new CornerRadius(radius),
                Padding = new Thickness(gutter, gap, gutter, gap),
                Margin = new Thickness(0, 0, gap, 0),
            };
            AutomationProperties.SetName(chip, item.VerdictBadge + " " + item.RepoTicket + " " + item.StatusTransition);
            return chip;
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(Refresh));
        }

        private void ApplyTheme()
        {
            double gap = resolver.ResolveMetric("Gap", 4.0);
            double gutter = resolver.ResolveMetric("Gutter", 8.0);
            double border = resolver.ResolveMetric("Border", 1.0);
            double text = resolver.ResolveMetric("Text", 12.0);
            double small = resolver.ResolveMetric("TextSmall", 11.0);

            Background = resolver.ResolveBrush(this, "SurfaceRaised");
            BorderBrush = resolver.ResolveBrush(this, "Border");
            BorderThickness = new Thickness(0, border, 0, 0);
            System.Windows.Documents.TextElement.SetFontFamily(this, new FontFamily(host.FontFamilyName));
            System.Windows.Documents.TextElement.SetFontSize(this, text);

            headerBar.Padding = new Thickness(gutter, gap, gutter, gap);
            headerText.Foreground = resolver.ResolveBrush(this, "TextPrimary");
            headerText.FontSize = small;

            stripScroller.Padding = new Thickness(gutter, 0, gutter, gap);
            emptyNote.Foreground = resolver.ResolveBrush(this, "TextMuted");
            emptyNote.FontSize = small;
            emptyNote.VerticalAlignment = VerticalAlignment.Center;
        }
    }
}
