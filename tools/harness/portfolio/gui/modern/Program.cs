using System;
using System.Threading;
using System.Windows;
using System.Windows.Threading;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Ui;
using Sza.UiKit.Shell;

namespace PQShell.Modern
{
    public static class Program
    {
        [STAThread]
        public static int Main(string[] args)
        {
            if (Stage.StageVerifyRunner.ShouldRun(args))
            {
                return Stage.StageVerifyRunner.Run(args);
            }

            // Set by the autostart task. Cleared at once, so nothing the panel launches inherits it.
            bool startInTray = Environment.GetEnvironmentVariable("SZA_PQSHELL_TRAY") == "1";
            Environment.SetEnvironmentVariable("SZA_PQSHELL_TRAY", null);
            // The panel's own switch; the command handler below would read it as a CLI verb.
            bool quitRequested = HasFlag(args, "--quit");
            args = Array.FindAll(args, a => !IsFlag(a, "--quit"));

            if (ShouldRunHeadlessRemoteServer(args))
            {
                return RunHeadlessRemoteServer();
            }

            if (RemoteBridge.LocalAppCommandHandler.ShouldHandle(args))
            {
                return RemoteBridge.LocalAppCommandHandler.RunMain(
                    args,
                    () => new FilePortfolioDataService(),
                    antivirusHook: RunAntivirusCommand);
            }

            if (SynchronizationContext.Current == null)
            {
                SynchronizationContext.SetSynchronizationContext(
                    new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
            }

            string? startupShowPage = ModernShellWindow.TryParseStartupShowPage(args);
            IPortfolioDataService dataService = new FilePortfolioDataService();
            using PqSingleInstance instance = PqSingleInstance.Open(dataService.PortfolioRoot);
            if (!instance.IsFirst)
            {
                if (quitRequested) instance.RequestQuit();
                else instance.RequestShow(startupShowPage);
                return 0;
            }
            if (quitRequested)
            {
                return 0;
            }
            using PqTraceLogListener traceListener = PqTraceLogListener.Install(dataService.PortfolioRoot);
            // Deck-hosted workers die with the shell, so a failing view must not end the process.
            Dispatcher.CurrentDispatcher.UnhandledException += (_, e) =>
            {
                PqTraceLogListener.LogException("ui.unhandled", e.Exception);
                e.Handled = true;
            };
            using PqKitHost host = new PqKitHost();
            PqModuleRegistry registry = PqModuleRegistry.CreateDefault(host, dataService);
            using ModernShellWindow shell = new ModernShellWindow(host, dataService, registry);

            try
            {
                KitWindow mainWindow = shell.OpenMainWindow(IntPtr.Zero);
                if (!string.IsNullOrWhiteSpace(startupShowPage))
                {
                    shell.HandleShowPage(startupShowPage);
                }
                mainWindow.Closed += (_, _) =>
                {
                    shell.StopRemoteBridgeSync();
                    KitApp.CloseAll();
                    Application.Current?.Shutdown(0);
                };

                using var tray = new PqTrayController(shell, host, mainWindow);
                instance.Listen(
                    mainWindow.Dispatcher,
                    page =>
                    {
                        shell.ShowMainWindow();
                        shell.HandleShowPage(page);
                    },
                    tray.Exit);
                if (startInTray && string.IsNullOrWhiteSpace(startupShowPage))
                {
                    mainWindow.Hide();
                }

                return Application.Current?.Run() ?? 0;
            }
            finally
            {
                KitApp.CloseAll();
            }
        }

        private static RemoteBridge.LocalAntivirusAnswer RunAntivirusCommand(string action)
        {
            AntivirusAnswer answer = new AntivirusExclusion().Run(action);
            return new RemoteBridge.LocalAntivirusAnswer
            {
                Status = answer.Status,
                ExitCode = answer.ExitCode,
                Reason = answer.Reason,
                Message = answer.Message,
                DataJson = answer.DataJson,
            };
        }

        private static bool IsFlag(string? arg, string flag) =>
            string.Equals((arg ?? string.Empty).Trim(), flag, StringComparison.OrdinalIgnoreCase);

        private static bool HasFlag(string[] args, string flag) => Array.Exists(args, a => IsFlag(a, flag));

        private static bool ShouldRunHeadlessRemoteServer(string[]? args)
        {
            if (args == null) return false;
            foreach (string arg in args)
            {
                if (string.Equals((arg ?? string.Empty).Trim(), "--remote-server", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        private static int RunHeadlessRemoteServer()
        {
            using var mutex = new Mutex(false, @"Local\sza-pqshell-remote-bridge-server", out bool createdNew);
            if (!createdNew)
            {
                return 0;
            }

            var dataService = new FilePortfolioDataService();
            using PqTraceLogListener traceListener = PqTraceLogListener.Install(dataService.PortfolioRoot);
            var triageAndReader = RemoteBridge.RemoteTriageAndReaderService.CreateDefault(
                dataService.PortfolioRoot,
                dataService: dataService);
            using var runtime = new RemoteBridge.RemoteBridgeRuntime(
                dataService,
                options: new RemoteBridge.RemoteBridgeRuntimeOptions
                {
                    PortfolioRoot = dataService.PortfolioRoot,
                    DispatchOptions = new RemoteBridge.RemoteDispatchOptions
                    {
                        PortfolioRoot = dataService.PortfolioRoot,
                        TriageAndReader = triageAndReader,
                    },
                });

            RemoteBridge.RemoteBridgeStartResult start = runtime.StartIfEnabledAsync().GetAwaiter().GetResult();
            if (!start.Started)
            {
                return 1;
            }

            using var stopEvent = new ManualResetEventSlim(false);
            ConsoleCancelEventHandler onCancel = (_, e) =>
            {
                e.Cancel = true;
                stopEvent.Set();
            };
            EventHandler onExit = (_, _) => stopEvent.Set();
            Console.CancelKeyPress += onCancel;
            AppDomain.CurrentDomain.ProcessExit += onExit;

            int publishing = 0;
            using var pushTimer = new Timer(_ =>
            {
                if (stopEvent.IsSet || runtime.ActiveStreamCount <= 0) return;
                if (Interlocked.CompareExchange(ref publishing, 1, 0) != 0) return;
                try
                {
                    PortfolioSnapshot snapshot = dataService.GetSnapshotAsync(recentPassLimit: 1).GetAwaiter().GetResult();
                    runtime.PublishPortfolioSnapshot(snapshot);
                }
                catch
                {
                    // Keep headless listener alive if a transient portfolio read fails.
                }
                finally
                {
                    Interlocked.Exchange(ref publishing, 0);
                }
            }, null, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(5));

            try
            {
                stopEvent.Wait();
            }
            finally
            {
                Console.CancelKeyPress -= onCancel;
                AppDomain.CurrentDomain.ProcessExit -= onExit;
                try
                {
                    runtime.StopAsync().GetAwaiter().GetResult();
                }
                catch
                {
                }
            }

            return 0;
        }
    }
}
