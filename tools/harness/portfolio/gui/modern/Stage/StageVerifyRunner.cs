#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Tables;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Stage
{
    /// <summary>
    /// Live WPF verification runner invoked only with <c>--stage-verify</c>. Exercises DPI scaling,
    /// Light/Dark theming, visual-tree layout integrity (clipped labels, overlapping buttons, broken
    /// scrollbars), F1 context help in main and secondary windows, and column state persistence
    /// across a real process restart.
    /// </summary>
    public static class StageVerifyRunner
    {
        private static readonly string[] CoreParityModules =
        {
            PqSurfaceIds.Dashboard,
            PqSurfaceIds.ProjectWorkspace,
            PqSurfaceIds.InboxQuiz,
            PqSurfaceIds.Releases,
            PqSurfaceIds.WorkerObservatory,
            PqSurfaceIds.Telemetry,
            PqSurfaceIds.Appearance
        };

        private static readonly string[] ExtendedModulesAt100 =
        {
            PqSurfaceIds.TerminalDeck,
            PqSurfaceIds.HealthHub,
            PqSurfaceIds.CodeChanges
        };

        private static readonly string[] ShotModules =
        {
            PqSurfaceIds.Dashboard,
            PqSurfaceIds.ProjectWorkspace,
            PqSurfaceIds.InboxQuiz,
            PqSurfaceIds.Releases,
            PqSurfaceIds.WorkerObservatory,
            PqSurfaceIds.Telemetry
        };

        private static readonly JsonSerializerOptions JsonOptions = new JsonSerializerOptions
        {
            WriteIndented = true
        };

        public static bool ShouldRun(string[]? args)
        {
            return args != null && args.Any(a => string.Equals(a, "--stage-verify", StringComparison.OrdinalIgnoreCase));
        }

        public static int Run(string[] args)
        {
            if (!TryParseArgs(args, out string outDir, out int phase, out int scaleTag, out string parseError))
            {
                Console.Error.WriteLine("stage-verify: " + parseError);
                return 2;
            }

            Directory.CreateDirectory(outDir);
            string shotsDir = Path.Combine(outDir, "shots");
            Directory.CreateDirectory(shotsDir);

            var report = new StageVerifyReport
            {
                Phase = phase,
                ScaleTag = scaleTag,
                StartedAtUtc = DateTimeOffset.UtcNow.ToString("O"),
                PortfolioRoot = ModernUiStateStore.ResolvePortfolioRoot()
            };

            var seenFirstChance = new HashSet<string>(StringComparer.Ordinal);
            EventHandler<System.Runtime.ExceptionServices.FirstChanceExceptionEventArgs> firstChanceHandler = (_, e) =>
            {
                if (report.FirstChanceDiagnostics.Count >= 25)
                {
                    return;
                }
                string src = e.Exception.Source ?? string.Empty;
                string stack = e.Exception.StackTrace ?? string.Empty;
                if (src.IndexOf("Sza.UiKit", StringComparison.OrdinalIgnoreCase) < 0
                    && src.IndexOf("PQShell", StringComparison.OrdinalIgnoreCase) < 0
                    && stack.IndexOf("Sza.UiKit", StringComparison.OrdinalIgnoreCase) < 0
                    && stack.IndexOf("PQShell", StringComparison.OrdinalIgnoreCase) < 0
                    && !(e.Exception is InvalidCastException)
                    && !(e.Exception is NullReferenceException)
                    && !(e.Exception is ArgumentException))
                {
                    return;
                }
                string where = $"{e.Exception.TargetSite?.DeclaringType?.Name}.{e.Exception.TargetSite?.Name}";
                string topStack = string.Join(" <- ", new System.Diagnostics.StackTrace(1, false)
                    .GetFrames()
                    .Take(10)
                    .Select(f => $"{f.GetMethod()?.DeclaringType?.Name}.{f.GetMethod()?.Name}"));
                string entry = $"{e.Exception.GetType().Name} [{src}]: {e.Exception.Message} @ {where} | {topStack}";
                lock (seenFirstChance)
                {
                    if (seenFirstChance.Add(entry) && report.FirstChanceDiagnostics.Count < 25)
                    {
                        report.FirstChanceDiagnostics.Add(entry);
                    }
                }
            };
            AppDomain.CurrentDomain.FirstChanceException += firstChanceHandler;

            try
            {
                if (System.Threading.SynchronizationContext.Current == null)
                {
                    System.Threading.SynchronizationContext.SetSynchronizationContext(
                        new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
                }

                using PqKitHost host = new PqKitHost();
                IPortfolioDataService dataService = new FilePortfolioDataService();
                PqModuleRegistry registry = PqModuleRegistry.CreateDefault(host, dataService);
                using ModernShellWindow shell = new ModernShellWindow(host, dataService, registry);

                PqDataTableHost.LoadFailed += (tableId, ex) =>
                {
                    lock (seenFirstChance)
                    {
                        string entry = $"TableLoad[{tableId}]: {ex.GetType().Name}: {ex.Message}";
                        if (seenFirstChance.Add(entry) && report.FirstChanceDiagnostics.Count < 25)
                        {
                            report.FirstChanceDiagnostics.Add(entry);
                        }
                    }
                };

                KitWindow mainWindow = shell.OpenMainWindow(IntPtr.Zero);
                Application? app = Application.Current;
                if (app != null)
                {
                    app.DispatcherUnhandledException += (_, e) =>
                    {
                        report.UnhandledExceptions.Add($"{e.Exception.GetType().Name}: {e.Exception.Message}");
                        e.Handled = true;
                    };
                }

                PumpDispatcher(400);
                mainWindow.UpdateLayout();

                DpiScale dpi = VisualTreeHelper.GetDpi(mainWindow);
                report.ActualDpiScaleX = Math.Round(dpi.DpiScaleX * 100.0, 2);
                report.ActualDpiScaleY = Math.Round(dpi.DpiScaleY * 100.0, 2);
                report.PixelsPerDip = dpi.PixelsPerDip;

                if (Math.Abs(report.ActualDpiScaleX - scaleTag) > 5.0)
                {
                    report.Failures.Add($"DPI mismatch: expected ~{scaleTag}%, actual {report.ActualDpiScaleX}%.");
                }

                if (phase == 1)
                {
                    RunPhase1(shell, host, mainWindow, registry, scaleTag, shotsDir, report);
                }
                else if (phase == 2)
                {
                    RunPhase2(shell, host, mainWindow, registry, scaleTag, shotsDir, report);
                }
                else
                {
                    report.Failures.Add($"Unsupported phase: {phase}");
                }

                try
                {
                    shell.HelpWindow.CloseWindow();
                    shell.Dialogs.CloseAll();
                    mainWindow.Close();
                }
                catch
                {
                    // Ignore close errors during teardown.
                }
                KitApp.CloseAll();
            }
            catch (Exception ex)
            {
                report.UnhandledExceptions.Add($"{ex.GetType().Name}: {ex.Message}");
                report.Failures.Add($"Fatal runner exception: {ex.GetType().Name}: {ex.Message}");
            }
            finally
            {
                AppDomain.CurrentDomain.FirstChanceException -= firstChanceHandler;
                report.FinishedAtUtc = DateTimeOffset.UtcNow.ToString("O");
                report.Passed = report.Failures.Count == 0 && report.UnhandledExceptions.Count == 0;
                string reportPath = Path.Combine(outDir, $"verify-phase{phase}-s{scaleTag}.json");
                File.WriteAllText(reportPath, JsonSerializer.Serialize(report, JsonOptions));
            }

            Console.WriteLine(
                $"stage-verify phase={phase} scale={scaleTag} dpi={report.ActualDpiScaleX}% passed={report.Passed} checks={report.Checks.Count} layoutIssues={report.LayoutIssues.Count} failures={report.Failures.Count} unhandled={report.UnhandledExceptions.Count}");
            return report.Passed ? 0 : 1;
        }

        private static void RunPhase1(
            ModernShellWindow shell,
            PqKitHost host,
            KitWindow mainWindow,
            PqModuleRegistry registry,
            int scaleTag,
            string shotsDir,
            StageVerifyReport report)
        {
            string[] themes = { ModernUiStateStore.ThemeLight, ModernUiStateStore.ThemeDark };
            string[] modulesToVisit = scaleTag == 100
                ? CoreParityModules.Concat(ExtendedModulesAt100).ToArray()
                : CoreParityModules;

            foreach (string theme in themes)
            {
                host.SetThemeMode(theme, persist: true);
                PumpDispatcher(350);
                mainWindow.UpdateLayout();

                foreach (string moduleId in modulesToVisit)
                {
                    string checkName = $"{theme}/module:{moduleId}";
                    try
                    {
                        shell.NavigateToModule(moduleId);
                        PumpDispatcher(350);
                        mainWindow.UpdateLayout();

                        AuditResult audit = AuditWindowVisualTree(mainWindow, checkName);
                        RecordAudit(report, audit);

                        if (ShotModules.Contains(moduleId, StringComparer.Ordinal))
                        {
                            string shotPath = Path.Combine(shotsDir, $"s{scaleTag}_{theme.ToLowerInvariant()}_{moduleId}.png");
                            CaptureWindowPng(mainWindow, shotPath);
                            report.Screenshots.Add(Path.GetFileName(shotPath));
                        }

                        report.Checks.Add(new StageCheckEntry
                        {
                            Name = checkName,
                            Passed = audit.Issues.Count == 0,
                            Detail = audit.Issues.Count == 0 ? "ok" : $"{audit.Issues.Count} layout issue(s)"
                        });
                    }
                    catch (Exception ex)
                    {
                        FailCheck(report, checkName, $"{ex.GetType().Name}: {ex.Message}");
                    }
                }

                // Main-window F1 context help check.
                VerifyF1Help(
                    shell,
                    mainWindow,
                    navigateFirst: () => shell.NavigateToModule(PqSurfaceIds.ProjectWorkspace),
                    expectedTopicId: "module.project-workspace",
                    checkName: $"{theme}/f1:main-projects",
                    shotFileName: $"s{scaleTag}_{theme.ToLowerInvariant()}_help_main.png",
                    shotsDir: shotsDir,
                    report: report);

                // Secondary windows parity, layout audit, and F1 context help.
                var dialogs = new (string Id, Func<KitWindow> Open, bool ShotAndF1, string ExpectedTopic)[]
                {
                    ("provider-limits", () => shell.Dialogs.OpenProviderLimits(), true, OperationalDialogIds.HelpLimits),
                    ("providers", () => shell.Dialogs.OpenProviders(), false, OperationalDialogIds.HelpProviders),
                    ("provider-routes", () => shell.Dialogs.OpenProviderRoutes(), false, OperationalDialogIds.HelpRoutes),
                    ("new-spec", () => shell.Dialogs.OpenNewSpec(), false, OperationalDialogIds.HelpNewSpec),
                    ("register", () => shell.Dialogs.OpenRegisterProject(), false, OperationalDialogIds.HelpRegister),
                    ("doctor", () => shell.Dialogs.OpenDoctor(), true, OperationalDialogIds.HelpDoctor),
                    ("daily-report", () => shell.Dialogs.OpenReport(ReportViewKind.DailyReport), false, OperationalDialogIds.HelpDailyReport),
                    ("about", () => shell.Dialogs.OpenAbout(), true, OperationalDialogIds.HelpAbout)
                };

                foreach (var dlg in dialogs)
                {
                    string checkName = $"{theme}/dialog:{dlg.Id}";
                    KitWindow? win = null;
                    try
                    {
                        win = dlg.Open();
                        PumpDispatcher(350);
                        win.UpdateLayout();

                        if (win.ActualWidth <= 0 || win.ActualHeight <= 0)
                        {
                            FailCheck(report, checkName, $"Invalid bounds: {win.ActualWidth}x{win.ActualHeight}");
                        }
                        else
                        {
                            AuditResult audit = AuditWindowVisualTree(win, checkName);
                            RecordAudit(report, audit);
                            report.Checks.Add(new StageCheckEntry
                            {
                                Name = checkName,
                                Passed = audit.Issues.Count == 0,
                                Detail = $"{Math.Round(win.ActualWidth)}x{Math.Round(win.ActualHeight)} issues={audit.Issues.Count}"
                            });
                        }

                        if (dlg.ShotAndF1 && win != null)
                        {
                            string shotPath = Path.Combine(shotsDir, $"s{scaleTag}_{theme.ToLowerInvariant()}_dlg_{dlg.Id}.png");
                            CaptureWindowPng(win, shotPath);
                            report.Screenshots.Add(Path.GetFileName(shotPath));

                            VerifyF1Help(
                                shell,
                                win,
                                navigateFirst: null,
                                expectedTopicId: dlg.ExpectedTopic,
                                checkName: $"{theme}/f1:dlg-{dlg.Id}",
                                shotFileName: null,
                                shotsDir: shotsDir,
                                report: report);
                        }
                    }
                    catch (Exception ex)
                    {
                        FailCheck(report, checkName, $"{ex.GetType().Name}: {ex.Message}");
                    }
                    finally
                    {
                        try
                        {
                            shell.HelpWindow.CloseWindow();
                            win?.Close();
                            PumpDispatcher(150);
                        }
                        catch
                        {
                            // Ignore teardown errors.
                        }
                    }
                }
            }

            // Persist modified Projects table state for Phase 2 restart verification.
            shell.NavigateToModule(PqSurfaceIds.ProjectWorkspace);
            PumpDispatcher(300);

            if (registry.Find(PqSurfaceIds.ProjectWorkspace) is not ProjectsPanelModule projectsModule
                || projectsModule.TabTableState == null)
            {
                FailCheck(report, "phase1/column-persist-setup", "ProjectsPanelModule.TabTableState is unavailable.");
                return;
            }

            PqTableStateController tableState = projectsModule.TabTableState;
            tableState.SetColumnWidth("key", 210, persist: true);
            tableState.ReorderColumn("state", 1, persist: true);
            tableState.SetColumnVisibility("queued", false, persist: true);
            tableState.SetColumnVisibility("role", true, persist: true);

            PumpDispatcher(200);
            ModernUiStateData diskState = ModernUiStateStore.Load();
            string listKey = $"{ModernShellWindow.MainWindowId}|{PqDashboardTableIds.Projects}";
            bool ok = diskState.ListStates.TryGetValue(listKey, out ListStateRecord? rec)
                && rec != null
                && rec.Widths.TryGetValue("key", out double w) && Math.Abs(w - 210.0) < 0.5
                && rec.Order != null && rec.Order.Length > 1 && string.Equals(rec.Order[1], "state", StringComparison.Ordinal)
                && rec.Visible != null && !rec.Visible.Contains("queued", StringComparer.Ordinal)
                && rec.Visible.Contains("role", StringComparer.Ordinal);

            if (ok)
            {
                report.Checks.Add(new StageCheckEntry
                {
                    Name = "phase1/column-persist-setup",
                    Passed = true,
                    Detail = "width(key)=210, order[1]=state, queued=hidden, role=visible written to modern-ui-state.json"
                });
            }
            else
            {
                FailCheck(report, "phase1/column-persist-setup", "modern-ui-state.json did not reflect persisted column mutations.");
            }
        }

        private static void RunPhase2(
            ModernShellWindow shell,
            PqKitHost host,
            KitWindow mainWindow,
            PqModuleRegistry registry,
            int scaleTag,
            string shotsDir,
            StageVerifyReport report)
        {
            shell.NavigateToModule(PqSurfaceIds.ProjectWorkspace);
            PumpDispatcher(400);
            mainWindow.UpdateLayout();

            if (registry.Find(PqSurfaceIds.ProjectWorkspace) is not ProjectsPanelModule projectsModule
                || projectsModule.TabTableState == null)
            {
                FailCheck(report, "phase2/column-persist-restart", "ProjectsPanelModule.TabTableState is unavailable after restart.");
                return;
            }

            PqTableStateController state = projectsModule.TabTableState;
            double keyWidth = state.GetColumnWidth("key");
            string orderAt1 = state.ColumnOrder.Count > 1 ? state.ColumnOrder[1] : string.Empty;
            bool queuedVisible = state.IsColumnVisible("queued");
            bool roleVisible = state.IsColumnVisible("role");

            var hostListState = host.LoadListState(ModernShellWindow.MainWindowId, PqDashboardTableIds.Projects);
            bool hostWidthOk = hostListState.Widths != null
                && hostListState.Widths.TryGetValue("key", out double hw)
                && Math.Abs(hw - 210.0) < 0.5;
            bool hostOrderOk = hostListState.Order != null
                && hostListState.Order.Length > 1
                && string.Equals(hostListState.Order[1], "state", StringComparison.Ordinal);
            bool hostVisOk = hostListState.Visible != null
                && !hostListState.Visible.Contains("queued", StringComparer.Ordinal)
                && hostListState.Visible.Contains("role", StringComparer.Ordinal);

            string detail = $"keyWidth={keyWidth}, order[1]={orderAt1}, queuedVisible={queuedVisible}, roleVisible={roleVisible}, hostMatch={hostWidthOk && hostOrderOk && hostVisOk}";
            bool passed = Math.Abs(keyWidth - 210.0) < 0.5
                && string.Equals(orderAt1, "state", StringComparison.Ordinal)
                && !queuedVisible
                && roleVisible
                && hostWidthOk && hostOrderOk && hostVisOk;

            if (passed)
            {
                report.Checks.Add(new StageCheckEntry
                {
                    Name = "phase2/column-persist-restart",
                    Passed = true,
                    Detail = detail
                });
            }
            else
            {
                FailCheck(report, "phase2/column-persist-restart", detail);
            }

            string shotPath = Path.Combine(shotsDir, $"s{scaleTag}_phase2_projects_restarted.png");
            CaptureWindowPng(mainWindow, shotPath);
            report.Screenshots.Add(Path.GetFileName(shotPath));
        }

        private static void VerifyF1Help(
            ModernShellWindow shell,
            KitWindow targetWindow,
            Action? navigateFirst,
            string expectedTopicId,
            string checkName,
            string? shotFileName,
            string shotsDir,
            StageVerifyReport report)
        {
            try
            {
                navigateFirst?.Invoke();
                PumpDispatcher(250);
                targetWindow.Activate();
                PumpDispatcher(150);

                bool openedByKey = false;
                bool handledByKey = false;
                UIElement target = Keyboard.FocusedElement as UIElement ?? targetWindow;
                PresentationSource? source = PresentationSource.FromVisual(targetWindow);
                if (source != null)
                {
                    var keyArgs = new KeyEventArgs(Keyboard.PrimaryDevice, source, Environment.TickCount, Key.F1)
                    {
                        RoutedEvent = Keyboard.KeyDownEvent
                    };
                    target.RaiseEvent(keyArgs);
                    handledByKey = keyArgs.Handled;
                    if (!handledByKey && !ReferenceEquals(target, targetWindow))
                    {
                        var winArgs = new KeyEventArgs(Keyboard.PrimaryDevice, source, Environment.TickCount, Key.F1)
                        {
                            RoutedEvent = Keyboard.KeyDownEvent
                        };
                        targetWindow.RaiseEvent(winArgs);
                        handledByKey = winArgs.Handled;
                    }
                    PumpDispatcher(300);
                    openedByKey = shell.HelpWindow.Window != null && shell.HelpWindow.Window.IsVisible;
                }
                else
                {
                    FailCheck(report, checkName, "PresentationSource is null; cannot dispatch F1.");
                    return;
                }

                KitWindow? helpWin = shell.HelpWindow.Window;
                if (!openedByKey || helpWin == null || !helpWin.IsVisible)
                {
                    string fallbackProbe = $"Handled={handledByKey}, LastOpenError={shell.HelpWindow.LastOpenError ?? "<none>"}";
                    if (shell.Host.HelpOpener != null)
                    {
                        shell.Host.OpenHelp(expectedTopicId, string.Empty);
                        PumpDispatcher(250);
                        bool directOk = shell.HelpWindow.Window != null && shell.HelpWindow.Window.IsVisible;
                        fallbackProbe += $", DirectOpenHelp={directOk}, DirectTopic={shell.HelpWindow.CurrentTopicId}, DirectErr={shell.HelpWindow.LastOpenError ?? "<none>"}, HelpExists={shell.Host.HelpExists(expectedTopicId, string.Empty)}";
                    }
                    FailCheck(report, checkName, $"Help window did not open on F1 ({fallbackProbe}; expected topic '{expectedTopicId}').");
                    return;
                }

                string actualTopic = shell.HelpWindow.CurrentTopicId;
                helpWin.UpdateLayout();
                AuditResult audit = AuditWindowVisualTree(helpWin, checkName);
                RecordAudit(report, audit);

                if (!string.IsNullOrEmpty(shotFileName))
                {
                    string shotPath = Path.Combine(shotsDir, shotFileName);
                    CaptureWindowPng(helpWin, shotPath);
                    report.Screenshots.Add(Path.GetFileName(shotPath));
                }

                bool topicOk = string.Equals(actualTopic, expectedTopicId, StringComparison.OrdinalIgnoreCase);
                if (topicOk && audit.Issues.Count == 0)
                {
                    report.Checks.Add(new StageCheckEntry
                    {
                        Name = checkName,
                        Passed = true,
                        Detail = $"topic={actualTopic}"
                    });
                }
                else
                {
                    FailCheck(report, checkName, $"topic expected='{expectedTopicId}' actual='{actualTopic}', layoutIssues={audit.Issues.Count}");
                }
            }
            catch (Exception ex)
            {
                FailCheck(report, checkName, $"{ex.GetType().Name}: {ex.Message}");
            }
            finally
            {
                try
                {
                    shell.HelpWindow.CloseWindow();
                    PumpDispatcher(150);
                }
                catch
                {
                    // Ignore teardown errors.
                }
            }
        }

        private static AuditResult AuditWindowVisualTree(Window window, string context)
        {
            var result = new AuditResult();
            if (window.Content is not DependencyObject root || window.ActualWidth <= 0 || window.ActualHeight <= 0)
            {
                return result;
            }

            Rect windowRect = new Rect(0, 0, window.ActualWidth, window.ActualHeight);
            Traverse(root, window, windowRect, context, result);
            return result;
        }

        private static void Traverse(
            DependencyObject node,
            Visual rootVisual,
            Rect windowRect,
            string context,
            AuditResult result)
        {
            if (node is UIElement ui && ui.Visibility != Visibility.Visible)
            {
                return;
            }

            if (node is TextBlock tbCheck
                && tbCheck.Visibility == Visibility.Visible
                && string.Equals(tbCheck.Text?.Trim(), "Could not load the list.", StringComparison.Ordinal))
            {
                result.Issues.Add($"{context}: visible list load error strip ('Could not load the list.').");
            }

            if (node is TextBlock tb
                && tb.TextTrimming == TextTrimming.None
                && tb.TextWrapping == TextWrapping.NoWrap
                && !string.IsNullOrWhiteSpace(tb.Text)
                && tb.ActualWidth > 0
                && tb.ActualHeight > 0)
            {
                Size desired = tb.DesiredSize;
                Thickness margin = tb.Margin;
                // WPF DesiredSize includes FrameworkElement.Margin whereas ActualWidth/ActualHeight exclude it.
                var metrics = ComputeTextBlockContentOverflow(
                    desired.Width,
                    desired.Height,
                    margin.Left,
                    margin.Top,
                    margin.Right,
                    margin.Bottom,
                    tb.ActualWidth,
                    tb.ActualHeight);
                if (metrics.OverflowWidth > 2.5 || metrics.OverflowHeight > 2.5)
                {
                    result.Issues.Add($"{context}: clipped TextBlock '{Truncate(tb.Text, 40)}' desired={metrics.DesiredContentWidth:0.#}x{metrics.DesiredContentHeight:0.#} actual={tb.ActualWidth:0.#}x{tb.ActualHeight:0.#}");
                }
                else
                {
                    Rect? bounds = TryTransformBounds(tb, rootVisual);
                    if (bounds.HasValue && (bounds.Value.Right > windowRect.Right + 2.5 || bounds.Value.Bottom > windowRect.Bottom + 2.5))
                    {
                        if (!IsInsideScrollViewer(tb))
                        {
                            result.Issues.Add($"{context}: overflowing TextBlock '{Truncate(tb.Text, 40)}' right={bounds.Value.Right:0.#}/{windowRect.Right:0.#} bottom={bounds.Value.Bottom:0.#}/{windowRect.Bottom:0.#}");
                        }
                    }
                }
            }

            if (node is TextBlock titleTb
                && titleTb.Visibility == Visibility.Visible
                && !string.IsNullOrWhiteSpace(titleTb.Text)
                && titleTb.ActualWidth > 0
                && titleTb.ActualHeight > 0
                && (string.Equals(titleTb.Name, "PART_Title", StringComparison.Ordinal)
                    || string.Equals(AutomationProperties.GetAutomationId(titleTb), "page-title", StringComparison.Ordinal)))
            {
                var titleWrap = EvaluatePageTitleWrapping(titleTb.FontSize, titleTb.LineHeight, titleTb.ActualHeight);
                if (titleWrap.Wrapped)
                {
                    result.Issues.Add($"{context}: wrapped page title '{Truncate(titleTb.Text, 40)}' actual={titleTb.ActualWidth:0.#}x{titleTb.ActualHeight:0.#} maxSingleLine={titleWrap.MaxAllowedHeight:0.#}");
                }
            }

            if (node is ScrollViewer sv)
            {
                if (double.IsNaN(sv.ViewportWidth) || double.IsNaN(sv.ViewportHeight)
                    || double.IsNaN(sv.ExtentWidth) || double.IsNaN(sv.ExtentHeight))
                {
                    result.Issues.Add($"{context}: ScrollViewer '{sv.Name}' has NaN viewport/extent.");
                }
                else if (sv.ExtentHeight > sv.ViewportHeight + 2.0 && sv.VerticalScrollBarVisibility == ScrollBarVisibility.Disabled)
                {
                    result.Issues.Add($"{context}: ScrollViewer '{sv.Name}' clips vertically (extent={sv.ExtentHeight:0.#} > viewport={sv.ViewportHeight:0.#}) with Disabled scrollbar.");
                }
            }

            if (node is Panel panel && panel.Children.Count > 1)
            {
                var buttons = new List<(ButtonBase Button, Rect Bounds)>();
                foreach (UIElement child in panel.Children)
                {
                    if (child is ButtonBase btn && btn.Visibility == Visibility.Visible && btn.ActualWidth > 0 && btn.ActualHeight > 0)
                    {
                        Rect? b = TryTransformBounds(btn, panel);
                        if (b.HasValue)
                        {
                            buttons.Add((btn, b.Value));
                        }
                    }
                }

                for (int i = 0; i < buttons.Count; i++)
                {
                    for (int j = i + 1; j < buttons.Count; j++)
                    {
                        Rect overlap = Rect.Intersect(buttons[i].Bounds, buttons[j].Bounds);
                        if (!overlap.IsEmpty && overlap.Width * overlap.Height > 4.0)
                        {
                            result.Issues.Add($"{context}: overlapping sibling buttons in {panel.GetType().Name} ('{buttons[i].Button.Name}' & '{buttons[j].Button.Name}', area={overlap.Width * overlap.Height:0.#})");
                        }
                    }
                }
            }

            int count = VisualTreeHelper.GetChildrenCount(node);
            for (int i = 0; i < count; i++)
            {
                DependencyObject child = VisualTreeHelper.GetChild(node, i);
                Traverse(child, rootVisual, windowRect, context, result);
            }
        }

        internal static (double DesiredContentWidth, double DesiredContentHeight, double OverflowWidth, double OverflowHeight) ComputeTextBlockContentOverflow(
            double desiredWidth,
            double desiredHeight,
            double marginLeft,
            double marginTop,
            double marginRight,
            double marginBottom,
            double actualWidth,
            double actualHeight)
        {
            double marginW = (double.IsFinite(marginLeft) ? marginLeft : 0.0) + (double.IsFinite(marginRight) ? marginRight : 0.0);
            double marginH = (double.IsFinite(marginTop) ? marginTop : 0.0) + (double.IsFinite(marginBottom) ? marginBottom : 0.0);
            double desiredContentW = Math.Max(0.0, desiredWidth - marginW);
            double desiredContentH = Math.Max(0.0, desiredHeight - marginH);
            return (desiredContentW, desiredContentH, desiredContentW - actualWidth, desiredContentH - actualHeight);
        }

        internal static (bool Wrapped, double SingleLineHeight, double MaxAllowedHeight) EvaluatePageTitleWrapping(
            double fontSize,
            double lineHeight,
            double actualHeight)
        {
            double safeFont = double.IsFinite(fontSize) && fontSize > 0.0 ? fontSize : 15.0;
            double singleLine = double.IsFinite(lineHeight) && lineHeight > 0.0
                ? lineHeight
                : safeFont * 1.4;
            double maxAllowed = singleLine * 1.5;
            bool wrapped = double.IsFinite(actualHeight) && actualHeight > maxAllowed;
            return (wrapped, singleLine, maxAllowed);
        }

        private static bool IsInsideScrollViewer(DependencyObject node)
        {
            DependencyObject? cur = VisualTreeHelper.GetParent(node);
            while (cur != null)
            {
                if (cur is ScrollViewer)
                {
                    return true;
                }
                cur = VisualTreeHelper.GetParent(cur);
            }
            return false;
        }

        private static Rect? TryTransformBounds(FrameworkElement element, Visual ancestor)
        {
            try
            {
                GeneralTransform transform = element.TransformToAncestor(ancestor);
                return transform.TransformBounds(new Rect(0, 0, element.ActualWidth, element.ActualHeight));
            }
            catch
            {
                return null;
            }
        }

        private static void CaptureWindowPng(Window window, string filePath)
        {
            DpiScale dpi = VisualTreeHelper.GetDpi(window);
            double widthDip = Math.Max(1.0, window.ActualWidth);
            double heightDip = Math.Max(1.0, window.ActualHeight);
            int pxWidth = Math.Max(1, (int)Math.Round(widthDip * dpi.DpiScaleX));
            int pxHeight = Math.Max(1, (int)Math.Round(heightDip * dpi.DpiScaleY));

            var target = new RenderTargetBitmap(pxWidth, pxHeight, dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
            target.Render(window);

            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(target));
            using FileStream fs = File.Create(filePath);
            encoder.Save(fs);
        }

        private static void PumpDispatcher(int delayMs)
        {
            DispatcherFrame frame = new DispatcherFrame();
            var timer = new DispatcherTimer(DispatcherPriority.Background)
            {
                Interval = TimeSpan.FromMilliseconds(Math.Max(50, delayMs))
            };
            timer.Tick += (_, _) =>
            {
                timer.Stop();
                frame.Continue = false;
            };
            timer.Start();
            Dispatcher.PushFrame(frame);
        }

        private static void RecordAudit(StageVerifyReport report, AuditResult audit)
        {
            if (audit.Issues.Count > 0)
            {
                report.LayoutIssues.AddRange(audit.Issues);
                foreach (string issue in audit.Issues)
                {
                    report.Failures.Add(issue);
                }
            }
        }

        private static void FailCheck(StageVerifyReport report, string name, string detail)
        {
            report.Checks.Add(new StageCheckEntry
            {
                Name = name,
                Passed = false,
                Detail = detail
            });
            report.Failures.Add($"{name}: {detail}");
        }

        private static string Truncate(string text, int max)
        {
            string flat = text.Replace('\r', ' ').Replace('\n', ' ').Trim();
            return flat.Length <= max ? flat : flat.Substring(0, max) + "..";
        }

        private static bool TryParseArgs(
            string[] args,
            out string outDir,
            out int phase,
            out int scaleTag,
            out string error)
        {
            outDir = string.Empty;
            phase = 1;
            scaleTag = 100;
            error = string.Empty;

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (string.Equals(a, "--stage-verify", StringComparison.OrdinalIgnoreCase))
                {
                    if (i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
                    {
                        outDir = args[++i];
                    }
                }
                else if (string.Equals(a, "--phase", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    if (!int.TryParse(args[++i], out phase) || (phase != 1 && phase != 2))
                    {
                        error = "--phase must be 1 or 2.";
                        return false;
                    }
                }
                else if (string.Equals(a, "--scale-tag", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    if (!int.TryParse(args[++i], out scaleTag) || scaleTag <= 0)
                    {
                        error = "--scale-tag must be a positive integer (e.g. 100, 125, 150).";
                        return false;
                    }
                }
            }

            if (string.IsNullOrWhiteSpace(outDir))
            {
                error = "Missing output directory after --stage-verify.";
                return false;
            }
            return true;
        }

        private sealed class AuditResult
        {
            public List<string> Issues { get; } = new List<string>();
        }

        private sealed class StageCheckEntry
        {
            public string Name { get; set; } = string.Empty;
            public bool Passed { get; set; }
            public string Detail { get; set; } = string.Empty;
        }

        private sealed class StageVerifyReport
        {
            public int Phase { get; set; }
            public int ScaleTag { get; set; }
            public string StartedAtUtc { get; set; } = string.Empty;
            public string FinishedAtUtc { get; set; } = string.Empty;
            public string PortfolioRoot { get; set; } = string.Empty;
            public double ActualDpiScaleX { get; set; }
            public double ActualDpiScaleY { get; set; }
            public double PixelsPerDip { get; set; }
            public bool Passed { get; set; }
            public List<StageCheckEntry> Checks { get; set; } = new List<StageCheckEntry>();
            public List<string> LayoutIssues { get; set; } = new List<string>();
            public List<string> UnhandledExceptions { get; set; } = new List<string>();
            public List<string> FirstChanceDiagnostics { get; set; } = new List<string>();
            public List<string> Failures { get; set; } = new List<string>();
            public List<string> Screenshots { get; set; } = new List<string>();
        }
    }
}
