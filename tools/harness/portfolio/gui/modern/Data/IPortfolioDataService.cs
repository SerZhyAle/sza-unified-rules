using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Data
{
    /// <summary>
    /// The one place of the panel that opens a ticket ledger for reading. The full build plugs the resident program
    /// (pqtickets) into <see cref="Program"/>; without it, or while it does not answer, the file is read.
    /// </summary>
    public static class TicketLedgerSource
    {
        /// <summary>The ledger text as the program has it, or null to read the file.</summary>
        public static Func<string, string?>? Program { get; set; }

        /// <summary>One line about the program for the Health view.</summary>
        public static Func<string>? ProgramLine { get; set; }

        /// <summary>A ticket changed, as told by the program's <c>wait</c>. Raised on a background thread.</summary>
        public static event Action? Changed;

        public static void RaiseChanged() => Changed?.Invoke();

        public static string DescribeProgram() => ProgramLine?.Invoke() ?? "Ticket program: not used";

        public static string ReadText(string ledgerPath)
        {
            string? text = Program?.Invoke(ledgerPath);
            if (text != null) return text;
            using var stream = new FileStream(ledgerPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }

    /// <summary>
    /// Decoupled portfolio read and steering mutation boundary. Backed by files and existing CLI
    /// scripts today (<see cref="FilePortfolioDataService"/>); swappable for the CANONR-0926 daemon later.
    /// </summary>
    public interface IPortfolioDataService
    {
        string PortfolioRoot { get; }
        string DataSourceName { get; }

        Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default);
        Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default);
        Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default);
        Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default);
        Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default);
        Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default);
        Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default);
        Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default);
        Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default);

        Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default);
        Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default);
        Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default);
        Task<PortfolioCliResult> CancelStopAsync(string? targetKind = null, string? target = null, CancellationToken ct = default)
        {
            return Task.FromResult(new PortfolioCliResult
            {
                ExitCode = 2,
                ErrorOutput = "CancelStopAsync is not implemented by this data service."
            });
        }
        Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default);
        Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default);
        Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default);
        Task<PortfolioCliResult> MoveQueueRowAsync(
            string target,
            string mode,
            string? anchorTarget = null,
            CancellationToken ct = default)
        {
            return Task.FromResult(new PortfolioCliResult
            {
                ExitCode = 2,
                ErrorOutput = "MoveQueueRowAsync is not implemented by this data service."
            });
        }
        Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default);
        Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default);
        Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default);
        Task<PortfolioCliResult> ClearTicketNotBeforeAsync(string repoKey, string ticketId, CancellationToken ct = default)
        {
            return Task.FromResult(new PortfolioCliResult
            {
                ExitCode = 2,
                ErrorOutput = "ClearTicketNotBeforeAsync is not implemented by this data service."
            });
        }
        Task<PortfolioCliResult> ReleaseStaleLeaseAsync(string repoKey, string ticketId, CancellationToken ct = default)
        {
            return Task.FromResult(new PortfolioCliResult
            {
                ExitCode = 2,
                ErrorOutput = "ReleaseStaleLeaseAsync is not implemented by this data service."
            });
        }
        Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default);
        Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default);
        Task<PortfolioCliResult> UpdateTicketStatusAsync(
            string repoKey,
            string ticketId,
            string newStatus,
            string? statusNote = null,
            string? expectedStatus = null,
            CancellationToken ct = default);
        Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default);
        Task<PortfolioCliResult> OpenPortfolioQueueAsync(bool init = false, CancellationToken ct = default)
        {
            return RunPqCommandAsync(init ? new[] { "queue", "-Init" } : new[] { "queue" }, ct);
        }

        string GetPortfolioQueuePath()
        {
            return Path.Combine(PortfolioRoot, "PORTFOLIO_QUEUE.md");
        }
        string? FindTicketSpecPath(string repoKey, string ticketId);
        string? GetProjectTicketQueuePath(string repoKey);
        string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo);
    }
}
