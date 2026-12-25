#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;
using Sza.UiKit.Theme;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// History side pane of the ticket workbench: the passes recorded for one ticket, oldest or newest first, with totals
    /// and a text-badged thrash cue ([THRASH] / [REPEAT FAIL]). Colors and sizes come only from <c>Sza.UiKit</c> palette
    /// roles and metrics; every state also carries a text badge so color is never the only signal.
    /// </summary>
    public sealed class TicketTimelinePane : IRichSurfaceHost
    {
        public const string EmptyText = "No recorded passes yet for this ticket";
        private const string SurfaceKey = "ticket-timeline";

        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketTimelineService _service;
        private RichSurfaceThemeTokenMap _tokens;
        private RichSurfaceMetricsSnapshot _metrics;
        private TicketWorkbenchDocument? _document;
        private TicketTimelineOrder _order = TicketTimelineOrder.NewestFirst;
        private TicketTimelineSummary _summary = TicketTimelineService.Summarize(Array.Empty<TicketPassTimelineEntry>(), TicketTimelineOrder.NewestFirst);
        private TimelineElement? _element;

        public TicketTimelinePane(PqKitHost host, TicketTimelineService service)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _resolver = new RichSurfacePaletteResolver(_host);
            _tokens = _resolver.BuildTokenMap();
            _metrics = _resolver.BuildMetricsSnapshot();
        }

        public string SurfaceId => SurfaceKey;
        public RichSurfaceKind Kind => RichSurfaceKind.Markdown;
        public RichSurfaceAccessibility Accessibility { get; } = new RichSurfaceAccessibility
        {
            AccessibleName = "Ticket history",
            AutomationId = "pq.workbench.history",
            HelpTopicKey = "workbench.history",
            KeyboardHint = "Mouse wheel or Page Up and Page Down scroll, O toggles newest first or oldest first."
        };
        public RichSurfaceThemeTokenMap ThemeTokens => _tokens;
        public RichSurfaceMetricsSnapshot Metrics => _metrics;
        public bool SupportsSearch => false;

        public TicketTimelineSummary Summary => _summary;
        public TicketTimelineOrder Order => _order;

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _tokens = tokens ?? _tokens;
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _metrics = metrics ?? _metrics;

        public string GetAccessibleSummary()
        {
            if (_summary.TotalPasses == 0) return EmptyText;
            string text = _summary.TotalPasses + " pass(es), " + TicketTimelineService.FormatDuration(_summary.TotalDurationSeconds)
                + ", " + TicketTimelineService.FormatCost(_summary.TotalCostUsd);
            return _summary.HasWarning ? _summary.WarningText + " " + text : text;
        }

        public void SetDocument(TicketWorkbenchDocument? document)
        {
            _document = document;
            Reload();
        }

        public void Reload()
        {
            if (_document == null || _document.Metadata.TicketId.Length == 0)
            {
                _summary = TicketTimelineService.Summarize(Array.Empty<TicketPassTimelineEntry>(), _order);
            }
            else
            {
                TicketHeaderMetadata m = _document.Metadata;
                _summary = _service.Load(m.RepoKey, m.TicketId, m.FormerIds, _order);
            }
            _element?.ResetScroll();
            _element?.InvalidateVisual();
        }

        public void ToggleOrder()
        {
            _order = _order == TicketTimelineOrder.NewestFirst ? TicketTimelineOrder.OldestFirst : TicketTimelineOrder.NewestFirst;
            Reload();
        }

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _element = new TimelineElement(_host, _resolver, this);
            return RichSurfaceLayoutHelper.CreateSurfaceShell(
                _host, BuildCommands(), null, _element, Accessibility.AccessibleName, Accessibility.AutomationId);
        }

        public CustomPage BuildPage()
        {
            return new CustomPage { Create = session => CreateElement(session) };
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand("history.order", "Newest first", _ =>
                {
                    ToggleOrder();
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _order == TicketTimelineOrder.NewestFirst ? "Order: newest first" : "Order: oldest first"
                },
                new KitCommand("history.refresh", "Refresh", _ =>
                {
                    Reload();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar }
            };
        }

        private sealed class TimelineElement : RichSurfaceElementBase
        {
            private readonly TicketTimelinePane _owner;
            private double _scroll;

            public TimelineElement(PqKitHost host, RichSurfacePaletteResolver resolver, TicketTimelinePane owner)
                : base(host, resolver, owner)
            {
                _owner = owner;
                MouseLeftButtonDown += (_, _) => Focus();
                MouseWheel += (_, e) =>
                {
                    Scroll(-Math.Sign(e.Delta) * RowHeight());
                    e.Handled = true;
                };
                KeyDown += (_, e) =>
                {
                    switch (e.Key)
                    {
                        case Key.PageDown: Scroll(Math.Max(RowHeight(), ActualHeight - RowHeight())); break;
                        case Key.PageUp: Scroll(-Math.Max(RowHeight(), ActualHeight - RowHeight())); break;
                        case Key.Down: Scroll(RowHeight()); break;
                        case Key.Up: Scroll(-RowHeight()); break;
                        case Key.O: _owner.ToggleOrder(); break;
                        default: return;
                    }
                    e.Handled = true;
                };
            }

            public void ResetScroll() => _scroll = 0;

            private RichSurfaceMetricsSnapshot M => _owner._metrics;
            private double RowHeight() => M.LineHeight * 2 + M.Gap;

            private void Scroll(double delta)
            {
                _scroll = Math.Max(0, _scroll + delta);
                InvalidateVisual();
            }

            protected override void OnRender(DrawingContext dc)
            {
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 2 || height <= 2) return;

                RichSurfaceMetricsSnapshot m = M;
                Brush? sunken = Resolver.ResolveBrush(this, "SurfaceSunken");
                Brush? band = Resolver.ResolveBrush(this, "Band");
                Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
                Brush? dangerInk = Resolver.ResolveBrush(this, "DangerInk");
                Brush? warningInk = Resolver.ResolveBrush(this, "WarningInk");
                Brush? successInk = Resolver.ResolveBrush(this, "SuccessInk");
                Pen? hairline = Resolver.CreatePen(this, "Hairline", m.BorderThickness);

                dc.DrawRectangle(sunken, null, new Rect(0, 0, width, height));
                TicketTimelineSummary s = _owner._summary;
                double textWidth = width - 2 * m.Gutter;

                if (s.TotalPasses == 0)
                {
                    dc.DrawText(Fit(EmptyText, m.TextSize, textMuted, textWidth), new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                double headH = m.LineHeight * (s.HasWarning ? 2 : 1) + m.Gap * 2;
                dc.DrawRectangle(band, hairline, new Rect(0, 0, width, headH));
                string totals = s.TotalPasses.ToString(CultureInfo.InvariantCulture) + " pass(es) - "
                    + TicketTimelineService.FormatDuration(s.TotalDurationSeconds) + " - est. cost "
                    + TicketTimelineService.FormatCost(s.TotalCostUsd) + (s.CostedPasses < s.TotalPasses ? " (partial)" : string.Empty);
                dc.DrawText(Fit(totals, m.SmallTextSize, textPrimary, textWidth), new Point(m.Gutter, m.Gap));
                if (s.HasWarning)
                {
                    Brush? warnBrush = s.WarningBadge == TicketTimelineSummary.RepeatFailBadge ? dangerInk : warningInk;
                    dc.DrawText(Fit(s.WarningText, m.SmallTextSize, warnBrush, textWidth), new Point(m.Gutter, m.Gap + m.LineHeight));
                }

                double rowH = RowHeight();
                double viewH = height - headH;
                double maxScroll = Math.Max(0, s.Entries.Count * rowH - viewH);
                _scroll = Math.Min(_scroll, maxScroll);
                dc.PushClip(new RectangleGeometry(new Rect(0, headH, width, Math.Max(1, viewH))));
                for (int i = 0; i < s.Entries.Count; i++)
                {
                    double y = headH + i * rowH - _scroll;
                    if (y + rowH < headH || y > height) continue;
                    TicketPassTimelineEntry e = s.Entries[i];
                    string badge = e.Failed ? "[FAIL]" : e.Advanced ? "[OK]" : "[--]";
                    Brush? ink = e.Failed ? dangerInk : e.Advanced ? successInk : textPrimary;
                    string who = e.Provider.Length > 0 && e.Model.Length > 0 ? e.Provider + "/" + e.Model : e.Provider + e.Model;
                    string first = badge + " " + e.TimestampText + "  " + e.StatusMove;
                    string second = (e.Outcome.Length > 0 ? e.Outcome : "-") + " - " + TicketTimelineService.FormatDuration(e.DurationSeconds)
                        + " - " + TicketTimelineService.FormatCost(e.CostUsd) + " - exit " + e.ExitCode.ToString(CultureInfo.InvariantCulture)
                        + (who.Length > 0 ? " - " + who : string.Empty) + (e.Note.Length > 0 ? " - " + e.Note : string.Empty);
                    dc.DrawText(Fit(first, m.SmallTextSize, ink, textWidth), new Point(m.Gutter, y + 2));
                    dc.DrawText(Fit(second, m.SmallTextSize, textMuted, textWidth), new Point(m.Gutter, y + 2 + m.LineHeight));
                    dc.DrawLine(hairline ?? new Pen(), new Point(0, y + rowH - 1), new Point(width, y + rowH - 1));
                }
                dc.Pop();
                DrawFocusRing(dc, new Rect(0, 0, width, height));
            }

            private FormattedText Fit(string text, double size, Brush? brush, double maxWidth)
            {
                FormattedText ft = CreateText(text, size, brush);
                ft.MaxTextWidth = Math.Max(8, maxWidth);
                ft.MaxLineCount = 1;
                ft.Trimming = TextTrimming.CharacterEllipsis;
                return ft;
            }
        }
    }
}
