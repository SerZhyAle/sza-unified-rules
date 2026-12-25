#nullable enable
using System;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Workbench
{
    /// <summary>
    /// Pure-.NET controller for the Cross-Project Dependency Graph canvas, implementing
    /// <see cref="IRichSurfaceHost"/> so it integrates cleanly with theme, metrics, and accessibility.
    /// </summary>
    public sealed class DependencyGraphController : IRichSurfaceHost
    {
        private readonly DependencyGraphService _service;
        private readonly DependencyGraphViewportController _viewport = new DependencyGraphViewportController();
        private readonly ITicketQueueActions? _queueActions;
        private ISelectiveSessionLauncher? _sessionLauncher;
        private ITicketWorkbenchOpener? _opener;

        private DependencyGraphFilter _filter = new DependencyGraphFilter();
        private DependencyGraphSnapshot _snapshot = new DependencyGraphSnapshot();
        private DependencyGraphLayout _layout = DependencyGraphLayoutEngine.ComputeLayout(new DependencyGraphSnapshot());
        private DependencyGraphEnrichment? _lastEnrichment;
        private string? _lastPortfolioRoot;
        private string? _selectedNodeKey;
        private string? _hoveredNodeKey;
        private RichSurfaceThemeTokenMap _themeTokens = RichSurfaceThemeTokenMap.CreateDefault();
        private RichSurfaceMetricsSnapshot _metrics = RichSurfaceMetricsSnapshot.Compact();

        public DependencyGraphController(
            DependencyGraphService? service = null,
            ITicketWorkbenchOpener? opener = null,
            ITicketQueueActions? queueActions = null,
            ISelectiveSessionLauncher? sessionLauncher = null)
        {
            _service = service ?? new DependencyGraphService();
            _opener = opener;
            _queueActions = queueActions;
            _sessionLauncher = sessionLauncher;
        }

        public event EventHandler? StateChanged;

        public string SurfaceId => "dependency-graph";
        public RichSurfaceKind Kind => RichSurfaceKind.Chart;
        public RichSurfaceAccessibility Accessibility { get; } = new RichSurfaceAccessibility
        {
            AccessibleName = "Cross-Project Dependency Graph",
            AutomationId = "pq.dependency-graph",
            HelpTopicKey = "module.dependency-graph",
            KeyboardHint = "Scroll to zoom, drag to pan, F fits, 1 resets to 100%, Tab cycles nodes, Enter opens selected ticket."
        };
        public RichSurfaceThemeTokenMap ThemeTokens => _themeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _metrics;
        public bool SupportsSearch => true;

        public DependencyGraphFilter Filter => _filter;
        public DependencyGraphSnapshot Snapshot => _snapshot;
        public DependencyGraphLayout Layout => _layout;
        public DependencyGraphViewportController Viewport => _viewport;
        public string? SelectedNodeKey => _selectedNodeKey;
        public string? HoveredNodeKey => _hoveredNodeKey;
        public bool HasSessionLauncher => _sessionLauncher != null;
        public bool HasQueueActions => _queueActions != null;

        public DependencyGraphNode? SelectedNode => _snapshot.FindNode(_selectedNodeKey);

        public void SetWorkbenchOpener(ITicketWorkbenchOpener? opener)
        {
            _opener = opener;
        }

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher)
        {
            _sessionLauncher = launcher;
            RaiseChanged();
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens)
        {
            _themeTokens = tokens ?? _themeTokens;
        }

        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics)
        {
            _metrics = metrics ?? _metrics;
        }

        public string GetAccessibleSummary()
        {
            if (_snapshot.IsEmpty)
            {
                return "No active blocker chains match the current filter.";
            }
            string cyclePart = _snapshot.HasCycles ? $", {_snapshot.Cycles.Count} cycle(s)" : string.Empty;
            string heldPart = _snapshot.HeldBlockers.Count > 0 ? $", {_snapshot.HeldBlockers.Count} held blocker(s)" : string.Empty;
            return $"{_snapshot.Nodes.Count} ticket(s), {_snapshot.Edges.Count} blocker link(s){cyclePart}{heldPart}.";
        }

        public void Reload(string portfolioRoot, DependencyGraphEnrichment? enrichment = null, bool fitAfterReload = false)
        {
            _lastPortfolioRoot = portfolioRoot;
            _lastEnrichment = enrichment ?? _lastEnrichment;
            LoadSnapshot(_service.BuildFromPortfolio(portfolioRoot, _filter, _lastEnrichment), fitAfterReload);
        }

        public void LoadSnapshot(DependencyGraphSnapshot snapshot, bool fitToViewport = false)
        {
            _snapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
            _layout = DependencyGraphLayoutEngine.ComputeLayout(_snapshot);

            if (_selectedNodeKey != null && _snapshot.FindNode(_selectedNodeKey) == null)
            {
                _selectedNodeKey = null;
            }
            if (_hoveredNodeKey != null && _snapshot.FindNode(_hoveredNodeKey) == null)
            {
                _hoveredNodeKey = null;
            }

            if (fitToViewport)
            {
                _viewport.FitToGraph(_layout);
            }
            RaiseChanged();
        }

        public void SetProjectFilter(string? projectKey)
        {
            _filter.ProjectKey = (projectKey ?? string.Empty).Trim();
            ReapplyPortfolioFilter();
        }

        public void SetSearchQuery(string? query)
        {
            _filter.SearchQuery = (query ?? string.Empty).Trim();
            ReapplyPortfolioFilter();
        }

        public void SetIncludeArchived(bool include)
        {
            _filter.IncludeArchivedOrReleased = include;
            ReapplyPortfolioFilter();
        }

        public void SetOnlyCrossProject(bool onlyCrossProject)
        {
            _filter.OnlyCrossProjectChains = onlyCrossProject;
            ReapplyPortfolioFilter();
        }

        public void SetOnlyHeldBlockers(bool onlyHeld)
        {
            _filter.OnlyHeldBlockers = onlyHeld;
            ReapplyPortfolioFilter();
        }

        public void SelectNode(string? key)
        {
            string? resolved = key != null && _snapshot.FindNode(key) != null ? key : null;
            if (!string.Equals(_selectedNodeKey, resolved, StringComparison.Ordinal))
            {
                _selectedNodeKey = resolved;
                RaiseChanged();
            }
        }

        public void SetHoveredNode(string? key)
        {
            string? resolved = key != null && _snapshot.FindNode(key) != null ? key : null;
            if (!string.Equals(_hoveredNodeKey, resolved, StringComparison.Ordinal))
            {
                _hoveredNodeKey = resolved;
                RaiseChanged();
            }
        }

        public DependencyGraphNode? SelectNodeAtScreenPoint(double screenX, double screenY)
        {
            GraphPoint world = _viewport.ScreenToWorld(screenX, screenY);
            DependencyGraphNodeLayout? hit = _layout.HitTestNode(world.X, world.Y);
            SelectNode(hit?.Node.Key);
            return hit?.Node;
        }

        public DependencyGraphNode? SelectNextNode(bool backwards = false)
        {
            if (_layout.Nodes.Count == 0) return null;
            int currentIdx = -1;
            if (_selectedNodeKey != null)
            {
                for (int i = 0; i < _layout.Nodes.Count; i++)
                {
                    if (string.Equals(_layout.Nodes[i].Node.Key, _selectedNodeKey, StringComparison.Ordinal))
                    {
                        currentIdx = i;
                        break;
                    }
                }
            }
            int nextIdx = backwards
                ? (currentIdx <= 0 ? _layout.Nodes.Count - 1 : currentIdx - 1)
                : (currentIdx < 0 || currentIdx >= _layout.Nodes.Count - 1 ? 0 : currentIdx + 1);
            DependencyGraphNodeLayout target = _layout.Nodes[nextIdx];
            _selectedNodeKey = target.Node.Key;
            _viewport.CenterOnNode(target);
            RaiseChanged();
            return target.Node;
        }

        public bool FocusNode(string key)
        {
            DependencyGraphNodeLayout? target = _layout.FindNodeLayout(key);
            if (target == null) return false;
            _selectedNodeKey = target.Node.Key;
            _viewport.CenterOnNode(target);
            RaiseChanged();
            return true;
        }

        public bool OpenNodeInWorkbench(string? key)
        {
            if (_opener == null || string.IsNullOrWhiteSpace(key)) return false;
            DependencyGraphNode? node = _snapshot.FindNode(key);
            if (node == null) return false;
            return _opener.OpenTicket(node.RepoKey, node.TicketId, string.IsNullOrWhiteSpace(node.SpecPath) ? null : node.SpecPath);
        }

        public bool OpenSelectedInWorkbench() => OpenNodeInWorkbench(_selectedNodeKey);

        public async Task<PortfolioCliResult> PinSelectedAsync(CancellationToken ct = default)
        {
            DependencyGraphNode? node = SelectedNode;
            if (node == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "No node selected." };
            if (_queueActions == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "Queue actions are not configured." };
            bool pin = !node.IsPinned;
            PortfolioCliResult res = await _queueActions.PinAsync(node.RepoKey, node.TicketId, pin, ct).ConfigureAwait(false);
            if (res.Success)
            {
                node.IsPinned = pin;
                RaiseChanged();
            }
            return res;
        }

        public async Task<PortfolioCliResult> HoldOrReleaseSelectedAsync(CancellationToken ct = default)
        {
            DependencyGraphNode? node = SelectedNode;
            if (node == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "No node selected." };
            if (_queueActions == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "Queue actions are not configured." };
            bool hold = !node.IsHeld;
            PortfolioCliResult res = await _queueActions.HoldAsync(node.Key, hold, ct).ConfigureAwait(false);
            if (res.Success)
            {
                node.IsHeld = hold;
                node.HoldReason = hold ? "queue hold" : string.Empty;
                RaiseChanged();
            }
            return res;
        }

        public async Task<PortfolioCliResult> RunSelectedNowAsync(CancellationToken ct = default)
        {
            DependencyGraphNode? node = SelectedNode;
            if (node == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "No node selected." };
            if (_queueActions == null) return new PortfolioCliResult { ExitCode = 2, ErrorOutput = "Queue actions are not configured." };
            return await _queueActions.RunNowAsync(node.Key, ct).ConfigureAwait(false);
        }

        public async Task<SelectiveSessionLaunchResult> LaunchSelectedSessionAsync(CancellationToken ct = default)
        {
            DependencyGraphNode? node = SelectedNode;
            if (node == null) return new SelectiveSessionLaunchResult { Launched = false, Message = "No node selected." };
            if (_sessionLauncher == null) return new SelectiveSessionLaunchResult { Launched = false, Message = "Session launcher is not configured." };
            string workingDir = string.IsNullOrWhiteSpace(node.SpecPath)
                ? string.Empty
                : (System.IO.Path.GetDirectoryName(node.SpecPath) ?? string.Empty);
            return await _sessionLauncher.LaunchAsync(new SelectiveSessionRequest
            {
                RepoKey = node.RepoKey,
                TicketId = node.TicketId,
                Target = node.Key,
                SpecPath = node.SpecPath,
                WorkingDirectory = workingDir
            }, ct).ConfigureAwait(false);
        }

        private void ReapplyPortfolioFilter()
        {
            if (!string.IsNullOrWhiteSpace(_lastPortfolioRoot))
            {
                LoadSnapshot(_service.BuildFromPortfolio(_lastPortfolioRoot!, _filter, _lastEnrichment), fitToViewport: true);
            }
            else
            {
                RaiseChanged();
            }
        }

        private void RaiseChanged() => StateChanged?.Invoke(this, EventArgs.Empty);
    }
}
