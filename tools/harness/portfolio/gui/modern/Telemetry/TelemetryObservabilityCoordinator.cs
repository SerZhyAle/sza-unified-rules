#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): pure-.NET view-model coordinator integrating
// TelemetryRunStore, TelemetryAnalyticsEngine, RouteBreakerEngine, CrossAuditAdoptionService,
// and AgentChatMonitorService over IPortfolioDataService.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero color literals, zero file writes.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Telemetry
{
    public enum TelemetrySubSection
    {
        Trends = 0,
        Compare = 1,
        Breakers = 2,
        AuditAdoption = 3,
        AgentChat = 4,
        RecentPasses = 5
    }

    public enum CrossAuditQueueFilter
    {
        All = 0,
        Pending = 1,
        Skipped = 2,
        Capped = 3
    }

    public sealed class TelemetryActionFeedback
    {
        public bool Success { get; init; }
        public string Message { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset TimestampUtc { get; init; }
    }

    public sealed class TelemetryObservabilityCoordinator : IDisposable
    {
        private readonly IPortfolioDataService _dataService;
        private readonly TelemetryRunStore _runStore;
        private readonly TelemetryAnalyticsEngine _analyticsEngine;
        private readonly RouteBreakerEngine _breakerEngine;
        private readonly CrossAuditAdoptionService _crossAuditService;
        private readonly AgentChatMonitorService _chatService;
        private readonly Func<DateTimeOffset> _clock;
        private readonly Func<string, string?> _reportOpener;
        private readonly object _sync = new object();

        private TelemetrySubSection _activeSubSection = TelemetrySubSection.Trends;
        private TelemetryFilter _filter = TelemetryFilter.Default;
        private TelemetryCompareDimension _compareDimension = TelemetryCompareDimension.Canon;
        private int _breakerReplayIndex;
        private bool _breakerReplayFollowLive = true;
        private CrossAuditQueueFilter _auditQueueFilter = CrossAuditQueueFilter.All;
        private IReadOnlyList<PortfolioRepoItem> _availableChatRepos = Array.Empty<PortfolioRepoItem>();
        private string _selectedChatRepoKey = string.Empty;
        private AgentChatFilter _chatFilter = AgentChatFilter.Default;
        private AgentChatSnapshot _chatSnapshot = new AgentChatSnapshot { TrustNotice = AgentChatSnapshot.DefaultTrustNotice };

        private IReadOnlyList<TelemetryRunRecord> _allRuns = Array.Empty<TelemetryRunRecord>();
        private int _malformedRunLinesSkipped;
        private TelemetryTrendsSnapshot _trendsSnapshot = new TelemetryTrendsSnapshot();
        private TelemetryCompareResult _compareResult = new TelemetryCompareResult();
        private RouteBreakerSettings _breakerSettings = RouteBreakerSettings.Default;
        private RouteBreakerReplayResult _breakerResult = new RouteBreakerReplayResult();
        private CrossAuditSnapshot _crossAuditSnapshot = new CrossAuditSnapshot();
        private OwnProgramsAdoptionSnapshot _adoptionSnapshot = new OwnProgramsAdoptionSnapshot();
        private IReadOnlyList<RouteBreakerRouteState> _displayedBreakerRoutes = Array.Empty<RouteBreakerRouteState>();
        private IReadOnlyList<CrossAuditEntry> _filteredAuditItems = Array.Empty<CrossAuditEntry>();

        private bool _isBusy;
        private bool _isExportingWebReport;
        private bool _isExportingProjectStats;
        private bool _isMutatingCrossAudit;
        private DateTimeOffset? _lastRefreshedAtUtc;
        private TelemetryActionFeedback? _lastFeedback;
        private bool _disposed;

        public TelemetryObservabilityCoordinator(
            IPortfolioDataService dataService,
            TelemetryRunStore? runStore = null,
            TelemetryAnalyticsEngine? analyticsEngine = null,
            RouteBreakerEngine? breakerEngine = null,
            CrossAuditAdoptionService? crossAuditService = null,
            AgentChatMonitorService? chatService = null,
            Func<DateTimeOffset>? clock = null,
            Func<string, string?>? reportOpener = null)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _reportOpener = reportOpener ?? OpenReportWithDefaultApp;
            _runStore = runStore ?? new TelemetryRunStore();
            _analyticsEngine = analyticsEngine ?? new TelemetryAnalyticsEngine(_clock);
            _breakerEngine = breakerEngine ?? new RouteBreakerEngine(_clock);
            _crossAuditService = crossAuditService ?? new CrossAuditAdoptionService(_dataService);
            _chatService = chatService ?? new AgentChatMonitorService(_clock);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<TelemetryActionFeedback>? ActionFeedbackRaised;

        public IPortfolioDataService DataService => _dataService;
        public TelemetrySubSection ActiveSubSection => _activeSubSection;
        public TelemetryFilter Filter => _filter;
        public TelemetryCompareDimension CompareDimension => _compareDimension;
        public int BreakerReplayIndex => _breakerReplayIndex;
        public int BreakerReplayStepCount => _breakerResult.StepCount;
        public bool BreakerReplayFollowLive => _breakerReplayFollowLive;
        public CrossAuditQueueFilter AuditQueueFilter => _auditQueueFilter;
        public IReadOnlyList<PortfolioRepoItem> AvailableChatRepos => _availableChatRepos;
        public string SelectedChatRepoKey => _selectedChatRepoKey;
        public AgentChatFilter ChatFilter => _chatFilter;
        public AgentChatSnapshot ChatSnapshot => _chatSnapshot;
        public IReadOnlyList<TelemetryRunRecord> AllRuns => _allRuns;
        public int MalformedRunLinesSkipped => _malformedRunLinesSkipped;
        public TelemetryTrendsSnapshot TrendsSnapshot => _trendsSnapshot;
        public TelemetryCompareResult CompareResult => _compareResult;
        public RouteBreakerSettings BreakerSettings => _breakerSettings;
        public RouteBreakerReplayResult BreakerResult => _breakerResult;
        public IReadOnlyList<RouteBreakerRouteState> DisplayedBreakerRoutes => _displayedBreakerRoutes;
        public CrossAuditSnapshot CrossAuditSnapshot => _crossAuditSnapshot;
        public IReadOnlyList<CrossAuditEntry> FilteredAuditItems => _filteredAuditItems;
        public OwnProgramsAdoptionSnapshot AdoptionSnapshot => _adoptionSnapshot;
        public bool IsBusy => _isBusy;
        public bool IsExportingWebReport => _isExportingWebReport;
        public bool IsExportingProjectStats => _isExportingProjectStats;
        public bool IsMutatingCrossAudit => _isMutatingCrossAudit;
        public DateTimeOffset? LastRefreshedAtUtc => _lastRefreshedAtUtc;
        public TelemetryActionFeedback? LastFeedback => _lastFeedback;

        public RouteBreakerReplayStep? SelectedReplayStep
        {
            get
            {
                int idx = _breakerReplayIndex;
                IReadOnlyList<RouteBreakerReplayStep> steps = _breakerResult.Steps;
                if (idx <= 0 || steps.Count == 0)
                {
                    return null;
                }

                int clamped = Math.Min(idx, steps.Count);
                return steps[clamped - 1];
            }
        }

        public static string ToSubSectionToken(TelemetrySubSection section)
        {
            return section switch
            {
                TelemetrySubSection.Compare => "compare",
                TelemetrySubSection.Breakers => "breakers",
                TelemetrySubSection.AuditAdoption => "audit",
                TelemetrySubSection.AgentChat => "chat",
                TelemetrySubSection.RecentPasses => "recent-passes",
                _ => "trends"
            };
        }

        public static TelemetrySubSection ParseSubSectionToken(string? token)
        {
            return (token ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "compare" or "comparison" => TelemetrySubSection.Compare,
                "breakers" or "breaker" or "circuit-breakers" => TelemetrySubSection.Breakers,
                "audit" or "audit-adoption" or "cross-audit" => TelemetrySubSection.AuditAdoption,
                "chat" or "agent-chat" => TelemetrySubSection.AgentChat,
                "recent" or "recent-passes" or "passes" => TelemetrySubSection.RecentPasses,
                _ => TelemetrySubSection.Trends
            };
        }

        public static string GetSubSectionLabel(TelemetrySubSection section)
        {
            return section switch
            {
                TelemetrySubSection.Compare => "Compare",
                TelemetrySubSection.Breakers => "Circuit Breakers",
                TelemetrySubSection.AuditAdoption => "Cross-Audit & Adoption",
                TelemetrySubSection.AgentChat => "Agent Chat",
                TelemetrySubSection.RecentPasses => "Recent Passes",
                _ => "Trends"
            };
        }

        public static string ToCompareDimensionToken(TelemetryCompareDimension dimension)
        {
            return dimension switch
            {
                TelemetryCompareDimension.Plugin => "plugin",
                TelemetryCompareDimension.Agent => "agent",
                TelemetryCompareDimension.Model => "model",
                TelemetryCompareDimension.ComplexityBand => "complexity",
                TelemetryCompareDimension.Repo => "repo",
                _ => "canon"
            };
        }

        public static TelemetryCompareDimension ParseCompareDimensionToken(string? token)
        {
            return (token ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "plugin" or "plugin-version" => TelemetryCompareDimension.Plugin,
                "agent" or "provider" => TelemetryCompareDimension.Agent,
                "model" => TelemetryCompareDimension.Model,
                "complexity" or "complexity-band" or "complexityband" => TelemetryCompareDimension.ComplexityBand,
                "repo" or "project" => TelemetryCompareDimension.Repo,
                _ => TelemetryCompareDimension.Canon
            };
        }

        public static string GetCompareDimensionLabel(TelemetryCompareDimension dimension)
        {
            return dimension switch
            {
                TelemetryCompareDimension.Plugin => "Plugin version",
                TelemetryCompareDimension.Agent => "Provider",
                TelemetryCompareDimension.Model => "Model",
                TelemetryCompareDimension.ComplexityBand => "Complexity band",
                TelemetryCompareDimension.Repo => "Project",
                _ => "Canon version"
            };
        }

        public static IReadOnlyList<string> BuildWebExportArguments(TelemetryTimeWindow window)
        {
            int? days = TelemetryFilter.GetWindowDays(window);
            if (!days.HasValue)
            {
                return new[] { "charts", "-Since", "all" };
            }

            return new[] { "charts", "-Days", days.Value.ToString(CultureInfo.InvariantCulture) };
        }

        public static IReadOnlyList<string> BuildProjectStatsArguments()
        {
            return new[] { "project-stats", "-NoOpen", "-Json" };
        }

        public async Task RefreshAllAsync(CancellationToken ct = default)
        {
            if (_disposed)
            {
                return;
            }

            _isBusy = true;
            RaiseStateChanged();

            try
            {
                string portfolioRoot = _dataService.PortfolioRoot ?? string.Empty;
                DateTimeOffset now = _clock();

                TelemetryStoreLoadResult loadResult = _runStore.Load(portfolioRoot);
                RouteBreakerSettings breakerSettings = RouteBreakerSettings.LoadFromPortfolio(portfolioRoot);
                CrossAuditSnapshot crossAudit = _crossAuditService.ReadCrossAuditSnapshot(portfolioRoot);
                OwnProgramsAdoptionSnapshot adoption = _crossAuditService.ReadOwnProgramsAdoption(portfolioRoot);

                IReadOnlyList<PortfolioRepoItem> repos = _availableChatRepos;
                try
                {
                    IReadOnlyList<PortfolioRepoItem> fetched = await _dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
                    if (fetched != null)
                    {
                        repos = fetched;
                    }
                }
                catch (NotSupportedException)
                {
                    // Partial or stub data services may leave repository listing unimplemented.
                }

                lock (_sync)
                {
                    _allRuns = loadResult.Runs;
                    _malformedRunLinesSkipped = loadResult.MalformedLinesSkipped;
                    _breakerSettings = breakerSettings;
                    _breakerResult = _breakerEngine.EvaluateLive(_allRuns, _breakerSettings, now);
                    if (_breakerReplayFollowLive || _breakerReplayIndex > _breakerResult.StepCount)
                    {
                        _breakerReplayIndex = _breakerResult.StepCount;
                    }

                    _displayedBreakerRoutes = ComputeDisplayedBreakerRoutesLocked();
                    _crossAuditSnapshot = crossAudit;
                    _filteredAuditItems = FilterAuditItemsLocked();
                    _adoptionSnapshot = adoption;

                    ApplyChatRepositoriesLocked(repos);
                    RecomputeAnalyticsLocked(now);
                    _chatSnapshot = ReadChatSnapshotLocked(now);
                    _lastRefreshedAtUtc = now.ToUniversalTime();
                }
            }
            finally
            {
                _isBusy = false;
                RaiseStateChanged();
            }
        }

        public void SetActiveSubSection(TelemetrySubSection section)
        {
            bool changed;
            lock (_sync)
            {
                changed = _activeSubSection != section;
                _activeSubSection = section;
            }

            if (changed)
            {
                RaiseStateChanged();
            }
        }

        public void SetTimeWindow(TelemetryTimeWindow window)
        {
            lock (_sync)
            {
                if (_filter.Window == window)
                {
                    return;
                }

                _filter = new TelemetryFilter
                {
                    Window = window,
                    RepoKey = _filter.RepoKey,
                    ProviderKey = _filter.ProviderKey
                };
                RecomputeAnalyticsLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetRepoFilter(string? repoKey)
        {
            string? clean = string.IsNullOrWhiteSpace(repoKey) ? null : repoKey.Trim();
            lock (_sync)
            {
                if (string.Equals(_filter.RepoKey, clean, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _filter = new TelemetryFilter
                {
                    Window = _filter.Window,
                    RepoKey = clean,
                    ProviderKey = _filter.ProviderKey
                };
                RecomputeAnalyticsLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetProviderFilter(string? providerKey)
        {
            string? clean = string.IsNullOrWhiteSpace(providerKey) ? null : providerKey.Trim();
            lock (_sync)
            {
                if (string.Equals(_filter.ProviderKey, clean, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _filter = new TelemetryFilter
                {
                    Window = _filter.Window,
                    RepoKey = _filter.RepoKey,
                    ProviderKey = clean
                };
                RecomputeAnalyticsLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void ClearTrendsFilters()
        {
            lock (_sync)
            {
                if (!_filter.HasRepoFilter && !_filter.HasProviderFilter)
                {
                    return;
                }

                _filter = new TelemetryFilter
                {
                    Window = _filter.Window,
                    RepoKey = null,
                    ProviderKey = null
                };
                RecomputeAnalyticsLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetCompareDimension(TelemetryCompareDimension dimension)
        {
            lock (_sync)
            {
                if (_compareDimension == dimension)
                {
                    return;
                }

                _compareDimension = dimension;
                _compareResult = _analyticsEngine.CompareRuns(_allRuns, _compareDimension, _filter, _clock());
            }

            RaiseStateChanged();
        }

        public void SetBreakerReplayIndex(int index)
        {
            lock (_sync)
            {
                int max = _breakerResult.StepCount;
                int clamped = Math.Clamp(index, 0, max);
                bool followLive = clamped >= max;
                if (clamped == _breakerReplayIndex && followLive == _breakerReplayFollowLive)
                {
                    return;
                }

                _breakerReplayIndex = clamped;
                _breakerReplayFollowLive = followLive;
                _displayedBreakerRoutes = ComputeDisplayedBreakerRoutesLocked();
            }

            RaiseStateChanged();
        }

        public void StepBreakerReplay(int delta)
        {
            int target;
            lock (_sync)
            {
                target = _breakerReplayIndex + delta;
            }

            SetBreakerReplayIndex(target);
        }

        public void SetAuditQueueFilter(CrossAuditQueueFilter filter)
        {
            lock (_sync)
            {
                if (_auditQueueFilter == filter)
                {
                    return;
                }

                _auditQueueFilter = filter;
                _filteredAuditItems = FilterAuditItemsLocked();
            }

            RaiseStateChanged();
        }

        public void SetChatRepositories(IReadOnlyList<PortfolioRepoItem>? repositories)
        {
            lock (_sync)
            {
                ApplyChatRepositoriesLocked(repositories ?? Array.Empty<PortfolioRepoItem>());
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SelectChatRepo(string? repoKey)
        {
            string clean = (repoKey ?? string.Empty).Trim();
            lock (_sync)
            {
                if (string.Equals(_selectedChatRepoKey, clean, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _selectedChatRepoKey = clean;
                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = _chatFilter.Stream,
                    Ticket = null,
                    Agent = null,
                    Kind = null,
                    IncludeExpired = _chatFilter.IncludeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetChatStreamFilter(AgentChatStreamKind? stream)
        {
            lock (_sync)
            {
                if (_chatFilter.Stream == stream)
                {
                    return;
                }

                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = stream,
                    Ticket = _chatFilter.Ticket,
                    Agent = _chatFilter.Agent,
                    Kind = _chatFilter.Kind,
                    IncludeExpired = _chatFilter.IncludeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetChatTicketFilter(string? ticket)
        {
            string? clean = string.IsNullOrWhiteSpace(ticket) ? null : ticket.Trim();
            lock (_sync)
            {
                if (string.Equals(_chatFilter.Ticket, clean, StringComparison.Ordinal))
                {
                    return;
                }

                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = _chatFilter.Stream,
                    Ticket = clean,
                    Agent = _chatFilter.Agent,
                    Kind = _chatFilter.Kind,
                    IncludeExpired = _chatFilter.IncludeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetChatAgentFilter(string? agent)
        {
            string? clean = string.IsNullOrWhiteSpace(agent) ? null : agent.Trim();
            lock (_sync)
            {
                if (string.Equals(_chatFilter.Agent, clean, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = _chatFilter.Stream,
                    Ticket = _chatFilter.Ticket,
                    Agent = clean,
                    Kind = _chatFilter.Kind,
                    IncludeExpired = _chatFilter.IncludeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetChatKindFilter(string? kind)
        {
            string? clean = string.IsNullOrWhiteSpace(kind) ? null : kind.Trim();
            lock (_sync)
            {
                if (string.Equals(_chatFilter.Kind, clean, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = _chatFilter.Stream,
                    Ticket = _chatFilter.Ticket,
                    Agent = _chatFilter.Agent,
                    Kind = clean,
                    IncludeExpired = _chatFilter.IncludeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void SetChatIncludeExpired(bool includeExpired)
        {
            lock (_sync)
            {
                if (_chatFilter.IncludeExpired == includeExpired)
                {
                    return;
                }

                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = _chatFilter.Stream,
                    Ticket = _chatFilter.Ticket,
                    Agent = _chatFilter.Agent,
                    Kind = _chatFilter.Kind,
                    IncludeExpired = includeExpired
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void ClearChatFilters()
        {
            lock (_sync)
            {
                _chatFilter = new AgentChatFilter
                {
                    RepoKey = _selectedChatRepoKey,
                    Stream = null,
                    Ticket = null,
                    Agent = null,
                    Kind = null,
                    IncludeExpired = false
                };
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public void RefreshAgentChatSnapshot()
        {
            lock (_sync)
            {
                _chatSnapshot = ReadChatSnapshotLocked(_clock());
            }

            RaiseStateChanged();
        }

        public async Task<PortfolioCliResult> ExportWebReportAsync(CancellationToken ct = default)
        {
            if (_isExportingWebReport)
            {
                return new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = "A web report export is already running."
                };
            }

            IReadOnlyList<string> args = BuildWebExportArguments(_filter.Window);
            string preview = "pq " + string.Join(" ", args);
            _isExportingWebReport = true;
            RaiseStateChanged();

            try
            {
                PortfolioCliResult result = await _dataService.RunPqCommandAsync(args, ct).ConfigureAwait(false);
                string message = result.Success
                    ? (string.IsNullOrWhiteSpace(result.Message) ? "Web telemetry report exported." : result.Message)
                    : (string.IsNullOrWhiteSpace(result.Message) ? $"Web report export failed (exit {result.ExitCode})." : result.Message);

                RecordFeedback(result.Success, message, string.IsNullOrWhiteSpace(result.CommandPreview) ? preview : result.CommandPreview);
                return result;
            }
            catch (Exception ex)
            {
                var failed = new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = ex.Message,
                    CommandPreview = preview
                };
                RecordFeedback(false, $"Web report export failed: {ex.Message}", preview);
                return failed;
            }
            finally
            {
                _isExportingWebReport = false;
                RaiseStateChanged();
            }
        }

        public async Task<PortfolioCliResult> ExportProjectStatsReportAsync(CancellationToken ct = default)
        {
            if (_isExportingProjectStats)
            {
                return new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = "A project statistics report is already running."
                };
            }

            IReadOnlyList<string> args = BuildProjectStatsArguments();
            string preview = "pq " + string.Join(" ", args);
            _isExportingProjectStats = true;
            RaiseStateChanged();

            try
            {
                PortfolioCliResult result = await _dataService.RunPqCommandAsync(args, ct).ConfigureAwait(false);
                string commandPreview = string.IsNullOrWhiteSpace(result.CommandPreview) ? preview : result.CommandPreview;
                if (!result.Success)
                {
                    string errMsg = string.IsNullOrWhiteSpace(result.Message)
                        ? $"Project statistics failed (exit {result.ExitCode})."
                        : $"Project statistics failed: {result.Message}";
                    RecordFeedback(false, errMsg, commandPreview);
                    return result;
                }

                string rawOutput = (result.Output ?? string.Empty).Trim();
                if (rawOutput.Length == 0)
                {
                    const string emptyMsg = "Project statistics returned empty output.";
                    RecordFeedback(false, emptyMsg, commandPreview);
                    return new PortfolioCliResult
                    {
                        ExitCode = 1,
                        Output = result.Output ?? string.Empty,
                        ErrorOutput = emptyMsg,
                        CommandPreview = commandPreview
                    };
                }

                string htmlPath = string.Empty;
                int projects = 0;
                int skipped = 0;
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(rawOutput);
                    JsonElement root = doc.RootElement;
                    if (root.ValueKind != JsonValueKind.Object)
                    {
                        const string notObjMsg = "Project statistics output could not be parsed: expected JSON object.";
                        RecordFeedback(false, notObjMsg, commandPreview);
                        return new PortfolioCliResult
                        {
                            ExitCode = 1,
                            Output = result.Output ?? string.Empty,
                            ErrorOutput = notObjMsg,
                            CommandPreview = commandPreview
                        };
                    }

                    if (root.TryGetProperty("report", out JsonElement reportProp) && reportProp.ValueKind == JsonValueKind.String)
                    {
                        htmlPath = (reportProp.GetString() ?? string.Empty).Trim();
                    }
                    if (root.TryGetProperty("projects", out JsonElement projectsProp) && projectsProp.ValueKind == JsonValueKind.Array)
                    {
                        projects = projectsProp.GetArrayLength();
                    }
                    if (root.TryGetProperty("skipped", out JsonElement skippedProp) && skippedProp.ValueKind == JsonValueKind.Array)
                    {
                        skipped = skippedProp.GetArrayLength();
                    }
                }
                catch (Exception ex)
                {
                    string parseMsg = $"Project statistics output could not be parsed: {ex.Message}";
                    RecordFeedback(false, parseMsg, commandPreview);
                    return new PortfolioCliResult
                    {
                        ExitCode = 1,
                        Output = result.Output ?? string.Empty,
                        ErrorOutput = parseMsg,
                        CommandPreview = commandPreview
                    };
                }

                if (string.IsNullOrWhiteSpace(htmlPath))
                {
                    const string noPathMsg = "Project statistics did not return a report path.";
                    RecordFeedback(false, noPathMsg, commandPreview);
                    return new PortfolioCliResult
                    {
                        ExitCode = 1,
                        Output = result.Output ?? string.Empty,
                        ErrorOutput = noPathMsg,
                        CommandPreview = commandPreview
                    };
                }

                if (!File.Exists(htmlPath))
                {
                    string missingMsg = $"Project statistics report file was not created: {htmlPath}";
                    RecordFeedback(false, missingMsg, commandPreview);
                    return new PortfolioCliResult
                    {
                        ExitCode = 1,
                        Output = result.Output ?? string.Empty,
                        ErrorOutput = missingMsg,
                        CommandPreview = commandPreview
                    };
                }

                string? openErr = _reportOpener(htmlPath);
                if (!string.IsNullOrEmpty(openErr))
                {
                    string openFailMsg = $"Cannot open project statistics ({htmlPath}): {openErr}";
                    RecordFeedback(false, openFailMsg, commandPreview);
                    return new PortfolioCliResult
                    {
                        ExitCode = 1,
                        Output = result.Output ?? string.Empty,
                        ErrorOutput = openFailMsg,
                        CommandPreview = commandPreview
                    };
                }

                string okMsg = $"Opened project statistics: {htmlPath} ({projects} projects, {skipped} skipped)";
                RecordFeedback(true, okMsg, commandPreview);
                return result;
            }
            catch (Exception ex)
            {
                var failed = new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = ex.Message,
                    CommandPreview = preview
                };
                RecordFeedback(false, $"Project statistics failed: {ex.Message}", preview);
                return failed;
            }
            finally
            {
                _isExportingProjectStats = false;
                RaiseStateChanged();
            }
        }

        private static string? OpenReportWithDefaultApp(string path)
        {
            try
            {
                Process.Start(new ProcessStartInfo { FileName = path, UseShellExecute = true })?.Dispose();
                return null;
            }
            catch (Exception ex)
            {
                return ex.Message;
            }
        }

        public async Task<PortfolioCliResult> SetCrossAuditEnabledAsync(bool enabled, CancellationToken ct = default)
        {
            if (_isMutatingCrossAudit)
            {
                return new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = "Another cross-audit command is already running."
                };
            }

            string preview = "pq " + string.Join(" ", CrossAuditAdoptionService.BuildSetCrossAuditEnabledArguments(enabled));
            _isMutatingCrossAudit = true;
            RaiseStateChanged();

            try
            {
                PortfolioCliResult result = await _crossAuditService.SetCrossAuditEnabledAsync(enabled, ct).ConfigureAwait(false);
                if (result.Success)
                {
                    CrossAuditSnapshot refreshed = _crossAuditService.ReadCrossAuditSnapshot(_dataService.PortfolioRoot);
                    lock (_sync)
                    {
                        _crossAuditSnapshot = refreshed;
                        _filteredAuditItems = FilterAuditItemsLocked();
                    }
                }

                string stateWord = enabled ? "enabled" : "disabled";
                string msg = result.Success
                    ? $"Cross-model audit {stateWord}."
                    : (string.IsNullOrWhiteSpace(result.Message) ? $"Could not change cross-model audit (exit {result.ExitCode})." : result.Message);
                RecordFeedback(result.Success, msg, string.IsNullOrWhiteSpace(result.CommandPreview) ? preview : result.CommandPreview);
                return result;
            }
            catch (Exception ex)
            {
                var failed = new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = ex.Message,
                    CommandPreview = preview
                };
                RecordFeedback(false, $"Cross-model audit toggle failed: {ex.Message}", preview);
                return failed;
            }
            finally
            {
                _isMutatingCrossAudit = false;
                RaiseStateChanged();
            }
        }

        public async Task<PortfolioCliResult> RequeueCrossAuditTicketAsync(string repo, string id, CancellationToken ct = default)
        {
            if (_isMutatingCrossAudit)
            {
                return new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = "Another cross-audit command is already running."
                };
            }

            string preview = "pq " + string.Join(" ", CrossAuditAdoptionService.BuildRequeueTicketArguments(repo, id));
            _isMutatingCrossAudit = true;
            RaiseStateChanged();

            try
            {
                PortfolioCliResult result = await _crossAuditService.RequeueTicketAsync(repo, id, ct).ConfigureAwait(false);
                if (result.Success)
                {
                    CrossAuditSnapshot refreshed = _crossAuditService.ReadCrossAuditSnapshot(_dataService.PortfolioRoot);
                    lock (_sync)
                    {
                        _crossAuditSnapshot = refreshed;
                        _filteredAuditItems = FilterAuditItemsLocked();
                    }
                }

                string target = string.Concat((repo ?? string.Empty).Trim(), ":", (id ?? string.Empty).Trim());
                string msg = result.Success
                    ? $"Re-queued {target} for cross-model audit."
                    : (string.IsNullOrWhiteSpace(result.Message) ? $"Could not re-queue {target} (exit {result.ExitCode})." : result.Message);
                RecordFeedback(result.Success, msg, string.IsNullOrWhiteSpace(result.CommandPreview) ? preview : result.CommandPreview);
                return result;
            }
            catch (Exception ex)
            {
                var failed = new PortfolioCliResult
                {
                    ExitCode = 1,
                    ErrorOutput = ex.Message,
                    CommandPreview = preview
                };
                RecordFeedback(false, $"Re-queue failed: {ex.Message}", preview);
                return failed;
            }
            finally
            {
                _isMutatingCrossAudit = false;
                RaiseStateChanged();
            }
        }

        public void Dispose()
        {
            _disposed = true;
        }

        private void RecomputeAnalyticsLocked(DateTimeOffset now)
        {
            _trendsSnapshot = _analyticsEngine.ComputeTrends(_allRuns, _filter, now);
            _compareResult = _analyticsEngine.CompareRuns(_allRuns, _compareDimension, _filter, now);
        }

        private IReadOnlyList<RouteBreakerRouteState> ComputeDisplayedBreakerRoutesLocked()
        {
            IReadOnlyList<RouteBreakerReplayStep> steps = _breakerResult.Steps;
            if (steps.Count == 0)
            {
                return _breakerResult.Routes;
            }

            if (_breakerReplayIndex <= 0)
            {
                var initial = new List<RouteBreakerRouteState>(_breakerResult.Routes.Count);
                for (int i = 0; i < _breakerResult.Routes.Count; i++)
                {
                    RouteBreakerRouteState r = _breakerResult.Routes[i];
                    initial.Add(new RouteBreakerRouteState
                    {
                        Agent = r.Agent,
                        Model = r.Model,
                        RouteKey = r.RouteKey,
                        RouteLabel = r.RouteLabel,
                        Status = RouteBreakerStatus.Open,
                        WindowCapacity = _breakerSettings.Window
                    });
                }

                return initial;
            }

            int stepPos = Math.Min(_breakerReplayIndex, steps.Count) - 1;
            return steps[stepPos].RouteStatesAtStep;
        }

        private IReadOnlyList<CrossAuditEntry> FilterAuditItemsLocked()
        {
            return _auditQueueFilter switch
            {
                CrossAuditQueueFilter.Pending => _crossAuditSnapshot.PendingItems,
                CrossAuditQueueFilter.Skipped => _crossAuditSnapshot.SkippedItems,
                CrossAuditQueueFilter.Capped => _crossAuditSnapshot.CappedItems,
                _ => _crossAuditSnapshot.AllItems
            };
        }

        private void ApplyChatRepositoriesLocked(IReadOnlyList<PortfolioRepoItem> repos)
        {
            _availableChatRepos = repos;
            if (repos.Count == 0)
            {
                return;
            }

            bool found = false;
            if (!string.IsNullOrWhiteSpace(_selectedChatRepoKey))
            {
                for (int i = 0; i < repos.Count; i++)
                {
                    if (string.Equals(repos[i].Key, _selectedChatRepoKey, StringComparison.OrdinalIgnoreCase))
                    {
                        _selectedChatRepoKey = repos[i].Key;
                        found = true;
                        break;
                    }
                }
            }

            if (!found)
            {
                _selectedChatRepoKey = repos[0].Key;
            }
        }

        private AgentChatSnapshot ReadChatSnapshotLocked(DateTimeOffset now)
        {
            string repoPath = string.Empty;
            string repoKey = _selectedChatRepoKey;
            for (int i = 0; i < _availableChatRepos.Count; i++)
            {
                PortfolioRepoItem repo = _availableChatRepos[i];
                if (string.Equals(repo.Key, repoKey, StringComparison.OrdinalIgnoreCase))
                {
                    repoPath = repo.Path;
                    repoKey = repo.Key;
                    break;
                }
            }

            var applied = new AgentChatFilter
            {
                RepoKey = repoKey,
                Stream = _chatFilter.Stream,
                Ticket = _chatFilter.Ticket,
                Agent = _chatFilter.Agent,
                Kind = _chatFilter.Kind,
                IncludeExpired = _chatFilter.IncludeExpired
            };
            _chatFilter = applied;

            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return new AgentChatSnapshot
                {
                    RepoKey = repoKey,
                    EvaluatedAtUtc = now.ToUniversalTime(),
                    AppliedFilter = applied,
                    TrustNotice = AgentChatSnapshot.DefaultTrustNotice
                };
            }

            return _chatService.ReadSnapshot(repoKey, repoPath, applied, now);
        }

        private void RecordFeedback(bool success, string message, string commandPreview)
        {
            var feedback = new TelemetryActionFeedback
            {
                Success = success,
                Message = message,
                CommandPreview = commandPreview,
                TimestampUtc = _clock().ToUniversalTime()
            };

            lock (_sync)
            {
                _lastFeedback = feedback;
            }

            ActionFeedbackRaised?.Invoke(this, feedback);
        }

        private void RaiseStateChanged()
        {
            if (!_disposed)
            {
                StateChanged?.Invoke(this, EventArgs.Empty);
            }
        }
    }
}
