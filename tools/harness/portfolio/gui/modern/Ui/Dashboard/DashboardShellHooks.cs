#nullable enable
using System;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Observatory;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Dashboard
{
    /// <summary>
    /// What the Dashboard asks of the shell window: other pages, dialogs, reports and worker starts.
    /// The shell fills it in once its own services exist; until then every action does nothing.
    /// </summary>
    public sealed class DashboardShellHooks
    {
        public static DashboardShellHooks Empty { get; } = new DashboardShellHooks();

        public ObservatoryNavigationHooks Workers { get; set; } = ObservatoryNavigationHooks.Empty;

        /// <summary>Shows a module page in the main window.</summary>
        public Action<string>? OpenModule { get; set; }

        /// <summary>Opens a module in a window of its own.</summary>
        public Action<string>? OpenModuleWindow { get; set; }

        public Action? OpenQuestions { get; set; }
        public Action? OpenQueueWindow { get; set; }
        public Action? OpenWorkersWindow { get; set; }
        public Action? OpenPassesWindow { get; set; }
        public Action? OpenConsoleWindow { get; set; }
        public Action? OpenNewSpec { get; set; }
        public Func<Task>? DictateAsync { get; set; }
        public Action<ReportViewKind>? OpenReport { get; set; }
        public Func<Task<PortfolioCliResult>>? ExportChartsAsync { get; set; }
        public Func<Task<PortfolioCliResult>>? ExportStatsAsync { get; set; }
        public Action? OpenProviders { get; set; }
        public Action? OpenProviderLimits { get; set; }
        public Action? OpenGradeRoutes { get; set; }
        public Action? OpenRegisterProject { get; set; }
        public Action? OpenDoctor { get; set; }
        public Action? OpenGuide { get; set; }
        public Action? OpenAbout { get; set; }
        public Action? CycleTheme { get; set; }

        /// <summary>The main window's status text, reused by the Dashboard's own window.</summary>
        public Func<StatusLine>? StatusLine { get; set; }

        /// <summary>Re-reads the status text after a Dashboard action changed the workers.</summary>
        public Action? RefreshStatus { get; set; }
    }
}
