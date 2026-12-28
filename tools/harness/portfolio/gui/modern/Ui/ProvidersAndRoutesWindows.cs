#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Tables;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modern <c>Sza.UiKit</c> window for ordering and enabling AI model providers, inspecting
    /// missing-CLI install commands, and releasing usage limit holds.
    /// </summary>
    public sealed class ProvidersWindow
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly Action? _openRoutes;
        private readonly Action? _openLimits;
        private readonly SemaphoreSlim _saveGate = new SemaphoreSlim(1, 1);
        private DateTime _loadedAtUtc;
        private readonly ProvidersController _controller = new ProvidersController();
        private readonly PqDataTableHost<ProviderOrderItem> _table;
        private bool _loaded;
        private string _statusMessage = string.Empty;
        private Tone _statusTone = Tone.Neutral;

        public ProvidersWindow(
            PqKitHost host,
            IPortfolioDataService dataService,
            Action? openRoutes = null,
            Action? openLimits = null)
        {
            _openLimits = openLimits;
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _openRoutes = openRoutes;

            _table = PqDataTableHost.Create(
                _host,
                OperationalDialogIds.Providers,
                "model-providers",
                "Model providers order",
                BuildColumns(),
                p => p.Id);
        }

        public event EventHandler<string>? ProvidersSaved;

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                OperationalDialogIds.Providers,
                () => "Model Providers",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.Providers,
                    "Model Providers",
                    "action.providers")
                {
                    Purpose = "Choose which providers may spend tokens and set the order in which they take tickets.",
                    HelpId = OperationalDialogIds.HelpProviders,
                    Content = BuildPageContent
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 720,
                DefaultHeight = 520,
                MinWidth = 560,
                MinHeight = 440,
                PlacementKey = OperationalDialogIds.Providers,
                ContextKey = OperationalDialogIds.Providers,
                HelpSurface = OperationalDialogIds.HelpProviders,
                Searchable = true,
                FirstPage = OperationalDialogIds.Providers,
                StatusLine = () => new StatusLine
                {
                    Tone = _statusTone,
                    Text = string.IsNullOrEmpty(_statusMessage)
                        ? "The first enabled provider works until its limit is spent or a ticket exceeds its grade. Changes are saved at once."
                        : _statusMessage
                }
            };
        }

        public ListPage BuildPageContent()
        {
            ListSpec<ProviderOrderItem> listSpec = _table.BuildListSpec(
                LoadProvidersAsync,
                commands: BuildCommands(),
                emptyText: "No providers reported",
                emptyDetail: "Click Refresh to query pq agents -Json.",
                multiSelect: false,
                filterText: p => $"{p.Label} {p.Id} {ProvidersController.FormatStatus(p).Label}",
                rowTone: p => ParseTone(ProvidersController.FormatStatus(p).ToneName),
                details: BuildDetailsGroups);

            return new ListPage
            {
                List = listSpec,
                ToolsInHeader = false
            };
        }

        private IReadOnlyList<PqTableColumn<ProviderOrderItem>> BuildColumns()
        {
            return new[]
            {
                new PqTableColumn<ProviderOrderItem>(
                    new PqTableColumnMeta { Id = "position", Header = "Order", MinWidth = 55, MaxWidth = 90, DefaultWidth = 64, Priority = 1, Sortable = false },
                    p => p.Enabled && p.Position > 0 ? p.Position.ToString(CultureInfo.InvariantCulture) : "-")
                {
                    Align = ColumnAlign.End
                },
                new PqTableColumn<ProviderOrderItem>(
                    new PqTableColumnMeta { Id = "enabled", Header = "Enabled", MinWidth = 65, MaxWidth = 100, DefaultWidth = 74, Priority = 1, Sortable = false },
                    p => p.Enabled ? "[ON] Yes" : "[OFF] No"),
                new PqTableColumn<ProviderOrderItem>(
                    new PqTableColumnMeta { Id = "label", Header = "Provider", Required = true, MinWidth = 120, MaxWidth = 300, DefaultWidth = 190, Priority = 1, Sortable = false },
                    p => p.Label),
                new PqTableColumn<ProviderOrderItem>(
                    new PqTableColumnMeta { Id = "status", Header = "Status", MinWidth = 130, MaxWidth = 360, DefaultWidth = 240, Priority = 2, Sortable = false },
                    p => ProvidersController.FormatStatus(p).DisplayText)
                {
                    Tone = p => ParseTone(ProvidersController.FormatStatus(p).ToneName)
                }
            };
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand("providers.toggle", "Enable / Disable", async ctx =>
                {
                    int idx = FindSelectedIndex(ctx);
                    if (idx < 0) return;
                    bool enable = !_controller.Items[idx].Enabled;
                    if (!_controller.TryToggleEnabled(idx, enable, out string? msg))
                    {
                        SetStatus(msg ?? "Cannot change this provider.", Tone.Warning);
                        ctx.Session.Notify(_statusMessage, Tone.Warning);
                        return;
                    }
                    if (!_controller.TryBuildApplyOrderArgs(out _, out string? error))
                    {
                        _controller.TryToggleEnabled(idx, !enable, out _);
                        SetStatus(error ?? "Keep at least one provider on.", Tone.Warning);
                        ctx.Session.Notify(_statusMessage, Tone.Warning);
                        return;
                    }
                    await SaveOrderAsync(ctx).ConfigureAwait(true);
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                },
                BuildMoveCommand("providers.top", "Move to top", "action.up", idx => -idx),
                BuildMoveCommand("providers.up", "Move up", "action.up", _ => -1),
                BuildMoveCommand("providers.down", "Move down", "action.down", _ => 1),
                new KitCommand("providers.clear-limit", "Clear limit", async ctx =>
                {
                    ProviderOrderItem? item = ctx.SelectedRows?.OfType<ProviderOrderItem>().FirstOrDefault();
                    if (item == null) return;
                    PortfolioCliResult res = await _dataService.RunPqCommandAsync(ProvidersController.BuildReleaseHoldArgs(item.Id)).ConfigureAwait(true);
                    if (res.Success)
                    {
                        string msg = $"Cleared usage limit hold for {item.Label}.";
                        SetStatus(msg, Tone.Ok);
                        ProvidersSaved?.Invoke(this, msg);
                        _loaded = false;
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    }
                    else
                    {
                        SetStatus(res.Message, Tone.Danger);
                        ctx.Session.Notify(res.Message, Tone.Danger);
                    }
                })
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                },
                new KitCommand("providers.copy-install", "Copy install", ctx =>
                {
                    ProviderOrderItem? item = ctx.SelectedRows?.OfType<ProviderOrderItem>().FirstOrDefault();
                    if (item == null || item.CliFound) return Task.CompletedTask;
                    string hint = ProvidersController.ExtractInstallHint(item.CliNote);
                    if (!string.IsNullOrEmpty(hint))
                    {
                        try
                        {
                            Clipboard.SetText(hint);
                            SetStatus("Copied install command to clipboard.", Tone.Ok);
                            ctx.Session.Notify(_statusMessage, Tone.Ok);
                        }
                        catch (Exception ex)
                        {
                            SetStatus($"Could not copy to clipboard: {ex.Message}", Tone.Danger);
                        }
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    CanRun = ctx =>
                    {
                        ProviderOrderItem? item = ctx.SelectedRows?.OfType<ProviderOrderItem>().FirstOrDefault();
                        return item != null && !item.CliFound && !string.IsNullOrWhiteSpace(item.CliNote);
                    }
                },
                new KitCommand("providers.routes", "Grade routes..", _ =>
                {
                    _openRoutes?.Invoke();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.routes",
                    Place = CommandPlace.Bar,
                    Description = "Edit 0-100 grade routes, raters, and weekly reserve."
                },
                new KitCommand("providers.limits", "Limits..", _ =>
                {
                    _openLimits?.Invoke();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.limits",
                    Place = CommandPlace.Bar,
                    Description = "Subscriptions and usage limits of every provider.",
                    CanRun = _ => _openLimits != null
                },
                new KitCommand("providers.refresh", "Refresh", async ctx =>
                {
                    _loaded = false;
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.More,
                    Shortcut = "F5"
                }
            };
        }

        private KitCommand BuildMoveCommand(string id, string caption, string glyph, Func<int, int> delta)
        {
            return new KitCommand(id, caption, async ctx =>
            {
                int idx = FindSelectedIndex(ctx);
                if (idx < 0 || _controller.MoveItem(idx, delta(idx)) == idx) return;
                await SaveOrderAsync(ctx).ConfigureAwait(true);
            })
            {
                Glyph = glyph,
                Place = CommandPlace.Bar,
                NeedsSelection = true,
                SingleSelection = true
            };
        }

        /// <summary>Writes the order shown on screen at once; a running worker uses it from its next ticket.</summary>
        private async Task SaveOrderAsync(CommandContext ctx)
        {
            await ctx.Session.RefreshAsync().ConfigureAwait(true);
            await _saveGate.WaitAsync().ConfigureAwait(true);
            try
            {
                if (!_controller.TryBuildApplyOrderArgs(out string[] args, out string? error))
                {
                    SetStatus(error ?? "Keep at least one provider on.", Tone.Warning);
                    ctx.Session.Notify(_statusMessage, Tone.Warning);
                    return;
                }
                PortfolioCliResult res = await _dataService.RunPqCommandAsync(args).ConfigureAwait(true);
                if (res.Success)
                {
                    _loadedAtUtc = DateTime.UtcNow;
                    string msg = $"Saved. Order: {args[2].Replace(",", " > ")}";
                    SetStatus(msg, Tone.Ok);
                    ProvidersSaved?.Invoke(this, msg);
                    ctx.Session.Notify(msg, Tone.Ok);
                }
                else
                {
                    // Show what is really stored, not the change that failed.
                    _loaded = false;
                    SetStatus(res.Message, Tone.Danger);
                    ctx.Session.Notify(res.Message, Tone.Danger);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                }
            }
            finally
            {
                _saveGate.Release();
            }
        }

        private async Task<IReadOnlyList<ProviderOrderItem>> LoadProvidersAsync(CancellationToken ct)
        {
            // Limit holds change on their own, so an old reading is taken again.
            if (!_loaded || DateTime.UtcNow - _loadedAtUtc > TimeSpan.FromSeconds(30))
            {
                PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "agents", "-Json" }, ct).ConfigureAwait(false);
                if (!res.Success)
                {
                    if ((res.Message ?? string.Empty).IndexOf("script not found", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        IReadOnlyList<PortfolioProviderItem> localProviders = await _dataService.GetProvidersAsync(ct).ConfigureAwait(false);
                        int pos = 0;
                        var fallbackPayload = localProviders.Select(p => new
                        {
                            id = p.Agent,
                            label = string.IsNullOrWhiteSpace(p.ProviderLabel) ? p.Agent : p.ProviderLabel,
                            cliFound = false,
                            cliNote = "Live CLI status unavailable (pq.ps1 not found on this host).",
                            position = ++pos,
                            held = p.Held,
                            holdKind = p.HoldKind ?? string.Empty,
                            holdUntil = p.HoldUntil?.ToString("O") ?? string.Empty
                        }).ToArray();
                        _controller.LoadFromAgentsJson(JsonSerializer.Serialize(fallbackPayload));
                        _loaded = true;
                        SetStatus("Showing local registry providers (pq.ps1 not found on this host).", Tone.Warning);
                        return _controller.Items.ToArray();
                    }
                    SetStatus(res.Message ?? "Could not read providers.", Tone.Danger);
                    throw new InvalidOperationException(string.IsNullOrWhiteSpace(res.Message) ? "Could not read providers." : res.Message);
                }
                _controller.LoadFromAgentsJson(res.Output);
                _loadedAtUtc = DateTime.UtcNow;
                _loaded = true;
            }
            return _controller.Items.ToArray();
        }

        private SettingGroup[] BuildDetailsGroups(ProviderOrderItem item)
        {
            string hintText = !item.CliFound && !string.IsNullOrWhiteSpace(item.CliNote)
                ? ProvidersController.ExtractInstallHint(item.CliNote)
                : $"{item.Label} is installed and ready.";

            return new[]
            {
                new SettingGroup("providers.details", item.Label)
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new InfoSetting("providers.details.status", "Status")
                        {
                            Value = () => ProvidersController.FormatStatus(item).DisplayText,
                            Tone = () => ParseTone(ProvidersController.FormatStatus(item).ToneName)
                        },
                        new InfoSetting("providers.details.install", item.CliFound ? "CLI" : "Install command")
                        {
                            Value = () => hintText,
                            Monospace = !item.CliFound,
                            IsData = true
                        }
                    }
                }
            };
        }

        private int FindSelectedIndex(CommandContext ctx)
        {
            ProviderOrderItem? selected = ctx.SelectedRows?.OfType<ProviderOrderItem>().FirstOrDefault();
            if (selected == null) return -1;
            for (int i = 0; i < _controller.Items.Count; i++)
            {
                if (string.Equals(_controller.Items[i].Id, selected.Id, StringComparison.Ordinal))
                {
                    return i;
                }
            }
            return -1;
        }

        private void SetStatus(string message, Tone tone)
        {
            _statusMessage = message;
            _statusTone = tone;
        }

        private static Tone ParseTone(string toneName)
        {
            return toneName switch
            {
                "Ok" => Tone.Ok,
                "Info" => Tone.Info,
                "Warning" => Tone.Warning,
                "Danger" => Tone.Danger,
                _ => Tone.Neutral
            };
        }
    }

    /// <summary>
    /// Modern <c>Sza.UiKit</c> window for editing 0-100 grade routes, raters, escalation, and
    /// weekly Claude reserve settings (always writes <c>"gradeScale": 100</c> via <c>pq agents -Apply</c>).
    /// </summary>
    public sealed class ProviderRoutesWindow
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly PqDataTableHost<ProviderRouteRow> _routesTable;
        private readonly PqDataTableHost<RaterRow> _ratersTable;
        private ProviderRoutesDocument _doc = new ProviderRoutesDocument();
        private WeeklyReserveReading _weekly = new WeeklyReserveReading();
        private bool _loaded;
        private string _statusMessage = string.Empty;
        private Tone _statusTone = Tone.Neutral;

        public ProviderRoutesWindow(PqKitHost host, IPortfolioDataService dataService)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));

            _routesTable = PqDataTableHost.Create(
                _host,
                OperationalDialogIds.ProviderRoutes,
                "grade-routes",
                "Grade routes (0-100)",
                new[]
                {
                    new PqTableColumn<ProviderRouteRow>(
                        new PqTableColumnMeta { Id = "agent", Header = "Agent", Required = true, MinWidth = 90, DefaultWidth = 135, Priority = 1, Sortable = false },
                        r => r.Agent),
                    new PqTableColumn<ProviderRouteRow>(
                        new PqTableColumnMeta { Id = "max", Header = "Max grade", MinWidth = 75, DefaultWidth = 95, Priority = 1, Sortable = false },
                        r => r.MaxGrade)
                    { Align = ColumnAlign.End },
                    new PqTableColumn<ProviderRouteRow>(
                        new PqTableColumnMeta { Id = "model", Header = "Model (empty = default)", MinWidth = 130, DefaultWidth = 220, Priority = 2, Sortable = false },
                        r => r.Model),
                    new PqTableColumn<ProviderRouteRow>(
                        new PqTableColumnMeta { Id = "effort", Header = "Effort", MinWidth = 70, DefaultWidth = 95, Priority = 3, Sortable = false },
                        r => r.Effort),
                    new PqTableColumn<ProviderRouteRow>(
                        new PqTableColumnMeta { Id = "parallel", Header = "Parallel", MinWidth = 70, DefaultWidth = 90, Priority = 3, Sortable = false },
                        r => r.Parallel)
                },
                r => r.Id);

            _ratersTable = PqDataTableHost.Create(
                _host,
                OperationalDialogIds.ProviderRoutes,
                "grade-raters",
                "Ticket raters",
                new[]
                {
                    new PqTableColumn<RaterRow>(
                        new PqTableColumnMeta { Id = "name", Header = "Name", Required = true, MinWidth = 90, DefaultWidth = 130, Priority = 1, Sortable = false },
                        r => r.Name),
                    new PqTableColumn<RaterRow>(
                        new PqTableColumnMeta { Id = "command", Header = "Command", MinWidth = 90, DefaultWidth = 130, Priority = 2, Sortable = false },
                        r => r.Command),
                    new PqTableColumn<RaterRow>(
                        new PqTableColumnMeta { Id = "model", Header = "Model", MinWidth = 120, DefaultWidth = 230, Priority = 2, Sortable = false },
                        r => r.Model),
                    new PqTableColumn<RaterRow>(
                        new PqTableColumnMeta { Id = "timeout", Header = "Timeout, s", MinWidth = 80, DefaultWidth = 100, Priority = 3, Sortable = false },
                        r => r.TimeoutSeconds)
                    { Align = ColumnAlign.End }
                },
                r => r.Id);
        }

        public event EventHandler<string>? RoutesSaved;

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                OperationalDialogIds.ProviderRoutes,
                () => "Grade Routes",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.ProviderRoutes,
                    "Grade Routes",
                    "action.routes")
                {
                    Purpose = "Configure 0-100 ticket grade routes, raters, escalation, and Claude weekly reserve.",
                    HelpId = OperationalDialogIds.HelpRoutes,
                    Content = BuildSettingsPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 820,
                DefaultHeight = 700,
                MinWidth = 640,
                MinHeight = 540,
                PlacementKey = OperationalDialogIds.ProviderRoutes,
                ContextKey = OperationalDialogIds.ProviderRoutes,
                HelpSurface = OperationalDialogIds.HelpRoutes,
                Searchable = true,
                FirstPage = OperationalDialogIds.ProviderRoutes,
                StatusLine = () => new StatusLine
                {
                    Tone = _statusTone,
                    Text = string.IsNullOrEmpty(_statusMessage)
                        ? "Grades use the 0-100 scale (saved with gradeScale: 100)."
                        : _statusMessage
                }
            };
        }

        private SettingsPage BuildSettingsPage()
        {
            ListSpec<ProviderRouteRow> routeList = _routesTable.BuildListSpec(
                async ct =>
                {
                    await EnsureLoadedAsync(ct).ConfigureAwait(false);
                    return _doc.Routes.ToArray();
                },
                commands: BuildRouteCommands(),
                emptyText: "No route rows",
                emptyDetail: "An agent with no rows accepts every grade (0-100).");

            ListSpec<RaterRow> raterList = _ratersTable.BuildListSpec(
                async ct =>
                {
                    await EnsureLoadedAsync(ct).ConfigureAwait(false);
                    return _doc.Raters.ToArray();
                },
                commands: BuildRaterCommands(),
                emptyText: "No raters configured",
                emptyDetail: "Without raters, ungraded tickets are not auto-rated.");

            var page = new SettingsPage
            {
                ShowRowCounts = false,
                Groups = new[]
                {
                    new SettingGroup("routes.group", "Routes (0-100 grade scale)")
                    {
                        InitiallyOpen = true,
                        Collapsible = true,
                        Description = "A ticket's grade (0-100) goes to the first row of an agent whose Max grade is at or above it. The last Max grade is its ceiling.",
                        Rows = new SettingBase[]
                        {
                            new ListSetting("routes.list", "Grade routes")
                            {
                                List = routeList,
                                MaxRows = 8,
                                SearchOnlyCaption = true
                            }
                        }
                    },
                    new SettingGroup("raters.group", "Raters")
                    {
                        InitiallyOpen = true,
                        Collapsible = true,
                        Description = "Before a pass, an ungraded ticket is graded once by the first rater that answers.",
                        Rows = new SettingBase[]
                        {
                            new ListSetting("raters.list", "Raters")
                            {
                                List = raterList,
                                MaxRows = 6,
                                SearchOnlyCaption = true
                            }
                        }
                    },
                    new SettingGroup("routes.options", "Escalation & weekly reserve")
                    {
                        InitiallyOpen = true,
                        Collapsible = true,
                        Rows = new SettingBase[]
                        {
                            new NumberSetting("routes.escalate", "Escalate by (0 = off)")
                            {
                                Description = "A failed pass raises the ticket's grade by this much.",
                                Minimum = 0,
                                Maximum = 100,
                                Increment = 5,
                                Read = () => _doc.EscalateBy,
                                Write = v => _doc.EscalateBy = v,
                                DefaultValue = () => 20
                            },
                            new NumberSetting("routes.reserve", "Keep for me, % of weekly Claude limit")
                            {
                                Description = "0 = off. Robots stop on the Claude subscription when weekly usage reaches 100 minus this reserve.",
                                Minimum = 0,
                                Maximum = 95,
                                Increment = 5,
                                EnabledWhen = () => _doc.HasClaude,
                                Read = () => _doc.ClaudeReservePercent,
                                Write = v => _doc.ClaudeReservePercent = v,
                                DefaultValue = () => 0
                            },
                            new BoolSetting("routes.no-opus", "No opus for robots on the subscription")
                            {
                                Description = "Hard tickets go to other configured providers.",
                                EnabledWhen = () => _doc.HasClaude,
                                Read = () => _doc.ClaudeNoOpus,
                                Write = v => _doc.ClaudeNoOpus = v,
                                DefaultValue = () => false
                            },
                            new InfoSetting("routes.weekly", "This week (Claude)")
                            {
                                Value = () => _weekly.SummaryText,
                                Tone = () => ParseTone(_weekly.ToneName)
                            }
                        }
                    }
                }
            };

            page.Commands = new[]
            {
                new KitCommand("routes.refresh", "Refresh", async ctx =>
                {
                    _loaded = false;
                    await EnsureLoadedAsync(ctx.Session.Cancel).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Shortcut = "F5"
                },
                new KitCommand("routes.apply", "Apply", async ctx =>
                {
                    await ApplySettingsAsync(ctx.Session).ConfigureAwait(true);
                })
                {
                    Glyph = "status.ok",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    Description = "Validate and save grade routes with gradeScale: 100."
                }
            };
            return page;
        }

        private KitCommand[] BuildRouteCommands()
        {
            return new[]
            {
                new KitCommand("routes.add", "Add route..", async ctx =>
                {
                    await EditRouteAsync(ctx.Session, existing: null).ConfigureAwait(true);
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar
                },
                new KitCommand("routes.edit", "Edit..", async ctx =>
                {
                    ProviderRouteRow? row = ctx.SelectedRows?.OfType<ProviderRouteRow>().FirstOrDefault();
                    if (row != null)
                    {
                        await EditRouteAsync(ctx.Session, row).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                },
                new KitCommand("routes.remove", "Remove", async ctx =>
                {
                    ProviderRouteRow? row = ctx.SelectedRows?.OfType<ProviderRouteRow>().FirstOrDefault();
                    if (row != null)
                    {
                        _doc.Routes.RemoveAll(r => string.Equals(r.Id, row.Id, StringComparison.Ordinal));
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.delete",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                }
            };
        }

        private KitCommand[] BuildRaterCommands()
        {
            return new[]
            {
                new KitCommand("raters.add", "Add rater..", async ctx =>
                {
                    await EditRaterAsync(ctx.Session, existing: null).ConfigureAwait(true);
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar
                },
                new KitCommand("raters.edit", "Edit..", async ctx =>
                {
                    RaterRow? row = ctx.SelectedRows?.OfType<RaterRow>().FirstOrDefault();
                    if (row != null)
                    {
                        await EditRaterAsync(ctx.Session, row).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                },
                new KitCommand("raters.remove", "Remove", async ctx =>
                {
                    RaterRow? row = ctx.SelectedRows?.OfType<RaterRow>().FirstOrDefault();
                    if (row != null)
                    {
                        _doc.Raters.RemoveAll(r => string.Equals(r.Id, row.Id, StringComparison.Ordinal));
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.delete",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true
                }
            };
        }

        private async Task EditRouteAsync(IPageSession session, ProviderRouteRow? existing)
        {
            string agentVal = existing?.Agent ?? (_doc.Agents.FirstOrDefault() ?? "claude");
            int maxVal = int.TryParse(existing?.MaxGrade, NumberStyles.Integer, CultureInfo.InvariantCulture, out int m) ? Math.Clamp(m, 0, 100) : 50;
            string modelVal = existing?.Model ?? string.Empty;
            string effortVal = existing?.Effort ?? string.Empty;
            string parallelVal = existing?.Parallel ?? string.Empty;

            var groups = new[]
            {
                new SettingGroup("route.edit", existing == null ? "New route row" : "Edit route row")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new ChoiceSetting("route.agent", "Agent")
                        {
                            Style = ChoiceStyle.DropDown,
                            Choices = () => _doc.Agents.Select(a => new ChoiceItem(a, a)).ToArray(),
                            Read = () => agentVal,
                            Write = v => agentVal = v
                        },
                        new NumberSetting("route.max", "Max grade (0-100)")
                        {
                            Minimum = 0,
                            Maximum = 100,
                            Increment = 5,
                            Read = () => maxVal,
                            Write = v => maxVal = v
                        },
                        new TextSetting("route.model", "Model (optional)")
                        {
                            Placeholder = "Leave empty for the agent's default model",
                            Read = () => modelVal,
                            Write = v => modelVal = v
                        },
                        new TextSetting("route.effort", "Effort (optional)")
                        {
                            Read = () => effortVal,
                            Write = v => effortVal = v
                        },
                        new ChoiceSetting("route.parallel", "Parallel")
                        {
                            Style = ChoiceStyle.DropDown,
                            Choices = () => new[]
                            {
                                new ChoiceItem(string.Empty, "Off"),
                                new ChoiceItem(ProviderRoutesController.ParallelDisplayOn, ProviderRoutesController.ParallelDisplayOn)
                            },
                            Read = () => parallelVal,
                            Write = v => parallelVal = v
                        }
                    }
                }
            };

            var dialog = new EditorDialog(
                "pq.dialog.route-row",
                existing == null ? "Add Grade Route" : "Edit Grade Route",
                groups,
                (draft, _) =>
                {
                    string finalAgent = draft.Get<string>("route.agent") ?? agentVal;
                    int finalMax = draft.IsChanged("route.max") ? draft.Get<int>("route.max") : maxVal;
                    string finalParallel = draft.Get<string>("route.parallel") ?? parallelVal;
                    if (!string.IsNullOrEmpty(finalParallel) && !string.Equals(finalAgent, "claude", StringComparison.Ordinal))
                    {
                        return Task.FromResult(DraftResult.Refused("Parallel mode is available for claude only.", "route.parallel"));
                    }

                    ProviderRouteRow target = existing ?? new ProviderRouteRow();
                    target.Agent = finalAgent;
                    target.MaxGrade = Math.Clamp(finalMax, 0, 100).ToString(CultureInfo.InvariantCulture);
                    target.Model = (draft.Get<string>("route.model") ?? modelVal).Trim();
                    target.Effort = (draft.Get<string>("route.effort") ?? effortVal).Trim();
                    target.Parallel = finalParallel;
                    if (existing == null)
                    {
                        _doc.Routes.Add(target);
                    }
                    return Task.FromResult(DraftResult.Applied);
                })
            {
                SaveCaption = existing == null ? "Add" : "Save",
                Width = DialogWidth.Medium,
                Resizable = true,
                HelpSurface = OperationalDialogIds.HelpRoutes
            };

            DialogOutcome outcome = await session.ShowAsync(dialog).ConfigureAwait(true);
            if (outcome.IsAffirmative)
            {
                await session.RefreshAsync().ConfigureAwait(true);
            }
        }

        private async Task EditRaterAsync(IPageSession session, RaterRow? existing)
        {
            string nameVal = existing?.Name ?? string.Empty;
            string cmdVal = existing?.Command ?? string.Empty;
            string modelVal = existing?.Model ?? string.Empty;
            string timeoutVal = existing?.TimeoutSeconds ?? string.Empty;

            var groups = new[]
            {
                new SettingGroup("rater.edit", existing == null ? "New rater" : "Edit rater")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new TextSetting("rater.name", "Name")
                        {
                            Placeholder = "lowercase letters, digits, hyphens",
                            Read = () => nameVal,
                            Write = v => nameVal = v
                        },
                        new TextSetting("rater.command", "Command")
                        {
                            Read = () => cmdVal,
                            Write = v => cmdVal = v
                        },
                        new TextSetting("rater.model", "Model")
                        {
                            Read = () => modelVal,
                            Write = v => modelVal = v
                        },
                        new TextSetting("rater.timeout", "Timeout, s (10-600, optional)")
                        {
                            Read = () => timeoutVal,
                            Write = v => timeoutVal = v
                        }
                    }
                }
            };

            var dialog = new EditorDialog(
                "pq.dialog.rater-row",
                existing == null ? "Add Rater" : "Edit Rater",
                groups,
                (draft, _) =>
                {
                    string n = (draft.Get<string>("rater.name") ?? nameVal).Trim();
                    string c = (draft.Get<string>("rater.command") ?? cmdVal).Trim();
                    string mod = (draft.Get<string>("rater.model") ?? modelVal).Trim();
                    string t = (draft.Get<string>("rater.timeout") ?? timeoutVal).Trim();
                    if (string.IsNullOrEmpty(n)) return Task.FromResult(DraftResult.Refused("Enter a name.", "rater.name"));
                    if (string.IsNullOrEmpty(c)) return Task.FromResult(DraftResult.Refused("Enter a command.", "rater.command"));
                    if (string.IsNullOrEmpty(mod)) return Task.FromResult(DraftResult.Refused("Enter a model name.", "rater.model"));

                    RaterRow target = existing ?? new RaterRow();
                    target.Name = n;
                    target.Command = c;
                    target.Model = mod;
                    target.TimeoutSeconds = t;
                    if (existing == null)
                    {
                        _doc.Raters.Add(target);
                    }
                    return Task.FromResult(DraftResult.Applied);
                })
            {
                SaveCaption = existing == null ? "Add" : "Save",
                Width = DialogWidth.Medium,
                Resizable = true,
                HelpSurface = OperationalDialogIds.HelpRoutes
            };

            DialogOutcome outcome = await session.ShowAsync(dialog).ConfigureAwait(true);
            if (outcome.IsAffirmative)
            {
                await session.RefreshAsync().ConfigureAwait(true);
            }
        }

        private async Task EnsureLoadedAsync(CancellationToken ct)
        {
            if (_loaded) return;
            PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "agents", "-Settings", "-Json" }, ct).ConfigureAwait(false);
            if (!res.Success)
            {
                _statusMessage = res.Message;
                _statusTone = Tone.Danger;
                return;
            }
            _doc = ProviderRoutesController.ParseSettingsJson(res.Output);
            _loaded = true;

            if (_doc.HasClaude)
            {
                PortfolioCliResult wRes = await _dataService.RunPqCommandAsync(new[] { "reserve", "-Json" }, ct).ConfigureAwait(false);
                if (wRes.Success && !string.IsNullOrWhiteSpace(wRes.Output))
                {
                    try
                    {
                        _weekly = ProviderRoutesController.ParseWeeklyReserveJson(wRes.Output);
                    }
                    catch
                    {
                        _weekly = new WeeklyReserveReading();
                    }
                }
            }
        }

        private async Task ApplySettingsAsync(IPageSession session)
        {
            string validationError = ProviderRoutesController.Validate(_doc);
            if (!string.IsNullOrEmpty(validationError))
            {
                _statusMessage = validationError;
                _statusTone = Tone.Danger;
                session.Notify(validationError, Tone.Danger);
                return;
            }

            string tempFile = Path.Combine(Path.GetTempPath(), $"pq-agent-settings-{Guid.NewGuid():N}.json");
            try
            {
                string json = ProviderRoutesController.BuildSettingsJson(_doc);
                File.WriteAllText(tempFile, json, new System.Text.UTF8Encoding(false));
                PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "agents", "-Apply", tempFile }).ConfigureAwait(true);
                if (res.Success)
                {
                    string msg = "Grade routes, raters and escalate by written. A running worker uses them from its next ticket.";
                    _statusMessage = msg;
                    _statusTone = Tone.Ok;
                    RoutesSaved?.Invoke(this, msg);
                    session.Notify(msg, Tone.Ok);
                }
                else
                {
                    _statusMessage = res.Message;
                    _statusTone = Tone.Danger;
                    session.Notify(res.Message, Tone.Danger);
                }
            }
            finally
            {
                try
                {
                    if (File.Exists(tempFile)) File.Delete(tempFile);
                }
                catch
                {
                    // Best-effort cleanup of temp JSON payload.
                }
            }
        }

        private static Tone ParseTone(string toneName)
        {
            return toneName switch
            {
                "Ok" => Tone.Ok,
                "Info" => Tone.Info,
                "Warning" => Tone.Warning,
                "Danger" => Tone.Danger,
                _ => Tone.Neutral
            };
        }
    }
}
