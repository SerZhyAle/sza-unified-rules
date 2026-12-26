#nullable enable
// CANONR-1034 (child 4/6 of CANONR-0937): Tab 5 (External Waits & Stalled Recovery) pure-.NET
// controller plus WPF + Sza.UiKit 0.19.1 split view. Zero automatic/background network polling
// (explicit user-clicked Re-check only), zero timers, zero hex colors, zero WinForms.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Workbench;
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
    /// <summary>
    /// Controller for Tab 5 (External Waits &amp; Stalled Recovery). External re-checks run strictly
    /// when the owner explicitly invokes <see cref="RecheckSelectedExternalAsync"/> or
    /// <see cref="RecheckVisibleExternalAsync"/>; loading or selecting items never performs any
    /// network or CLI call.
    /// </summary>
    public sealed class ExternalAndStalledTabController : IDisposable
    {
        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly List<ExternalWaitItem> _externalWaits = new List<ExternalWaitItem>();
        private readonly List<StalledTicketItem> _stalledTickets = new List<StalledTicketItem>();
        private readonly Dictionary<string, ExternalRecheckResult> _lastRecheckResults =
            new Dictionary<string, ExternalRecheckResult>(StringComparer.OrdinalIgnoreCase);

        private int _selectedExternalIndex = -1;
        private int _selectedStalledIndex = -1;
        private bool _isRecheckingExternal;
        private bool _isResumingStalled;
        private string _externalBannerText = string.Empty;
        private InboxToastKind _externalBannerKind = InboxToastKind.Info;
        private bool _disposed;

        public ExternalAndStalledTabController(
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null)
        {
            _decisionService = decisionService ?? throw new ArgumentNullException(nameof(decisionService));
            _hooks = hooks ?? InboxQuizHooks.Empty;
        }

        public event EventHandler? StateChanged;
        public event EventHandler? ExternalSelectionChanged;
        public event EventHandler? StalledSelectionChanged;
        public event EventHandler<InboxToastEventArgs>? ToastRaised;
        public event EventHandler<ExternalRecheckResult>? ExternalRechecked;
        public event EventHandler<InboxDecisionResult>? StalledResumed;

        public IReadOnlyList<ExternalWaitItem> ExternalWaits => _externalWaits;
        public IReadOnlyList<StalledTicketItem> StalledTickets => _stalledTickets;
        public IReadOnlyDictionary<string, ExternalRecheckResult> LastRecheckResults => _lastRecheckResults;
        public InboxQuizHooks Hooks => _hooks;

        public int SelectedExternalIndex => _selectedExternalIndex;
        public ExternalWaitItem? SelectedExternalItem =>
            _selectedExternalIndex >= 0 && _selectedExternalIndex < _externalWaits.Count ? _externalWaits[_selectedExternalIndex] : null;
        public bool IsRecheckingExternal => _isRecheckingExternal;
        public string ExternalBannerText => _externalBannerText;
        public InboxToastKind ExternalBannerKind => _externalBannerKind;
        public bool HasExternalBanner => !string.IsNullOrWhiteSpace(_externalBannerText);

        public bool CanRecheckSelectedExternal => SelectedExternalItem != null && !_isRecheckingExternal;
        public bool CanRecheckAllVisibleExternal => _externalWaits.Count > 0 && !_isRecheckingExternal;
        public bool CanDiscussSelectedExternalInAiQuiz => SelectedExternalItem != null && !_isRecheckingExternal && _hooks.CanEscalateToAiQuiz;

        public int SelectedStalledIndex => _selectedStalledIndex;
        public StalledTicketItem? SelectedStalledItem =>
            _selectedStalledIndex >= 0 && _selectedStalledIndex < _stalledTickets.Count ? _stalledTickets[_selectedStalledIndex] : null;
        public bool IsResumingStalled => _isResumingStalled;

        public bool CanResumeSelectedStalled => SelectedStalledItem != null && !_isResumingStalled;
        public bool CanOpenSelectedStalledWorkbench => SelectedStalledItem != null && _hooks.CanOpenWorkbench;
        public bool CanLaunchSelectedStalledSession => SelectedStalledItem != null && !_isResumingStalled && _hooks.CanLaunchSelectiveSession;
        public bool CanDiscussSelectedStalledInAiQuiz => SelectedStalledItem != null && !_isResumingStalled && _hooks.CanEscalateToAiQuiz;

        public bool IsEscalateVisible => _hooks.CanEscalateToAiQuiz;
        public bool IsOpenWorkbenchVisible => _hooks.CanOpenWorkbench;
        public bool IsLaunchSelectiveSessionVisible => _hooks.CanLaunchSelectiveSession;

        public static string FormatTargetLabel(ExternalTargetInfo target)
        {
            if (target == null)
            {
                return string.Empty;
            }
            string kind = (target.Kind ?? string.Empty).Trim().ToLowerInvariant();
            string label = kind switch
            {
                "winget-pr" => "winget PR",
                "msstore" => "MS Store",
                "play" => target.ListingOnly ? "Google Play (listing)" : "Google Play",
                "chrome" => "Chrome Web Store",
                "edge" => "Edge Add-ons",
                _ => string.IsNullOrWhiteSpace(target.Kind) ? "External target" : target.Kind,
            };
            if (!string.IsNullOrWhiteSpace(target.Ref))
            {
                return $"{label}: {target.Ref}";
            }
            return label;
        }

        public static string FormatStallKindBadge(StalledTicketKind kind)
        {
            return kind switch
            {
                StalledTicketKind.IdleHold => "[IDLE HOLD]",
                StalledTicketKind.Quarantined => "[QUARANTINED]",
                StalledTicketKind.Dropped => "[DROPPED]",
                StalledTicketKind.QueueHold => "[QUEUE HOLD]",
                _ => "[STALLED]",
            };
        }

        /// <summary>Updates external wait items without triggering any automatic re-check or CLI call.</summary>
        public void SetExternalWaits(IReadOnlyList<ExternalWaitItem>? items)
        {
            string? prevRef = SelectedExternalItem?.TicketRef;
            _externalWaits.Clear();
            var presentRefs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (items != null)
            {
                for (int i = 0; i < items.Count; i++)
                {
                    ExternalWaitItem? item = items[i];
                    if (item != null)
                    {
                        _externalWaits.Add(item);
                        if (!string.IsNullOrWhiteSpace(item.TicketRef))
                        {
                            presentRefs.Add(item.TicketRef);
                        }
                    }
                }
            }

            List<string> staleKeys = _lastRecheckResults.Keys.Where(k => !presentRefs.Contains(k)).ToList();
            for (int i = 0; i < staleKeys.Count; i++)
            {
                _lastRecheckResults.Remove(staleKeys[i]);
            }

            int nextIdx = -1;
            if (_externalWaits.Count > 0)
            {
                if (!string.IsNullOrEmpty(prevRef))
                {
                    nextIdx = _externalWaits.FindIndex(x => string.Equals(x.TicketRef, prevRef, StringComparison.OrdinalIgnoreCase));
                }
                if (nextIdx < 0)
                {
                    nextIdx = 0;
                }
            }

            _selectedExternalIndex = nextIdx;
            ExternalSelectionChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        public void SetStalledTickets(IReadOnlyList<StalledTicketItem>? items)
        {
            string? prevRef = SelectedStalledItem?.TicketRef;
            _stalledTickets.Clear();
            if (items != null)
            {
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i] != null)
                    {
                        _stalledTickets.Add(items[i]);
                    }
                }
            }

            int nextIdx = -1;
            if (_stalledTickets.Count > 0)
            {
                if (!string.IsNullOrEmpty(prevRef))
                {
                    nextIdx = _stalledTickets.FindIndex(x => string.Equals(x.TicketRef, prevRef, StringComparison.OrdinalIgnoreCase));
                }
                if (nextIdx < 0)
                {
                    nextIdx = 0;
                }
            }

            _selectedStalledIndex = nextIdx;
            StalledSelectionChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        public void SetItems(IReadOnlyList<ExternalWaitItem>? externalWaits, IReadOnlyList<StalledTicketItem>? stalledTickets)
        {
            SetExternalWaits(externalWaits);
            SetStalledTickets(stalledTickets);
        }

        public bool SelectExternalIndex(int index)
        {
            if (index < 0 || index >= _externalWaits.Count)
            {
                return false;
            }
            if (index == _selectedExternalIndex)
            {
                return true;
            }
            _selectedExternalIndex = index;
            ExternalSelectionChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
            return true;
        }

        public bool SelectExternalByRef(string ticketRef)
        {
            if (string.IsNullOrWhiteSpace(ticketRef))
            {
                return false;
            }
            int idx = _externalWaits.FindIndex(x => string.Equals(x.TicketRef, ticketRef.Trim(), StringComparison.OrdinalIgnoreCase));
            return idx >= 0 && SelectExternalIndex(idx);
        }

        public bool SelectStalledIndex(int index)
        {
            if (index < 0 || index >= _stalledTickets.Count)
            {
                return false;
            }
            if (index == _selectedStalledIndex)
            {
                return true;
            }
            _selectedStalledIndex = index;
            StalledSelectionChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
            return true;
        }

        public bool SelectStalledByRef(string ticketRef)
        {
            if (string.IsNullOrWhiteSpace(ticketRef))
            {
                return false;
            }
            int idx = _stalledTickets.FindIndex(x => string.Equals(x.TicketRef, ticketRef.Trim(), StringComparison.OrdinalIgnoreCase));
            return idx >= 0 && SelectStalledIndex(idx);
        }

        public async Task<ExternalRecheckResult> RecheckSelectedExternalAsync(CancellationToken ct = default)
        {
            ExternalWaitItem? item = SelectedExternalItem;
            if (item == null)
            {
                var empty = new ExternalRecheckResult { Success = false, Reason = "No external wait is selected." };
                RaiseToast(InboxToastKind.Warning, empty.Reason, string.Empty);
                return empty;
            }
            if (_isRecheckingExternal)
            {
                return new ExternalRecheckResult { Success = false, TicketRef = item.TicketRef, Reason = "An external re-check is already running." };
            }

            _isRecheckingExternal = true;
            RaiseStateChanged();
            try
            {
                ExternalRecheckResult result = await _decisionService.RecheckExternalWaitAsync(item, repoRoot: null, ct).ConfigureAwait(false);
                _lastRecheckResults[item.TicketRef] = result;

                bool moved = result.Success && string.Equals(result.Action, "moved", StringComparison.OrdinalIgnoreCase);
                if (moved)
                {
                    RemoveExternalByRef(item.TicketRef);
                    _externalBannerKind = InboxToastKind.Success;
                    _externalBannerText = $"{item.TicketRef} moved -> {result.TargetStatus}: {result.Reason}".TrimEnd(':', ' ');
                    RaiseToast(InboxToastKind.Success, _externalBannerText, item.TicketRef);
                }
                else if (result.Success)
                {
                    _externalBannerKind = InboxToastKind.Info;
                    _externalBannerText = string.IsNullOrWhiteSpace(result.Reason)
                        ? $"{item.TicketRef} is still waiting externally."
                        : $"{item.TicketRef}: {result.Reason}";
                    RaiseToast(InboxToastKind.Info, _externalBannerText, item.TicketRef);
                }
                else
                {
                    _externalBannerKind = InboxToastKind.Error;
                    _externalBannerText = string.IsNullOrWhiteSpace(result.Reason)
                        ? $"Re-check failed for {item.TicketRef}."
                        : $"Re-check failed for {item.TicketRef}: {result.Reason}";
                    RaiseToast(InboxToastKind.Error, _externalBannerText, item.TicketRef);
                }

                ExternalRechecked?.Invoke(this, result);
                return result;
            }
            catch (Exception ex)
            {
                var err = new ExternalRecheckResult { Success = false, TicketRef = item.TicketRef, Reason = ex.Message };
                _lastRecheckResults[item.TicketRef] = err;
                _externalBannerKind = InboxToastKind.Error;
                _externalBannerText = $"Re-check failed for {item.TicketRef}: {ex.Message}";
                RaiseToast(InboxToastKind.Error, _externalBannerText, item.TicketRef);
                return err;
            }
            finally
            {
                _isRecheckingExternal = false;
                RaiseStateChanged();
            }
        }

        public async Task<IReadOnlyList<ExternalRecheckResult>> RecheckVisibleExternalAsync(CancellationToken ct = default)
        {
            if (_externalWaits.Count == 0 || _isRecheckingExternal)
            {
                return Array.Empty<ExternalRecheckResult>();
            }

            _isRecheckingExternal = true;
            RaiseStateChanged();
            var results = new List<ExternalRecheckResult>(_externalWaits.Count);
            int movedCount = 0;
            int errorCount = 0;
            try
            {
                ExternalWaitItem[] snapshot = _externalWaits.ToArray();
                for (int i = 0; i < snapshot.Length; i++)
                {
                    ct.ThrowIfCancellationRequested();
                    ExternalWaitItem item = snapshot[i];
                    ExternalRecheckResult result;
                    try
                    {
                        result = await _decisionService.RecheckExternalWaitAsync(item, repoRoot: null, ct).ConfigureAwait(false);
                    }
                    catch (Exception ex)
                    {
                        result = new ExternalRecheckResult { Success = false, TicketRef = item.TicketRef, Reason = ex.Message };
                    }

                    results.Add(result);
                    _lastRecheckResults[item.TicketRef] = result;
                    if (result.Success && string.Equals(result.Action, "moved", StringComparison.OrdinalIgnoreCase))
                    {
                        movedCount++;
                        RemoveExternalByRef(item.TicketRef);
                    }
                    else if (!result.Success)
                    {
                        errorCount++;
                    }
                    ExternalRechecked?.Invoke(this, result);
                }

                _externalBannerKind = errorCount > 0
                    ? InboxToastKind.Warning
                    : (movedCount > 0 ? InboxToastKind.Success : InboxToastKind.Info);
                _externalBannerText = string.Format(
                    CultureInfo.InvariantCulture,
                    "Re-checked {0} wait(s): {1} moved, {2} still waiting, {3} error(s).",
                    snapshot.Length,
                    movedCount,
                    snapshot.Length - movedCount - errorCount,
                    errorCount);
                RaiseToast(_externalBannerKind, _externalBannerText, string.Empty);
                return results;
            }
            finally
            {
                _isRecheckingExternal = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxAiQuizEscalationResult> DiscussSelectedExternalInAiQuizAsync(CancellationToken ct = default)
        {
            ExternalWaitItem? item = SelectedExternalItem;
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No external wait is selected.");
                RaiseToast(InboxToastKind.Warning, empty.Message, string.Empty);
                return empty;
            }

            InboxAiQuizEscalationResult result = await _hooks.EscalateToAiQuizAsync(
                new InboxAiQuizEscalationRequest
                {
                    Repo = item.Repo,
                    TicketId = item.TicketId,
                    TicketRef = item.TicketRef,
                    SpecPath = item.SpecPath,
                    ContextSummary = !string.IsNullOrWhiteSpace(item.StatusNote) ? item.StatusNote : item.Title,
                    SourceTab = InboxTabKind.ExternalAndStalled,
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Launched ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Launched ? $"Opened AI Quiz session for {item.TicketRef}." : "Could not open AI Quiz session."),
                item.TicketRef);
            return result;
        }

        public bool OpenSelectedExternalInWorkbench()
        {
            ExternalWaitItem? item = SelectedExternalItem;
            if (item == null)
            {
                return false;
            }
            bool opened = _hooks.TryOpenWorkbench(item.Repo, item.TicketId, item.SpecPath);
            if (!opened)
            {
                RaiseToast(InboxToastKind.Warning, $"Could not open workbench for {item.TicketRef}.", item.TicketRef);
            }
            return opened;
        }

        public async Task<InboxDecisionResult> ResumeSelectedStalledAsync(CancellationToken ct = default)
        {
            StalledTicketItem? item = SelectedStalledItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No stalled ticket is selected.");
            }
            if (_isResumingStalled)
            {
                return EmitFailure(item.TicketRef, "Another resume action is already running.");
            }

            _isResumingStalled = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.ResumeStalledTicketAsync(item, ct).ConfigureAwait(false);
                if (result.Success)
                {
                    RemoveSelectedStalled();
                    RaiseToast(InboxToastKind.Success, $"Resumed {item.TicketRef}.", item.TicketRef);
                    StalledResumed?.Invoke(this, result);
                }
                else
                {
                    RaiseToast(InboxToastKind.Error, result.Message, item.TicketRef);
                }
                return result;
            }
            catch (Exception ex)
            {
                return EmitFailure(item.TicketRef, ex.Message);
            }
            finally
            {
                _isResumingStalled = false;
                RaiseStateChanged();
            }
        }

        public bool OpenSelectedStalledInWorkbench()
        {
            StalledTicketItem? item = SelectedStalledItem;
            if (item == null)
            {
                return false;
            }
            bool opened = _hooks.TryOpenWorkbench(item.Repo, item.TicketId, item.SpecPath);
            if (!opened)
            {
                RaiseToast(InboxToastKind.Warning, $"Could not open workbench for {item.TicketRef}.", item.TicketRef);
            }
            return opened;
        }

        public async Task<SelectiveSessionLaunchResult> LaunchSelectedStalledSessionAsync(CancellationToken ct = default)
        {
            StalledTicketItem? item = SelectedStalledItem;
            if (item == null)
            {
                var empty = new SelectiveSessionLaunchResult { Launched = false, Message = "No stalled ticket is selected." };
                RaiseToast(InboxToastKind.Warning, empty.Message, string.Empty);
                return empty;
            }

            SelectiveSessionLaunchResult result = await _hooks.LaunchSelectiveSessionAsync(
                new SelectiveSessionRequest
                {
                    RepoKey = item.Repo,
                    TicketId = item.TicketId,
                    Target = item.TicketRef,
                    SpecPath = item.SpecPath,
                    WorkingDirectory = ResolveRepoWorkingDirectory(item.SpecPath),
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Launched ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Launched ? $"Launched session for {item.TicketRef}." : "Could not launch selective session."),
                item.TicketRef);
            return result;
        }

        public async Task<InboxAiQuizEscalationResult> DiscussSelectedStalledInAiQuizAsync(CancellationToken ct = default)
        {
            StalledTicketItem? item = SelectedStalledItem;
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No stalled ticket is selected.");
                RaiseToast(InboxToastKind.Warning, empty.Message, string.Empty);
                return empty;
            }

            InboxAiQuizEscalationResult result = await _hooks.EscalateToAiQuizAsync(
                new InboxAiQuizEscalationRequest
                {
                    Repo = item.Repo,
                    TicketId = item.TicketId,
                    TicketRef = item.TicketRef,
                    SpecPath = item.SpecPath,
                    ContextSummary = !string.IsNullOrWhiteSpace(item.Reason) ? item.Reason : item.Title,
                    SourceTab = InboxTabKind.ExternalAndStalled,
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Launched ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Launched ? $"Opened AI Quiz session for {item.TicketRef}." : "Could not open AI Quiz session."),
                item.TicketRef);
            return result;
        }

        public void Dispose()
        {
            _disposed = true;
        }

        private void RemoveExternalByRef(string ticketRef)
        {
            int idx = _externalWaits.FindIndex(x => string.Equals(x.TicketRef, ticketRef, StringComparison.OrdinalIgnoreCase));
            if (idx < 0)
            {
                return;
            }
            _externalWaits.RemoveAt(idx);
            _selectedExternalIndex = _externalWaits.Count == 0 ? -1 : Math.Min(_selectedExternalIndex, _externalWaits.Count - 1);
            ExternalSelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        private void RemoveSelectedStalled()
        {
            if (_selectedStalledIndex < 0 || _selectedStalledIndex >= _stalledTickets.Count)
            {
                return;
            }
            _stalledTickets.RemoveAt(_selectedStalledIndex);
            _selectedStalledIndex = _stalledTickets.Count == 0 ? -1 : Math.Min(_selectedStalledIndex, _stalledTickets.Count - 1);
            StalledSelectionChanged?.Invoke(this, EventArgs.Empty);
        }

        private static string ResolveRepoWorkingDirectory(string? specPath)
        {
            if (string.IsNullOrWhiteSpace(specPath))
            {
                return string.Empty;
            }
            try
            {
                string? dir = Path.GetDirectoryName(Path.GetFullPath(specPath));
                while (!string.IsNullOrEmpty(dir))
                {
                    if (string.Equals(Path.GetFileName(dir), "PLAN", StringComparison.OrdinalIgnoreCase))
                    {
                        return Path.GetDirectoryName(dir) ?? dir;
                    }
                    dir = Path.GetDirectoryName(dir);
                }
                return Path.GetDirectoryName(Path.GetFullPath(specPath)) ?? string.Empty;
            }
            catch
            {
                return string.Empty;
            }
        }

        private InboxDecisionResult EmitFailure(string ticketRef, string message)
        {
            RaiseToast(InboxToastKind.Error, message, ticketRef);
            return new InboxDecisionResult { Success = false, TicketRef = ticketRef, Message = message };
        }

        private void RaiseToast(InboxToastKind kind, string message, string ticketRef)
        {
            if (!_disposed)
            {
                ToastRaised?.Invoke(this, new InboxToastEventArgs(kind, message, ticketRef));
            }
        }

        private void RaiseStateChanged()
        {
            if (!_disposed)
            {
                StateChanged?.Invoke(this, EventArgs.Empty);
            }
        }
    }

