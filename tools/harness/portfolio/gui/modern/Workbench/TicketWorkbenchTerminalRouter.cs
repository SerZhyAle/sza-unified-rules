#nullable enable
using System;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.Workbench
{
    /// <summary>
    /// Pure-.NET adapter that routes clicked ticket IDs from terminal output into the
    /// <see cref="ITicketWorkbenchOpener"/>, resolving project context first and falling back
    /// across all registered portfolio repositories (including <c>formerIds</c>).
    /// </summary>
    public sealed class TicketWorkbenchTerminalRouter
    {
        public const string HandlerName = "ticket-workbench";

        private readonly ITicketWorkbenchOpener _opener;
        private readonly Func<string>? _portfolioRootProvider;

        public TicketWorkbenchTerminalRouter(
            ITicketWorkbenchOpener opener,
            Func<string>? portfolioRootProvider = null)
        {
            _opener = opener ?? throw new ArgumentNullException(nameof(opener));
            _portfolioRootProvider = portfolioRootProvider;
        }

        public TerminalReferenceRouteResult RouteTicketId(
            string rawTicketId,
            TerminalReferenceContext? context = null)
        {
            string portfolioRoot = _portfolioRootProvider?.Invoke() ?? string.Empty;
            if (!TicketWorkbenchSpecResolver.TryResolveAcrossPortfolio(
                portfolioRoot,
                rawTicketId,
                context?.ProjectKey,
                context?.WorkingDirectory,
                context?.RepositoryRoot,
                out string resolvedRepoKey,
                out string resolvedTicketId,
                out string specPath,
                out _))
            {
                return TerminalReferenceRouteResult.NotHandled(
                    HandlerName,
                    $"Could not resolve ticket '{rawTicketId}' across registered repositories.");
            }

            if (_opener.OpenTicket(resolvedRepoKey, resolvedTicketId, specPath))
            {
                return TerminalReferenceRouteResult.Success(
                    HandlerName,
                    specPath,
                    $"Opened {resolvedRepoKey}:{resolvedTicketId} in Ticket Workbench.");
            }

            return TerminalReferenceRouteResult.NotHandled(
                HandlerName,
                $"Ticket Workbench declined to open {resolvedRepoKey}:{resolvedTicketId}.",
                specPath);
        }

        public static TicketWorkbenchTerminalRouter AttachTo(
            DefaultTerminalReferenceRouter router,
            ITicketWorkbenchOpener opener,
            Func<string>? portfolioRootProvider = null)
        {
            if (router == null)
            {
                throw new ArgumentNullException(nameof(router));
            }
            var adapter = new TicketWorkbenchTerminalRouter(opener, portfolioRootProvider);
            router.RegisterTicketWorkbenchHandler(adapter.RouteTicketId);
            return adapter;
        }
    }
}
