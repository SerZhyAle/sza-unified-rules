#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): calm empty state shown when zero workers are running,
// displaying the diagnosed reason (Idle, Paused, Stopped, Provider Limit), upcoming queued tickets,
// and a one-click Start Worker button (hidden when unwired). Strictly Sza.UiKit palette roles.
using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;

namespace PQShell.Modern.Observatory
{
    public sealed class ObservatoryEmptyStateControl : Border
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly ObservatoryEmptyStateController controller;
        private ObservatoryNavigationHooks navigationHooks;

        private readonly Border card = new Border();
        private readonly Border reasonPill = new Border();
        private readonly TextBlock reasonBadgeText = new TextBlock();
        private readonly TextBlock headlineText = new TextBlock();
        private readonly TextBlock detailText = new TextBlock();
        private readonly Button startWorkerButton = new Button();
        private readonly TextBlock queueHeading = new TextBlock();
        private readonly StackPanel queueList = new StackPanel();

        public ObservatoryEmptyStateControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ObservatoryEmptyStateController controller,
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
            AutomationProperties.SetName(this, "Observatory empty state");

            reasonBadgeText.FontWeight = FontWeights.SemiBold;
            reasonPill.Child = reasonBadgeText;
            reasonPill.HorizontalAlignment = HorizontalAlignment.Left;

            headlineText.FontWeight = FontWeights.SemiBold;
            detailText.TextWrapping = TextWrapping.Wrap;

            startWorkerButton.Content = "Start Worker";
            startWorkerButton.HorizontalAlignment = HorizontalAlignment.Left;
            startWorkerButton.Click += (_, _) => controller.TriggerStartWorker(navigationHooks);
            AutomationProperties.SetName(startWorkerButton, "Start a worker pass");

            queueHeading.Text = "Next queued tickets";
            queueHeading.FontWeight = FontWeights.SemiBold;

            var stack = new StackPanel();
            stack.Children.Add(reasonPill);
            stack.Children.Add(headlineText);
            stack.Children.Add(detailText);
            stack.Children.Add(startWorkerButton);
            stack.Children.Add(queueHeading);
            stack.Children.Add(queueList);

            card.Child = stack;
            card.MaxWidth = 560;
            card.HorizontalAlignment = HorizontalAlignment.Center;
            card.VerticalAlignment = VerticalAlignment.Center;

            Child = card;
        }

        private void Refresh()
        {
            var p = controller.Presentation;
            reasonBadgeText.Text = p.Badge;
            headlineText.Text = p.Headline;
            detailText.Text = p.Detail;
            startWorkerButton.Visibility = p.ShowStartWorkerButton && navigationHooks.CanStartWorker
                ? Visibility.Visible
                : Visibility.Collapsed;

            queueList.Children.Clear();
            queueHeading.Visibility = p.UpcomingTickets.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

            double gap = resolver.ResolveMetric("Gap", 4.0);
            double gutter = resolver.ResolveMetric("Gutter", 8.0);
            double radius = resolver.ResolveMetric("Radius", 4.0);
            double border = resolver.ResolveMetric("Border", 1.0);
            double small = resolver.ResolveMetric("TextSmall", 11.0);

            for (int i = 0; i < p.UpcomingTickets.Count; i++)
            {
                ObservatoryQueuedTicket ticket = p.UpcomingTickets[i];
                string lineText = (ticket.IsPinned ? "[PINNED] " : "") + ticket.Target + "  " + ticket.Status;
                var label = new TextBlock
                {
                    Text = lineText,
                    FontSize = small,
                    Foreground = resolver.ResolveBrush(this, "TextPrimary"),
                };

                if (p.CanOpenQueuedTicket && navigationHooks.CanOpenTicketWorkbench)
                {
                    var btn = new Button
                    {
                        Content = label,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        Background = resolver.ResolveBrush(this, "Band"),
                        BorderBrush = resolver.ResolveBrush(this, "Hairline"),
                        BorderThickness = new Thickness(border),
                        Padding = new Thickness(gutter, gap, gutter, gap),
                        Margin = new Thickness(0, 0, 0, gap),
                    };
                    AutomationProperties.SetName(btn, "Open queued ticket " + ticket.Target);
                    ObservatoryQueuedTicket captured = ticket;
                    btn.Click += (_, _) => controller.OpenQueuedTicket(captured, navigationHooks);
                    queueList.Children.Add(btn);
                }
                else
                {
                    var row = new Border
                    {
                        Child = label,
                        Background = resolver.ResolveBrush(this, "Band"),
                        BorderBrush = resolver.ResolveBrush(this, "Hairline"),
                        BorderThickness = new Thickness(border),
                        CornerRadius = new CornerRadius(radius),
                        Padding = new Thickness(gutter, gap, gutter, gap),
                        Margin = new Thickness(0, 0, 0, gap),
                    };
                    queueList.Children.Add(row);
                }
            }

            ApplyTheme();
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(Refresh));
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
            var tone = controller.Presentation.Tone;

            Background = resolver.ResolveBrush(this, "SurfaceWindow");
            System.Windows.Documents.TextElement.SetFontFamily(this, new FontFamily(host.FontFamilyName));
            System.Windows.Documents.TextElement.SetFontSize(this, text);

            card.Background = resolver.ResolveBrush(this, "SurfaceRaised");
            card.BorderBrush = resolver.ResolveBrush(this, tone.BorderRole);
            card.BorderThickness = new Thickness(border);
            card.CornerRadius = new CornerRadius(radius);
            card.Padding = new Thickness(gutter * 2, gutter * 2, gutter * 2, gutter * 2);

            reasonPill.Background = resolver.ResolveBrush(this, tone.FillRole);
            reasonPill.BorderBrush = resolver.ResolveBrush(this, tone.BorderRole);
            reasonPill.BorderThickness = new Thickness(border);
            reasonPill.CornerRadius = new CornerRadius(radius);
            reasonPill.Padding = new Thickness(gutter, gap / 2.0, gutter, gap / 2.0);
            reasonPill.Margin = new Thickness(0, 0, 0, gutter);
            reasonBadgeText.Foreground = resolver.ResolveBrush(this, tone.InkRole);
            reasonBadgeText.FontSize = small;

            headlineText.Foreground = resolver.ResolveBrush(this, "TextPrimary");
            headlineText.FontSize = title;
            headlineText.Margin = new Thickness(0, 0, 0, gap);

            detailText.Foreground = resolver.ResolveBrush(this, "TextMuted");
            detailText.FontSize = text;
            detailText.Margin = new Thickness(0, 0, 0, gutter);

            startWorkerButton.Margin = new Thickness(0, 0, 0, gutter);
            queueHeading.Foreground = resolver.ResolveBrush(this, "TextPrimary");
            queueHeading.FontSize = small;
            queueHeading.Margin = new Thickness(0, gap, 0, gap);
        }
    }
}
