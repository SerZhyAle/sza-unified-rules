using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Collapsible, ANSI-stripped command log console UI host built purely from
    /// <see cref="Sza.UiKit"/> declarative models and a themed <see cref="DrawingContext"/> canvas.
    /// </summary>
    public sealed class CommandLogConsoleHost : IDisposable
    {
        public const int EmbeddedTailCount = 12;

        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CommandLogConsoleController _controller;
        private readonly Action? _onPopOutRequested;
        private readonly List<CommandLogCanvasElement> _canvases = new List<CommandLogCanvasElement>(2);
        private Action? _toggleWindowSearch;
        private bool _disposed;

        public CommandLogConsoleHost(
            PqKitHost host,
            CommandLogConsoleController controller,
            Action? onPopOutRequested = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _onPopOutRequested = onPopOutRequested;
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller.LogChanged += OnLogChanged;
        }

        public CommandLogConsoleController Controller => _controller;

        public SettingGroup BuildCollapsibleGroup()
        {
            var headerCommands = new List<KitCommand>
            {
                new KitCommand("console.toggle", "Toggle", ctx =>
                {
                    _controller.ToggleCollapsed();
                    _host.SetConsoleCollapsed(_controller.IsCollapsed, persist: true);
                    return ctx.Session.RefreshAsync();
                })
                {
                    Glyph = "action.console",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsCollapsed ? "Expand console" : "Collapse console",
                    Description = "Expand or collapse the command log console."
                },
                new KitCommand("console.copy", "Copy", _ =>
                {
                    string text = _controller.FormatCopyText();
                    if (!string.IsNullOrEmpty(text))
                    {
                        Clipboard.SetText(text);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar,
                    Description = "Copy all ANSI-stripped command log lines to the clipboard."
                },
                new KitCommand("console.clear", "Clear", ctx =>
                {
                    _controller.Clear();
                    return ctx.Session.RefreshAsync();
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.Bar,
                    Description = "Clear the command log console."
                }
            };

            if (_onPopOutRequested != null)
            {
                headerCommands.Add(new KitCommand("console.popout", "Open window", _ =>
                {
                    _onPopOutRequested();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.tearoff",
                    Place = CommandPlace.More,
                    Description = "Open the full command log console in its own window."
                });
            }

            return new SettingGroup("command-log-console", "Command log")
            {
                Collapsible = true,
                InitiallyOpen = !_controller.IsCollapsed,
                OpenWhen = () => !_controller.IsCollapsed,
                DynamicCaption = () => _controller.HeaderCaption,
                HeaderCommands = headerCommands.ToArray(),
                DynamicRows = BuildTailRows
            };
        }

        public CustomPage BuildConsolePage()
        {
            return new CustomPage
            {
                Create = _ =>
                {
                    FrameworkElement element = CreateConsoleElement(out Action toggleSearch);
                    _toggleWindowSearch = toggleSearch;
                    return element;
                },
                Commands = new[]
                {
                    new KitCommand("console.page.toggle", "Toggle", _ =>
                    {
                        _controller.ToggleCollapsed();
                        _host.SetConsoleCollapsed(_controller.IsCollapsed, persist: true);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.console",
                        Place = CommandPlace.Bar,
                        LiveCaption = () => _controller.IsCollapsed ? "Expand" : "Collapse"
                    },
                    new KitCommand("console.page.find", "Find", _ =>
                    {
                        _toggleWindowSearch?.Invoke();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "nav.search",
                        Place = CommandPlace.Bar,
                        Shortcut = "Ctrl+F"
                    },
                    new KitCommand("console.page.copy", "Copy", _ =>
                    {
                        string text = _controller.FormatCopyText();
                        if (!string.IsNullOrEmpty(text))
                        {
                            Clipboard.SetText(text);
                        }
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.copy",
                        Place = CommandPlace.Bar
                    },
                    new KitCommand("console.page.clear", "Clear", _ =>
                    {
                        _controller.Clear();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.clear",
                        Place = CommandPlace.Bar
                    }
                }
            };
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                "pqshell-console",
                () => "PQShell - Command Log",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection("diagnostics", "Diagnostics")
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode("command-log", "Command log", "action.console")
                                {
                                    IdentityInk = "pq.shell",
                                    Purpose = "ANSI-stripped command and steering log output.",
                                    HelpId = "module.command-log",
                                    Content = BuildConsolePage
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = 920,
                DefaultHeight = 460,
                MinWidth = 540,
                MinHeight = 240,
                PlacementKey = "console",
                ContextKey = "pqshell-console",
                HelpSurface = "module.command-log",
                Searchable = false,
                FirstPage = "command-log",
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Neutral,
                    Text = _controller.HeaderCaption
                }
            };
        }

        /// <summary>
        /// Creates one command log canvas with its own filter box. Several can be shown at once; each
        /// redraws on new log lines for as long as it is loaded.
        /// </summary>
        internal FrameworkElement CreateConsoleElement(out Action openSearch)
        {
            var searchBox = new KitTextBox
            {
                Placeholder = "Filter command log.. (Ctrl+F)",
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(searchBox, "Filter command log");
            AutomationProperties.SetAutomationId(searchBox, "pq.console.search");

            void ShowSearchBox()
            {
                searchBox.Visibility = Visibility.Visible;
                searchBox.Focus();
                searchBox.SelectAll();
            }

            openSearch = ShowSearchBox;
            var adapter = new CommandLogSurfaceAdapter(_controller, _resolver);
            var canvas = new CommandLogCanvasElement(_host, _resolver, adapter, _controller, ShowSearchBox);
            canvas.Loaded += (_, _) =>
            {
                lock (_canvases)
                {
                    if (!_canvases.Contains(canvas))
                    {
                        _canvases.Add(canvas);
                    }
                }
                canvas.InvalidateVisual();
            };
            canvas.Unloaded += (_, _) =>
            {
                lock (_canvases)
                {
                    _canvases.Remove(canvas);
                }
            };

            searchBox.TextChanged += (_, _) =>
            {
                _controller.Search(searchBox.Text);
                canvas.InvalidateVisual();
            };
            searchBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Escape)
                {
                    searchBox.Visibility = Visibility.Collapsed;
                    canvas.Focus();
                    e.Handled = true;
                }
            };

            var root = new DockPanel { LastChildFill = true };
            AutomationProperties.SetName(root, "Command log console");
            AutomationProperties.SetAutomationId(root, "pq.console.shell");

            var metrics = _host.Metrics();
            searchBox.Margin = new Thickness(metrics.Gap, metrics.Gap / 2.0, metrics.Gap, metrics.Gap / 2.0);
            DockPanel.SetDock(searchBox, Dock.Top);
            root.Children.Add(searchBox);
            root.Children.Add(canvas);
            return root;
        }

        private SettingBase[] BuildTailRows()
        {
            IReadOnlyList<CommandLogEntry> tail = _controller.GetTailEntries(EmbeddedTailCount);
            if (tail.Count == 0)
            {
                return new SettingBase[]
                {
                    new InfoSetting("console.empty", "Status")
                    {
                        Value = () => "No command output recorded yet.",
                        Tone = () => Tone.Neutral
                    }
                };
            }

            var rows = new SettingBase[tail.Count];
            for (int i = 0; i < tail.Count; i++)
            {
                CommandLogEntry entry = tail[tail.Count - 1 - i];
                rows[i] = new InfoSetting($"console.row.{i}", entry.Badge)
                {
                    Value = () => entry.FormattedLine,
                    Monospace = true,
                    IsData = true,
                    LtrValue = true,
                    Tone = () => MapLogTone(entry.Tone)
                };
            }
            return rows;
        }

        private static Tone MapLogTone(CommandLogTone tone)
        {
            return tone switch
            {
                CommandLogTone.Command => Tone.Info,
                CommandLogTone.Success => Tone.Ok,
                CommandLogTone.Warning => Tone.Warning,
                CommandLogTone.Error => Tone.Danger,
                _ => Tone.Neutral
            };
        }

        private void OnLogChanged(object? sender, EventArgs e)
        {
            CommandLogCanvasElement[] live;
            lock (_canvases)
            {
                live = _canvases.ToArray();
            }
            foreach (CommandLogCanvasElement canvas in live)
            {
                canvas.Dispatcher.BeginInvoke(new Action(canvas.InvalidateVisual));
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _controller.LogChanged -= OnLogChanged;
            _resolver.Dispose();
        }

        private sealed class CommandLogSurfaceAdapter : IRichSurfaceHost
        {
            private readonly CommandLogConsoleController _console;
            private RichSurfaceThemeTokenMap _tokens;
            private RichSurfaceMetricsSnapshot _metrics;

            public CommandLogSurfaceAdapter(CommandLogConsoleController console, RichSurfacePaletteResolver resolver)
            {
                _console = console;
                _tokens = resolver.BuildTokenMap();
                _metrics = resolver.BuildMetricsSnapshot();
                Accessibility = new RichSurfaceAccessibility
                {
                    AccessibleName = "Command log console",
                    AutomationId = "pq.console.surface",
                    HelpTopicKey = "module.command-log",
                    KeyboardHint = "Use Ctrl+F to filter, Mouse Wheel or Page Up/Down to scroll."
                };
            }

            public string SurfaceId => "command-log";
            public RichSurfaceKind Kind => RichSurfaceKind.Terminal;
            public RichSurfaceAccessibility Accessibility { get; }
            public RichSurfaceThemeTokenMap ThemeTokens => _tokens;
            public RichSurfaceMetricsSnapshot Metrics => _metrics;
            public bool SupportsSearch => true;

            public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _tokens = tokens;
            public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _metrics = metrics;
            public string GetAccessibleSummary() => _console.HeaderCaption;
        }

        private sealed class CommandLogCanvasElement : RichSurfaceElementBase
        {
            private readonly CommandLogConsoleController _console;
            private readonly Action _openSearch;
            private int _scrollFromEnd;

            public CommandLogCanvasElement(
                PqKitHost host,
                RichSurfacePaletteResolver resolver,
                IRichSurfaceHost adapter,
                CommandLogConsoleController console,
                Action openSearch)
                : base(host, resolver, adapter)
            {
                _console = console;
                _openSearch = openSearch;

                MouseWheel += (_, e) =>
                {
                    _scrollFromEnd = Math.Max(0, _scrollFromEnd + (e.Delta > 0 ? 3 : -3));
                    InvalidateVisual();
                    e.Handled = true;
                };
                MouseDown += (_, _) => Focus();
                KeyDown += (_, e) =>
                {
                    if ((Keyboard.Modifiers & ModifierKeys.Control) != 0 && e.Key == Key.F)
                    {
                        _openSearch();
                        e.Handled = true;
                    }
                    else if (e.Key == Key.End)
                    {
                        _scrollFromEnd = 0;
                        InvalidateVisual();
                        e.Handled = true;
                    }
                };
            }

            protected override void OnRender(DrawingContext dc)
            {
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 2 || height <= 2)
                {
                    return;
                }

                RichSurfaceMetricsSnapshot m = Surface.Metrics;
                Brush? bg = Resolver.ResolveBrush(this, "SurfaceSunken");
                Brush? muted = Resolver.ResolveBrush(this, "TextMuted");
                Brush? markBack = Resolver.ResolveBrush(this, "MarkBack");
                dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

                IReadOnlyList<CommandLogEntry> entries = _console.Entries;
                if (entries.Count == 0)
                {
                    dc.DrawText(
                        CreateText("Command log is empty. Steering and worker actions appear here..", m.MonospaceTextSize, muted, monospace: true),
                        new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                double lineH = Math.Max(12.0, m.LineHeight);
                int visibleCapacity = Math.Max(1, (int)Math.Floor((height - m.Gap * 2) / lineH));
                int maxScroll = Math.Max(0, entries.Count - visibleCapacity);
                if (_scrollFromEnd > maxScroll)
                {
                    _scrollFromEnd = maxScroll;
                }
                int start = Math.Max(0, entries.Count - visibleCapacity - _scrollFromEnd);
                string query = _console.SearchQuery;

                double y = m.Gap;
                for (int i = start; i < entries.Count && y < height; i++)
                {
                    CommandLogEntry entry = entries[i];
                    if (!string.IsNullOrWhiteSpace(query)
                        && entry.FormattedLine.IndexOf(query, StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        dc.DrawRectangle(markBack, null, new Rect(m.Gutter - 2, y, Math.Max(10, width - m.Gutter * 2 + 4), lineH));
                    }

                    string role = entry.Tone switch
                    {
                        CommandLogTone.Command => "InfoInk",
                        CommandLogTone.Success => "SuccessInk",
                        CommandLogTone.Warning => "WarningInk",
                        CommandLogTone.Error => "DangerInk",
                        _ => "TextPrimary"
                    };
                    Brush? fg = Resolver.ResolveBrush(this, role);
                    dc.DrawText(
                        CreateText(entry.FormattedLine, m.MonospaceTextSize, fg, monospace: true),
                        new Point(m.Gutter, y));
                    y += lineH;
                }

                DrawFocusRing(dc, new Rect(0, 0, width, height));
            }
        }
    }
}