#if !PQSHELL_INBOX_CORE_ONLY
    /// <summary>
    /// Split External Waits and Stalled Recovery surface built with <c>Sza.UiKit 0.19.1</c>
    /// controls. Re-checks run strictly on explicit owner clicks (zero background polling).
    /// Zero hex colors, zero WinForms.
    /// </summary>
    public sealed class ExternalAndStalledTabView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ExternalAndStalledTabController _controller;
        private readonly bool _ownsController;
        private readonly ExternalSectionHeaderElement _externalHeader;
        private readonly ExternalRecheckBannerElement _bannerElement;
        private readonly KitEmptyState _externalEmptyState;
        private readonly ExternalWaitsListElement _externalList;
        private readonly KitCommandBar _externalCommandBar;
        private readonly ExternalSectionHeaderElement _stalledHeader;
        private readonly KitEmptyState _stalledEmptyState;
        private readonly StalledTicketsListElement _stalledList;
        private readonly KitCommandBar _stalledCommandBar;
        private readonly KitSplit _split;
        private bool _disposed;

        public ExternalAndStalledTabView(
            PqKitHost host,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            ExternalAndStalledTabController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (decisionService == null) throw new ArgumentNullException(nameof(decisionService));

            _resolver = new RichSurfacePaletteResolver(_host);
            if (controller != null)
            {
                _controller = controller;
                _ownsController = false;
            }
            else
            {
                _controller = new ExternalAndStalledTabController(decisionService, hooks);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "External waits and stalled recovery");
            AutomationProperties.SetAutomationId(this, "pq.inbox.external-stalled");

            _externalHeader = new ExternalSectionHeaderElement(_host, _resolver, "External Waits", () => _controller.ExternalWaits.Count);
            _bannerElement = new ExternalRecheckBannerElement(_host, _resolver, _controller) { Visibility = Visibility.Collapsed };
            _externalEmptyState = new KitEmptyState
            {
                State = new EmptyState("No external waits."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_externalEmptyState, "pq.inbox.external.empty");
            _externalList = new ExternalWaitsListElement(_host, _resolver, _controller) { Visibility = Visibility.Collapsed };

            var extCommands = new[]
            {
                new KitCommand("inbox.external.recheck", "Re-check", async ctx =>
                {
                    _ = await _controller.RecheckSelectedExternalAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanRecheckSelectedExternal,
                    Description = "Explicitly re-check the selected external store or PR wait.",
                },
                new KitCommand("inbox.external.recheck-all", "Re-check all visible", async ctx =>
                {
                    _ = await _controller.RecheckVisibleExternalAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanRecheckAllVisibleExternal,
                    Description = "Explicitly re-check every visible external wait listed above.",
                },
                new KitCommand("inbox.external.ai-quiz", "Discuss in AI Quiz session", async ctx =>
                {
                    _ = await _controller.DiscussSelectedExternalInAiQuizAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.quiz",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsEscalateVisible,
                    CanRun = _ => _controller.CanDiscussSelectedExternalInAiQuiz,
                    Description = "Open a focused AI Quiz session for this ticket.",
                },
                new KitCommand("inbox.external.workbench", "Open Workbench", ctx =>
                {
                    _ = _controller.OpenSelectedExternalInWorkbench();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workbench",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsOpenWorkbenchVisible,
                    CanRun = _ => _controller.SelectedExternalItem != null,
                    Description = "Open this ticket in the Ticket Workbench.",
                },
            };

            _externalCommandBar = new KitCommandBar(extCommands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(_externalCommandBar, "External waits actions");
            AutomationProperties.SetAutomationId(_externalCommandBar, "pq.inbox.external.actions");

            var extTop = new StackPanel { Orientation = Orientation.Vertical };
            extTop.Children.Add(_externalHeader);
            extTop.Children.Add(_bannerElement);

            var extBarSurface = new KitBarSurface(hairlineAtTop: true) { Child = _externalCommandBar };
            var extPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(extTop, Dock.Top);
            DockPanel.SetDock(extBarSurface, Dock.Bottom);
            extPane.Children.Add(extTop);
            extPane.Children.Add(extBarSurface);
            extPane.Children.Add(_externalEmptyState);
            extPane.Children.Add(_externalList);

            _stalledHeader = new ExternalSectionHeaderElement(_host, _resolver, "Stalled Recovery", () => _controller.StalledTickets.Count);
            _stalledEmptyState = new KitEmptyState
            {
                State = new EmptyState("No stalled or held tickets."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_stalledEmptyState, "pq.inbox.stalled.empty");
            _stalledList = new StalledTicketsListElement(_host, _resolver, _controller) { Visibility = Visibility.Collapsed };

            var stalledCommands = new[]
            {
                new KitCommand("inbox.stalled.resume", "Resume", async ctx =>
                {
                    _ = await _controller.ResumeSelectedStalledAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanResumeSelectedStalled,
                    Description = "Lift hold or clear quarantine for the selected stalled ticket.",
                },
                new KitCommand("inbox.stalled.workbench", "Open Workbench", ctx =>
                {
                    _ = _controller.OpenSelectedStalledInWorkbench();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workbench",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsOpenWorkbenchVisible,
                    CanRun = _ => _controller.CanOpenSelectedStalledWorkbench,
                    Description = "Open this ticket in the Ticket Workbench.",
                },
                new KitCommand("inbox.stalled.session", "Launch Selective Session", async ctx =>
                {
                    _ = await _controller.LaunchSelectedStalledSessionAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsLaunchSelectiveSessionVisible,
                    CanRun = _ => _controller.CanLaunchSelectedStalledSession,
                    Description = "Launch a selective session for this stalled ticket.",
                },
                new KitCommand("inbox.stalled.ai-quiz", "Discuss in AI Quiz session", async ctx =>
                {
                    _ = await _controller.DiscussSelectedStalledInAiQuizAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.quiz",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsEscalateVisible,
                    CanRun = _ => _controller.CanDiscussSelectedStalledInAiQuiz,
                    Description = "Open a focused AI Quiz session for this ticket.",
                },
            };

            _stalledCommandBar = new KitCommandBar(stalledCommands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(_stalledCommandBar, "Stalled recovery actions");
            AutomationProperties.SetAutomationId(_stalledCommandBar, "pq.inbox.stalled.actions");

            var stalledBarSurface = new KitBarSurface(hairlineAtTop: true) { Child = _stalledCommandBar };
            var stalledPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_stalledHeader, Dock.Top);
            DockPanel.SetDock(stalledBarSurface, Dock.Bottom);
            stalledPane.Children.Add(_stalledHeader);
            stalledPane.Children.Add(stalledBarSurface);
            stalledPane.Children.Add(_stalledEmptyState);
            stalledPane.Children.Add(_stalledList);

            _split = new KitSplit
            {
                First = extPane,
                Second = stalledPane,
                Ratio = 0.50,
                SecondVisible = true,
            };
            Children.Add(_split);

            ApplySpacing();

            _controller.StateChanged += OnControllerStateChanged;
            _controller.ExternalSelectionChanged += OnControllerStateChanged;
            _controller.StalledSelectionChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncAllUi();
        }

        public event EventHandler<InboxToastEventArgs>? ToastRaised
        {
            add => _controller.ToastRaised += value;
            remove => _controller.ToastRaised -= value;
        }

        public event EventHandler<ExternalRecheckResult>? ExternalRechecked
        {
            add => _controller.ExternalRechecked += value;
            remove => _controller.ExternalRechecked -= value;
        }

        public event EventHandler<InboxDecisionResult>? StalledResumed
        {
            add => _controller.StalledResumed += value;
            remove => _controller.StalledResumed -= value;
        }

        public ExternalAndStalledTabController Controller => _controller;

        public void UpdateItems(IReadOnlyList<ExternalWaitItem> externalWaits, IReadOnlyList<StalledTicketItem> stalledTickets)
        {
            _controller.SetItems(externalWaits, stalledTickets);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.ExternalSelectionChanged -= OnControllerStateChanged;
            _controller.StalledSelectionChanged -= OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _externalHeader.InvalidateVisual();
                _bannerElement.InvalidateVisual();
                _externalList.InvalidateVisual();
                _stalledHeader.InvalidateVisual();
                _stalledList.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            _externalCommandBar.Margin = new Thickness(gap * 0.5, gap * 0.25, gap * 0.5, gap * 0.25);
            _stalledCommandBar.Margin = new Thickness(gap * 0.5, gap * 0.25, gap * 0.5, gap * 0.25);
        }

        private void SyncAllUi()
        {
            bool hasExt = _controller.ExternalWaits.Count > 0;
            _externalEmptyState.Visibility = hasExt ? Visibility.Collapsed : Visibility.Visible;
            _externalList.Visibility = hasExt ? Visibility.Visible : Visibility.Collapsed;
            _bannerElement.Visibility = _controller.HasExternalBanner ? Visibility.Visible : Visibility.Collapsed;

            bool hasStalled = _controller.StalledTickets.Count > 0;
            _stalledEmptyState.Visibility = hasStalled ? Visibility.Collapsed : Visibility.Visible;
            _stalledList.Visibility = hasStalled ? Visibility.Visible : Visibility.Collapsed;

            _externalHeader.InvalidateVisual();
            _bannerElement.InvalidateVisual();
            _externalList.InvalidateVisual();
            _stalledHeader.InvalidateVisual();
            _stalledList.InvalidateVisual();
            _externalCommandBar.Refresh();
            _stalledCommandBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed)
            {
                return;
            }
            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }
    }

    internal sealed class ExternalSectionHeaderElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly string _title;
        private readonly Func<int> _countProvider;

        public ExternalSectionHeaderElement(PqKitHost host, RichSurfacePaletteResolver resolver, string title, Func<int> countProvider)
        {
            _host = host;
            _resolver = resolver;
            _title = title;
            _countProvider = countProvider;
            ClipToBounds = true;
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            return new Size(double.IsInfinity(availableSize.Width) ? 300 : availableSize.Width, Math.Max(30.0, m.LineHeight + m.Gap * 2.5));
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairlinePen != null)
            {
                dc.DrawLine(hairlinePen, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            FormattedText titleFt = new FormattedText(_title, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd);
            dc.DrawText(titleFt, new Point(m.Gutter, (height - titleFt.Height) * 0.5));
            string countText = string.Format(CultureInfo.InvariantCulture, "{0} item(s)", _countProvider());
            FormattedText countFt = new FormattedText(countText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textMuted, ppd);
            dc.DrawText(countFt, new Point(Math.Max(m.Gutter, width - m.Gutter - countFt.Width), (height - countFt.Height) * 0.5));
        }
    }

    internal sealed class ExternalRecheckBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ExternalAndStalledTabController _controller;

        public ExternalRecheckBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver, ExternalAndStalledTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "External re-check result banner");
            AutomationProperties.SetAutomationId(this, "pq.inbox.external.banner");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            return new Size(double.IsInfinity(availableSize.Width) ? 300 : availableSize.Width, Math.Max(28.0, m.LineHeight + m.Gap * 2));
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2 || !_controller.HasExternalBanner)
            {
                return;
            }
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            (string bgRole, string inkRole, string prefix) = _controller.ExternalBannerKind switch
            {
                InboxToastKind.Success => ("SuccessTint", "SuccessInk", "[OK] "),
                InboxToastKind.Warning => ("WarningTint", "WarningInk", "[WARN] "),
                InboxToastKind.Error => ("DangerTint", "DangerInk", "[ERR] "),
                _ => ("InfoTint", "InfoInk", "[INFO] "),
            };
            Brush? bg = _resolver.ResolveBrush(this, bgRole);
            Brush? ink = _resolver.ResolveBrush(this, inkRole);
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairlinePen != null)
            {
                dc.DrawLine(hairlinePen, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            FormattedText ft = new FormattedText(prefix + _controller.ExternalBannerText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20, width - m.Gutter * 2),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(ft, new Point(m.Gutter, (height - ft.Height) * 0.5));
        }
    }

    internal sealed class ExternalWaitsListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ExternalAndStalledTabController _controller;
        private double _scrollOffset;

        public ExternalWaitsListElement(PqKitHost host, RichSurfacePaletteResolver resolver, ExternalAndStalledTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "External waits");
            AutomationProperties.SetAutomationId(this, "pq.inbox.external.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -44 : 44));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double CardHeight => Math.Max(74.0, _host.Metrics().RowHeight * 2.7);
        private double CardGap => Math.Max(4.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            double stride = CardHeight + CardGap;
            int idx = (int)Math.Floor((y - CardGap) / stride);
            if (idx >= 0 && idx < _controller.ExternalWaits.Count)
            {
                _controller.SelectExternalIndex(idx);
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _controller.ExternalWaits.Count;
            if (count == 0)
            {
                return;
            }
            int current = Math.Max(0, _controller.SelectedExternalIndex);
            if (e.Key == Key.Down && current < count - 1) { _controller.SelectExternalIndex(current + 1); e.Handled = true; }
            else if (e.Key == Key.Up && current > 0) { _controller.SelectExternalIndex(current - 1); e.Handled = true; }
            else if (e.Key == Key.Home) { _controller.SelectExternalIndex(0); e.Handled = true; }
            else if (e.Key == Key.End) { _controller.SelectExternalIndex(count - 1); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? info = _resolver.ResolveBrush(this, "Info");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double cardH = CardHeight;
            double gap = CardGap;
            double totalH = gap + _controller.ExternalWaits.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double y = gap - _scrollOffset;
            double cardW = Math.Max(40, width - gap * 2);

            for (int i = 0; i < _controller.ExternalWaits.Count; i++)
            {
                ExternalWaitItem item = _controller.ExternalWaits[i];
                if (y + cardH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedExternalIndex;
                    Rect rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    string meta = $"{SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)} | {SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount)}";
                    FormattedText metaFt = new FormattedText(meta, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, item.FreesCount > 0 ? warning : textMuted, ppd);
                    FormattedText topFt = new FormattedText($"[{item.Repo}] {item.TicketId} - {item.Title}", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, selected ? accent : textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 3 - metaFt.Width),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(topFt, new Point(rect.X + gap, rect.Y + gap * 0.7));
                    dc.DrawText(metaFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - metaFt.Width), rect.Y + gap * 0.7));

                    string targetsLine = item.Targets.Count > 0
                        ? string.Join(" | ", item.Targets.Select(ExternalAndStalledTabController.FormatTargetLabel))
                        : item.StatusNote;
                    FormattedText tFt = new FormattedText(targetsLine, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, info, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(tFt, new Point(rect.X + gap, rect.Y + gap * 0.7 + topFt.Height + 3));

                    if (_controller.LastRecheckResults.TryGetValue(item.TicketRef, out ExternalRecheckResult? last))
                    {
                        string lastLine = string.IsNullOrWhiteSpace(last.Reason) ? last.Action : last.Reason;
                        FormattedText lFt = new FormattedText($"Last check: {lastLine}", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                        {
                            MaxTextWidth = Math.Max(20, cardW - gap * 2),
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(lFt, new Point(rect.X + gap, Math.Max(rect.Y + gap, rect.Bottom - gap * 0.6 - lFt.Height)));
                    }
                }
                y += cardH + gap;
            }
        }
    }

    internal sealed class StalledTicketsListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ExternalAndStalledTabController _controller;
        private double _scrollOffset;

        public StalledTicketsListElement(PqKitHost host, RichSurfacePaletteResolver resolver, ExternalAndStalledTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Stalled and held tickets");
            AutomationProperties.SetAutomationId(this, "pq.inbox.stalled.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -44 : 44));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double CardHeight => Math.Max(70.0, _host.Metrics().RowHeight * 2.5);
        private double CardGap => Math.Max(4.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            double stride = CardHeight + CardGap;
            int idx = (int)Math.Floor((y - CardGap) / stride);
            if (idx >= 0 && idx < _controller.StalledTickets.Count)
            {
                _controller.SelectStalledIndex(idx);
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _controller.StalledTickets.Count;
            if (count == 0)
            {
                return;
            }
            int current = Math.Max(0, _controller.SelectedStalledIndex);
            if (e.Key == Key.Down && current < count - 1) { _controller.SelectStalledIndex(current + 1); e.Handled = true; }
            else if (e.Key == Key.Up && current > 0) { _controller.SelectStalledIndex(current - 1); e.Handled = true; }
            else if (e.Key == Key.Home) { _controller.SelectStalledIndex(0); e.Handled = true; }
            else if (e.Key == Key.End) { _controller.SelectStalledIndex(count - 1); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double cardH = CardHeight;
            double gap = CardGap;
            double totalH = gap + _controller.StalledTickets.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double y = gap - _scrollOffset;
            double cardW = Math.Max(40, width - gap * 2);

            for (int i = 0; i < _controller.StalledTickets.Count; i++)
            {
                StalledTicketItem item = _controller.StalledTickets[i];
                if (y + cardH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedStalledIndex;
                    Rect rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    string badge = ExternalAndStalledTabController.FormatStallKindBadge(item.StallKind);
                    string meta = $"{SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)} | {SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount)}";
                    FormattedText metaFt = new FormattedText(meta, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, item.FreesCount > 0 ? warning : textMuted, ppd);
                    FormattedText topFt = new FormattedText($"{badge} [{item.Repo}] {item.TicketId}", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, selected ? accent : warning, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 3 - metaFt.Width),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(topFt, new Point(rect.X + gap, rect.Y + gap * 0.7));
                    dc.DrawText(metaFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - metaFt.Width), rect.Y + gap * 0.7));

                    string detail = $"{item.Title} - {item.Reason}";
                    FormattedText dFt = new FormattedText(detail, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 2,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(dFt, new Point(rect.X + gap, rect.Y + gap * 0.7 + topFt.Height + 2));
                }
                y += cardH + gap;
            }
        }
    }
#endif
}
