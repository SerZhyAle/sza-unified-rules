#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): strictly read-only Live Agent-Chat Stream view with
// persistent descriptive-only trust notice banner, project/stream/ticket/agent/kind filters,
// evidence exit badges, and live TTL countdown timers / staleness pills.
// Zero XAML, zero raw WPF control instantiations, zero hex/color literals, zero WinForms.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Telemetry
{
    public sealed class AgentChatStreamView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly AgentChatTrustBannerElement _trustBanner;
        private readonly KitCommandBar _filterBar;
        private readonly KitTextBox _ticketFilterBox;
        private readonly AgentChatFeedElement _feedElement;
        private readonly KitEmptyState _emptyState;
        private readonly DispatcherTimer _countdownTimer;
        private bool _syncingTicketBox;
        private bool _disposed;

        public AgentChatStreamView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Live agent-chat stream");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.agent-chat");

            // Persistent descriptive-only trust notice banner (Section 4) - always visible.
            _trustBanner = new AgentChatTrustBannerElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_trustBanner, Dock.Top);
            Children.Add(_trustBanner);

            _filterBar = new KitCommandBar(BuildCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_filterBar, "Agent chat filters");
            AutomationProperties.SetAutomationId(_filterBar, "pq.telemetry.agent-chat.bar");

            _ticketFilterBox = new KitTextBox
            {
                Placeholder = "Filter by ticket id.."
            };
            AutomationProperties.SetName(_ticketFilterBox, "Filter agent chat by ticket id");
            AutomationProperties.SetAutomationId(_ticketFilterBox, "pq.telemetry.agent-chat.ticket-filter");
            _ticketFilterBox.TextChanged += OnTicketFilterChanged;

            var toolbarStack = new StackPanel { Orientation = Orientation.Vertical };
            toolbarStack.Children.Add(_filterBar);
            toolbarStack.Children.Add(_ticketFilterBox);

            var topBar = new KitBarSurface(hairlineAtTop: false) { Child = toolbarStack };
            DockPanel.SetDock(topBar, Dock.Top);
            Children.Add(topBar);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No agent-chat messages match these filters.")
                {
                    Detail = "Select another project, enable Show expired, or clear filters."
                },
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.telemetry.agent-chat.empty");

            _feedElement = new AgentChatFeedElement(_host, _resolver, _coordinator)
            {
                Visibility = Visibility.Collapsed
            };

            var contentHost = new Grid();
            contentHost.Children.Add(_emptyState);
            contentHost.Children.Add(_feedElement);
            Children.Add(contentHost);

            _countdownTimer = new DispatcherTimer(DispatcherPriority.Background, Dispatcher)
            {
                Interval = TimeSpan.FromSeconds(15)
            };
            _countdownTimer.Tick += (_, _) => _feedElement.InvalidateVisual();

            Loaded += (_, _) => { if (!_disposed) _countdownTimer.Start(); };
            Unloaded += (_, _) => _countdownTimer.Stop();

            ApplySpacing();

            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncFromCoordinator();
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand("telemetry.chat.repo", "Project: (none)", _ => Task.CompletedTask)
                {
                    Glyph = "pq.workspace",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => string.IsNullOrWhiteSpace(_coordinator.SelectedChatRepoKey)
                        ? "Project: (none)"
                        : "Project: " + _coordinator.SelectedChatRepoKey,
                    Submenu = BuildRepoSubmenu,
                    Description = "Select which project's agent-chat stream to inspect."
                },
                new KitCommand("telemetry.chat.stream.all", "All", _ =>
                {
                    _coordinator.SetChatStreamFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Checked = () => !_coordinator.ChatFilter.Stream.HasValue,
                    Description = "Show both progress notes and shared findings."
                },
                new KitCommand("telemetry.chat.stream.progress", "Progress", _ =>
                {
                    _coordinator.SetChatStreamFilter(AgentChatStreamKind.Progress);
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    Checked = () => _coordinator.ChatFilter.Stream == AgentChatStreamKind.Progress,
                    Description = "Show progress notes only."
                },
                new KitCommand("telemetry.chat.stream.findings", "Findings", _ =>
                {
                    _coordinator.SetChatStreamFilter(AgentChatStreamKind.Finding);
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    Checked = () => _coordinator.ChatFilter.Stream == AgentChatStreamKind.Finding,
                    Description = "Show shared findings with TTL timers and evidence."
                },
                new KitCommand("telemetry.chat.agent", "Agent: All", _ => Task.CompletedTask)
                {
                    Glyph = "pq.workers",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    LiveCaption = () => string.IsNullOrWhiteSpace(_coordinator.ChatFilter.Agent)
                        ? "Agent: All"
                        : "Agent: " + _coordinator.ChatFilter.Agent,
                    Submenu = BuildAgentSubmenu,
                    Description = "Filter messages to one agent."
                },
                new KitCommand("telemetry.chat.kind", "Kind: All", _ => Task.CompletedTask)
                {
                    Glyph = "pq.inbox",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => string.IsNullOrWhiteSpace(_coordinator.ChatFilter.Kind)
                        ? "Kind: All"
                        : "Kind: " + _coordinator.ChatFilter.Kind,
                    Submenu = BuildKindSubmenu,
                    Description = "Filter messages by message kind."
                },
                new KitCommand("telemetry.chat.expired", "Show expired", _ =>
                {
                    _coordinator.SetChatIncludeExpired(!_coordinator.ChatFilter.IncludeExpired);
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    Checked = () => _coordinator.ChatFilter.IncludeExpired,
                    Description = "Include expired and scope-invalidated findings."
                },
                new KitCommand("telemetry.chat.clear", "Clear filters", _ =>
                {
                    _coordinator.ClearChatFilters();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.Bar,
                    Description = "Reset stream, ticket, agent, kind, and expired filters."
                }
            };
        }

        private KitCommand[] BuildRepoSubmenu()
        {
            IReadOnlyList<PortfolioRepoItem> repos = _coordinator.AvailableChatRepos;
            if (repos.Count == 0)
            {
                return new[]
                {
                    new KitCommand("telemetry.chat.repo.none", "(no repositories registered)", _ => Task.CompletedTask)
                    {
                        CanRun = _ => false
                    }
                };
            }

            var items = new KitCommand[repos.Count];
            for (int i = 0; i < repos.Count; i++)
            {
                string key = repos[i].Key;
                items[i] = new KitCommand("telemetry.chat.repo." + key, key, _ =>
                {
                    _coordinator.SelectChatRepo(key);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_coordinator.SelectedChatRepoKey, key, StringComparison.OrdinalIgnoreCase)
                };
            }
            return items;
        }

        private KitCommand[] BuildAgentSubmenu()
        {
            IReadOnlyList<string> agents = _coordinator.ChatSnapshot.AvailableAgents;
            var items = new List<KitCommand>(agents.Count + 1)
            {
                new KitCommand("telemetry.chat.agent.all", "All agents", _ =>
                {
                    _coordinator.SetChatAgentFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.IsNullOrWhiteSpace(_coordinator.ChatFilter.Agent)
                }
            };

            for (int i = 0; i < agents.Count; i++)
            {
                string agent = agents[i];
                items.Add(new KitCommand("telemetry.chat.agent." + agent, agent, _ =>
                {
                    _coordinator.SetChatAgentFilter(agent);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_coordinator.ChatFilter.Agent, agent, StringComparison.OrdinalIgnoreCase)
                });
            }

            return items.ToArray();
        }

        private KitCommand[] BuildKindSubmenu()
        {
            IReadOnlyList<string> kinds = _coordinator.ChatSnapshot.AvailableKinds;
            var items = new List<KitCommand>(kinds.Count + 1)
            {
                new KitCommand("telemetry.chat.kind.all", "All kinds", _ =>
                {
                    _coordinator.SetChatKindFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.IsNullOrWhiteSpace(_coordinator.ChatFilter.Kind)
                }
            };

            for (int i = 0; i < kinds.Count; i++)
            {
                string kind = kinds[i];
                items.Add(new KitCommand("telemetry.chat.kind." + kind, kind, _ =>
                {
                    _coordinator.SetChatKindFilter(kind);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_coordinator.ChatFilter.Kind, kind, StringComparison.OrdinalIgnoreCase)
                });
            }

            return items.ToArray();
        }

        private void OnTicketFilterChanged(object sender, TextChangedEventArgs e)
        {
            if (_syncingTicketBox)
            {
                return;
            }

            _coordinator.SetChatTicketFilter(_ticketFilterBox.Text);
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncFromCoordinator);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _trustBanner.InvalidateVisual();
                _feedElement.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            _ticketFilterBox.Margin = new Thickness(gap, 2.0, gap, gap);
        }

        private void SyncFromCoordinator()
        {
            AgentChatSnapshot snap = _coordinator.ChatSnapshot;
            bool hasMessages = snap.Messages.Count > 0;
            _emptyState.Visibility = hasMessages ? Visibility.Collapsed : Visibility.Visible;
            _feedElement.Visibility = hasMessages ? Visibility.Visible : Visibility.Collapsed;

            string filterTicket = _coordinator.ChatFilter.Ticket ?? string.Empty;
            if (!string.Equals(_ticketFilterBox.Text, filterTicket, StringComparison.Ordinal))
            {
                _syncingTicketBox = true;
                try
                {
                    _ticketFilterBox.Text = filterTicket;
                    _ticketFilterBox.CaretIndex = filterTicket.Length;
                }
                finally
                {
                    _syncingTicketBox = false;
                }
            }

            _trustBanner.InvalidateVisual();
            _feedElement.InvalidateVisual();
            _filterBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed)
            {
                return;
            }

            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _countdownTimer.Stop();
            _ticketFilterBox.TextChanged -= OnTicketFilterChanged;
            _coordinator.StateChanged -= OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
        }
    }

    internal sealed class AgentChatTrustBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public AgentChatTrustBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            ClipToBounds = true;
            Height = Math.Max(36.0, _resolver.BuildMetricsSnapshot().LineHeight * 1.9);
            AutomationProperties.SetName(this, "Agent chat trust notice");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.agent-chat.trust-banner");
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new AgentChatTrustAutomationPeer(this, _coordinator);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 12)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            AgentChatSnapshot snap = _coordinator.ChatSnapshot;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? surface = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? infoBrush = _resolver.ResolveBrush(this, "Info");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Pen? borderPen = _resolver.CreatePen(this, "Info", Math.Max(1.0, m.BorderThickness));

            dc.DrawRectangle(surface, borderPen, new Rect(0, 0, width, height));

            FormattedText pillFt = MakeText("[DESCRIPTIVE ONLY]", m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 150.0);
            double pillH = Math.Max(20.0, pillFt.Height + 4.0);
            double pillW = pillFt.Width + 12.0;
            double pillY = (height - pillH) / 2.0;

            dc.DrawRoundedRectangle(infoBrush, null, new Rect(m.Gutter, pillY, pillW, pillH), 3.0, 3.0);
            dc.DrawText(pillFt, new Point(m.Gutter + 6.0, pillY + (pillH - pillFt.Height) / 2.0));

            string notice = string.IsNullOrWhiteSpace(snap.TrustNotice)
                ? AgentChatSnapshot.DefaultTrustNotice
                : snap.TrustNotice;
            double tx = m.Gutter + pillW + m.Gap * 2;
            FormattedText noteFt = MakeText(notice, m.SmallTextSize, textPrimary, FontWeights.SemiBold, ppd, Math.Max(40.0, width - tx - m.Gutter));
            dc.DrawText(noteFt, new Point(tx, (height - noteFt.Height) / 2.0));
        }

        private FormattedText MakeText(string text, double size, Brush? brush, FontWeight weight, double ppd, double maxWidth)
        {
            return new FormattedText(
                text ?? string.Empty,
                _host.UiCulture,
                FlowDirection.LeftToRight,
                new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, weight, FontStretches.Normal),
                Math.Max(9.0, size),
                brush,
                ppd)
            {
                MaxTextWidth = maxWidth,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
        }
    }

    internal sealed class AgentChatTrustAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public AgentChatTrustAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Agent chat trust notice";
        protected override string GetAutomationIdCore() => "pq.telemetry.agent-chat.trust-banner";
        protected override string GetItemStatusCore() => _coordinator.ChatSnapshot.TrustNotice;
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Text;
    }

    internal sealed class AgentChatFeedElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private double _scrollOffset;
        private int _selectedIndex = -1;

        public AgentChatFeedElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Agent chat message feed");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.agent-chat.feed");

            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0.0, _scrollOffset + (e.Delta > 0 ? -48.0 : 48.0));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new AgentChatFeedAutomationPeer(this, _coordinator);
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _coordinator.ChatSnapshot.Messages.Count;
            if (count == 0)
            {
                return;
            }

            if (e.Key == Key.Down) { _selectedIndex = Math.Min(count - 1, Math.Max(0, _selectedIndex + 1)); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Up) { _selectedIndex = Math.Max(0, _selectedIndex - 1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Home) { _selectedIndex = 0; InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.End) { _selectedIndex = count - 1; InvalidateVisual(); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 20)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            IReadOnlyList<AgentChatMessage> messages = _coordinator.ChatSnapshot.Messages;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            DateTimeOffset nowUtc = DateTimeOffset.UtcNow;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? infoBrush = _resolver.ResolveBrush(this, "Info");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Brush? dangerBrush = _resolver.ResolveBrush(this, "Danger");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double gap = Math.Max(6.0, m.Gap);
            double cardH = Math.Max(70.0, m.LineHeight * 3.6);
            double totalH = gap + messages.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0.0, Math.Max(0.0, totalH - height));

            double cardW = Math.Max(80.0, width - gap * 2);
            double y = gap - _scrollOffset;

            for (int i = 0; i < messages.Count; i++)
            {
                if (y + cardH >= 0 && y <= height)
                {
                    AgentChatMessage msg = messages[i];
                    bool selected = i == _selectedIndex;
                    var rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? focusPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    double x = gap + m.Gutter;
                    double py = y + m.Gap;

                    // Stream badge
                    bool isFinding = msg.Stream == AgentChatStreamKind.Finding;
                    string streamText = isFinding ? "[FINDING]" : "[PROGRESS]";
                    Brush? streamBg = isFinding ? okBrush : infoBrush;
                    x += DrawPill(dc, x, py, streamText, streamBg, accentInk, m.SmallTextSize, ppd) + m.Gap;

                    // Kind & ticket badges
                    if (!string.IsNullOrWhiteSpace(msg.Kind))
                    {
                        x += DrawPill(dc, x, py, msg.Kind, infoBrush, accentInk, m.SmallTextSize, ppd) + m.Gap;
                    }
                    if (!string.IsNullOrWhiteSpace(msg.Ticket))
                    {
                        x += DrawPill(dc, x, py, msg.Ticket, warnBrush, accentInk, m.SmallTextSize, ppd) + m.Gap;
                    }

                    // Live TTL countdown / staleness pill for findings
                    if (isFinding)
                    {
                        (string valText, Brush? valBg) = FormatLiveValidityPill(msg, nowUtc, okBrush, warnBrush, dangerBrush);
                        x += DrawPill(dc, x, py, valText, valBg, accentInk, m.SmallTextSize, ppd) + m.Gap;
                    }

                    string agentLabel = string.IsNullOrWhiteSpace(msg.AgentName) ? msg.AgentId : msg.AgentName;
                    string timeLabel = msg.TimestampUtc.ToLocalTime().ToString("MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
                    double rightAvail = Math.Max(40.0, (gap + cardW - m.Gutter) - x);
                    FormattedText headFt = MakeText($"{agentLabel} ({msg.AgentRole})  |  {timeLabel}", m.SmallTextSize, textMuted, FontWeights.Normal, ppd, rightAvail);
                    dc.DrawText(headFt, new Point(x, py + 2.0));

                    // Note / Topic body
                    string body = !string.IsNullOrWhiteSpace(msg.FindingTopic)
                        ? $"{msg.FindingTopic}: {msg.Note}"
                        : msg.Note;
                    double bodyW = Math.Max(40.0, cardW - m.Gutter * 2);
                    FormattedText bodyFt = MakeText(body, m.TextSize, textPrimary, FontWeights.Normal, ppd, bodyW);
                    dc.DrawText(bodyFt, new Point(gap + m.Gutter, py + Math.Max(22.0, headFt.Height + 6.0)));

                    // Evidence / validity reason footer
                    string footer = msg.Evidence != null && msg.Evidence.HasEvidence
                        ? "Evidence: " + msg.Evidence.FormattedSummary
                        : (!string.IsNullOrWhiteSpace(msg.ValidityReason) ? msg.ValidityReason : string.Empty);
                    if (!string.IsNullOrWhiteSpace(footer))
                    {
                        Brush? footBrush = (msg.Evidence != null && msg.Evidence.ExitCode.HasValue && msg.Evidence.ExitCode.Value != 0)
                            ? dangerBrush
                            : textMuted;
                        FormattedText footFt = MakeText(footer, m.SmallTextSize, footBrush, FontWeights.Normal, ppd, bodyW);
                        dc.DrawText(footFt, new Point(gap + m.Gutter, y + cardH - footFt.Height - 4.0));
                    }
                }

                y += cardH + gap;
            }
        }

        private (string Label, Brush? Bg) FormatLiveValidityPill(
            AgentChatMessage msg,
            DateTimeOffset nowUtc,
            Brush? okBrush,
            Brush? warnBrush,
            Brush? dangerBrush)
        {
            if (msg.ValidityState == AgentChatValidityState.ScopeChanged)
            {
                return ("[SCOPE CHANGED]", warnBrush);
            }
            if (msg.ValidityState == AgentChatValidityState.ScopeMissing)
            {
                return ("[SCOPE MISSING]", dangerBrush);
            }
            if (msg.ValidityState == AgentChatValidityState.Expired)
            {
                return ("[EXPIRED]", dangerBrush);
            }

            if (msg.ExpiresAtUtc.HasValue)
            {
                TimeSpan rem = msg.ExpiresAtUtc.Value - nowUtc;
                if (rem <= TimeSpan.Zero)
                {
                    return ("[EXPIRED]", dangerBrush);
                }

                string label = rem.TotalMinutes < 1.0
                    ? "<1m"
                    : rem.TotalMinutes < 60.0
                        ? string.Concat(((int)Math.Floor(rem.TotalMinutes)).ToString(CultureInfo.InvariantCulture), "m")
                        : string.Format(CultureInfo.InvariantCulture, "{0}h{1:00}m", (int)Math.Floor(rem.TotalMinutes) / 60, (int)Math.Floor(rem.TotalMinutes) % 60);
                return ($"[ACTIVE {label}]", okBrush);
            }

            return ("[ACTIVE]", okBrush);
        }

        private double DrawPill(DrawingContext dc, double x, double y, string text, Brush? bg, Brush? fg, double size, double ppd)
        {
            FormattedText ft = MakeText(text, size, fg, FontWeights.SemiBold, ppd, 170.0);
            double h = Math.Max(19.0, ft.Height + 3.0);
            double w = ft.Width + 10.0;
            dc.DrawRoundedRectangle(bg, null, new Rect(x, y, w, h), 3.0, 3.0);
            dc.DrawText(ft, new Point(x + 5.0, y + (h - ft.Height) / 2.0));
            return w;
        }

        private FormattedText MakeText(string text, double size, Brush? brush, FontWeight weight, double ppd, double maxWidth)
        {
            return new FormattedText(
                text ?? string.Empty,
                _host.UiCulture,
                FlowDirection.LeftToRight,
                new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, weight, FontStretches.Normal),
                Math.Max(9.0, size),
                brush,
                ppd)
            {
                MaxTextWidth = maxWidth,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
        }
    }

    internal sealed class AgentChatFeedAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public AgentChatFeedAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Agent chat message feed";
        protected override string GetAutomationIdCore() => "pq.telemetry.agent-chat.feed";
        protected override string GetItemStatusCore() => $"{_coordinator.ChatSnapshot.Messages.Count} message(s), {_coordinator.ChatSnapshot.ActiveFindingCount} active finding(s).";
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.List;
    }
}
