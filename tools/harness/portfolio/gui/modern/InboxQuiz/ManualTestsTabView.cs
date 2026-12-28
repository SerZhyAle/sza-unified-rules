#nullable enable
// CANONR-1034 (child 4/6 of CANONR-0937): Tab 4 (Manual Device Tests) pure-.NET controller plus
// WPF + Sza.UiKit 0.19.1 searchable checklist view. Filters by platform chips, opens builds/folders
// without publishing, attaches files or clipboard PNG screenshots non-overwriting to attachments/,
// records immediate Pass or Fail with notes (and optional voice dictation), and escalates to AI Quiz.
// Zero hex colors, zero WinForms, zero background timers, zero network APIs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;
#if !PQSHELL_INBOX_CORE_ONLY
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.InboxQuiz
{
    public sealed class ManualTestPlatformChipInfo
    {
        public ManualTestPlatform Platform { get; init; }
        public string Label { get; init; } = string.Empty;
        public int Count { get; init; }
        public bool IsActive { get; init; }
    }

    /// <summary>
    /// Controller for Tab 4 (Manual Device Tests): platform and text filtering, staged screenshot
    /// attachments (file picker + clipboard PNG), build/folder launcher seam, immediate Pass and
    /// Fail-with-notes write-back, optional voice dictation, and AI Quiz escalation.
    /// </summary>
    public sealed class ManualTestsTabController : IDisposable
    {
        private static readonly byte[] PngSignature = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        private static readonly ManualTestPlatform[] AllPlatforms =
        {
            ManualTestPlatform.All,
            ManualTestPlatform.Android,
            ManualTestPlatform.Windows,
            ManualTestPlatform.Web,
            ManualTestPlatform.Other,
        };

        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly List<ManualDeviceTestItem> _allItems = new List<ManualDeviceTestItem>();
        private readonly List<ManualDeviceTestItem> _visibleItems = new List<ManualDeviceTestItem>();
        private readonly List<string> _pendingAttachmentPaths = new List<string>();

        private ManualTestPlatform _platformFilter = ManualTestPlatform.All;
        private string _searchText = string.Empty;
        private int _selectedIndex = -1;
        private InboxSpecFingerprint? _selectedFingerprint;
        private string _notesText = string.Empty;
        private byte[]? _pendingClipboardPngBytes;
        private bool _isBusy;
        private bool _isDictating;
        private string _voiceStatusText = string.Empty;
        private bool _disposed;

        public ManualTestsTabController(
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null)
        {
            _decisionService = decisionService ?? throw new ArgumentNullException(nameof(decisionService));
            _hooks = hooks ?? InboxQuizHooks.Empty;

            if (_hooks.VoiceInputProvider != null)
            {
                _hooks.VoiceInputProvider.AvailabilityChanged += OnVoiceAvailabilityChanged;
            }
        }

        public event EventHandler? StateChanged;
        public event EventHandler? SelectedItemChanged;
        public event EventHandler<ManualTestPlatform>? PlatformFilterChanged;
        public event EventHandler<InboxToastEventArgs>? ToastRaised;
        public event EventHandler<InboxDecisionResult>? TestDecided;

        public IReadOnlyList<ManualDeviceTestItem> AllItems => _allItems;
        public IReadOnlyList<ManualDeviceTestItem> Items => _visibleItems;
        public int SelectedIndex => _selectedIndex;
        public ManualDeviceTestItem? SelectedItem =>
            _selectedIndex >= 0 && _selectedIndex < _visibleItems.Count ? _visibleItems[_selectedIndex] : null;
        public InboxQuizHooks Hooks => _hooks;

        public ManualTestPlatform PlatformFilter => _platformFilter;

        public string SearchText
        {
            get => _searchText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_searchText, next, StringComparison.Ordinal))
                {
                    _searchText = next;
                    RecomputeVisibleItems(keepSelectionByRef: true);
                }
            }
        }

        public string NotesText
        {
            get => _notesText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_notesText, next, StringComparison.Ordinal))
                {
                    _notesText = next;
                    RaiseStateChanged();
                }
            }
        }

        public IReadOnlyList<string> PendingAttachmentPaths => _pendingAttachmentPaths;
        public byte[]? PendingClipboardPngBytes => _pendingClipboardPngBytes;
        public bool HasPendingAttachments => _pendingAttachmentPaths.Count > 0 || (_pendingClipboardPngBytes != null && _pendingClipboardPngBytes.Length > 0);

        public string PendingAttachmentSummary
        {
            get
            {
                int files = _pendingAttachmentPaths.Count;
                bool hasClip = _pendingClipboardPngBytes != null && _pendingClipboardPngBytes.Length > 0;
                if (files == 0 && !hasClip)
                {
                    return string.Empty;
                }
                if (files > 0 && hasClip)
                {
                    return string.Format(CultureInfo.InvariantCulture, "{0} file(s) + clipboard PNG staged", files);
                }
                return hasClip
                    ? "Clipboard PNG staged"
                    : string.Format(CultureInfo.InvariantCulture, "{0} file(s) staged", files);
            }
        }

        public bool IsBusy => _isBusy;
        public bool IsDictating => _isDictating;
        public string VoiceStatusText => _voiceStatusText;

        public bool IsLaunchBuildVisible => _hooks.CanLaunchBuild;
        public bool IsVoiceDictationVisible => _hooks.CanDictateVoice;
        public bool IsEscalateVisible => _hooks.CanEscalateToAiQuiz;
        public bool IsOpenWorkbenchVisible => _hooks.CanOpenWorkbench;

        public bool CanLaunchBuild => SelectedItem != null && !_isBusy && _hooks.CanLaunchBuild;
        public bool CanPass => SelectedItem != null && !_isBusy;
        public bool CanFail => SelectedItem != null && !_isBusy && !string.IsNullOrWhiteSpace(_notesText);
        public bool CanDiscussInAiQuiz => SelectedItem != null && !_isBusy && _hooks.CanEscalateToAiQuiz;

        public void SetItems(IReadOnlyList<ManualDeviceTestItem>? items)
        {
            _allItems.Clear();
            if (items != null)
            {
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i] != null)
                    {
                        _allItems.Add(items[i]);
                    }
                }
            }
            RecomputeVisibleItems(keepSelectionByRef: true);
        }

        public bool SelectIndex(int index)
        {
            if (index < 0 || index >= _visibleItems.Count)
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
            int idx = _visibleItems.FindIndex(x => string.Equals(x.TicketRef, ticketRef.Trim(), StringComparison.OrdinalIgnoreCase));
            return idx >= 0 && SelectIndex(idx);
        }

        public void SetPlatformFilter(ManualTestPlatform platform)
        {
            if (_platformFilter == platform)
            {
                return;
            }
            _platformFilter = platform;
            PlatformFilterChanged?.Invoke(this, _platformFilter);
            RecomputeVisibleItems(keepSelectionByRef: true);
        }

        public IReadOnlyList<ManualTestPlatformChipInfo> GetPlatformChips()
        {
            List<ManualDeviceTestItem> searchMatches = _allItems.Where(MatchesSearchOnly).ToList();
            var chips = new List<ManualTestPlatformChipInfo>(AllPlatforms.Length);
            for (int i = 0; i < AllPlatforms.Length; i++)
            {
                ManualTestPlatform p = AllPlatforms[i];
                int count = p == ManualTestPlatform.All
                    ? searchMatches.Count
                    : searchMatches.Count(x => x.Platform == p);
                chips.Add(new ManualTestPlatformChipInfo
                {
                    Platform = p,
                    Label = p.ToString(),
                    Count = count,
                    IsActive = _platformFilter == p,
                });
            }
            return chips;
        }

        public void ClearFilters()
        {
            bool platformChanged = _platformFilter != ManualTestPlatform.All;
            _platformFilter = ManualTestPlatform.All;
            _searchText = string.Empty;
            if (platformChanged)
            {
                PlatformFilterChanged?.Invoke(this, _platformFilter);
            }
            RecomputeVisibleItems(keepSelectionByRef: true);
        }

        public bool AddAttachmentFile(string filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath))
            {
                return false;
            }
            string fullPath;
            try
            {
                fullPath = Path.GetFullPath(filePath.Trim());
            }
            catch
            {
                return false;
            }
            if (!File.Exists(fullPath))
            {
                RaiseToast(InboxToastKind.Warning, $"Attachment file not found: {fullPath}", SelectedItem?.TicketRef ?? string.Empty);
                return false;
            }
            if (_pendingAttachmentPaths.Any(p => string.Equals(p, fullPath, StringComparison.OrdinalIgnoreCase)))
            {
                return false;
            }
            _pendingAttachmentPaths.Add(fullPath);
            RaiseToast(InboxToastKind.Info, $"Staged screenshot: {Path.GetFileName(fullPath)}", SelectedItem?.TicketRef ?? string.Empty);
            RaiseStateChanged();
            return true;
        }

        public int AddAttachmentFiles(IEnumerable<string>? filePaths)
        {
            if (filePaths == null)
            {
                return 0;
            }
            int added = 0;
            foreach (string path in filePaths)
            {
                if (AddAttachmentFile(path))
                {
                    added++;
                }
            }
            return added;
        }

        public bool SetClipboardScreenshotPng(byte[]? pngBytes)
        {
            if (pngBytes == null || !HasPngSignature(pngBytes))
            {
                RaiseToast(InboxToastKind.Warning, "Clipboard data is not a valid PNG image.", SelectedItem?.TicketRef ?? string.Empty);
                return false;
            }
            byte[] copy = new byte[pngBytes.Length];
            Buffer.BlockCopy(pngBytes, 0, copy, 0, pngBytes.Length);
            _pendingClipboardPngBytes = copy;
            RaiseToast(InboxToastKind.Info, "Staged clipboard screenshot (PNG).", SelectedItem?.TicketRef ?? string.Empty);
            RaiseStateChanged();
            return true;
        }

        public bool RemoveAttachmentAt(int index)
        {
            if (index < 0 || index >= _pendingAttachmentPaths.Count)
            {
                return false;
            }
            _pendingAttachmentPaths.RemoveAt(index);
            RaiseStateChanged();
            return true;
        }

        public void ClearPendingAttachments()
        {
            if (_pendingAttachmentPaths.Count == 0 && _pendingClipboardPngBytes == null)
            {
                return;
            }
            _pendingAttachmentPaths.Clear();
            _pendingClipboardPngBytes = null;
            RaiseStateChanged();
        }

        public async Task<InboxBuildLaunchResult> LaunchSelectedBuildAsync(CancellationToken ct = default)
        {
            ManualDeviceTestItem? item = SelectedItem;
            if (item == null)
            {
                var missing = InboxBuildLaunchResult.Failed("No manual device test is selected.");
                RaiseToast(InboxToastKind.Warning, missing.Message, string.Empty);
                return missing;
            }

            InboxBuildLaunchResult result = await _hooks.LaunchBuildOrFolderAsync(
                new InboxBuildLaunchRequest
                {
                    Repo = item.Repo,
                    TicketId = item.TicketId,
                    TicketRef = item.TicketRef,
                    SpecPath = item.SpecPath,
                    BuildHintPath = item.BuildHintPath,
                    Platform = item.Platform,
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Opened ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Opened ? "Opened build or folder." : "Could not open build or folder."),
                item.TicketRef);
            return result;
        }

        public async Task<InboxDecisionResult> PassSelectedAsync(CancellationToken ct = default)
        {
            ManualDeviceTestItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No manual device test is selected.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.RecordManualTestPassAsync(
                    item,
                    string.IsNullOrWhiteSpace(_notesText) ? null : _notesText.Trim(),
                    _pendingAttachmentPaths.ToArray(),
                    _pendingClipboardPngBytes,
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    RemoveSelectedFromWaiting();
                    RaiseToast(InboxToastKind.Success, $"Marked {item.TicketRef} PASSED -> {result.TargetStatus}.", item.TicketRef);
                    TestDecided?.Invoke(this, result);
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

        public async Task<InboxDecisionResult> FailSelectedAsync(CancellationToken ct = default)
        {
            ManualDeviceTestItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No manual device test is selected.");
            }
            if (string.IsNullOrWhiteSpace(_notesText))
            {
                return EmitFailure(item.TicketRef, "Enter failure notes before clicking Fail with notes.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.RecordManualTestFailAsync(
                    item,
                    _notesText.Trim(),
                    _pendingAttachmentPaths.ToArray(),
                    _pendingClipboardPngBytes,
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    RemoveSelectedFromWaiting();
                    RaiseToast(InboxToastKind.Warning, $"Marked {item.TicketRef} FAILED -> {result.TargetStatus}.", item.TicketRef);
                    TestDecided?.Invoke(this, result);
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

        public async Task<VoiceDictationResult> DictateNotesAsync(string? languageHint = null, CancellationToken ct = default)
        {
            ManualDeviceTestItem? item = SelectedItem;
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
                    _notesText,
                    languageHint,
                    ct).ConfigureAwait(false);

                if (result.Succeeded)
                {
                    _notesText = InboxQuizHooks.MergeDictatedText(_notesText, result.Text);
                    _voiceStatusText = "Notes dictated (review before sending).";
                    RaiseToast(InboxToastKind.Info, "Dictated text inserted into test notes.", item?.TicketRef ?? string.Empty);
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
            ManualDeviceTestItem? item = SelectedItem;
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No manual device test is selected.");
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
                    ContextSummary = item.DeviceChecks.Count > 0 ? item.DeviceChecks[0] : item.Title,
                    SourceTab = InboxTabKind.ManualTests,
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
            ManualDeviceTestItem? item = SelectedItem;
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

        private bool MatchesSearchOnly(ManualDeviceTestItem item)
        {
            if (string.IsNullOrWhiteSpace(_searchText))
            {
                return true;
            }
            string q = _searchText.Trim();
            return item.TicketRef.Contains(q, StringComparison.OrdinalIgnoreCase)
                || item.Repo.Contains(q, StringComparison.OrdinalIgnoreCase)
                || item.Title.Contains(q, StringComparison.OrdinalIgnoreCase)
                || item.Platform.ToString().Contains(q, StringComparison.OrdinalIgnoreCase)
                || item.DeviceChecks.Any(c => c.Contains(q, StringComparison.OrdinalIgnoreCase));
        }

        private void RecomputeVisibleItems(bool keepSelectionByRef)
        {
            string? prevRef = keepSelectionByRef ? SelectedItem?.TicketRef : null;
            _visibleItems.Clear();
            for (int i = 0; i < _allItems.Count; i++)
            {
                ManualDeviceTestItem item = _allItems[i];
                if ((_platformFilter == ManualTestPlatform.All || item.Platform == _platformFilter) && MatchesSearchOnly(item))
                {
                    _visibleItems.Add(item);
                }
            }

            int nextIndex = -1;
            if (_visibleItems.Count > 0)
            {
                if (!string.IsNullOrEmpty(prevRef))
                {
                    nextIndex = _visibleItems.FindIndex(x => string.Equals(x.TicketRef, prevRef, StringComparison.OrdinalIgnoreCase));
                }
                if (nextIndex < 0)
                {
                    nextIndex = 0;
                }
            }

            bool clearInputs = !string.Equals(
                prevRef,
                nextIndex >= 0 ? _visibleItems[nextIndex].TicketRef : null,
                StringComparison.OrdinalIgnoreCase);
            ApplySelection(nextIndex, clearInputs);
        }

        private void ApplySelection(int nextIndex, bool clearInputs)
        {
            _selectedIndex = nextIndex;
            if (clearInputs)
            {
                _notesText = string.Empty;
                _voiceStatusText = string.Empty;
                _pendingAttachmentPaths.Clear();
                _pendingClipboardPngBytes = null;
            }
            LoadSelectedFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        private void RemoveSelectedFromWaiting()
        {
            ManualDeviceTestItem? removed = SelectedItem;
            if (removed == null)
            {
                return;
            }
            _allItems.RemoveAll(x => string.Equals(x.TicketRef, removed.TicketRef, StringComparison.OrdinalIgnoreCase));
            int prevIdx = _selectedIndex;
            _visibleItems.RemoveAt(_selectedIndex);
            int nextIndex = _visibleItems.Count == 0 ? -1 : Math.Min(prevIdx, _visibleItems.Count - 1);
            _selectedIndex = nextIndex;
            _notesText = string.Empty;
            _voiceStatusText = string.Empty;
            _pendingAttachmentPaths.Clear();
            _pendingClipboardPngBytes = null;
            LoadSelectedFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
        }

        private void LoadSelectedFingerprint()
        {
            ManualDeviceTestItem? item = SelectedItem;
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

        private static bool HasPngSignature(byte[] bytes)
        {
            if (bytes.Length < PngSignature.Length)
            {
                return false;
            }
            for (int i = 0; i < PngSignature.Length; i++)
            {
                if (bytes[i] != PngSignature[i])
                {
                    return false;
                }
            }
            return true;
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
    /// Searchable Manual Device Tests checklist built with <c>Sza.UiKit 0.19.1</c> controls:
    /// platform filter chips, search box, device check list/detail, staged screenshot attachments,
    /// Launch Build / Open Folder, Pass, Fail with notes, voice dictation, and AI Quiz escalation.
    /// Zero hex colors, zero WinForms.
    /// </summary>
    public sealed class ManualTestsTabView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ManualTestsTabController _controller;
        private readonly bool _ownsController;
        private readonly KitChipStrip _platformChipStrip;
        private readonly KitTextBox _searchBox;
        private readonly KitEmptyState _emptyState;
        private readonly KitSplit _split;
        private readonly ManualTestChecklistElement _listElement;
        private readonly ManualTestDetailElement _detailElement;
        private readonly KitChipStrip _attachmentsStrip;
        private readonly KitTextBox _notesBox;
        private readonly KitCommandBar _commandBar;
        private bool _syncingBoxes;
        private bool _disposed;

        public ManualTestsTabView(
            PqKitHost host,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            ManualTestsTabController? controller = null)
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
                _controller = new ManualTestsTabController(decisionService, hooks);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Manual device tests");
            AutomationProperties.SetAutomationId(this, "pq.inbox.manual-tests");

            _platformChipStrip = new KitChipStrip(BuildPlatformChips);
            AutomationProperties.SetName(_platformChipStrip, "Platform filter");
            AutomationProperties.SetAutomationId(_platformChipStrip, "pq.inbox.manual-tests.platforms");

            _searchBox = new KitTextBox { Placeholder = "Search manual device checks.." };
            AutomationProperties.SetName(_searchBox, "Search manual device checks");
            AutomationProperties.SetAutomationId(_searchBox, "pq.inbox.manual-tests.search");

            var filterGrid = new Grid();
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(_platformChipStrip, 0);
            Grid.SetColumn(_searchBox, 1);
            filterGrid.Children.Add(_platformChipStrip);
            filterGrid.Children.Add(_searchBox);

            var filterBarSurface = new KitBarSurface(hairlineAtTop: false)
            {
                Child = filterGrid,
            };
            DockPanel.SetDock(filterBarSurface, Dock.Top);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No manual device tests waiting."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.inbox.manual-tests.empty");

            _listElement = new ManualTestChecklistElement(_host, _resolver, _controller);
            _detailElement = new ManualTestDetailElement(_host, _resolver, _controller);

            _attachmentsStrip = new KitChipStrip(BuildAttachmentChips);
            AutomationProperties.SetName(_attachmentsStrip, "Staged screenshots");
            AutomationProperties.SetAutomationId(_attachmentsStrip, "pq.inbox.manual-tests.attachments");

            _notesBox = new KitTextBox { Placeholder = "Pass/fail notes (required for Fail).." };
            AutomationProperties.SetName(_notesBox, "Test notes");
            AutomationProperties.SetAutomationId(_notesBox, "pq.inbox.manual-tests.notes");

            var commands = new[]
            {
                new KitCommand("inbox.manual.pass", "Pass", async ctx =>
                {
                    _ = await _controller.PassSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.test-pass",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanPass,
                    Description = "Record this manual device test as passed and remove it from waiting.",
                },
                new KitCommand("inbox.manual.fail", "Fail with notes", async ctx =>
                {
                    _ = await _controller.FailSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.test-fail",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Destructive,
                    CanRun = _ => _controller.CanFail,
                    DisabledReason = _ => string.IsNullOrWhiteSpace(_controller.NotesText)
                        ? "Enter failure notes first."
                        : "Busy.",
                    Description = "Record failure notes and staged screenshots, returning the ticket to Partial.",
                },
                new KitCommand("inbox.manual.dictate", "Dictate", async ctx =>
                {
                    _ = await _controller.DictateNotesAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsDictating ? "Stop" : "Dictate",
                    Visible = () => _controller.IsVoiceDictationVisible,
                    CanRun = _ => _controller.IsVoiceDictationVisible && _controller.SelectedItem != null && !_controller.IsBusy,
                    Description = "Dictate test notes without submitting automatically.",
                },
                new KitCommand("inbox.manual.attach", "Attach Screenshot", ctx =>
                {
                    AttachFilesViaDialog();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.attach",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.SelectedItem != null && !_controller.IsBusy,
                    Description = "Pick screenshot files to copy non-overwriting to attachments/.",
                },
                new KitCommand("inbox.manual.paste", "Paste Screenshot", ctx =>
                {
                    PasteScreenshotFromClipboard();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.paste",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.SelectedItem != null && !_controller.IsBusy,
                    Description = "Paste a screenshot image or file list from the clipboard.",
                },
                new KitCommand("inbox.manual.launch-build", "Launch Build / Open Folder", async ctx =>
                {
                    _ = await _controller.LaunchSelectedBuildAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsLaunchBuildVisible,
                    CanRun = _ => _controller.CanLaunchBuild,
                    Description = "Open the latest build or app folder without running a publish or release.",
                },
                new KitCommand("inbox.manual.ai-quiz", "Discuss in AI Quiz session", async ctx =>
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
                new KitCommand("inbox.manual.workbench", "Open Workbench", ctx =>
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
            AutomationProperties.SetName(_commandBar, "Manual test actions");
            AutomationProperties.SetAutomationId(_commandBar, "pq.inbox.manual-tests.actions");

            var bottomStack = new StackPanel { Orientation = Orientation.Vertical };
            bottomStack.Children.Add(_attachmentsStrip);
            bottomStack.Children.Add(_notesBox);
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
                Ratio = 0.40,
                SecondVisible = true,
                Visibility = Visibility.Collapsed,
            };

            Children.Add(filterBarSurface);
            Children.Add(_emptyState);
            Children.Add(_split);

            ApplySpacing();

            PreviewKeyDown += OnPreviewKeyDown;
            _searchBox.TextChanged += OnInputBoxChanged;
            _notesBox.TextChanged += OnInputBoxChanged;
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

        public event EventHandler<InboxDecisionResult>? TestDecided
        {
            add => _controller.TestDecided += value;
            remove => _controller.TestDecided -= value;
        }

        public event EventHandler<ManualTestPlatform>? PlatformFilterChanged
        {
            add => _controller.PlatformFilterChanged += value;
            remove => _controller.PlatformFilterChanged -= value;
        }

        public ManualTestsTabController Controller => _controller;

        public void UpdateItems(IReadOnlyList<ManualDeviceTestItem> items)
        {
            _controller.SetItems(items);
        }

        public void SetPlatformFilter(ManualTestPlatform platform)
        {
            _controller.SetPlatformFilter(platform);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            PreviewKeyDown -= OnPreviewKeyDown;
            _searchBox.TextChanged -= OnInputBoxChanged;
            _notesBox.TextChanged -= OnInputBoxChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.SelectedItemChanged -= OnControllerSelectedItemChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }

        private KitChip[] BuildPlatformChips()
        {
            IReadOnlyList<ManualTestPlatformChipInfo> infoList = _controller.GetPlatformChips();
            var chips = new KitChip[infoList.Count];
            for (int i = 0; i < infoList.Count; i++)
            {
                ManualTestPlatformChipInfo info = infoList[i];
                ManualTestPlatform target = info.Platform;
                string prefix = info.IsActive ? "[x] " : string.Empty;
                string label = string.Format(CultureInfo.InvariantCulture, "{0}{1} ({2})", prefix, info.Label, info.Count);
                chips[i] = new KitChip("platform-" + info.Label, string.Empty, label)
                {
                    Tone = info.IsActive ? Tone.Info : Tone.Neutral,
                    ToolTip = $"Filter manual device checks by {info.Label}.",
                    Command = new KitCommand("inbox.manual.platform." + info.Label, label, ctx =>
                    {
                        _controller.SetPlatformFilter(target);
                        return Task.CompletedTask;
                    }),
                };
            }
            return chips;
        }

        private KitChip[] BuildAttachmentChips()
        {
            var chips = new List<KitChip>();
            for (int i = 0; i < _controller.PendingAttachmentPaths.Count; i++)
            {
                int idx = i;
                string name = Path.GetFileName(_controller.PendingAttachmentPaths[i]);
                chips.Add(new KitChip("att-" + idx, string.Empty, name + " [x]")
                {
                    Tone = Tone.Info,
                    ToolTip = $"Remove staged file {_controller.PendingAttachmentPaths[i]}.",
                    Command = new KitCommand("inbox.manual.remove-att." + idx, name, ctx =>
                    {
                        _controller.RemoveAttachmentAt(idx);
                        return Task.CompletedTask;
                    }),
                });
            }
            if (_controller.PendingClipboardPngBytes != null && _controller.PendingClipboardPngBytes.Length > 0)
            {
                chips.Add(new KitChip("att-clip", string.Empty, "Clipboard PNG [x]")
                {
                    Tone = Tone.Info,
                    ToolTip = "Remove staged clipboard screenshot.",
                    Command = new KitCommand("inbox.manual.remove-clip", "Clipboard PNG", ctx =>
                    {
                        _controller.ClearPendingAttachments();
                        return Task.CompletedTask;
                    }),
                });
            }
            return chips.ToArray();
        }

        private void AttachFilesViaDialog()
        {
            var dlg = new OpenFileDialog
            {
                Title = "Attach screenshot(s)",
                Filter = "Images (*.png;*.jpg;*.jpeg;*.webp;*.bmp)|*.png;*.jpg;*.jpeg;*.webp;*.bmp|All files (*.*)|*.*",
                Multiselect = true,
                CheckFileExists = true,
            };
            if (dlg.ShowDialog() == true)
            {
                _controller.AddAttachmentFiles(dlg.FileNames);
            }
        }

        private void PasteScreenshotFromClipboard()
        {
            try
            {
                if (Clipboard.ContainsImage())
                {
                    BitmapSource? image = Clipboard.GetImage();
                    if (image != null)
                    {
                        var encoder = new PngBitmapEncoder();
                        encoder.Frames.Add(BitmapFrame.Create(image));
                        using var stream = new MemoryStream();
                        encoder.Save(stream);
                        _controller.SetClipboardScreenshotPng(stream.ToArray());
                        return;
                    }
                }
                if (Clipboard.ContainsFileDropList())
                {
                    string[] files = Clipboard.GetFileDropList().Cast<string>().ToArray();
                    _controller.AddAttachmentFiles(files);
                }
            }
            catch (ExternalException)
            {
                // Clipboard busy; leave staged attachments unchanged.
            }
        }

        private void OnPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.V && (Keyboard.Modifiers & ModifierKeys.Control) != 0 && _controller.SelectedItem != null)
            {
                bool inTextBox = ReferenceEquals(Keyboard.FocusedElement, _searchBox) || ReferenceEquals(Keyboard.FocusedElement, _notesBox);
                try
                {
                    if (!inTextBox || Clipboard.ContainsImage())
                    {
                        if (Clipboard.ContainsImage() || (!inTextBox && Clipboard.ContainsFileDropList()))
                        {
                            PasteScreenshotFromClipboard();
                            e.Handled = true;
                        }
                    }
                }
                catch (ExternalException)
                {
                    // Ignore transient clipboard lock.
                }
            }
        }

        private void OnInputBoxChanged(object sender, TextChangedEventArgs e)
        {
            if (_syncingBoxes)
            {
                return;
            }
            if (ReferenceEquals(sender, _searchBox))
            {
                _controller.SearchText = _searchBox.Text ?? string.Empty;
            }
            else if (ReferenceEquals(sender, _notesBox))
            {
                _controller.NotesText = _notesBox.Text ?? string.Empty;
            }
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
            _platformChipStrip.Margin = new Thickness(gap, gap * 0.5, gap * 0.5, gap * 0.5);
            _searchBox.Margin = new Thickness(gap * 0.5, gap * 0.5, gap, gap * 0.5);
            _attachmentsStrip.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, 0);
            _notesBox.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _commandBar.Margin = new Thickness(gap * 0.5, 0, gap * 0.5, gap * 0.5);
        }

        private void SyncAllUi()
        {
            bool hasItems = _controller.Items.Count > 0;
            _emptyState.Visibility = hasItems ? Visibility.Collapsed : Visibility.Visible;
            _split.Visibility = hasItems ? Visibility.Visible : Visibility.Collapsed;
            _attachmentsStrip.Visibility = _controller.HasPendingAttachments ? Visibility.Visible : Visibility.Collapsed;

            _syncingBoxes = true;
            try
            {
                SyncTextBox(_searchBox, _controller.SearchText);
                SyncTextBox(_notesBox, _controller.NotesText);
            }
            finally
            {
                _syncingBoxes = false;
            }

            _platformChipStrip.Refresh();
            _attachmentsStrip.Refresh();
            _listElement.InvalidateVisual();
            _detailElement.InvalidateVisual();
            _commandBar.Refresh();
        }

        private static void SyncTextBox(KitTextBox box, string value)
        {
            if (!string.Equals(box.Text, value, StringComparison.Ordinal))
            {
                box.Text = value;
                box.CaretIndex = value.Length;
            }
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

    internal sealed class ManualTestChecklistElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ManualTestsTabController _controller;
        private double _scrollOffset;

        public ManualTestChecklistElement(PqKitHost host, RichSurfacePaletteResolver resolver, ManualTestsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Waiting manual device tests");
            AutomationProperties.SetAutomationId(this, "pq.inbox.manual-tests.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -44 : 44));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double CardHeight => Math.Max(68.0, _host.Metrics().RowHeight * 2.5);
        private double CardGap => Math.Max(4.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            double stride = CardHeight + CardGap;
            int idx = (int)Math.Floor((y - CardGap) / stride);
            if (idx >= 0 && idx < _controller.Items.Count)
            {
                _controller.SelectIndex(idx);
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
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            Brush? info = _resolver.ResolveBrush(this, "Info");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double cardH = CardHeight;
            double gap = CardGap;
            double totalH = gap + _controller.Items.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double y = gap - _scrollOffset;
            double cardW = Math.Max(40, width - gap * 2);

            for (int i = 0; i < _controller.Items.Count; i++)
            {
                ManualDeviceTestItem item = _controller.Items[i];
                if (y + cardH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedIndex;
                    Rect rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    string rightMeta = $"{SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)} | {SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount)}";
                    FormattedText rightFt = new FormattedText(rightMeta, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, item.FreesCount > 0 ? warning : textMuted, ppd);

                    string topLine = $"[{item.Platform}] [{item.Repo}] {item.TicketId}";
                    FormattedText topFt = new FormattedText(topLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, selected ? accent : info, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 3 - rightFt.Width),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(topFt, new Point(rect.X + gap, rect.Y + gap * 0.7));
                    dc.DrawText(rightFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - rightFt.Width), rect.Y + gap * 0.7));

                    string summary = item.DeviceChecks.Count > 0 ? item.DeviceChecks[0] : item.Title;
                    FormattedText bodyFt = new FormattedText(summary, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 2,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(bodyFt, new Point(rect.X + gap, rect.Y + gap * 0.7 + topFt.Height + 2));
                }
                y += cardH + gap;
            }
        }
    }

    internal sealed class ManualTestDetailElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ManualTestsTabController _controller;

        public ManualTestDetailElement(PqKitHost host, RichSurfacePaletteResolver resolver, ManualTestsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Selected manual device check details");
            AutomationProperties.SetAutomationId(this, "pq.inbox.manual-tests.detail");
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
            Brush? info = _resolver.ResolveBrush(this, "Info");
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            ManualDeviceTestItem? item = _controller.SelectedItem;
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

            string platLine = $"Platform: [{item.Platform}]  |  Age: {SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)}  |  {SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount)}";
            FormattedText pFt = new FormattedText(platLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, info, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(pFt, new Point(x, y));
            y += pFt.Height + m.Gap;

            string titleLine = $"[{item.Repo}] {item.TicketId} - {item.Title}";
            FormattedText tFt = new FormattedText(titleLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TitleTextSize, accent, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 2,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(tFt, new Point(x, y));
            y += tFt.Height + m.Gap * 1.5;

            FormattedText hFt = new FormattedText("Device checks:", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textMuted, ppd);
            dc.DrawText(hFt, new Point(x, y));
            y += hFt.Height + m.Gap * 0.5;

            for (int i = 0; i < item.DeviceChecks.Count && y < height - 16; i++)
            {
                FormattedText cFt = new FormattedText($"- {item.DeviceChecks[i]}", _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(cFt, new Point(x, y));
                y += cFt.Height + m.Gap;
            }

            if (!string.IsNullOrWhiteSpace(item.BuildHintPath) && y < height - 16)
            {
                FormattedText bFt = new FormattedText($"Latest build hint: {item.BuildHintPath}", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(bFt, new Point(x, y + m.Gap * 0.5));
                y += bFt.Height + m.Gap;
            }

            if (item.UnblockChain.Count > 0 && y < height - 16)
            {
                FormattedText uFt = new FormattedText($"Unlocks: {string.Join(", ", item.UnblockChain)}", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = contentW,
                };
                dc.DrawText(uFt, new Point(x, y + m.Gap * 0.5));
            }
        }
    }
#endif
}
