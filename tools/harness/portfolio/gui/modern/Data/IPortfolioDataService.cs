using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Data
{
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
