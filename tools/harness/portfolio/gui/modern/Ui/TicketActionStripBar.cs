#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using PQShell.Modern.Data;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Host;
using PQShell.Modern.Terminal;
using PQShell.Modern.Workbench;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>Queue actions routed through the dashboard coordinator so every outcome reaches the command log.</summary>
    public sealed class CoordinatorTicketQueueActions : ITicketQueueActions
    {
        private readonly DashboardActionCoordinator _coordinator;

        public CoordinatorTicketQueueActions(DashboardActionCoordinator coordinator)
        {
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
        }

        public Task<PortfolioCliResult> PinAsync(string repoKey, string ticketId, bool pin, CancellationToken ct)
        {
            return pin
                ? _coordinator.SteerPinTopAsync(repoKey + ":" + ticketId, null, null, ct)
                : _coordinator.SteerUnpinAsync(repoKey, ticketId, ct);
        }

        public Task<PortfolioCliResult> HoldAsync(string target, bool hold, CancellationToken ct)
        {
            return hold ? _coordinator.SteerHoldAsync(target, null, ct) : _coordinator.SteerReleaseAsync(target, null, ct);
        }

        public Task<PortfolioCliResult> RunNowAsync(string target, CancellationToken ct)
        {
            return _coordinator.RunTicketNowAsync(target, null, ct);
        }
    }

    /// <summary>Explorer and clipboard side effects for the action strip.</summary>
    public sealed class WpfTicketShellServices : ITicketShellServices
    {
        public bool OpenFolder(string path)
        {
            try
            {
                Process.Start(new ProcessStartInfo("explorer.exe", "\"" + path + "\"") { UseShellExecute = true });
                return true;
            }
            catch
            {
                return false;
            }
        }

        public bool CopyText(string text)
        {
            try
            {
                Clipboard.SetText(text);
                return true;
            }
            catch
            {
                return false;
            }
        }
    }

    /// <summary>
    /// Selective session launcher: tries the terminal deck route when the shell supplies one, otherwise pops an external
    /// terminal open in the repository root with the ticket target in its environment.
    /// </summary>
    public sealed class SelectiveSessionLauncher : ISelectiveSessionLauncher
    {
        private readonly Func<SelectiveSessionRequest, SelectiveSessionLaunchResult?>? _deckRoute;
        private readonly ExternalTerminalLauncher _external;

        public SelectiveSessionLauncher(
            Func<SelectiveSessionRequest, SelectiveSessionLaunchResult?>? deckRoute = null,
            ExternalTerminalLauncher? external = null)
        {
            _deckRoute = deckRoute;
            _external = external ?? new ExternalTerminalLauncher();
        }

        public Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct)
        {
            SelectiveSessionLaunchResult? viaDeck = _deckRoute?.Invoke(request);
            if (viaDeck != null && viaDeck.Launched) return Task.FromResult(viaDeck);

            ExternalTerminalLaunchResult res = _external.PopOut(new ExternalTerminalPopOutRequest
            {
                WorkingDirectory = request.WorkingDirectory,
                Title = "Selective session " + request.Target,
                ProjectKey = request.RepoKey,
                EnvironmentVariables = new Dictionary<string, string> { ["SZA_TICKET_TARGET"] = request.Target, ["SZA_TICKET_SPEC"] = request.SpecPath }
            });
            return Task.FromResult(new SelectiveSessionLaunchResult
            {
                Launched = res.Launched,
                Message = res.Launched ? "Opened a terminal for " + request.Target : (res.Error ?? "No terminal could be opened.")
            });
        }
    }

    /// <summary>
    /// Action strip of the ticket workbench: one bar of commands whose caption, visibility and enabled state follow
    /// <see cref="TicketActionStripController"/>. An action with no backing seam is absent, never a dead button.
    /// </summary>
    public sealed class TicketActionStripBar
    {
        private readonly PqKitHost _host;
        private readonly TicketActionStripController _controller;
        private readonly Action<string, bool>? _report;
        private readonly Grid _root = new Grid();

        public TicketActionStripBar(PqKitHost host, TicketActionStripController controller, Action<string, bool>? report = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _report = report;
            _controller.StateChanged += (_, _) =>
            {
                if (_root.Dispatcher.CheckAccess()) Rebuild(); else _root.Dispatcher.BeginInvoke(new Action(Rebuild));
            };
            Rebuild();
        }

        public FrameworkElement Element => _root;

        private void Rebuild()
        {
            var commands = new List<KitCommand>();
            foreach (TicketActionItem item in _controller.GetActions())
            {
                TicketActionItem captured = item;
                commands.Add(new KitCommand(captured.Id, captured.Label, async _ =>
                {
                    TicketActionResult r = await _controller.ExecuteAsync(captured.Kind).ConfigureAwait(true);
                    _report?.Invoke(r.Message, r.Success);
                })
                {
                    Place = CommandPlace.Bar,
                    CanRun = _ => captured.Enabled,
                    DisabledReason = _ => captured.DisabledReason
                });
            }

            _root.Children.Clear();
            var bar = new KitCommandBar(commands.ToArray(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            System.Windows.Automation.AutomationProperties.SetName(bar, "Ticket actions");
            System.Windows.Automation.AutomationProperties.SetAutomationId(bar, "pq.workbench.actions");
            _root.Children.Add(bar);
        }
    }
}
