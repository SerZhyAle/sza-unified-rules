#nullable enable
// CANONR-1033 (child 3/6 of CANONR-0937): Tab 1 (Spec Approvals) pure-.NET controller plus
// WPF + Sza.UiKit 0.19.1 side-by-side view. Strictly individual-only review (zero batch approve,
// zero multi-select, zero hex colors, zero raw Window subclasses, zero WinForms).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Terminal;
#if !PQSHELL_INBOX_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.InboxQuiz
{
    public sealed class SpecApprovalSummaryViewModel
    {
        public string TicketRef { get; init; } = string.Empty;
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Headline { get; init; } = string.Empty;
        public string AgeBadge { get; init; } = string.Empty;
        public string ImpactBadge { get; init; } = string.Empty;
        public string WhatItIs { get; init; } = string.Empty;
        public string WhoNeedsIt { get; init; } = string.Empty;
        public string WhatUserWillSee { get; init; } = string.Empty;
        public string NotIncluded { get; init; } = string.Empty;
        public string SizeAndRisk { get; init; } = string.Empty;
        public string OpenChoices { get; init; } = string.Empty;
    }

    /// <summary>
    /// Single-selection controller for pending <c>APPROVE:</c> specification cards. Enforces
    /// one-by-one review with immediate write-back through <see cref="InboxQuizDecisionService"/>
    /// and hides optional voice/escalation/workbench actions when no seam is registered.
    /// </summary>
    public sealed class SpecApprovalsTabController : IDisposable
    {
        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly MarkdownSurfaceController _markdownController;
        private readonly Func<string, string> _specFileReader;
        private readonly List<SpecApprovalCardItem> _items = new List<SpecApprovalCardItem>();
        private int _selectedIndex = -1;
        private string _loadedMarkdownText = string.Empty;
        private InboxSpecFingerprint? _selectedFingerprint;
        private string _ownerNoteText = string.Empty;
        private string _feedbackText = string.Empty;
        private string _rejectReasonText = string.Empty;
        private bool _isBusy;
        private bool _isDictating;
        private string _voiceStatusText = string.Empty;
        private bool _disposed;

        public SpecApprovalsTabController(
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            MarkdownSurfaceController? markdownController = null,
            Func<string, string>? specFileReader = null)
        {
            _decisionService = decisionService ?? throw new ArgumentNullException(nameof(decisionService));
            _hooks = hooks ?? InboxQuizHooks.Empty;
            _markdownController = markdownController ?? new MarkdownSurfaceController("inbox-spec-viewer", "Specification preview");
            _specFileReader = specFileReader ?? ReadFileSharedUtf8;

            if (_hooks.VoiceInputProvider != null)
            {
                _hooks.VoiceInputProvider.AvailabilityChanged += OnVoiceAvailabilityChanged;
            }
        }

        public event EventHandler? StateChanged;
        public event EventHandler? SelectedItemChanged;
        public event EventHandler<InboxToastEventArgs>? ToastRaised;
        public event EventHandler<InboxDecisionResult>? ItemDecided;

        public IReadOnlyList<SpecApprovalCardItem> Items => _items;
        public int SelectedIndex => _selectedIndex;
        public SpecApprovalCardItem? SelectedItem =>
            _selectedIndex >= 0 && _selectedIndex < _items.Count ? _items[_selectedIndex] : null;
        public MarkdownSurfaceController MarkdownController => _markdownController;
        public string LoadedMarkdownText => _loadedMarkdownText;
        public InboxSpecFingerprint? SelectedFingerprint => _selectedFingerprint;
        public InboxQuizHooks Hooks => _hooks;

        public bool IsBusy => _isBusy;
        public bool IsDictating => _isDictating;
        public string VoiceStatusText => _voiceStatusText;

        public bool IsVoiceDictationVisible => _hooks.CanDictateVoice;
        public bool IsEscalateVisible => _hooks.CanEscalateToAiQuiz;
        public bool IsOpenWorkbenchVisible => _hooks.CanOpenWorkbench;

        public string OwnerNoteText
        {
            get => _ownerNoteText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_ownerNoteText, next, StringComparison.Ordinal))
                {
                    _ownerNoteText = next;
                    RaiseStateChanged();
                }
            }
        }

        public string FeedbackText
        {
            get => _feedbackText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_feedbackText, next, StringComparison.Ordinal))
                {
                    _feedbackText = next;
                    RaiseStateChanged();
                }
            }
        }

        public string RejectReasonText
        {
            get => _rejectReasonText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_rejectReasonText, next, StringComparison.Ordinal))
                {
                    _rejectReasonText = next;
                    RaiseStateChanged();
                }
            }
        }

        public bool CanApprove => SelectedItem != null && !_isBusy;
        public bool CanRequestChanges => SelectedItem != null && !_isBusy && !string.IsNullOrWhiteSpace(_feedbackText);
        public bool CanReject => SelectedItem != null && !_isBusy && !string.IsNullOrWhiteSpace(_rejectReasonText);
        public bool CanCopyFullMarkdown => SelectedItem != null && _loadedMarkdownText.Length > 0 && _hooks.CanCopyText;
        public bool CanDiscussInAiQuiz => SelectedItem != null && !_isBusy && _hooks.CanEscalateToAiQuiz;

        public static string FormatAgeBadge(double ageDays)
        {
            if (ageDays < 0 || double.IsNaN(ageDays) || double.IsInfinity(ageDays))
            {
                return "0d";
            }
            if (ageDays < 1.0)
            {
                return "<1d";
            }
            return string.Format(CultureInfo.InvariantCulture, "{0}d", (int)Math.Floor(ageDays));
        }

        public static string FormatUnblockImpactBadge(int freesCount)
        {
            if (freesCount <= 0)
            {
                return "0 blocked";
            }
            return string.Format(CultureInfo.InvariantCulture, "Frees {0}", freesCount);
        }

        public SpecApprovalSummaryViewModel? GetSelectedSummary()
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                return null;
            }
            return new SpecApprovalSummaryViewModel
            {
                TicketRef = item.TicketRef,
                Repo = item.Repo,
                TicketId = item.TicketId,
                Title = item.Title,
                Headline = !string.IsNullOrWhiteSpace(item.SummaryLine) ? item.SummaryLine : item.Title,
                AgeBadge = FormatAgeBadge(item.AgeDays),
                ImpactBadge = FormatUnblockImpactBadge(item.FreesCount),
                WhatItIs = FallbackSummary(item.WhatItIs),
                WhoNeedsIt = FallbackSummary(item.WhoNeedsIt),
                WhatUserWillSee = FallbackSummary(item.WhatUserWillSee),
                NotIncluded = FallbackSummary(item.NotIncluded),
                SizeAndRisk = FallbackSummary(item.SizeAndRisk),
                OpenChoices = FallbackSummary(item.OpenChoices),
            };
        }

        public void SetItems(IReadOnlyList<SpecApprovalCardItem>? items)
        {
            string? prevRef = SelectedItem?.TicketRef;
            _items.Clear();
            if (items != null)
            {
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i] != null)
                    {
                        _items.Add(items[i]);
                    }
                }
            }

            int nextIndex = -1;
            if (_items.Count > 0)
            {
                if (!string.IsNullOrEmpty(prevRef))
                {
                    nextIndex = _items.FindIndex(x => string.Equals(x.TicketRef, prevRef, StringComparison.OrdinalIgnoreCase));
                }
                if (nextIndex < 0)
                {
                    nextIndex = 0;
                }
            }

            bool clearInputs = !string.Equals(
                prevRef,
                nextIndex >= 0 ? _items[nextIndex].TicketRef : null,
                StringComparison.OrdinalIgnoreCase);

            ApplySelection(nextIndex, clearInputs);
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

        public async Task<InboxDecisionResult> ApproveSelectedAsync(CancellationToken ct = default)
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No specification card is selected.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.ApproveSpecAsync(
                    item,
                    string.IsNullOrWhiteSpace(_ownerNoteText) ? null : _ownerNoteText.Trim(),
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    if (!string.Equals(result.TargetStatus, "BlockQuestions", StringComparison.OrdinalIgnoreCase))
                    {
                        RemoveSelectedAndAdvance();
                        RaiseToast(InboxToastKind.Success, $"Approved {item.TicketRef} -> {result.TargetStatus}.", item.TicketRef);
                    }
                    else
                    {
                        _ownerNoteText = string.Empty;
                        LoadSelectedMarkdownAndFingerprint();
                        RaiseToast(InboxToastKind.Success, $"Recorded approval for {item.TicketRef}; other open items keep it in BlockQuestions.", item.TicketRef);
                    }
                    ItemDecided?.Invoke(this, result);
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

        public async Task<InboxDecisionResult> RequestChangesSelectedAsync(CancellationToken ct = default)
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No specification card is selected.");
            }
            if (string.IsNullOrWhiteSpace(_feedbackText))
            {
                return EmitFailure(item.TicketRef, "Enter change feedback before clicking Request Changes.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.RequestSpecChangesAsync(
                    item,
                    _feedbackText.Trim(),
                    updatedSummary: null,
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    _feedbackText = string.Empty;
                    LoadSelectedMarkdownAndFingerprint();
                    RaiseToast(InboxToastKind.Success, $"Saved change feedback for {item.TicketRef} (kept in BlockQuestions).", item.TicketRef);
                    ItemDecided?.Invoke(this, result);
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

        public async Task<InboxDecisionResult> RejectSelectedAsync(CancellationToken ct = default)
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                return EmitFailure(string.Empty, "No specification card is selected.");
            }
            if (string.IsNullOrWhiteSpace(_rejectReasonText))
            {
                return EmitFailure(item.TicketRef, "Enter a reason before clicking Reject.");
            }
            if (_isBusy)
            {
                return EmitFailure(item.TicketRef, "Another decision is already running.");
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                InboxDecisionResult result = await _decisionService.RejectSpecAsync(
                    item,
                    _rejectReasonText.Trim(),
                    _selectedFingerprint,
                    repoRoot: null,
                    ct).ConfigureAwait(false);

                if (result.Success)
                {
                    RemoveSelectedAndAdvance();
                    RaiseToast(InboxToastKind.Success, $"Rejected {item.TicketRef} -> Archived.", item.TicketRef);
                    ItemDecided?.Invoke(this, result);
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

        public async Task<VoiceDictationResult> DictateFeedbackAsync(string? languageHint = null, CancellationToken ct = default)
        {
            SpecApprovalCardItem? item = SelectedItem;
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
                    _feedbackText,
                    languageHint,
                    ct).ConfigureAwait(false);

                if (result.Succeeded)
                {
                    _feedbackText = InboxQuizHooks.MergeDictatedText(_feedbackText, result.Text);
                    _voiceStatusText = "Feedback dictated (review before sending).";
                    RaiseToast(InboxToastKind.Info, "Dictated text inserted into change feedback.", item?.TicketRef ?? string.Empty);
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
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No specification card is selected.");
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
                    ContextSummary = !string.IsNullOrWhiteSpace(item.SummaryLine) ? item.SummaryLine : item.Title,
                    SourceTab = InboxTabKind.SpecApprovals,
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
            SpecApprovalCardItem? item = SelectedItem;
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

        public bool CopySelectedMarkdown()
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null || _loadedMarkdownText.Length == 0)
            {
                return false;
            }
            bool copied = _hooks.CopyText(_loadedMarkdownText);
            RaiseToast(
                copied ? InboxToastKind.Info : InboxToastKind.Warning,
                copied ? $"Copied specification markdown for {item.TicketRef}." : "Clipboard handler is not available.",
                item.TicketRef);
            return copied;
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

        private void ApplySelection(int nextIndex, bool clearInputs)
        {
            _selectedIndex = nextIndex;
            if (clearInputs)
            {
                _ownerNoteText = string.Empty;
                _feedbackText = string.Empty;
                _rejectReasonText = string.Empty;
                _voiceStatusText = string.Empty;
            }
            LoadSelectedMarkdownAndFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        private void RemoveSelectedAndAdvance()
        {
            if (_selectedIndex < 0 || _selectedIndex >= _items.Count)
            {
                return;
            }
            _items.RemoveAt(_selectedIndex);
            int nextIndex = _items.Count == 0 ? -1 : Math.Min(_selectedIndex, _items.Count - 1);
            _selectedIndex = nextIndex;
            _ownerNoteText = string.Empty;
            _feedbackText = string.Empty;
            _rejectReasonText = string.Empty;
            _voiceStatusText = string.Empty;
            LoadSelectedMarkdownAndFingerprint();
            SelectedItemChanged?.Invoke(this, EventArgs.Empty);
        }

        private void LoadSelectedMarkdownAndFingerprint()
        {
            SpecApprovalCardItem? item = SelectedItem;
            if (item == null)
            {
                _loadedMarkdownText = string.Empty;
                _selectedFingerprint = null;
                _markdownController.LoadMarkdown(string.Empty);
                return;
            }

            string mdPath = !string.IsNullOrWhiteSpace(item.FullMarkdownPath) ? item.FullMarkdownPath : item.SpecPath;
            try
            {
                _loadedMarkdownText = !string.IsNullOrWhiteSpace(mdPath) && File.Exists(mdPath)
                    ? _specFileReader(mdPath)
                    : string.Empty;
                _selectedFingerprint = !string.IsNullOrWhiteSpace(item.SpecPath) && File.Exists(item.SpecPath)
                    ? InboxQuizSpecWriter.CaptureFingerprint(item.SpecPath)
                    : null;
            }
            catch (Exception ex)
            {
                _loadedMarkdownText = $"Could not read specification file: {ex.Message}";
                _selectedFingerprint = null;
            }

            _markdownController.LoadMarkdown(_loadedMarkdownText);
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

        private static string FallbackSummary(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? "(not provided in spec)" : value.Trim();
        }

        private static string ReadFileSharedUtf8(string path)
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }

#if !PQSHELL_INBOX_CORE_ONLY
    /// <summary>
    /// Side-by-side Spec Approvals surface built with <c>Sza.UiKit 0.19.1</c> controls and
    /// theme-token canvas elements: individual card list on the left, structured 6-line summary
    /// above the existing <see cref="MarkdownViewerHost"/> and explicit single-card action bar on
    /// the right. Zero hex colors, zero raw Window subclasses, zero WinForms.
    /// </summary>
    public sealed class SpecApprovalsTabView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly MarkdownViewerHost _markdownHost;
        private readonly SpecApprovalsTabController _controller;
        private readonly bool _ownsController;
        private readonly KitEmptyState _emptyState;
        private readonly KitSplit _split;
        private readonly SpecApprovalCardListElement _listElement;
        private readonly SpecApprovalSummaryCardElement _summaryElement;
        private readonly KitTextBox _ownerNoteBox;
        private readonly KitTextBox _feedbackBox;
        private readonly KitTextBox _rejectReasonBox;
        private readonly KitCommandBar _commandBar;
        private string? _lastRenderedMarkdown;
        private bool _syncingBoxes;
        private bool _disposed;

        public SpecApprovalsTabView(
            PqKitHost host,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            SpecApprovalsTabController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (decisionService == null) throw new ArgumentNullException(nameof(decisionService));

            _resolver = new RichSurfacePaletteResolver(_host);
            _markdownHost = new MarkdownViewerHost(_host, "inbox-spec-approval-md", "Specification preview");
            if (controller != null)
            {
                _controller = controller;
                _ownsController = false;
            }
            else
            {
                _controller = new SpecApprovalsTabController(decisionService, hooks, _markdownHost.Controller);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Spec approvals");
            AutomationProperties.SetAutomationId(this, "pq.inbox.approvals");

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No specifications waiting for approval."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.inbox.approvals.empty");

            _listElement = new SpecApprovalCardListElement(_host, _resolver, _controller);
            _summaryElement = new SpecApprovalSummaryCardElement(_host, _resolver, _controller);
            FrameworkElement markdownElement = _markdownHost.CreateElement();
            markdownElement.PreviewKeyDown += OnMarkdownPreviewKeyDown;

            _ownerNoteBox = new KitTextBox { Placeholder = "Optional approval note.." };
            AutomationProperties.SetName(_ownerNoteBox, "Optional approval note");
            AutomationProperties.SetAutomationId(_ownerNoteBox, "pq.inbox.approvals.note");

            _feedbackBox = new KitTextBox { Placeholder = "Change feedback (required for Request Changes).." };
            AutomationProperties.SetName(_feedbackBox, "Change feedback");
            AutomationProperties.SetAutomationId(_feedbackBox, "pq.inbox.approvals.feedback");

            _rejectReasonBox = new KitTextBox { Placeholder = "Rejection reason (required for Reject).." };
            AutomationProperties.SetName(_rejectReasonBox, "Rejection reason");
            AutomationProperties.SetAutomationId(_rejectReasonBox, "pq.inbox.approvals.reject-reason");

            var commands = new[]
            {
                new KitCommand("inbox.approval.approve", "Approve", async ctx =>
                {
                    _ = await _controller.ApproveSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.approve",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanApprove,
                    Description = "Approve this specification individually and write the decision immediately.",
                },
                new KitCommand("inbox.approval.request-changes", "Request Changes", async ctx =>
                {
                    _ = await _controller.RequestChangesSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanRequestChanges,
                    DisabledReason = _ => string.IsNullOrWhiteSpace(_controller.FeedbackText) ? "Enter change feedback first." : "Busy.",
                    Description = "Save feedback and keep this specification in BlockQuestions.",
                },
                new KitCommand("inbox.approval.dictate", "Dictate", async ctx =>
                {
                    _ = await _controller.DictateFeedbackAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsDictating ? "Stop" : "Dictate",
                    Visible = () => _controller.IsVoiceDictationVisible,
                    CanRun = _ => _controller.IsVoiceDictationVisible && _controller.SelectedItem != null && !_controller.IsBusy,
                    Description = "Dictate change feedback without submitting automatically.",
                },
                new KitCommand("inbox.approval.reject", "Reject", async ctx =>
                {
                    _ = await _controller.RejectSelectedAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.reject",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Destructive,
                    CanRun = _ => _controller.CanReject,
                    DisabledReason = _ => string.IsNullOrWhiteSpace(_controller.RejectReasonText) ? "Enter a rejection reason first." : "Busy.",
                    Description = "Reject and archive this specification with your reason.",
                },
                new KitCommand("inbox.approval.copy", "Copy spec", ctx =>
                {
                    _ = _controller.CopySelectedMarkdown();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanCopyFullMarkdown,
                    Description = "Copy the full specification Markdown to the clipboard.",
                },
                new KitCommand("inbox.approval.ai-quiz", "Discuss in AI Quiz session", async ctx =>
                {
                    _ = await _controller.DiscussSelectedInAiQuizAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.quiz",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsEscalateVisible,
                    CanRun = _ => _controller.CanDiscussInAiQuiz,
                    Description = "Open a focused AI Quiz session for this exact ticket.",
                },
                new KitCommand("inbox.approval.workbench", "Open Workbench", ctx =>
                {
                    _ = _controller.OpenSelectedInWorkbench();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workbench",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsOpenWorkbenchVisible,
                    CanRun = _ => _controller.SelectedItem != null,
                    Description = "Open this specification in the Ticket Workbench.",
                },
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(_commandBar, "Spec approval actions");
            AutomationProperties.SetAutomationId(_commandBar, "pq.inbox.approvals.actions");

            var inputGrid = new Grid();
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.4, GridUnitType.Star) });
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.2, GridUnitType.Star) });
            Grid.SetColumn(_ownerNoteBox, 0);
            Grid.SetColumn(_feedbackBox, 1);
            Grid.SetColumn(_rejectReasonBox, 2);
            inputGrid.Children.Add(_ownerNoteBox);
            inputGrid.Children.Add(_feedbackBox);
            inputGrid.Children.Add(_rejectReasonBox);

            var actionStack = new StackPanel { Orientation = Orientation.Vertical };
            actionStack.Children.Add(inputGrid);
            actionStack.Children.Add(_commandBar);

            var actionBarSurface = new KitBarSurface(hairlineAtTop: true)
            {
                Child = actionStack,
            };

            var rightPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_summaryElement, Dock.Top);
            DockPanel.SetDock(actionBarSurface, Dock.Bottom);
            rightPane.Children.Add(_summaryElement);
            rightPane.Children.Add(actionBarSurface);
            rightPane.Children.Add(markdownElement);

            _split = new KitSplit
            {
                First = _listElement,
                Second = rightPane,
                Ratio = 0.36,
                SecondVisible = true,
                Visibility = Visibility.Collapsed,
            };

            Children.Add(_emptyState);
            Children.Add(_split);

            ApplySpacing();

            _ownerNoteBox.TextChanged += OnInputBoxChanged;
            _feedbackBox.TextChanged += OnInputBoxChanged;
            _rejectReasonBox.TextChanged += OnInputBoxChanged;
            _controller.StateChanged += OnControllerStateChanged;
            _controller.SelectedItemChanged += OnControllerSelectedItemChanged;
            _controller.MarkdownController.ContentChanged += OnMarkdownContentChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncMarkdownHost();
            SyncAllUi();
        }

        public event EventHandler<InboxToastEventArgs>? ToastRaised
        {
            add => _controller.ToastRaised += value;
            remove => _controller.ToastRaised -= value;
        }

        public event EventHandler<InboxDecisionResult>? ItemDecided
        {
            add => _controller.ItemDecided += value;
            remove => _controller.ItemDecided -= value;
        }

        public SpecApprovalsTabController Controller => _controller;

        public void UpdateItems(IReadOnlyList<SpecApprovalCardItem> items)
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
            _ownerNoteBox.TextChanged -= OnInputBoxChanged;
            _feedbackBox.TextChanged -= OnInputBoxChanged;
            _rejectReasonBox.TextChanged -= OnInputBoxChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.SelectedItemChanged -= OnControllerSelectedItemChanged;
            _controller.MarkdownController.ContentChanged -= OnMarkdownContentChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _markdownHost.Dispose();
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }

        private void OnInputBoxChanged(object sender, TextChangedEventArgs e)
        {
            if (_syncingBoxes)
            {
                return;
            }
            if (ReferenceEquals(sender, _ownerNoteBox))
            {
                _controller.OwnerNoteText = _ownerNoteBox.Text ?? string.Empty;
            }
            else if (ReferenceEquals(sender, _feedbackBox))
            {
                _controller.FeedbackText = _feedbackBox.Text ?? string.Empty;
            }
            else if (ReferenceEquals(sender, _rejectReasonBox))
            {
                _controller.RejectReasonText = _rejectReasonBox.Text ?? string.Empty;
            }
        }

        private void OnMarkdownPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.C && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
            {
                if (_controller.CopySelectedMarkdown())
                {
                    e.Handled = true;
                }
            }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnControllerSelectedItemChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                SyncMarkdownHost();
                SyncAllUi();
            });
        }

        private void OnMarkdownContentChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncMarkdownHost);
        }

        private void SyncMarkdownHost()
        {
            string current = _controller.LoadedMarkdownText;
            if (!string.Equals(_lastRenderedMarkdown, current, StringComparison.Ordinal))
            {
                _lastRenderedMarkdown = current;
                _markdownHost.LoadMarkdown(current);
            }
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _listElement.InvalidateVisual();
                _summaryElement.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            Thickness boxMargin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _ownerNoteBox.Margin = boxMargin;
            _feedbackBox.Margin = boxMargin;
            _rejectReasonBox.Margin = boxMargin;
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
                SyncTextBox(_ownerNoteBox, _controller.OwnerNoteText);
                SyncTextBox(_feedbackBox, _controller.FeedbackText);
                SyncTextBox(_rejectReasonBox, _controller.RejectReasonText);
            }
            finally
            {
                _syncingBoxes = false;
            }

            _listElement.InvalidateVisual();
            _summaryElement.InvalidateVisual();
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

    internal sealed class SpecApprovalCardListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SpecApprovalsTabController _controller;
        private double _scrollOffset;

        public SpecApprovalCardListElement(PqKitHost host, RichSurfacePaletteResolver resolver, SpecApprovalsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Pending specification approvals");
            AutomationProperties.SetAutomationId(this, "pq.inbox.approvals.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -42 : 42));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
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
                SpecApprovalCardItem item = _controller.Items[i];
                if (y + cardH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedIndex;
                    Rect rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    string topLine = $"[{item.Repo}] {item.TicketId}  {SpecApprovalsTabController.FormatAgeBadge(item.AgeDays)}";
                    FormattedText topFt = new FormattedText(topLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, selected ? accent : textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - 110),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(topFt, new Point(rect.X + gap, rect.Y + gap * 0.75));

                    string impact = SpecApprovalsTabController.FormatUnblockImpactBadge(item.FreesCount);
                    FormattedText impFt = new FormattedText(impact, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, item.FreesCount > 0 ? warning : textMuted, ppd);
                    dc.DrawText(impFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - impFt.Width), rect.Y + gap * 0.75));

                    string headline = !string.IsNullOrWhiteSpace(item.SummaryLine) ? item.SummaryLine : item.Title;
                    FormattedText headFt = new FormattedText(headline, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 2,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(headFt, new Point(rect.X + gap, rect.Y + gap * 0.75 + topFt.Height + 3));
                }
                y += cardH + gap;
            }
        }
    }

    internal sealed class SpecApprovalSummaryCardElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SpecApprovalsTabController _controller;

        public SpecApprovalSummaryCardElement(PqKitHost host, RichSurfacePaletteResolver resolver, SpecApprovalsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            MinHeight = 148;
            MaxHeight = 230;
            AutomationProperties.SetName(this, "Specification six-line summary");
            AutomationProperties.SetAutomationId(this, "pq.inbox.approvals.summary");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            double h = Math.Max(148.0, _resolver.BuildMetricsSnapshot().LineHeight * 7.8 + _resolver.BuildMetricsSnapshot().Gap * 4);
            return new Size(double.IsInfinity(availableSize.Width) ? 400 : availableSize.Width, Math.Min(230.0, h));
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
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Pen? borderPen = _resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (borderPen != null)
            {
                dc.DrawLine(borderPen, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            SpecApprovalSummaryViewModel? s = _controller.GetSelectedSummary();
            if (s == null)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double x = m.Gutter;
            double y = m.Gap;
            double contentW = Math.Max(40, width - m.Gutter * 2);

            string titleLine = $"[{s.Repo}] {s.TicketId} - {s.Headline}  ({s.AgeBadge}, {s.ImpactBadge})";
            FormattedText titleFt = new FormattedText(titleLine, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TitleTextSize, accent, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(titleFt, new Point(x, y));
            y += titleFt.Height + m.Gap * 0.75;

            var rows = new (string Label, string Value)[]
            {
                ("What it is", s.WhatItIs),
                ("Who needs it", s.WhoNeedsIt),
                ("What the user will see", s.WhatUserWillSee),
                ("Not included", s.NotIncluded),
                ("Size and risk", s.SizeAndRisk),
                ("Open choices", s.OpenChoices),
            };

            double labelW = 148.0;
            double valueW = Math.Max(40, contentW - labelW);
            foreach ((string label, string value) in rows)
            {
                if (y >= height - 6)
                {
                    break;
                }
                FormattedText lf = new FormattedText(label + ":", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = labelW - 6,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                FormattedText vf = new FormattedText(value, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
                {
                    MaxTextWidth = valueW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(lf, new Point(x, y));
                dc.DrawText(vf, new Point(x + labelW, y));
                y += Math.Max(lf.Height, vf.Height) + 3.0;
            }
        }
    }
#endif
}
