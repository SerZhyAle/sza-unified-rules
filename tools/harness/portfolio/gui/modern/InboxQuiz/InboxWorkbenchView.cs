#nullable enable
// CANONR-1035 (child 5/6 of CANONR-0937): composite 5-tab Inbox & Quiz Workbench pure-.NET
// controller plus WPF + Sza.UiKit 0.19.1 host view. Coordinates Spec Approvals, Questions,
// Owner Actions, Manual Tests, and External & Stalled tabs with live count badges, shared
// project/age/priority/search filters, Impact (default) / Oldest / Project sort chips,
// non-color confirmation toast banner, F5 refresh, calm empty states, and Ctrl+1..5 / Ctrl+F / Esc
// keyboard shortcuts. Zero hex colors, zero WinForms, zero network APIs, zero timers.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;
#if !PQSHELL_INBOX_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.InboxQuiz
{
    public enum InboxWorkbenchShortcutAction
    {
        None = 0,
        SelectTab = 1,
        FocusSearch = 2,
        ClearFiltersOrToast = 3,
        Refresh = 4,
    }

    public sealed class InboxTabBadgeInfo
    {
        public InboxTabKind Tab { get; init; }
        public string Title { get; init; } = string.Empty;
        public int Count { get; init; }
        public string BadgeText => string.Format(CultureInfo.InvariantCulture, "{0} ({1})", Title, Count);
        public string Shortcut { get; init; } = string.Empty;
        public bool IsActive { get; init; }
        public string EmptyTitle { get; init; } = string.Empty;
        public string EmptyDetail { get; init; } = string.Empty;
    }

    public sealed class InboxToastState
    {
        public static InboxToastState Empty { get; } = new InboxToastState();

        public bool IsVisible { get; init; }
        public InboxToastKind Kind { get; init; } = InboxToastKind.Info;
        public string PrefixBadge { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public DateTimeOffset? RaisedAtUtc { get; init; }

        public string DisplayText
        {
            get
            {
                if (!IsVisible) return string.Empty;
                string prefix = string.IsNullOrEmpty(PrefixBadge) ? "[INFO]" : PrefixBadge;
                return !string.IsNullOrWhiteSpace(TicketRef)
                    ? $"{prefix} {TicketRef} - {Message}"
                    : $"{prefix} {Message}";
            }
        }
    }

    /// <summary>
    /// Pure-.NET coordinator for the 5-tab Inbox &amp; Quiz Workbench. Synchronizes live tab counts,
    /// shared filters, Impact/Oldest/Project sort chips, confirmation toast feedback, calm empty
    /// states, keyboard shortcuts, and persistent <see cref="InboxQuizPreferencesRecord"/> state.
    /// </summary>
    public sealed class InboxWorkbenchController : IDisposable
    {
        private static readonly InboxTabKind[] OrderedTabs =
        {
            InboxTabKind.SpecApprovals,
            InboxTabKind.Questions,
            InboxTabKind.OwnerActions,
            InboxTabKind.ManualTests,
            InboxTabKind.ExternalAndStalled,
        };

        private static readonly InboxSortMode[] OrderedSortModes =
        {
            InboxSortMode.Impact,
            InboxSortMode.Oldest,
            InboxSortMode.Project,
        };

        private readonly string _portfolioRoot;
        private readonly InboxQuizScanner _scanner;
        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly Action<InboxQuizPreferencesRecord>? _onPreferencesChanged;
        private readonly Func<DateTimeOffset> _clockUtc;
        private readonly InboxFilterCriteria _filter;

        private InboxTabKind _activeTab;
        private InboxWorkbenchSnapshot _sourceSnapshot;
        private InboxWorkbenchSnapshot _currentSnapshot;
        private InboxTabCounts _currentCounts = new InboxTabCounts();
        private InboxToastState _currentToast = InboxToastState.Empty;
        private string[] _availableProjects = Array.Empty<string>();
        private bool _isRefreshing;
        private bool _syncingPlatform;
        private bool _disposed;

        public InboxWorkbenchController(
            string portfolioRoot,
            InboxQuizScanner? scanner,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            InboxQuizPreferencesRecord? initialPreferences = null,
            Action<InboxQuizPreferencesRecord>? onPreferencesChanged = null,
            Func<DateTimeOffset>? clockUtc = null)
        {
            _portfolioRoot = portfolioRoot ?? string.Empty;
            _clockUtc = clockUtc ?? (() => DateTimeOffset.UtcNow);
            _scanner = scanner ?? new InboxQuizScanner(_clockUtc);
            _decisionService = decisionService ?? throw new ArgumentNullException(nameof(decisionService));
            _hooks = hooks ?? InboxQuizHooks.Empty;
            _onPreferencesChanged = onPreferencesChanged;

            InboxQuizPreferencesRecord normalizedPrefs = ModernUiStateStore.NormalizeInboxQuiz(initialPreferences);
            _activeTab = ParseTabKind(normalizedPrefs.LastTab);
            _filter = new InboxFilterCriteria
            {
                SortMode = ParseSortMode(normalizedPrefs.DefaultSort),
                Platform = ParsePlatform(normalizedPrefs.PlatformFilter),
            };

            _sourceSnapshot = new InboxWorkbenchSnapshot
            {
                PortfolioRoot = _portfolioRoot,
                CapturedAtUtc = _clockUtc(),
                AppliedFilter = CloneFilter(_filter),
            };
            _currentSnapshot = _sourceSnapshot;

            ApprovalsController = new SpecApprovalsTabController(_decisionService, _hooks);
            QuestionsController = new InteractiveQuestionsTabController(_decisionService, _hooks);
            OwnerActionsController = new OwnerActionsTabController(_decisionService, _hooks);
            ManualTestsController = new ManualTestsTabController(_decisionService, _hooks);
            ExternalAndStalledController = new ExternalAndStalledTabController(_decisionService, _hooks);

            _syncingPlatform = true;
            try { ManualTestsController.SetPlatformFilter(_filter.Platform); }
            finally { _syncingPlatform = false; }

            SubscribeChildEvents();
        }

        public event EventHandler? StateChanged;
        public event EventHandler<InboxTabKind>? ActiveTabChanged;
        public event EventHandler<InboxWorkbenchSnapshot>? SnapshotChanged;
        public event EventHandler<InboxTabCounts>? CountsChanged;
        public event EventHandler<InboxToastState>? ToastChanged;

        public string PortfolioRoot => _portfolioRoot;
        public InboxQuizScanner Scanner => _scanner;
        public InboxQuizDecisionService DecisionService => _decisionService;
        public InboxQuizHooks Hooks => _hooks;

        public SpecApprovalsTabController ApprovalsController { get; }
        public InteractiveQuestionsTabController QuestionsController { get; }
        public OwnerActionsTabController OwnerActionsController { get; }
        public ManualTestsTabController ManualTestsController { get; }
        public ExternalAndStalledTabController ExternalAndStalledController { get; }

        public InboxTabKind ActiveTab => _activeTab;
        public InboxFilterCriteria Filter => _filter;
        public InboxSortMode SortMode => _filter.SortMode;
        public ManualTestPlatform PlatformFilter => _filter.Platform;
        public IReadOnlyList<string> AvailableProjects => _availableProjects;
        public InboxTabCounts CurrentCounts => _currentCounts;
        public InboxToastState CurrentToast => _currentToast;
        public bool IsRefreshing => _isRefreshing;

        public bool HasActiveFilters =>
            !string.IsNullOrWhiteSpace(_filter.ProjectKey)
            || _filter.AgeBucket != InboxAgeBucket.Any
            || _filter.MinAgeDays.HasValue
            || _filter.MaxAgeDays.HasValue
            || _filter.MinPriority.HasValue
            || _filter.Platform != ManualTestPlatform.All
            || !string.IsNullOrWhiteSpace(_filter.SearchText);

        public static IReadOnlyList<InboxTabKind> GetOrderedTabs() => OrderedTabs;
        public static IReadOnlyList<InboxSortMode> GetOrderedSortModes() => OrderedSortModes;

        public static string FormatToastPrefix(InboxToastKind kind) => kind switch
        {
            InboxToastKind.Success => "[OK]",
            InboxToastKind.Warning => "[WARN]",
            InboxToastKind.Error => "[ERR]",
            _ => "[INFO]",
        };

        public static (string Title, string Detail) GetCalmEmptyState(InboxTabKind tab, bool filtered)
        {
            if (filtered)
            {
                return (
                    "No items match the current filters.",
                    "Clear filters (Esc) or widen Project, Age, Priority, or search.");
            }
            return tab switch
            {
                InboxTabKind.SpecApprovals => ("No specifications waiting for approval.", "New APPROVE: proposals appear here one by one for individual review."),
                InboxTabKind.Questions => ("No open questions waiting for an answer.", "Shared and single Q: questions from waiting tickets appear here."),
                InboxTabKind.OwnerActions => ("No owner actions waiting.", "Owner-only DO: tasks grouped by sitting appear here when due."),
                InboxTabKind.ManualTests => ("No manual device tests waiting.", "Tickets in BlockNeedUserTest with Device check items appear here."),
                InboxTabKind.ExternalAndStalled => ("No external waits or stalled tickets.", "BlockExternal waits and idle, quarantined, dropped, or held tickets appear here."),
                _ => ("Nothing waiting.", "Press F5 to refresh."),
            };
        }

        public static string FormatTabTitle(InboxTabKind tab) => tab switch
        {
            InboxTabKind.SpecApprovals => "Spec Approvals",
            InboxTabKind.Questions => "Questions",
            InboxTabKind.OwnerActions => "Owner Actions",
            InboxTabKind.ManualTests => "Manual Tests",
            InboxTabKind.ExternalAndStalled => "External & Stalled",
            _ => "Spec Approvals",
        };

        public static string FormatTabShortcut(InboxTabKind tab) => tab switch
        {
            InboxTabKind.SpecApprovals => "Ctrl+1",
            InboxTabKind.Questions => "Ctrl+2",
            InboxTabKind.OwnerActions => "Ctrl+3",
            InboxTabKind.ManualTests => "Ctrl+4",
            InboxTabKind.ExternalAndStalled => "Ctrl+5",
            _ => string.Empty,
        };

        public static InboxTabKind ParseTabKind(string? raw) => ModernUiStateStore.NormalizeInboxQuizTab(raw) switch
        {
            ModernUiStateStore.InboxQuizTabQuestions => InboxTabKind.Questions,
            ModernUiStateStore.InboxQuizTabOwnerActions => InboxTabKind.OwnerActions,
            ModernUiStateStore.InboxQuizTabManualTests => InboxTabKind.ManualTests,
            ModernUiStateStore.InboxQuizTabExternalAndStalled => InboxTabKind.ExternalAndStalled,
            _ => InboxTabKind.SpecApprovals,
        };

        public static string FormatTabKind(InboxTabKind tab) => tab switch
        {
            InboxTabKind.Questions => ModernUiStateStore.InboxQuizTabQuestions,
            InboxTabKind.OwnerActions => ModernUiStateStore.InboxQuizTabOwnerActions,
            InboxTabKind.ManualTests => ModernUiStateStore.InboxQuizTabManualTests,
            InboxTabKind.ExternalAndStalled => ModernUiStateStore.InboxQuizTabExternalAndStalled,
            _ => ModernUiStateStore.InboxQuizTabSpecApprovals,
        };

        public static InboxSortMode ParseSortMode(string? raw) => ModernUiStateStore.NormalizeInboxQuizSort(raw) switch
        {
            ModernUiStateStore.InboxQuizSortOldest => InboxSortMode.Oldest,
            ModernUiStateStore.InboxQuizSortProject => InboxSortMode.Project,
            _ => InboxSortMode.Impact,
        };

        public static string FormatSortMode(InboxSortMode sort) => sort switch
        {
            InboxSortMode.Oldest => ModernUiStateStore.InboxQuizSortOldest,
            InboxSortMode.Project => ModernUiStateStore.InboxQuizSortProject,
            _ => ModernUiStateStore.InboxQuizSortImpact,
        };

        public static ManualTestPlatform ParsePlatform(string? raw) => ModernUiStateStore.NormalizeInboxQuizPlatformFilter(raw) switch
        {
            ModernUiStateStore.InboxQuizPlatformAndroid => ManualTestPlatform.Android,
            ModernUiStateStore.InboxQuizPlatformWindows => ManualTestPlatform.Windows,
            ModernUiStateStore.InboxQuizPlatformWeb => ManualTestPlatform.Web,
            ModernUiStateStore.InboxQuizPlatformOther => ManualTestPlatform.Other,
            _ => ManualTestPlatform.All,
        };

        public static string FormatPlatform(ManualTestPlatform platform) => platform switch
        {
            ManualTestPlatform.Android => ModernUiStateStore.InboxQuizPlatformAndroid,
            ManualTestPlatform.Windows => ModernUiStateStore.InboxQuizPlatformWindows,
            ManualTestPlatform.Web => ModernUiStateStore.InboxQuizPlatformWeb,
            ManualTestPlatform.Other => ModernUiStateStore.InboxQuizPlatformOther,
            _ => ModernUiStateStore.InboxQuizPlatformAll,
        };

        public InboxWorkbenchSnapshot Refresh(bool announceToast = false)
        {
            if (_disposed) return GetCurrentSnapshot();
            _isRefreshing = true;
            RaiseStateChanged();
            try
            {
                InboxWorkbenchSnapshot scanned = _scanner.Scan(_portfolioRoot, BuildScannerFilter());
                ApplyPreparedSnapshot(scanned, isSourceSnapshot: true);
                if (announceToast)
                {
                    ShowToast(InboxToastKind.Info, string.Format(CultureInfo.InvariantCulture, "Refreshed inbox: {0} waiting item(s).", _currentCounts.TotalWaiting));
                }
                return GetCurrentSnapshot();
            }
            finally
            {
                _isRefreshing = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxWorkbenchSnapshot> RefreshAsync(bool announceToast = false, CancellationToken ct = default)
        {
            if (_disposed) return GetCurrentSnapshot();
            _isRefreshing = true;
            RaiseStateChanged();
            try
            {
                InboxFilterCriteria scanFilter = BuildScannerFilter();
                InboxWorkbenchSnapshot scanned = await Task.Run(() => _scanner.Scan(_portfolioRoot, scanFilter), ct).ConfigureAwait(false);
                ApplyPreparedSnapshot(scanned, isSourceSnapshot: true);
                if (announceToast)
                {
                    ShowToast(InboxToastKind.Info, string.Format(CultureInfo.InvariantCulture, "Refreshed inbox: {0} waiting item(s).", _currentCounts.TotalWaiting));
                }
                return GetCurrentSnapshot();
            }
            catch (OperationCanceledException)
            {
                return GetCurrentSnapshot();
            }
            finally
            {
                _isRefreshing = false;
                RaiseStateChanged();
            }
        }

        public void ApplySnapshot(InboxWorkbenchSnapshot snapshot, bool isSourceSnapshot = true)
        {
            if (snapshot == null || _disposed) return;
            if (isSourceSnapshot)
            {
                _sourceSnapshot = snapshot;
                ApplyPreparedSnapshot(FilterAndSortInMemory(snapshot, _filter), isSourceSnapshot: false);
                return;
            }
            ApplyPreparedSnapshot(snapshot, isSourceSnapshot: false);
        }

        private void ApplyPreparedSnapshot(InboxWorkbenchSnapshot snapshot, bool isSourceSnapshot)
        {
            if (snapshot == null || _disposed) return;
            if (isSourceSnapshot) _sourceSnapshot = snapshot;
            _currentSnapshot = snapshot;

            if (snapshot.AvailableProjects != null && snapshot.AvailableProjects.Count > 0)
            {
                _availableProjects = snapshot.AvailableProjects
                    .Where(p => !string.IsNullOrWhiteSpace(p))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .OrderBy(p => p, StringComparer.OrdinalIgnoreCase)
                    .ToArray();
            }
            else if (isSourceSnapshot)
            {
                _availableProjects = CollectProjectsFromSnapshot(snapshot);
            }

            ApprovalsController.SetItems(snapshot.SpecApprovals);
            QuestionsController.SetGroups(snapshot.QuestionGroups);
            OwnerActionsController.SetSittings(snapshot.OwnerSittings);

            _syncingPlatform = true;
            try
            {
                ManualTestsController.SetPlatformFilter(_filter.Platform);
                ManualTestsController.SetItems(snapshot.ManualTests);
            }
            finally { _syncingPlatform = false; }

            ExternalAndStalledController.SetItems(snapshot.ExternalWaits, snapshot.StalledTickets);
            RecomputeLiveCounts(raiseEvent: true);
            SnapshotChanged?.Invoke(this, GetCurrentSnapshot());
            RaiseStateChanged();
        }

        public void SetActiveTab(InboxTabKind tab)
        {
            if (_activeTab == tab) return;
            _activeTab = tab;
            NotifyPreferencesChanged();
            ActiveTabChanged?.Invoke(this, _activeTab);
            RaiseStateChanged();
        }

        public void SetProjectFilter(string? projectKey)
        {
            string next = (projectKey ?? string.Empty).Trim();
            if (string.Equals(_filter.ProjectKey, next, StringComparison.OrdinalIgnoreCase)) return;
            _filter.ProjectKey = next;
            ReapplyFilterAndSort();
        }

        public void SetAgeFilter(InboxAgeBucket ageBucket)
        {
            if (_filter.AgeBucket == ageBucket) return;
            _filter.AgeBucket = ageBucket;
            ReapplyFilterAndSort();
        }

        public void SetPriorityFilter(int? minPriority)
        {
            if (_filter.MinPriority == minPriority) return;
            _filter.MinPriority = minPriority;
            ReapplyFilterAndSort();
        }

        public void SetPlatformFilter(ManualTestPlatform platform)
        {
            if (_filter.Platform == platform) return;
            _filter.Platform = platform;
            _syncingPlatform = true;
            try { ManualTestsController.SetPlatformFilter(platform); }
            finally { _syncingPlatform = false; }
            NotifyPreferencesChanged();
            RecomputeLiveCounts(raiseEvent: true);
            SnapshotChanged?.Invoke(this, GetCurrentSnapshot());
            RaiseStateChanged();
        }

        public void SetSearchText(string? searchText)
        {
            string next = searchText ?? string.Empty;
            if (string.Equals(_filter.SearchText, next, StringComparison.Ordinal)) return;
            _filter.SearchText = next;
            ReapplyFilterAndSort();
        }

        public void SetSortMode(InboxSortMode sortMode)
        {
            if (_filter.SortMode == sortMode) return;
            _filter.SortMode = sortMode;
            NotifyPreferencesChanged();
            ReapplyFilterAndSort();
        }

        public bool ClearFilters()
        {
            if (!HasActiveFilters) return false;
            bool platformChanged = _filter.Platform != ManualTestPlatform.All;
            _filter.ProjectKey = string.Empty;
            _filter.AgeBucket = InboxAgeBucket.Any;
            _filter.MinAgeDays = null;
            _filter.MaxAgeDays = null;
            _filter.MinPriority = null;
            _filter.Platform = ManualTestPlatform.All;
            _filter.SearchText = string.Empty;

            _syncingPlatform = true;
            try { ManualTestsController.ClearFilters(); }
            finally { _syncingPlatform = false; }

            if (platformChanged) NotifyPreferencesChanged();
            ReapplyFilterAndSort();
            return true;
        }

        public IReadOnlyList<InboxTabBadgeInfo> GetTabBadges()
        {
            bool filtered = HasActiveFilters;
            var badges = new List<InboxTabBadgeInfo>(OrderedTabs.Length);
            for (int i = 0; i < OrderedTabs.Length; i++)
            {
                InboxTabKind tab = OrderedTabs[i];
                int count = tab switch
                {
                    InboxTabKind.SpecApprovals => _currentCounts.SpecApprovals,
                    InboxTabKind.Questions => _currentCounts.Questions,
                    InboxTabKind.OwnerActions => _currentCounts.OwnerActions,
                    InboxTabKind.ManualTests => _currentCounts.ManualTests,
                    InboxTabKind.ExternalAndStalled => _currentCounts.ExternalAndStalled,
                    _ => 0,
                };
                (string emptyTitle, string emptyDetail) = GetCalmEmptyState(tab, filtered);
                badges.Add(new InboxTabBadgeInfo
                {
                    Tab = tab,
                    Title = FormatTabTitle(tab),
                    Count = count,
                    Shortcut = FormatTabShortcut(tab),
                    IsActive = _activeTab == tab,
                    EmptyTitle = emptyTitle,
                    EmptyDetail = emptyDetail,
                });
            }
            return badges;
        }

        public InboxWorkbenchSnapshot GetCurrentSnapshot()
        {
            return new InboxWorkbenchSnapshot
            {
                PortfolioRoot = !string.IsNullOrEmpty(_currentSnapshot.PortfolioRoot) ? _currentSnapshot.PortfolioRoot : _portfolioRoot,
                CapturedAtUtc = _currentSnapshot.CapturedAtUtc,
                AppliedFilter = CloneFilter(_filter),
                AvailableProjects = _availableProjects.ToArray(),
                SkippedRepos = _currentSnapshot.SkippedRepos.ToArray(),
                Counts = new InboxTabCounts
                {
                    SpecApprovals = _currentCounts.SpecApprovals,
                    Questions = _currentCounts.Questions,
                    QuestionTickets = _currentCounts.QuestionTickets,
                    OwnerActions = _currentCounts.OwnerActions,
                    DeferredOwnerActions = _currentCounts.DeferredOwnerActions,
                    ManualTests = _currentCounts.ManualTests,
                    ExternalWaits = _currentCounts.ExternalWaits,
                    StalledTickets = _currentCounts.StalledTickets,
                },
                SpecApprovals = ApprovalsController.Items.ToArray(),
                QuestionGroups = QuestionsController.Groups.ToArray(),
                OwnerSittings = OwnerActionsController.Sittings.ToArray(),
                ManualTests = ManualTestsController.Items.ToArray(),
                ExternalWaits = ExternalAndStalledController.ExternalWaits.ToArray(),
                StalledTickets = ExternalAndStalledController.StalledTickets.ToArray(),
            };
        }

        public void ShowToast(InboxToastKind kind, string message, string ticketRef = "")
        {
            string cleanMessage = (message ?? string.Empty).Trim();
            if (cleanMessage.Length == 0) return;
            _currentToast = new InboxToastState
            {
                IsVisible = true,
                Kind = kind,
                PrefixBadge = FormatToastPrefix(kind),
                TicketRef = (ticketRef ?? string.Empty).Trim(),
                Message = cleanMessage,
                RaisedAtUtc = _clockUtc(),
            };
            ToastChanged?.Invoke(this, _currentToast);
            RaiseStateChanged();
        }

        public bool DismissToast()
        {
            if (!_currentToast.IsVisible) return false;
            _currentToast = InboxToastState.Empty;
            ToastChanged?.Invoke(this, _currentToast);
            RaiseStateChanged();
            return true;
        }

        public InboxWorkbenchShortcutAction HandleShortcut(string keyName, bool ctrl, bool alt = false, bool shift = false)
        {
            string key = (keyName ?? string.Empty).Trim();
            if (key.Length == 0) return InboxWorkbenchShortcutAction.None;
            if (!ctrl && !alt && !shift && string.Equals(key, "F5", StringComparison.OrdinalIgnoreCase))
            {
                return InboxWorkbenchShortcutAction.Refresh;
            }
            if (ctrl && !alt && !shift)
            {
                switch (key.ToUpperInvariant())
                {
                    case "1": case "D1": case "NUMPAD1": SetActiveTab(InboxTabKind.SpecApprovals); return InboxWorkbenchShortcutAction.SelectTab;
                    case "2": case "D2": case "NUMPAD2": SetActiveTab(InboxTabKind.Questions); return InboxWorkbenchShortcutAction.SelectTab;
                    case "3": case "D3": case "NUMPAD3": SetActiveTab(InboxTabKind.OwnerActions); return InboxWorkbenchShortcutAction.SelectTab;
                    case "4": case "D4": case "NUMPAD4": SetActiveTab(InboxTabKind.ManualTests); return InboxWorkbenchShortcutAction.SelectTab;
                    case "5": case "D5": case "NUMPAD5": SetActiveTab(InboxTabKind.ExternalAndStalled); return InboxWorkbenchShortcutAction.SelectTab;
                    case "F": return InboxWorkbenchShortcutAction.FocusSearch;
                }
            }
            if (!ctrl && !alt && !shift
                && (string.Equals(key, "Escape", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(key, "Esc", StringComparison.OrdinalIgnoreCase)))
            {
                if (HasActiveFilters) { ClearFilters(); return InboxWorkbenchShortcutAction.ClearFiltersOrToast; }
                if (DismissToast()) return InboxWorkbenchShortcutAction.ClearFiltersOrToast;
            }
            return InboxWorkbenchShortcutAction.None;
        }

        public InboxQuizPreferencesRecord ExportPreferences(string viewMode = ModernUiStateStore.InboxQuizViewWorkbench) =>
            ModernUiStateStore.NormalizeInboxQuiz(new InboxQuizPreferencesRecord
            {
                DefaultSort = FormatSortMode(_filter.SortMode),
                LastTab = FormatTabKind(_activeTab),
                ViewMode = viewMode,
                PlatformFilter = FormatPlatform(_filter.Platform),
            });

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            UnsubscribeChildEvents();
            ApprovalsController.Dispose();
            QuestionsController.Dispose();
            OwnerActionsController.Dispose();
            ManualTestsController.Dispose();
            ExternalAndStalledController.Dispose();
        }

        private void ReapplyFilterAndSort()
        {
            if (!string.IsNullOrWhiteSpace(_portfolioRoot) && Directory.Exists(_portfolioRoot))
            {
                ApplyPreparedSnapshot(_scanner.Scan(_portfolioRoot, BuildScannerFilter()), isSourceSnapshot: false);
                return;
            }
            ApplyPreparedSnapshot(FilterAndSortInMemory(_sourceSnapshot, _filter), isSourceSnapshot: false);
        }

        private InboxFilterCriteria BuildScannerFilter()
        {
            InboxFilterCriteria clone = CloneFilter(_filter);
            clone.Platform = ManualTestPlatform.All;
            return clone;
        }

        private static InboxFilterCriteria CloneFilter(InboxFilterCriteria src) => new InboxFilterCriteria
        {
            ProjectKey = src.ProjectKey ?? string.Empty,
            AgeBucket = src.AgeBucket,
            MinAgeDays = src.MinAgeDays,
            MaxAgeDays = src.MaxAgeDays,
            MinPriority = src.MinPriority,
            Platform = src.Platform,
            SearchText = src.SearchText ?? string.Empty,
            SortMode = src.SortMode,
            IncludeDeferredOwnerActions = src.IncludeDeferredOwnerActions,
            IncludeNotYetDueOwnerActions = src.IncludeNotYetDueOwnerActions,
        };

        private static InboxWorkbenchSnapshot FilterAndSortInMemory(InboxWorkbenchSnapshot source, InboxFilterCriteria f)
        {
            List<SpecApprovalCardItem> approvals = SortItems(
                source.SpecApprovals.Where(a => MatchesFilter(f, a.Repo, a.AgeDays, a.Priority, a.TicketRef, a.Title, a.SummaryLine, a.OpenChoices)),
                f.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            List<SharedQuizQuestionGroup> questions = SortQuestions(
                source.QuestionGroups.Where(g => g.Items.Count > 0
                    ? g.Items.Any(item => MatchesFilter(f, item.Repo, item.AgeDays, item.Priority, item.TicketRef, item.Title, g.QuestionText, g.ShareKey))
                    : MatchesFilter(f, g.AffectedTickets.Count > 0 ? ExtractRepo(g.AffectedTickets[0]) : string.Empty, g.MaxAgeDays, g.MaxPriority, string.Join(" ", g.AffectedTickets), g.QuestionText, g.ShareKey, string.Empty)),
                f.SortMode).ToList();

            List<OwnerActionItem> ownerItems = source.OwnerSittings
                .SelectMany(s => s.Items)
                .Where(o => MatchesFilter(f, o.Repo, o.AgeDays, o.Priority, o.TicketRef, o.Title, o.PrimaryActionText, o.SittingKey))
                .ToList();

            var ownerSittings = new List<OwnerSittingGroup>();
            foreach (OwnerSittingInfo info in InboxQuizSpecParser.GetAllSittings())
            {
                List<OwnerActionItem> members = ownerItems.Where(i => i.SittingKind == info.Kind).ToList();
                if (members.Count == 0) continue;
                List<OwnerActionItem> sorted = SortItems(members, f.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();
                ownerSittings.Add(new OwnerSittingGroup
                {
                    SittingKind = info.Kind,
                    SittingKey = info.Key,
                    SittingTitle = info.Title,
                    Items = sorted,
                    TotalFreesCount = sorted.SelectMany(m => m.UnblockChain).Distinct(StringComparer.OrdinalIgnoreCase).Count(),
                    DeferredCount = sorted.Count(m => m.IsDeferred),
                    NotYetDueCount = sorted.Count(m => m.IsNotYetDue),
                    MaxPriority = sorted.Max(m => m.Priority),
                    MaxAgeDays = sorted.Max(m => m.AgeDays),
                });
            }
            ownerSittings = f.SortMode switch
            {
                InboxSortMode.Oldest => ownerSittings.OrderByDescending(g => g.MaxAgeDays).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
                InboxSortMode.Project => ownerSittings.OrderBy(g => g.Items[0].Repo, StringComparer.OrdinalIgnoreCase).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
                _ => ownerSittings.OrderByDescending(g => g.TotalFreesCount).ThenByDescending(g => g.MaxPriority).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
            };

            List<ManualDeviceTestItem> manualTests = SortItems(
                source.ManualTests.Where(m => MatchesFilter(f, m.Repo, m.AgeDays, m.Priority, m.TicketRef, m.Title, string.Join(" ", m.DeviceChecks), m.Platform.ToString())),
                f.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            List<ExternalWaitItem> externalWaits = SortItems(
                source.ExternalWaits.Where(w => MatchesFilter(f, w.Repo, w.AgeDays, w.Priority, w.TicketRef, w.Title, w.StatusNote, string.Join(" ", w.Targets.Select(t => t.Ref)))),
                f.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            List<StalledTicketItem> stalledTickets = SortItems(
                source.StalledTickets.Where(s => MatchesFilter(f, s.Repo, s.AgeDays, s.Priority, s.TicketRef, s.Title, s.Reason, s.StallKind.ToString())),
                f.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            return new InboxWorkbenchSnapshot
            {
                PortfolioRoot = source.PortfolioRoot,
                CapturedAtUtc = source.CapturedAtUtc,
                AppliedFilter = CloneFilter(f),
                AvailableProjects = source.AvailableProjects,
                SkippedRepos = source.SkippedRepos,
                Counts = new InboxTabCounts
                {
                    SpecApprovals = approvals.Count,
                    Questions = questions.Count,
                    QuestionTickets = questions.SelectMany(g => g.AffectedTickets).Distinct(StringComparer.OrdinalIgnoreCase).Count(),
                    OwnerActions = ownerItems.Count(o => !o.IsDeferred),
                    DeferredOwnerActions = source.Counts.DeferredOwnerActions,
                    ManualTests = manualTests.Count(m => f.Platform == ManualTestPlatform.All || m.Platform == f.Platform),
                    ExternalWaits = externalWaits.Count,
                    StalledTickets = stalledTickets.Count,
                },
                SpecApprovals = approvals,
                QuestionGroups = questions,
                OwnerSittings = ownerSittings,
                ManualTests = manualTests,
                ExternalWaits = externalWaits,
                StalledTickets = stalledTickets,
            };
        }

        private static bool MatchesFilter(InboxFilterCriteria f, string repo, double ageDays, int priority, string ticketRef, string title, string body, string extra)
        {
            if (!string.IsNullOrWhiteSpace(f.ProjectKey) && !string.Equals(repo, f.ProjectKey.Trim(), StringComparison.OrdinalIgnoreCase)) return false;
            if (f.AgeBucket == InboxAgeBucket.UnderOneDay && ageDays >= 1.0) return false;
            if (f.AgeBucket == InboxAgeBucket.OneToSevenDays && (ageDays < 1.0 || ageDays > 7.0)) return false;
            if (f.AgeBucket == InboxAgeBucket.OverSevenDays && ageDays <= 7.0) return false;
            if (f.AgeBucket == InboxAgeBucket.OverThirtyDays && ageDays <= 30.0) return false;
            if (f.MinAgeDays.HasValue && ageDays < f.MinAgeDays.Value) return false;
            if (f.MaxAgeDays.HasValue && ageDays > f.MaxAgeDays.Value) return false;
            if (f.MinPriority.HasValue && priority < f.MinPriority.Value) return false;
            if (!string.IsNullOrWhiteSpace(f.SearchText))
            {
                string q = f.SearchText.Trim();
                if (!ticketRef.Contains(q, StringComparison.OrdinalIgnoreCase) && !title.Contains(q, StringComparison.OrdinalIgnoreCase)
                    && !body.Contains(q, StringComparison.OrdinalIgnoreCase) && !extra.Contains(q, StringComparison.OrdinalIgnoreCase)
                    && !repo.Contains(q, StringComparison.OrdinalIgnoreCase)) return false;
            }
            return true;
        }

        private static IEnumerable<T> SortItems<T>(IEnumerable<T> src, InboxSortMode mode, Func<T, int> frees, Func<T, int> prio, Func<T, double> age, Func<T, string> repo, Func<T, string> key) => mode switch
        {
            InboxSortMode.Oldest => src.OrderByDescending(age).ThenByDescending(frees).ThenBy(key, StringComparer.OrdinalIgnoreCase),
            InboxSortMode.Project => src.OrderBy(repo, StringComparer.OrdinalIgnoreCase).ThenByDescending(prio).ThenBy(key, StringComparer.OrdinalIgnoreCase),
            _ => src.OrderByDescending(frees).ThenByDescending(prio).ThenByDescending(age).ThenBy(key, StringComparer.OrdinalIgnoreCase),
        };

        private static IEnumerable<SharedQuizQuestionGroup> SortQuestions(IEnumerable<SharedQuizQuestionGroup> src, InboxSortMode mode) => mode switch
        {
            InboxSortMode.Oldest => src.OrderByDescending(x => x.MaxAgeDays).ThenByDescending(x => x.TotalFreesCount).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
            InboxSortMode.Project => src.OrderBy(x => x.AffectedTickets.Count > 0 ? x.AffectedTickets[0] : string.Empty, StringComparer.OrdinalIgnoreCase).ThenByDescending(x => x.MaxPriority).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
            _ => src.OrderByDescending(x => x.TotalFreesCount).ThenByDescending(x => x.MaxPriority).ThenByDescending(x => x.MaxAgeDays).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
        };

        private static string ExtractRepo(string ticketRef)
        {
            int colon = (ticketRef ?? string.Empty).IndexOf(':');
            return colon > 0 ? ticketRef!.Substring(0, colon) : string.Empty;
        }

        private static string[] CollectProjectsFromSnapshot(InboxWorkbenchSnapshot snapshot)
        {
            var projects = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (SpecApprovalCardItem item in snapshot.SpecApprovals) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
            foreach (SharedQuizQuestionGroup g in snapshot.QuestionGroups)
            {
                foreach (QuizQuestionItem item in g.Items) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
                foreach (string tref in g.AffectedTickets) { string repo = ExtractRepo(tref); if (!string.IsNullOrWhiteSpace(repo)) projects.Add(repo); }
            }
            foreach (OwnerSittingGroup s in snapshot.OwnerSittings) foreach (OwnerActionItem item in s.Items) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
            foreach (ManualDeviceTestItem item in snapshot.ManualTests) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
            foreach (ExternalWaitItem item in snapshot.ExternalWaits) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
            foreach (StalledTicketItem item in snapshot.StalledTickets) if (!string.IsNullOrWhiteSpace(item.Repo)) projects.Add(item.Repo);
            return projects.OrderBy(p => p, StringComparer.OrdinalIgnoreCase).ToArray();
        }

        private void RecomputeLiveCounts(bool raiseEvent)
        {
            int questionTickets = QuestionsController.Groups.SelectMany(g => g.AffectedTickets).Distinct(StringComparer.OrdinalIgnoreCase).Count();
            _currentCounts = new InboxTabCounts
            {
                SpecApprovals = ApprovalsController.Items.Count,
                Questions = QuestionsController.Groups.Count,
                QuestionTickets = questionTickets,
                OwnerActions = OwnerActionsController.Items.Count(o => !o.IsDeferred),
                DeferredOwnerActions = Math.Max(_sourceSnapshot.Counts.DeferredOwnerActions, OwnerActionsController.Items.Count(o => o.IsDeferred)),
                ManualTests = ManualTestsController.Items.Count,
                ExternalWaits = ExternalAndStalledController.ExternalWaits.Count,
                StalledTickets = ExternalAndStalledController.StalledTickets.Count,
            };
            if (raiseEvent) CountsChanged?.Invoke(this, _currentCounts);
        }

        private void SubscribeChildEvents()
        {
            ApprovalsController.ToastRaised += OnChildToastRaised;
            QuestionsController.ToastRaised += OnChildToastRaised;
            OwnerActionsController.ToastRaised += OnChildToastRaised;
            ManualTestsController.ToastRaised += OnChildToastRaised;
            ExternalAndStalledController.ToastRaised += OnChildToastRaised;
            ApprovalsController.ItemDecided += OnChildDecisionChanged;
            QuestionsController.GroupDecided += OnChildGroupDecisionChanged;
            OwnerActionsController.ActionDecided += OnChildDecisionChanged;
            ManualTestsController.TestDecided += OnChildDecisionChanged;
            ExternalAndStalledController.ExternalRechecked += OnChildExternalRechecked;
            ExternalAndStalledController.StalledResumed += OnChildDecisionChanged;
            ManualTestsController.PlatformFilterChanged += OnManualTestPlatformFilterChanged;
        }

        private void UnsubscribeChildEvents()
        {
            ApprovalsController.ToastRaised -= OnChildToastRaised;
            QuestionsController.ToastRaised -= OnChildToastRaised;
            OwnerActionsController.ToastRaised -= OnChildToastRaised;
            ManualTestsController.ToastRaised -= OnChildToastRaised;
            ExternalAndStalledController.ToastRaised -= OnChildToastRaised;
            ApprovalsController.ItemDecided -= OnChildDecisionChanged;
            QuestionsController.GroupDecided -= OnChildGroupDecisionChanged;
            OwnerActionsController.ActionDecided -= OnChildDecisionChanged;
            ManualTestsController.TestDecided -= OnChildDecisionChanged;
            ExternalAndStalledController.ExternalRechecked -= OnChildExternalRechecked;
            ExternalAndStalledController.StalledResumed -= OnChildDecisionChanged;
            ManualTestsController.PlatformFilterChanged -= OnManualTestPlatformFilterChanged;
        }

        private void OnChildToastRaised(object? sender, InboxToastEventArgs e) { if (e != null) ShowToast(e.Kind, e.Message, e.TicketRef); }
        private void OnChildDecisionChanged(object? sender, InboxDecisionResult e) { _ = e; NotifySnapshotUpdated(); }
        private void OnChildGroupDecisionChanged(object? sender, SharedQuestionDecisionResult e) { _ = e; NotifySnapshotUpdated(); }
        private void OnChildExternalRechecked(object? sender, ExternalRecheckResult e) { _ = e; NotifySnapshotUpdated(); }

        private void OnManualTestPlatformFilterChanged(object? sender, ManualTestPlatform platform)
        {
            if (_syncingPlatform || _filter.Platform == platform) return;
            _filter.Platform = platform;
            NotifyPreferencesChanged();
            NotifySnapshotUpdated();
        }

        private void NotifySnapshotUpdated()
        {
            RecomputeLiveCounts(raiseEvent: true);
            SnapshotChanged?.Invoke(this, GetCurrentSnapshot());
            RaiseStateChanged();
        }

        private void NotifyPreferencesChanged() => _onPreferencesChanged?.Invoke(ExportPreferences());
        private void RaiseStateChanged() => StateChanged?.Invoke(this, EventArgs.Empty);
    }

#if !PQSHELL_INBOX_CORE_ONLY
    /// <summary>
    /// Composite 5-tab Inbox &amp; Quiz Workbench view built strictly with <c>Sza.UiKit 0.19.1</c>
    /// controls and palette tokens. Zero raw WPF control instantiations, zero hex colors, zero WinForms.
    /// </summary>
    public sealed class InboxWorkbenchView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InboxWorkbenchController _controller;
        private readonly bool _ownsController;
        private readonly KitChipStrip _tabChipStrip;
        private readonly KitCommandBar _topActionBar;
        private readonly KitCommandBar _filterCommandBar;
        private readonly KitChipStrip _sortChipStrip;
        private readonly KitTextBox _searchBox;
        private readonly InboxToastBannerElement _toastBanner;
        private readonly SpecApprovalsTabView _approvalsView;
        private readonly InteractiveQuestionsTabView _questionsView;
        private readonly OwnerActionsTabView _ownerActionsView;
        private readonly ManualTestsTabView _manualTestsView;
        private readonly ExternalAndStalledTabView _externalStalledView;
        private readonly Grid _bodyHost;
        private bool _syncingSearch;
        private bool _disposed;

        public InboxWorkbenchView(PqKitHost host, InboxWorkbenchController controller, bool ownsController = false)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _ownsController = ownsController;
            _resolver = new RichSurfacePaletteResolver(_host);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            Focusable = true;
            AutomationProperties.SetName(this, "Inbox and quiz workbench");
            AutomationProperties.SetAutomationId(this, "pq.inbox.workbench");

            _tabChipStrip = new KitChipStrip(BuildTabChips);
            AutomationProperties.SetName(_tabChipStrip, "Inbox tabs");
            AutomationProperties.SetAutomationId(_tabChipStrip, "pq.inbox.workbench.tabs");

            _topActionBar = new KitCommandBar(
                new[]
                {
                    new KitCommand("inbox.workbench.refresh", "Refresh", async ctx => { _ = await _controller.RefreshAsync(announceToast: true).ConfigureAwait(true); })
                    {
                        Glyph = "action.refresh", Place = CommandPlace.Bar, Shortcut = "F5",
                        CanRun = _ => !_controller.IsRefreshing,
                        LiveCaption = () => _controller.IsRefreshing ? "Refreshing.." : "Refresh",
                        Description = "Rescan waiting approvals, questions, owner actions, manual tests, and stalled tickets (F5).",
                    }
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!)) { Wraps = false };
            AutomationProperties.SetName(_topActionBar, "Inbox workbench actions");
            AutomationProperties.SetAutomationId(_topActionBar, "pq.inbox.workbench.actions");

            var tabsGrid = new Grid();
            tabsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tabsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(_tabChipStrip, 0);
            Grid.SetColumn(_topActionBar, 1);
            tabsGrid.Children.Add(_tabChipStrip);
            tabsGrid.Children.Add(_topActionBar);
            var tabsBarSurface = new KitBarSurface(hairlineAtTop: false) { Child = tabsGrid };
            DockPanel.SetDock(tabsBarSurface, Dock.Top);
            Children.Add(tabsBarSurface);

            _filterCommandBar = new KitCommandBar(BuildFilterCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!)) { Wraps = true };
            AutomationProperties.SetName(_filterCommandBar, "Inbox filters");
            AutomationProperties.SetAutomationId(_filterCommandBar, "pq.inbox.workbench.filters");

            _sortChipStrip = new KitChipStrip(BuildSortChips);
            AutomationProperties.SetName(_sortChipStrip, "Inbox sort order");
            AutomationProperties.SetAutomationId(_sortChipStrip, "pq.inbox.workbench.sort");

            _searchBox = new KitTextBox { Placeholder = "Search inbox (Ctrl+F).." };
            AutomationProperties.SetName(_searchBox, "Search inbox");
            AutomationProperties.SetAutomationId(_searchBox, "pq.inbox.workbench.search");

            var filterGrid = new Grid();
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(_filterCommandBar, 0);
            Grid.SetColumn(_sortChipStrip, 1);
            Grid.SetColumn(_searchBox, 2);
            filterGrid.Children.Add(_filterCommandBar);
            filterGrid.Children.Add(_sortChipStrip);
            filterGrid.Children.Add(_searchBox);
            var filterBarSurface = new KitBarSurface(hairlineAtTop: false) { Child = filterGrid };
            DockPanel.SetDock(filterBarSurface, Dock.Top);
            Children.Add(filterBarSurface);

            _toastBanner = new InboxToastBannerElement(_host, _resolver, _controller) { Visibility = Visibility.Collapsed };
            DockPanel.SetDock(_toastBanner, Dock.Top);
            Children.Add(_toastBanner);

            InboxQuizDecisionService decisionService = _controller.DecisionService;
            InboxQuizHooks hooks = _controller.Hooks;
            _approvalsView = new SpecApprovalsTabView(_host, decisionService, hooks, _controller.ApprovalsController);
            _questionsView = new InteractiveQuestionsTabView(_host, decisionService, hooks, controller: _controller.QuestionsController);
            _ownerActionsView = new OwnerActionsTabView(_host, decisionService, hooks, controller: _controller.OwnerActionsController);
            _manualTestsView = new ManualTestsTabView(_host, decisionService, hooks, _controller.ManualTestsController);
            _externalStalledView = new ExternalAndStalledTabView(_host, decisionService, hooks, _controller.ExternalAndStalledController);

            _bodyHost = new Grid();
            _bodyHost.Children.Add(_approvalsView);
            _bodyHost.Children.Add(_questionsView);
            _bodyHost.Children.Add(_ownerActionsView);
            _bodyHost.Children.Add(_manualTestsView);
            _bodyHost.Children.Add(_externalStalledView);
            Children.Add(_bodyHost);

            ApplySpacing();
            _searchBox.TextChanged += OnSearchBoxTextChanged;
            PreviewKeyDown += OnWorkbenchPreviewKeyDown;
            _controller.StateChanged += OnControllerStateChanged;
            _controller.ActiveTabChanged += OnControllerTabChanged;
            _controller.ToastChanged += OnControllerToastChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            SyncAllUi();
        }

        public InboxWorkbenchController Controller => _controller;

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _searchBox.TextChanged -= OnSearchBoxTextChanged;
            PreviewKeyDown -= OnWorkbenchPreviewKeyDown;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.ActiveTabChanged -= OnControllerTabChanged;
            _controller.ToastChanged -= OnControllerToastChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _approvalsView.Dispose();
            _questionsView.Dispose();
            _ownerActionsView.Dispose();
            _manualTestsView.Dispose();
            _externalStalledView.Dispose();
            _resolver.Dispose();
            if (_ownsController) _controller.Dispose();
        }

        private KitChip[] BuildTabChips()
        {
            IReadOnlyList<InboxTabBadgeInfo> badges = _controller.GetTabBadges();
            var chips = new KitChip[badges.Count];
            for (int i = 0; i < badges.Count; i++)
            {
                InboxTabBadgeInfo info = badges[i];
                InboxTabKind tab = info.Tab;
                string kind = InboxWorkbenchController.FormatTabKind(tab);
                chips[i] = new KitChip("inbox.tab." + kind, string.Empty, info.IsActive ? "[x] " + info.BadgeText : info.BadgeText)
                {
                    Tone = info.IsActive ? Tone.Info : Tone.Neutral,
                    ToolTip = $"{info.Title} ({info.Shortcut})",
                    Command = new KitCommand("inbox.tab.select." + kind, info.Title, ctx => { _controller.SetActiveTab(tab); return Task.CompletedTask; }),
                };
            }
            return chips;
        }

        private KitChip[] BuildSortChips()
        {
            IReadOnlyList<InboxSortMode> modes = InboxWorkbenchController.GetOrderedSortModes();
            var chips = new KitChip[modes.Count];
            for (int i = 0; i < modes.Count; i++)
            {
                InboxSortMode mode = modes[i];
                string label = InboxWorkbenchController.FormatSortMode(mode);
                bool active = _controller.SortMode == mode;
                chips[i] = new KitChip("inbox.sort." + label.ToLowerInvariant(), string.Empty, active ? "[x] " + label : label)
                {
                    Tone = active ? Tone.Info : Tone.Neutral,
                    ToolTip = $"Sort by {label}",
                    Command = new KitCommand("inbox.sort.select." + label.ToLowerInvariant(), label, ctx => { _controller.SetSortMode(mode); return Task.CompletedTask; }),
                };
            }
            return chips;
        }

        private KitCommand[] BuildFilterCommands() => new[]
        {
            new KitCommand("inbox.filter.project", "Project", ctx => Task.CompletedTask)
            {
                Glyph = "pq.workspace", Place = CommandPlace.Bar,
                LiveCaption = () => string.IsNullOrWhiteSpace(_controller.Filter.ProjectKey) ? "Project: All" : "Project: " + _controller.Filter.ProjectKey,
                Submenu = BuildProjectFilterMenu,
                Description = "Filter all inbox tabs to a single project.",
            },
            new KitCommand("inbox.filter.age", "Age", ctx => Task.CompletedTask)
            {
                Glyph = "action.density", Place = CommandPlace.Bar,
                LiveCaption = () => "Age: " + FormatAgeBucket(_controller.Filter.AgeBucket),
                Submenu = BuildAgeFilterMenu,
                Description = "Filter all inbox tabs by waiting age.",
            },
            new KitCommand("inbox.filter.priority", "Priority", ctx => Task.CompletedTask)
            {
                Glyph = "status.info", Place = CommandPlace.Bar,
                LiveCaption = () => _controller.Filter.MinPriority.HasValue ? string.Format(CultureInfo.InvariantCulture, "Priority: >= {0}", _controller.Filter.MinPriority.Value) : "Priority: Any",
                Submenu = BuildPriorityFilterMenu,
                Description = "Filter all inbox tabs by minimum ticket priority.",
            },
            new KitCommand("inbox.filter.clear", "Clear filters", ctx => { _controller.ClearFilters(); return Task.CompletedTask; })
            {
                Glyph = "action.clear", Place = CommandPlace.Bar,
                Visible = () => _controller.HasActiveFilters,
                Description = "Clear Project, Age, Priority, Platform, and search filters (Esc).",
            },
        };

        private KitCommand[] BuildProjectFilterMenu()
        {
            var items = new List<KitCommand>
            {
                new KitCommand("inbox.filter.project.all", "All projects", ctx => { _controller.SetProjectFilter(string.Empty); return Task.CompletedTask; })
                { Checked = () => string.IsNullOrWhiteSpace(_controller.Filter.ProjectKey) }
            };
            IReadOnlyList<string> projects = _controller.AvailableProjects;
            for (int i = 0; i < projects.Count; i++)
            {
                string key = projects[i];
                items.Add(new KitCommand("inbox.filter.project." + key, key, ctx => { _controller.SetProjectFilter(key); return Task.CompletedTask; })
                { Checked = () => string.Equals(_controller.Filter.ProjectKey, key, StringComparison.OrdinalIgnoreCase) });
            }
            return items.ToArray();
        }

        private KitCommand[] BuildAgeFilterMenu()
        {
            InboxAgeBucket[] buckets = { InboxAgeBucket.Any, InboxAgeBucket.UnderOneDay, InboxAgeBucket.OneToSevenDays, InboxAgeBucket.OverSevenDays, InboxAgeBucket.OverThirtyDays };
            var items = new KitCommand[buckets.Length];
            for (int i = 0; i < buckets.Length; i++)
            {
                InboxAgeBucket bucket = buckets[i];
                items[i] = new KitCommand("inbox.filter.age." + bucket, FormatAgeBucket(bucket), ctx => { _controller.SetAgeFilter(bucket); return Task.CompletedTask; })
                { Checked = () => _controller.Filter.AgeBucket == bucket };
            }
            return items;
        }

        private KitCommand[] BuildPriorityFilterMenu()
        {
            (string Id, string Label, int? Min)[] options = { ("any", "Any priority", null), ("50", ">= 50", 50), ("70", ">= 70", 70), ("90", ">= 90", 90) };
            var items = new KitCommand[options.Length];
            for (int i = 0; i < options.Length; i++)
            {
                (string id, string label, int? min) = options[i];
                items[i] = new KitCommand("inbox.filter.priority." + id, label, ctx => { _controller.SetPriorityFilter(min); return Task.CompletedTask; })
                { Checked = () => _controller.Filter.MinPriority == min };
            }
            return items;
        }

        private static string FormatAgeBucket(InboxAgeBucket bucket) => bucket switch
        {
            InboxAgeBucket.UnderOneDay => "< 1d",
            InboxAgeBucket.OneToSevenDays => "1-7d",
            InboxAgeBucket.OverSevenDays => "7d+",
            InboxAgeBucket.OverThirtyDays => "30d+",
            _ => "Any",
        };

        private void OnSearchBoxTextChanged(object sender, TextChangedEventArgs e)
        {
            if (!_syncingSearch) _controller.SetSearchText(_searchBox.Text ?? string.Empty);
        }

        private void OnWorkbenchPreviewKeyDown(object sender, KeyEventArgs e)
        {
            ModifierKeys mods = Keyboard.Modifiers;
            InboxWorkbenchShortcutAction action = _controller.HandleShortcut(
                e.Key.ToString(),
                (mods & ModifierKeys.Control) == ModifierKeys.Control,
                (mods & ModifierKeys.Alt) == ModifierKeys.Alt,
                (mods & ModifierKeys.Shift) == ModifierKeys.Shift);
            if (action == InboxWorkbenchShortcutAction.FocusSearch) { _searchBox.Focus(); e.Handled = true; }
            else if (action == InboxWorkbenchShortcutAction.Refresh) { _ = _controller.RefreshAsync(announceToast: true); e.Handled = true; }
            else if (action == InboxWorkbenchShortcutAction.SelectTab || action == InboxWorkbenchShortcutAction.ClearFiltersOrToast) { e.Handled = true; }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e) => RunOnUi(SyncAllUi);
        private void OnControllerTabChanged(object? sender, InboxTabKind tab) { _ = tab; RunOnUi(SyncAllUi); }
        private void OnControllerToastChanged(object? sender, InboxToastState toast)
        {
            _ = toast;
            RunOnUi(() => { _toastBanner.Visibility = _controller.CurrentToast.IsVisible ? Visibility.Visible : Visibility.Collapsed; _toastBanner.InvalidateVisual(); });
        }
        private void OnAppearanceChanged(object? sender, EventArgs e) => RunOnUi(() => { ApplySpacing(); _toastBanner.InvalidateVisual(); });

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            _tabChipStrip.Margin = new Thickness(gap, gap * 0.5, gap * 0.5, gap * 0.5);
            _topActionBar.Margin = new Thickness(gap * 0.5, gap * 0.5, gap, gap * 0.5);
            _filterCommandBar.Margin = new Thickness(gap, gap * 0.5, gap * 0.5, gap * 0.5);
            _sortChipStrip.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _searchBox.Margin = new Thickness(gap * 0.5, gap * 0.5, gap, gap * 0.5);
        }

        private void SyncAllUi()
        {
            InboxTabKind active = _controller.ActiveTab;
            _approvalsView.Visibility = active == InboxTabKind.SpecApprovals ? Visibility.Visible : Visibility.Collapsed;
            _questionsView.Visibility = active == InboxTabKind.Questions ? Visibility.Visible : Visibility.Collapsed;
            _ownerActionsView.Visibility = active == InboxTabKind.OwnerActions ? Visibility.Visible : Visibility.Collapsed;
            _manualTestsView.Visibility = active == InboxTabKind.ManualTests ? Visibility.Visible : Visibility.Collapsed;
            _externalStalledView.Visibility = active == InboxTabKind.ExternalAndStalled ? Visibility.Visible : Visibility.Collapsed;
            _toastBanner.Visibility = _controller.CurrentToast.IsVisible ? Visibility.Visible : Visibility.Collapsed;

            _syncingSearch = true;
            try
            {
                string desired = _controller.Filter.SearchText ?? string.Empty;
                if (!string.Equals(_searchBox.Text, desired, StringComparison.Ordinal)) { _searchBox.Text = desired; _searchBox.CaretIndex = desired.Length; }
            }
            finally { _syncingSearch = false; }

            _tabChipStrip.Refresh();
            _topActionBar.Refresh();
            _filterCommandBar.Refresh();
            _sortChipStrip.Refresh();
            _toastBanner.InvalidateVisual();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed) return;
            if (Dispatcher.CheckAccess()) action();
            else _ = Dispatcher.BeginInvoke(action);
        }
    }

    internal sealed class InboxToastBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InboxWorkbenchController _controller;

        public InboxToastBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver, InboxWorkbenchController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Height = Math.Max(30.0, _host.Metrics().RowHeight + 6.0);
            ClipToBounds = true;
            ToolTip = "Click to dismiss notification (Esc).";
            AutomationProperties.SetName(this, "Inbox confirmation toast");
            AutomationProperties.SetAutomationId(this, "pq.inbox.workbench.toast");
            MouseLeftButtonDown += (_, e) => { _controller.DismissToast(); e.Handled = true; };
        }

        protected override void OnRender(DrawingContext dc)
        {
            InboxToastState toast = _controller.CurrentToast;
            double width = ActualWidth;
            double height = ActualHeight;
            if (!toast.IsVisible || width <= 4 || height <= 4) return;

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            string role = toast.Kind switch { InboxToastKind.Success => "Success", InboxToastKind.Warning => "Warning", InboxToastKind.Error => "Danger", _ => "Accent" };
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? toneBrush = _resolver.ResolveBrush(this, role) ?? _resolver.ResolveBrush(this, "Accent");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);

            dc.DrawRectangle(bg, borderPen, new Rect(0, 0, width, height));
            if (toneBrush != null) dc.DrawRectangle(toneBrush, null, new Rect(0, 0, 4.0, height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            string hint = "Dismiss (Esc)";
            var hintFt = new FormattedText(hint, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, body, Math.Max(10.0, m.TextSize - 1.0), textMuted ?? textPrimary, ppd);
            double hintWidth = hintFt.WidthIncludingTrailingWhitespace;
            double pad = Math.Max(10.0, m.Gap);
            var msgFt = new FormattedText(toast.DisplayText, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd)
            {
                MaxTextWidth = Math.Max(40.0, width - pad * 3.0 - hintWidth - 8.0),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(msgFt, new Point(pad + 4.0, Math.Max(2.0, (height - msgFt.Height) * 0.5)));
            if (width > hintWidth + pad * 4.0) dc.DrawText(hintFt, new Point(width - pad - hintWidth, Math.Max(2.0, (height - hintFt.Height) * 0.5)));
        }
    }
#endif
}
