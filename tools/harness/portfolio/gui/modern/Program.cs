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

            if (RemoteBridge.LocalAppCommandHandler.ShouldHandle(args))
            {
                return RemoteBridge.LocalAppCommandHandler.RunMain(args, () => new FilePortfolioDataService());
            }

            if (SynchronizationContext.Current == null)
            {
                SynchronizationContext.SetSynchronizationContext(
                    new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
            }

            string? startupShowPage = ModernShellWindow.TryParseStartupShowPage(args);
            using PqKitHost host = new PqKitHost();
            IPortfolioDataService dataService = new FilePortfolioDataService();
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

                return Application.Current?.Run() ?? 0;
            }
            finally
            {
                KitApp.CloseAll();
            }
        }
    }
}
