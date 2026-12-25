using System;
using System.Windows;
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
            using PqKitHost host = new PqKitHost();
            IPortfolioDataService dataService = new FilePortfolioDataService();
            PqModuleRegistry registry = PqModuleRegistry.CreateDefault(host, dataService);
            using ModernShellWindow shell = new ModernShellWindow(host, dataService, registry);

            try
            {
                KitWindow mainWindow = shell.OpenMainWindow(IntPtr.Zero);
                mainWindow.Closed += (_, _) =>
                {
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
