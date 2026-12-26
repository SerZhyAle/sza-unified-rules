#nullable enable
// CANONR-1034 (child 4/6 of CANONR-0937): Tab 3 (Owner Actions) pure-.NET controller plus
// WPF + Sza.UiKit 0.19.1 grouped sitting view. Organizes DO: items across all 9 fixed sitting
// types with total unlocked counts, required observed-result text for Done, owner-acts.ps1 -Defer
// routing, optional voice dictation, and AI Quiz escalation. Zero hex colors, zero WinForms.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;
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
    public sealed class OwnerSittingSummaryInfo
    {
        public OwnerSittingKind SittingKind { get; init; }
        public string SittingKey { get; init; } = string.Empty;
        public string SittingTitle { get; init; } = string.Empty;
        public int ItemCount { get; init; }
        public int TotalFreesCount { get; init; }
        public int DeferredCount { get; init; }
        public int NotYetDueCount { get; init; }
    }

    public sealed class OwnerActionDisplayRow
    {
        public bool IsSittingHeader { get; init; }
        public OwnerSittingKind SittingKind { get; init; }
        public string SittingKey { get; init; } = string.Empty;
        public string SittingTitle { get; init; } = string.Empty;
        public int SittingItemCount { get; init; }
        public int SittingTotalFreesCount { get; init; }
        public int SittingIndex { get; init; } = -1;
        public OwnerActionItem? Item { get; init; }
        public int ItemIndex { get; init; } = -1;
    }

    /// <summary>
    /// Controller for Tab 3 (Owner Actions): groups <c>DO:</c> items by the 9 fixed sitting types,
    /// requires a non-empty observed result before enabling Done, routes Defer through
    /// <c>owner-acts.ps1 -Defer</c>, and keeps optional voice/escalation/workbench seams hidden
    /// when unregistered.
    /// </summary>
    public sealed class OwnerActionsTabController : IDisposable
    {
        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly string[] _idPrefixes;
        private readonly List<OwnerSittingGroup> _sittings = new List<OwnerSittingGroup>();
        private readonly List<OwnerActionItem> _items = new List<OwnerActionItem>();
        private readonly List<int> _itemSittingIndices = new List<int>();
        private readonly List<OwnerActionDisplayRow> _displayRows = new List<OwnerActionDisplayRow>();

        private int _selectedIndex = -1;
        private InboxSpecFingerprint? _selectedFingerprint;
        private string _observedResultText = string.Empty;
        private bool _isBusy;
        private bool _isDictating;
        private string _voiceStatusText = string.Empty;
        private bool _disposed;

        public OwnerActionsTabController(
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            IEnumerable<string>? idPrefixes = null)
        {
            _decisionService = decisionService ?? throw new ArgumentNullException(nameof(decisionService));
            _hooks = hooks ?? InboxQuizHooks.Empty;
            _idPrefixes = idPrefixes?.Where(p => !string.IsNullOrWhiteSpace(p)).ToArray() ?? Array.Empty<string>();

            if (_hooks.VoiceInputProvider != null)
            {
                _hooks.VoiceInputProvider.AvailabilityChanged += OnVoiceAvailabilityChanged;
            }
        }

        public event EventHandler? StateChanged;
        public event EventHandler? SelectedItemChanged;
        public event EventHandler<InboxToastEventArgs>? ToastRaised;
        public event EventHandler<InboxDecisionResult>? ActionDecided;

        public IReadOnlyList<OwnerSittingGroup> Sittings => _sittings;
        public IReadOnlyList<OwnerActionItem> Items => _items;
        public IReadOnlyList<OwnerActionDisplayRow> DisplayRows => _displayRows;
        public int SelectedIndex => _selectedIndex;
        public OwnerActionItem? SelectedItem =>
            _selectedIndex >= 0 && _selectedIndex < _items.Count ? _items[_selectedIndex] : null;
        public OwnerSittingGroup? SelectedSitting
        {
            get
            {
                if (_selectedIndex < 0 || _selectedIndex >= _itemSittingIndices.Count)
                {
                    return null;
                }
                int sIdx = _itemSittingIndices[_selectedIndex];
                return sIdx >= 0 && sIdx < _sittings.Count ? _sittings[sIdx] : null;
            }
        }

        public InboxQuizHooks Hooks => _hooks;
        public bool IsBusy => _isBusy;
        public bool IsDictating => _isDictating;
        public string VoiceStatusText => _voiceStatusText;

        public bool IsVoiceDictationVisible => _hooks.CanDictateVoice;
        public bool IsEscalateVisible => _hooks.CanEscalateToAiQuiz;
        public bool IsOpenWorkbenchVisible => _hooks.CanOpenWorkbench;

        public string ObservedResultText
        {
            get => _observedResultText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_observedResultText, next, StringComparison.Ordinal))
                {
                    _observedResultText = next;
                    RaiseStateChanged();
                }
            }
        }

        public bool CanMarkDone => SelectedItem != null && !_isBusy && !string.IsNullOrWhiteSpace(_observedResultText);
        public bool CanDeferItem => SelectedItem != null && !_isBusy;
        public bool CanDeferSitting => SelectedSitting != null && SelectedSitting.Items.Count > 0 && !_isBusy;
        public bool CanDiscussInAiQuiz => SelectedItem != null && !_isBusy && _hooks.CanEscalateToAiQuiz;

        public static IReadOnlyList<OwnerSittingInfo> GetFixedSittings() => InboxQuizSpecParser.GetAllSittings();

        public IReadOnlyList<OwnerSittingSummaryInfo> GetAllSittingSummaries()
        {
            IReadOnlyList<OwnerSittingInfo> fixedSittings = InboxQuizSpecParser.GetAllSittings();
            var summaries = new List<OwnerSittingSummaryInfo>(fixedSittings.Count);
            for (int i = 0; i < fixedSittings.Count; i++)
            {
                OwnerSittingInfo info = fixedSittings[i];
                OwnerSittingGroup? group = _sittings.FirstOrDefault(g => g.SittingKind == info.Kind);
                summaries.Add(new OwnerSittingSummaryInfo
                {
                    SittingKind = info.Kind,
                    SittingKey = info.Key,
                    SittingTitle = info.Title,
                    ItemCount = group?.Items.Count ?? 0,
                    TotalFreesCount = group?.TotalFreesCount ?? 0,
                    DeferredCount = group?.DeferredCount ?? 0,
                    NotYetDueCount = group?.NotYetDueCount ?? 0,
                });
            }
            return summaries;
        }

        public void SetSittings(IReadOnlyList<OwnerSittingGroup>? sittings)
        {
            string? prevRef = SelectedItem?.TicketRef;
            _sittings.Clear();
            if (sittings != null)
            {
                for (int i = 0; i < sittings.Count; i++)
                {
                    OwnerSittingGroup? raw = sittings[i];
                    if (raw == null || raw.Items.Count == 0)
                    {
                        continue;
                    }
                    OwnerSittingInfo info = InboxQuizSpecParser.GetSittingInfo(raw.SittingKind);
                    List<OwnerActionItem> validItems = raw.Items.Where(x => x != null).ToList();
                    if (validItems.Count == 0)
                    {
                        continue;
                    }
                    int totalFrees = raw.TotalFreesCount > 0 ? raw.TotalFreesCount : ComputeGroupFreesCount(validItems);
                    _sittings.Add(new OwnerSittingGroup
                    {
                        SittingKind = raw.SittingKind,
                        SittingKey = !string.IsNullOrWhiteSpace(raw.SittingKey) ? raw.SittingKey : info.Key,
                        SittingTitle = !string.IsNullOrWhiteSpace(raw.SittingTitle) ? raw.SittingTitle : info.Title,
                        Items = validItems,
                        TotalFreesCount = totalFrees,
                        DeferredCount = validItems.Count(x => x.IsDeferred),
                        NotYetDueCount = validItems.Count(x => x.IsNotYetDue),
                        MaxPriority = validItems.Max(x => x.Priority),
                        MaxAgeDays = validItems.Max(x => x.AgeDays),
                    });
                }
            }

            RebuildDisplayRows();
            int nextIndex = ResolveNextIndex(prevRef);
            bool clearInputs = !string.Equals(
                prevRef,
                nextIndex >= 0 ? _items[nextIndex].TicketRef : null,
                StringComparison.OrdinalIgnoreCase);
            ApplySelection(nextIndex, clearInputs);
        }

        public void SetItems(IReadOnlyList<OwnerActionItem>? items)
        {
            var grouped = new List<OwnerSittingGroup>();
            if (items != null)
            {
                List<OwnerActionItem> valid = items.Where(x => x != null).ToList();
                foreach (OwnerSittingInfo info in InboxQuizSpecParser.GetAllSittings())
                {
                    List<OwnerActionItem> members = valid.Where(i => i.SittingKind == info.Kind).ToList();
                    if (members.Count == 0)
                    {
                        continue;
                    }
                    grouped.Add(new OwnerSittingGroup
                    {
                        SittingKind = info.Kind,
                        SittingKey = info.Key,
                        SittingTitle = info.Title,
                        Items = members,
                        TotalFreesCount = ComputeGroupFreesCount(members),
                        DeferredCount = members.Count(m => m.IsDeferred),
                        NotYetDueCount = members.Count(m => m.IsNotYetDue),
                        MaxPriority = members.Max(m => m.Priority),
                        MaxAgeDays = members.Max(m => m.AgeDays),
                    });
                }
            }
            SetSittings(grouped);
        }

        public bool SelectIndex(int index)
        {
            if (index < 0 || index >= _items.Count)
            {
                return false;
            }
            if (index == _selectedIndex)
            {
                return true;
            }
            ApplySelection(index, clearInputs: true);
            return true;
        }

        public bool SelectByTicketRef(string ticketRef)
        {
            if (string.IsNullOrWhiteSpace(ticketRef))
            {
                return false;
            }
            int idx = _items.FindIndex(x => string.Equals(x.TicketRef, ticketRef.Trim(), StringComparison.OrdinalIgnoreCase));
            return idx >= 0 && SelectIndex(idx);
        }

        public async Task<InboxDecisionResult> CompleteSelectedAsync(CancellationToken ct = default)
        {
            OwnerActionItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No owner action is selected.");
            }
            if (string.IsNullOrWhiteSpace(_observedResultText))
            {
                return EmitFailure(item.TicketRef, "Enter the observed result before clicking Done.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                string actionText = !string.IsNullOrWhiteSpace(item.PrimaryActionText)
                    ? item.PrimaryActionText
                    : (item.ActionTexts.Count > 0 ? item.ActionTexts[0] : string.Empty);

                InboxDecisionResult result = await _decisionService.CompleteOwnerActionAsync(
                    item,
                    _observedResultText.Trim(),
                    actionText,
                    _idPrefixes,
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    string priorStatus = string.IsNullOrWhiteSpace(item.Status) ? "BlockQuestions" : item.Status;
                    bool settledOrMoved = result.SpecWrite?.AllItemsSettled == true
                        || !string.Equals(result.TargetStatus, priorStatus, StringComparison.OrdinalIgnoreCase);

                    if (settledOrMoved)
                    {
                        RemoveSelectedAndAdvance();
                        RaiseToast(InboxToastKind.Success, $"Completed owner action for {item.TicketRef} -> {result.TargetStatus}.", item.TicketRef);
                    }
                    else
                    {
                        _observedResultText = string.Empty;
                        LoadSelectedFingerprint();
                        RaiseToast(InboxToastKind.Success, $"Recorded result for {item.TicketRef}; other open items remain.", item.TicketRef);
                    }
                    ActionDecided?.Invoke(this, result);
                }
                else
                {
                    RaiseToast(result.ConflictDetected ? InboxToastKind.Warning : InboxToastKind.Error, result.Message, item.TicketRef);
                }
                return result;
            }
            catch (Exception ex)
            {
                return EmitFailure(item.TicketRef, ex.Message);
            }
            finally
            {
                _isBusy = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxDecisionResult> DeferSelectedAsync(CancellationToken ct = default)
        {
            OwnerActionItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No owner action is selected.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.DeferOwnerActionAsync(item, ct).ConfigureAwait(false);
                if (result.Success)
                {
                    RemoveSelectedAndAdvance();
                    RaiseToast(InboxToastKind.Info, $"Deferred {item.TicketRef}.", item.TicketRef);
                    ActionDecided?.Invoke(this, result);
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
                _isBusy = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxDecisionResult> DeferSelectedSittingAsync(CancellationToken ct = default)
        {
            OwnerSittingGroup? sitting = SelectedSitting;
            if (sitting == null || sitting.Items.Count == 0)
            {
                return EmitFailure(string.Empty, "No sitting is selected.");
            }
            if (_isBusy)
            {
                return EmitFailure(sitting.SittingKey, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.DeferOwnerActionAsync(sitting.SittingKey, ct).ConfigureAwait(false);
                if (result.Success)
                {
                    int sIdx = _sittings.FindIndex(s => s.SittingKind == sitting.SittingKind);
                    if (sIdx >= 0)
                    {
                        _sittings.RemoveAt(sIdx);
                    }
                    RebuildDisplayRows();
                    int nextIndex = _items.Count == 0 ? -1 : 0;
                    ApplySelection(nextIndex, clearInputs: true);
                    RaiseToast(InboxToastKind.Info, $"Deferred sitting '{sitting.SittingKey}'.", sitting.SittingKey);
                    ActionDecided?.Invoke(this, result);
                }
                else
                {
                    RaiseToast(InboxToastKind.Error, result.Message, sitting.SittingKey);
                }
                return result;
            }
            catch (Exception ex)
            {
                return EmitFailure(sitting.SittingKey, ex.Message);
            }
            finally
            {
                _isBusy = false;
                RaiseStateChanged();
            }
        }

        public async Task<VoiceDictationResult> DictateObservedResultAsync(string? languageHint = null, CancellationToken ct = default)
        {
            OwnerActionItem? item = SelectedItem;
            if (!_hooks.CanDictateVoice)
            {
                return VoiceDictationResult.FromError("Voice input is not available.");
            }
            if (_isDictating)
            {
                _hooks.CancelVoiceDictation();
                _isDictating = false;
                _voiceStatusText = "Dictation cancelled.";
                RaiseStateChanged();
                return VoiceDictationResult.FromCancel();
            }

            _isDictating = true;
            _voiceStatusText = "Listening..";
            RaiseStateChanged();
            try
            {
                VoiceDictationResult result = await _hooks.DictateOnceAsync(
                    item?.Repo ?? string.Empty,
                    item?.TicketId ?? string.Empty,
                    _observedResultText,
                    languageHint,
                    ct).ConfigureAwait(false);

                if (result.Succeeded)
                {
                    _observedResultText = InboxQuizHooks.MergeDictatedText(_observedResultText, result.Text);
                    _voiceStatusText = "Observed result dictated (review before Done).";
                    RaiseToast(InboxToastKind.Info, "Dictated text inserted into observed result.", item?.TicketRef ?? string.Empty);
                }
                else if (result.Cancelled)
                {
                    _voiceStatusText = "Dictation cancelled.";
                }
                else
                {
                    _voiceStatusText = result.ErrorMessage ?? "Dictation failed.";
                    RaiseToast(InboxToastKind.Warning, _voiceStatusText, item?.TicketRef ?? string.Empty);
                }
                return result;
            }
            finally
            {
                _isDictating = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxAiQuizEscalationResult> DiscussSelectedInAiQuizAsync(CancellationToken ct = default)
        {
            OwnerActionItem? item = SelectedItem;
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No owner action is selected.");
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
                    ContextSummary = !string.IsNullOrWhiteSpace(item.PrimaryActionText) ? item.PrimaryActionText : item.Title,
                    SourceTab = InboxTabKind.OwnerActions,
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Launched ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Launched ? $"Opened AI Quiz session for {item.TicketRef}." : "Could not open AI Quiz session."),
                item.TicketRef);
            return result;
        }

        public bool OpenSelectedInWorkbench()
        {
            OwnerActionItem? item = SelectedItem;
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

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            if (_hooks.VoiceInputProvider != null)
            {
                _hooks.VoiceInputProvider.AvailabilityChanged -= OnVoiceAvailabilityChanged;
            }
        }

        private void RebuildDisplayRows()
        {
            _items.Clear();
            _itemSittingIndices.Clear();
            _displayRows.Clear();

            for (int sIdx = 0; sIdx < _sittings.Count; sIdx++)
            {
                OwnerSittingGroup group = _sittings[sIdx];
                _displayRows.Add(new OwnerActionDisplayRow
                {
                    IsSittingHeader = true,
                    SittingKind = group.SittingKind,
                    SittingKey = group.SittingKey,
                    SittingTitle = group.SittingTitle,
                    SittingItemCount = group.Items.Count,
                    SittingTotalFreesCount = group.TotalFreesCount,
                    SittingIndex = sIdx,
                });

                for (int i = 0; i < group.Items.Count; i++)
                {
                    OwnerActionItem item = group.Items[i];
                    int flatIdx = _items.Count;
                    _items.Add(item);
                    _itemSittingIndices.Add(sIdx);
                    _displayRows.Add(new OwnerActionDisplayRow
                    {
                        IsSittingHeader = false,
                        SittingKind = group.SittingKind,
                        SittingKey = group.SittingKey,
                        SittingTitle = group.SittingTitle,
                        SittingItemCount = group.Items.Count,
                        SittingTotalFreesCount = group.TotalFreesCount,
                        SittingIndex = sIdx,
                        Item = item,
                        ItemIndex = flatIdx,
                    });
                }
            }
        }

        private int ResolveNextIndex(string? prevRef)
        {
            if (_items.Count == 0)
            {
                return -1;
            }
            if (!string.IsNullOrEmpty(prevRef))
            {
                int found = _items.FindIndex(x => string.Equals(x.TicketRef, prevRef, StringComparison.OrdinalIgnoreCase));
                if (found >= 0)
                {
                    return found;
                }
            }
            return 0;
        }

        private void ApplySelection(int nextIndex, bool clearInputs)
        {
            _selectedIndex = nextIndex;
            if (clearInputs)
            {
                _observedResultText = string.Empty;
                _voiceStatusText = string.Empty;
            }
            LoadSelectedFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        private void RemoveSelectedAndAdvance()
        {
            if (_selectedIndex < 0 || _selectedIndex >= _items.Count)
            {
                return;
            }
            OwnerActionItem removed = _items[_selectedIndex];
            int sIdx = _itemSittingIndices[_selectedIndex];
            if (sIdx >= 0 && sIdx < _sittings.Count)
            {
                OwnerSittingGroup group = _sittings[sIdx];
                List<OwnerActionItem> remaining = group.Items
                    .Where(x => !string.Equals(x.TicketRef, removed.TicketRef, StringComparison.OrdinalIgnoreCase))
                    .ToList();
                if (remaining.Count == 0)
                {
                    _sittings.RemoveAt(sIdx);
                }
                else
                {
                    _sittings[sIdx] = new OwnerSittingGroup
                    {
                        SittingKind = group.SittingKind,
                        SittingKey = group.SittingKey,
                        SittingTitle = group.SittingTitle,
                        Items = remaining,
                        TotalFreesCount = ComputeGroupFreesCount(remaining),
                        DeferredCount = remaining.Count(x => x.IsDeferred),
                        NotYetDueCount = remaining.Count(x => x.IsNotYetDue),
                        MaxPriority = remaining.Max(x => x.Priority),
                        MaxAgeDays = remaining.Max(x => x.AgeDays),
                    };
                }
            }

            RebuildDisplayRows();
            int nextIndex = _items.Count == 0 ? -1 : Math.Min(_selectedIndex, _items.Count - 1);
            _selectedIndex = nextIndex;
            _observedResultText = string.Empty;
            _voiceStatusText = string.Empty;
            LoadSelectedFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
        }

        private void LoadSelectedFingerprint()
        {
            OwnerActionItem? item = SelectedItem;
            if (item == null || string.IsNullOrWhiteSpace(item.SpecPath) || !File.Exists(item.SpecPath))
            {
                _selectedFingerprint = null;
                return;
            }
            try
            {
                _selectedFingerprint = InboxQuizSpecWriter.CaptureFingerprint(item.SpecPath);
            }
            catch
            {
                _selectedFingerprint = null;
            }
        }

        private static int ComputeGroupFreesCount(IReadOnlyList<OwnerActionItem> members)
        {
            int distinctChain = members
                .Where(m => m.UnblockChain != null)
                .SelectMany(m => m.UnblockChain)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .Count();
            int sumFrees = members.Sum(m => Math.Max(0, m.FreesCount));
            return Math.Max(distinctChain, sumFrees);
        }

        private InboxDecisionResult EmitFailure(string ticketRef, string message)
        {
            RaiseToast(InboxToastKind.Error, message, ticketRef);
            return new InboxDecisionResult { Success = false, TicketRef = ticketRef, Message = message };
        }

        private void OnVoiceAvailabilityChanged(object? sender, bool available)
        {
            _ = available;
            RaiseStateChanged();
        }

        private void RaiseToast(InboxToastKind kind, string message, string ticketRef)
        {
            ToastRaised?.Invoke(this, new InboxToastEventArgs(kind, message, ticketRef));
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_INBOX_CORE_ONLY
    /// <summary>
    /// Grouped Owner Actions surface built with <c>Sza.UiKit 0.19.1</c> controls: displays all 9
    /// fixed sitting groups with unlocked ticket totals on the left, full action details and
    /// inline observed-result + Done/Defer bar on the right. Zero hex colors, zero WinForms.
    /// </summary>
    public sealed class OwnerActionsTabView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly OwnerActionsTabController _controller;
        private readonly bool _ownsController;
        private readonly KitEmptyState _emptyState;
        private readonly KitSplit _split;
        private readonly OwnerSittingListElement _listElement;
        private readonly OwnerActionDetailElement _detailElement;
        private readonly KitTextBox _resultBox;
        private readonly KitCommandBar _commandBar;
        private bool _syncingBoxes;
        private bool _disposed;

        public OwnerActionsTabView(
            PqKitHost host,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            IEnumerable<string>? idPrefixes = null,
            OwnerActionsTabController? controller = null)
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
                _controller = new OwnerActionsTabController(decisionService, hooks, idPrefixes);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Owner actions");
            AutomationProperties.SetAutomationId(this, "pq.inbox.owner-actions");

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No owner actions waiting."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.inbox.owner-actions.empty");

            _listElement = new OwnerSittingListElement(_host, _resolver, _controller);
            _detailElement = new OwnerActionDetailElement(_host, _resolver, _controller);

            _resultBox = new KitTextBox { Placeholder = "Observed result (required for Done).." };
            AutomationProperties.SetName(_resultBox, "Observed result");
            AutomationProperties.SetAutomationId(_resultBox, "pq.inbox.owner-actions.result");

            var commands = new[]
            {
                new KitCommand("inbox.owner.done", "Done", async ctx =>
                {
                    _ = await _controller.CompleteSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "status.ok",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanMarkDone,
                    DisabledReason = _ => string.IsNullOrWhiteSpace(_controller.ObservedResultText)
                        ? "Enter the observed result first."
                        : "Busy.",
                    Description = "Mark this owner action done with your observed result.",
                },
                new KitCommand("inbox.owner.defer", "Defer", async ctx =>
                {
                    _ = await _controller.DeferSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanDeferItem,
                    Description = "Defer this owner action via owner-acts.ps1 -Defer.",
                },
                new KitCommand("inbox.owner.defer-sitting", "Defer sitting", async ctx =>
                {
                    _ = await _controller.DeferSelectedSittingAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanDeferSitting,
                    Description = "Defer this entire sitting group via owner-acts.ps1 -Defer.",
                },
                new KitCommand("inbox.owner.dictate", "Dictate", async ctx =>
                {
                    _ = await _controller.DictateObservedResultAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsDictating ? "Stop" : "Dictate",
                    Visible = () => _controller.IsVoiceDictationVisible,
                    CanRun = _ => _controller.IsVoiceDictationVisible && _controller.SelectedItem != null && !_controller.IsBusy,
                    Description = "Dictate the observed result without submitting automatically.",
                },
                new KitCommand("inbox.owner.ai-quiz", "Discuss in AI Quiz session", async ctx =>
                {
                    _ = await _controller.DiscussSelectedInAiQuizAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.quiz",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsEscalateVisible,
                    CanRun = _ => _controller.CanDiscussInAiQuiz,
                    Description = "Open a focused AI Quiz session for this ticket.",
                },
                new KitCommand("inbox.owner.workbench", "Open Workbench", ctx =>
                {
                    _ = _controller.OpenSelectedInWorkbench();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workbench",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsOpenWorkbenchVisible,
                    CanRun = _ => _controller.SelectedItem != null,
                    Description = "Open this ticket in the Ticket Workbench.",
                },
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(_commandBar, "Owner action controls");
            AutomationProperties.SetAutomationId(_commandBar, "pq.inbox.owner-actions.controls");

            var bottomStack = new StackPanel { Orientation = Orientation.Vertical };
            bottomStack.Children.Add(_resultBox);
            bottomStack.Children.Add(_commandBar);

            var actionBarSurface = new KitBarSurface(hairlineAtTop: true)
            {
                Child = bottomStack,
            };

            var rightPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(actionBarSurface, Dock.Bottom);
            rightPane.Children.Add(actionBarSurface);
            rightPane.Children.Add(_detailElement);

            _split = new KitSplit
            {
                First = _listElement,
                Second = rightPane,
                Ratio = 0.42,
                SecondVisible = true,
                Visibility = Visibility.Collapsed,
            };

            Children.Add(_emptyState);
            Children.Add(_split);

            ApplySpacing();

            _resultBox.TextChanged += OnResultBoxChanged;
            _controller.StateChanged += OnControllerStateChanged;
            _controller.SelectedItemChanged += OnControllerSelectedItemChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncAllUi();
        }

        public event EventHandler<InboxToastEventArgs>? ToastRaised
        {
            add => _controller.ToastRaised += value;
            remove => _controller.ToastRaised -= value;
        }

        public event EventHandler<InboxDecisionResult>? ActionDecided
        {
            add => _controller.ActionDecided += value;
            remove => _controller.ActionDecided -= value;
        }

        public OwnerActionsTabController Controller => _controller;

        public void UpdateSittings(IReadOnlyList<OwnerSittingGroup> sittings)
        {
            _controller.SetSittings(sittings);
        }

        public void UpdateItems(IReadOnlyList<OwnerActionItem> items)
        {
            _controller.SetItems(items);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _resultBox.TextChanged -= OnResultBoxChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.SelectedItemChanged -= OnControllerSelectedItemChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }

        private void OnResultBoxChanged(object sender, TextChangedEventArgs e)
        {
            if (_syncingBoxes)
            {
                return;
            }
            _controller.ObservedResultText = _resultBox.Text ?? string.Empty;
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnControllerSelectedItemChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _listElement.InvalidateVisual();
                _detailElement.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            _resultBox.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _commandBar.Margin = new Thickness(gap * 0.5, 0, gap * 0.5, gap * 0.5);
        }

        private void SyncAllUi()
        {
            bool hasItems = _controller.Items.Count > 0;
            _emptyState.Visibility = hasItems ? Visibility.Collapsed : Visibility.Visible;
            _split.Visibility = hasItems ? Visibility.Visible : Visibility.Collapsed;

            _syncingBoxes = true;
            try
            {
                if (!string.Equals(_resultBox.Text, _controller.ObservedResultText, StringComparison.Ordinal))
                {
                    _resultBox.Text = _controller.ObservedResultText;
                    _resultBox.CaretIndex = _resultBox.Text.Length;
                }
            }
            finally
            {
                _syncingBoxes = false;
            }

            _listElement.InvalidateVisual();
            _detailElement.InvalidateVisual();
            _commandBar.Refresh();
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

    internal sealed class OwnerSittingListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly OwnerActionsTabController _controller;
        private double _scrollOffset;

        public OwnerSittingListElement(PqKitHost host, RichSurfacePaletteResolver resolver, OwnerActionsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Grouped owner actions");
            AutomationProperties.SetAutomationId(this, "pq.inbox.owner-actions.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -44 : 44));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double HeaderHeight => Math.Max(32.0, _host.Metrics().RowHeight * 1.3);
        private double CardHeight => Math.Max(66.0, _host.Metrics().RowHeight * 2.4);
        private double RowGap => Math.Max(4.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double targetY = e.GetPosition(this).Y + _scrollOffset;
            double y = RowGap;
            IReadOnlyList<OwnerActionDisplayRow> rows = _controller.DisplayRows;
            for (int i = 0; i < rows.Count; i++)
            {
                OwnerActionDisplayRow row = rows[i];
                double h = row.IsSittingHeader ? HeaderHeight : CardHeight;
                if (targetY >= y && targetY <= y + h && !row.IsSittingHeader && row.ItemIndex >= 0)
                {
                    _controller.SelectIndex(row.ItemIndex);
                    break;
                }
                y += h + RowGap;
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _controller.Items.Count;
            if (count == 0)
            {
                return;
            }
            int current = Math.Max(0, _controller.SelectedIndex);
            if (e.Key == Key.Down && current < count - 1) { _controller.SelectIndex(current + 1); e.Handled = true; }
            else if (e.Key == Key.Up && current > 0) { _controller.SelectIndex(current - 1); e.Handled = true; }
            else if (e.Key == Key.Home) { _controller.SelectIndex(0); e.Handled = true; }
            else if (e.Key == Key.End) { _controller.SelectIndex(count - 1); e.Handled = true; }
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
            Brush? hdrBg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            Brush? info = _resolver.ResolveBrush(this, "Info");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<OwnerActionDisplayRow> rows = _controller.DisplayRows;
            double gap = RowGap;
            double hdrH = HeaderHeight;
            double cardH = CardHeight;
            double totalH = gap;
            for (int i = 0; i < rows.Count; i++)
            {
                totalH += (rows[i].IsSittingHeader ? hdrH : cardH) + gap;
            }
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double y = gap - _scrollOffset;
            double rowW = Math.Max(40, width - gap * 2);

            for (int i = 0; i < rows.Count; i++)
            {
                OwnerActionDisplayRow row = rows[i];
                double h = row.IsSittingHeader ? hdrH : cardH;
                if (y + h >= 0 && y <= height)
                {
                    Rect rect = new Rect(gap, y, rowW, h);
                    if (row.IsSittingHeader)
                    {
                        dc.DrawRoundedRectangle(hdrBg, hairlinePen, rect, m.CornerRadius, m.CornerRadius);
                        string freesBadge = string.Format(CultureInfo.InvariantCulture, "{0} item(s) | Frees {1}", row.SittingItemCount, row.SittingTotalFreesCount);
                        FormattedText badgeFt = new FormattedText(freesBadge, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, row.SittingTotalFreesCount > 0 ? warning : textMuted, ppd);
                        double maxTitleW = Math.Max(20, rowW - gap * 3 - badgeFt.Width);
                        string hdrLabel = $"[{row.SittingKey}] {row.SittingTitle}";
                        FormattedText hdrFt = new FormattedText(hdrLabel, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, info, ppd)
                        {
                            MaxTextWidth = maxTitleW,
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(hdrFt, new Point(rect.X + gap, rect.Y + (hdrH - hdrFt.Height) * 0.5));
                        dc.DrawText(badgeFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - badgeFt.Width), rect.Y + (hdrH - badgeFt.Height) * 0.5));
                    }
                    else if (row.Item != null)
                    {
                        OwnerActionItem item = row.Item;
                        bool selected = row.ItemIndex == _controller.SelectedIndex;
                        dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                        string topLine = $"[{item.Repo}] {item.TicketId}  {SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)}";
                        string impact = SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount);
                        FormattedText impFt = new FormattedText(impact, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, item.FreesCount > 0 ? warning : textMuted, ppd);
                        FormattedText topFt = new FormattedText(topLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, selected ? accent : textPrimary, ppd)
                        {
                            MaxTextWidth = Math.Max(20, rowW - gap * 3 - impFt.Width),
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(topFt, new Point(rect.X + gap, rect.Y + gap * 0.7));
                        dc.DrawText(impFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - impFt.Width), rect.Y + gap * 0.7));

                        string actText = !string.IsNullOrWhiteSpace(item.PrimaryActionText) ? item.PrimaryActionText : item.Title;
                        FormattedText actFt = new FormattedText(actText, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                        {
                            MaxTextWidth = Math.Max(20, rowW - gap * 2),
                            MaxLineCount = 2,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(actFt, new Point(rect.X + gap, rect.Y + gap * 0.7 + topFt.Height + 2));
                    }
                }
                y += h + gap;
            }
        }
    }

    internal sealed class OwnerActionDetailElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly OwnerActionsTabController _controller;

        public OwnerActionDetailElement(PqKitHost host, RichSurfacePaletteResolver resolver, OwnerActionsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Selected owner action details");
            AutomationProperties.SetAutomationId(this, "pq.inbox.owner-actions.detail");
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
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            OwnerActionItem? item = _controller.SelectedItem;
            OwnerSittingGroup? sitting = _controller.SelectedSitting;
            if (item == null)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double x = m.Gutter;
            double y = m.Gutter;
            double contentW = Math.Max(40, width - m.Gutter * 2);

            string sittingLine = sitting != null
                ? string.Format(CultureInfo.InvariantCulture, "Sitting [{0}] {1}  (Total frees {2})", sitting.SittingKey, sitting.SittingTitle, sitting.TotalFreesCount)
                : $"Sitting [{item.SittingKey}]";
            FormattedText sFt = new FormattedText(sittingLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, warning, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(sFt, new Point(x, y));
            y += sFt.Height + m.Gap;

            string titleLine = $"[{item.Repo}] {item.TicketId} - {item.Title}";
            FormattedText tFt = new FormattedText(titleLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TitleTextSize, accent, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 2,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(tFt, new Point(x, y));
            y += tFt.Height + m.Gap * 1.5;

            string meta = $"Age: {SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)} | {SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount)}";
            if (!string.IsNullOrWhiteSpace(item.NotBeforeDate)) meta += $" | Due on/after: {item.NotBeforeDate}";
            if (item.IsDeferred) meta += " | [DEFERRED]";
            FormattedText metaFt = new FormattedText(meta, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(metaFt, new Point(x, y));
            y += metaFt.Height + m.Gap * 1.5;

            IReadOnlyList<string> acts = item.ActionTexts.Count > 0 ? item.ActionTexts : new[] { item.PrimaryActionText };
            for (int i = 0; i < acts.Count && y < height - 16; i++)
            {
                string line = $"DO: {acts[i]}";
                FormattedText aFt = new FormattedText(line, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(aFt, new Point(x, y));
                y += aFt.Height + m.Gap;
            }

            if (!string.IsNullOrWhiteSpace(item.OwnerClassWhy) && y < height - 16)
            {
                FormattedText wFt = new FormattedText($"Why owner only: {item.OwnerClassWhy}", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(wFt, new Point(x, y + m.Gap * 0.5));
                y += wFt.Height + m.Gap;
            }

            if (item.UnblockChain.Count > 0 && y < height - 16)
            {
                string chainText = $"Unlocks: {string.Join(", ", item.UnblockChain)}";
                FormattedText cFt = new FormattedText(chainText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(cFt, new Point(x, y + m.Gap * 0.5));
            }
        }
    }
#endif
}
