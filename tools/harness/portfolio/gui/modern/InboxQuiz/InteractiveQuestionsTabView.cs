#nullable enable
// CANONR-1033 (child 3/6 of CANONR-0937): Tab 2 (Interactive Questions) pure-.NET controller
// plus WPF + Sza.UiKit 0.19.1 view. Groups shared Q: questions cleanly, displays every affected
// ticket chip before clicking, highlights (Recommended) with non-color cues, and never
// auto-answers without an explicit owner action. Zero hex colors, zero WinForms.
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
    public sealed class QuestionTicketChipInfo
    {
        public string TicketRef { get; init; } = string.Empty;
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
    }

    /// <summary>
    /// Controller for single and grouped shared <c>Q:</c> questions. Never pre-selects or
    /// auto-submits any option (including <c>(Recommended)</c>) and routes immediate write-backs
    /// through <see cref="InboxQuizDecisionService.AnswerSharedQuestionGroupAsync"/>.
    /// </summary>
    public sealed class InteractiveQuestionsTabController : IDisposable
    {
        private readonly InboxQuizDecisionService _decisionService;
        private readonly InboxQuizHooks _hooks;
        private readonly string[] _idPrefixes;
        private readonly List<SharedQuizQuestionGroup> _groups = new List<SharedQuizQuestionGroup>();
        private readonly Dictionary<string, InboxSpecFingerprint> _fingerprints =
            new Dictionary<string, InboxSpecFingerprint>(StringComparer.OrdinalIgnoreCase);

        private int _selectedIndex = -1;
        private int _selectedOptionIndex = -1;
        private string _customAnswerText = string.Empty;
        private string _reasonText = string.Empty;
        private bool _isBusy;
        private bool _isDictating;
        private string _voiceStatusText = string.Empty;
        private bool _disposed;

        public InteractiveQuestionsTabController(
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
        public event EventHandler? SelectedGroupChanged;
        public event EventHandler<InboxToastEventArgs>? ToastRaised;
        public event EventHandler<SharedQuestionDecisionResult>? GroupDecided;

        public IReadOnlyList<SharedQuizQuestionGroup> Groups => _groups;
        public int SelectedIndex => _selectedIndex;
        public SharedQuizQuestionGroup? SelectedGroup =>
            _selectedIndex >= 0 && _selectedIndex < _groups.Count ? _groups[_selectedIndex] : null;
        public int SelectedOptionIndex => _selectedOptionIndex;
        public InboxQuizHooks Hooks => _hooks;

        public bool IsBusy => _isBusy;
        public bool IsDictating => _isDictating;
        public string VoiceStatusText => _voiceStatusText;

        public bool IsVoiceDictationVisible => _hooks.CanDictateVoice;
        public bool IsEscalateVisible => _hooks.CanEscalateToAiQuiz;
        public bool IsOpenWorkbenchVisible => _hooks.CanOpenWorkbench;

        public string CustomAnswerText
        {
            get => _customAnswerText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_customAnswerText, next, StringComparison.Ordinal))
                {
                    _customAnswerText = next;
                    if (!string.IsNullOrWhiteSpace(next))
                    {
                        _selectedOptionIndex = -1;
                    }
                    RaiseStateChanged();
                }
            }
        }

        public string ReasonText
        {
            get => _reasonText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_reasonText, next, StringComparison.Ordinal))
                {
                    _reasonText = next;
                    RaiseStateChanged();
                }
            }
        }

        public IReadOnlyList<string> AffectedTickets =>
            SelectedGroup?.AffectedTickets ?? Array.Empty<string>();

        public string EffectiveAnswerText
        {
            get
            {
                if (!string.IsNullOrWhiteSpace(_customAnswerText))
                {
                    return _customAnswerText.Trim();
                }
                SharedQuizQuestionGroup? group = SelectedGroup;
                if (group != null && _selectedOptionIndex >= 0 && _selectedOptionIndex < group.Options.Count)
                {
                    return group.Options[_selectedOptionIndex].Label.Trim();
                }
                return string.Empty;
            }
        }

        public bool CanSubmitAnswer =>
            SelectedGroup != null && !_isBusy && !string.IsNullOrWhiteSpace(EffectiveAnswerText);

        public string SubmitButtonCaption
        {
            get
            {
                int count = SelectedGroup?.AffectedTickets.Count ?? 0;
                if (count > 1)
                {
                    return string.Format(CultureInfo.InvariantCulture, "Answer {0} tickets", count);
                }
                return "Answer ticket";
            }
        }

        public IReadOnlyList<QuestionTicketChipInfo> GetAffectedTicketChips()
        {
            SharedQuizQuestionGroup? group = SelectedGroup;
            if (group == null)
            {
                return Array.Empty<QuestionTicketChipInfo>();
            }

            var chips = new List<QuestionTicketChipInfo>(group.AffectedTickets.Count);
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            for (int i = 0; i < group.Items.Count; i++)
            {
                QuizQuestionItem item = group.Items[i];
                if (string.IsNullOrWhiteSpace(item.TicketRef) || !seen.Add(item.TicketRef))
                {
                    continue;
                }
                chips.Add(new QuestionTicketChipInfo
                {
                    TicketRef = item.TicketRef,
                    Repo = item.Repo,
                    TicketId = item.TicketId,
                    Title = item.Title,
                    SpecPath = item.SpecPath,
                });
            }

            for (int i = 0; i < group.AffectedTickets.Count; i++)
            {
                string ticketRef = group.AffectedTickets[i];
                if (string.IsNullOrWhiteSpace(ticketRef) || !seen.Add(ticketRef))
                {
                    continue;
                }
                int colon = ticketRef.IndexOf(':');
                string repo = colon > 0 ? ticketRef.Substring(0, colon) : string.Empty;
                string id = colon >= 0 ? ticketRef.Substring(colon + 1) : ticketRef;
                chips.Add(new QuestionTicketChipInfo
                {
                    TicketRef = ticketRef,
                    Repo = repo,
                    TicketId = id,
                });
            }

            return chips;
        }

        public void SetGroups(IReadOnlyList<SharedQuizQuestionGroup>? groups)
        {
            string? prevKey = SelectedGroup?.ShareKey;
            _groups.Clear();
            if (groups != null)
            {
                for (int i = 0; i < groups.Count; i++)
                {
                    if (groups[i] != null)
                    {
                        _groups.Add(groups[i]);
                    }
                }
            }

            int nextIndex = -1;
            if (_groups.Count > 0)
            {
                if (!string.IsNullOrEmpty(prevKey))
                {
                    nextIndex = _groups.FindIndex(g => string.Equals(g.ShareKey, prevKey, StringComparison.OrdinalIgnoreCase));
                }
                if (nextIndex < 0)
                {
                    nextIndex = 0;
                }
            }

            ApplySelection(nextIndex);
        }

        public bool SelectIndex(int index)
        {
            if (index < 0 || index >= _groups.Count)
            {
                return false;
            }
            if (index == _selectedIndex)
            {
                return true;
            }
            ApplySelection(index);
            return true;
        }

        public bool SelectByShareKey(string shareKey)
        {
            if (string.IsNullOrWhiteSpace(shareKey))
            {
                return false;
            }
            int idx = _groups.FindIndex(g => string.Equals(g.ShareKey, shareKey.Trim(), StringComparison.OrdinalIgnoreCase));
            return idx >= 0 && SelectIndex(idx);
        }

        /// <summary>
        /// Explicitly selects one option card in response to an owner click or key press.
        /// Never auto-submits.
        /// </summary>
        public bool SelectOption(int optionIndex)
        {
            SharedQuizQuestionGroup? group = SelectedGroup;
            if (group == null || optionIndex < 0 || optionIndex >= group.Options.Count)
            {
                return false;
            }
            _selectedOptionIndex = optionIndex;
            _customAnswerText = string.Empty;
            RaiseStateChanged();
            return true;
        }

        public async Task<SharedQuestionDecisionResult> SubmitOptionAsync(int optionIndex, CancellationToken ct = default)
        {
            if (!SelectOption(optionIndex))
            {
                string msg = "Selected option is invalid.";
                RaiseToast(InboxToastKind.Error, msg, string.Empty);
                return new SharedQuestionDecisionResult { ShareKey = SelectedGroup?.ShareKey ?? string.Empty };
            }
            return await SubmitAnswerAsync(ct).ConfigureAwait(false);
        }

        public async Task<SharedQuestionDecisionResult> SubmitAnswerAsync(CancellationToken ct = default)
        {
            SharedQuizQuestionGroup? group = SelectedGroup;
            if (group == null)
            {
                RaiseToast(InboxToastKind.Error, "No question is selected.", string.Empty);
                return new SharedQuestionDecisionResult();
            }

            string answer = EffectiveAnswerText;
            if (string.IsNullOrWhiteSpace(answer))
            {
                RaiseToast(InboxToastKind.Warning, "Choose an option or enter a custom answer before submitting.", group.AffectedTickets.FirstOrDefault() ?? string.Empty);
                return new SharedQuestionDecisionResult { ShareKey = group.ShareKey };
            }

            if (_isBusy)
            {
                RaiseToast(InboxToastKind.Warning, "Another answer is already being saved.", group.AffectedTickets.FirstOrDefault() ?? string.Empty);
                return new SharedQuestionDecisionResult { ShareKey = group.ShareKey };
            }

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                SharedQuestionDecisionResult result = await _decisionService.AnswerSharedQuestionGroupAsync(
                    group,
                    answer,
                    string.IsNullOrWhiteSpace(_reasonText) ? null : _reasonText.Trim(),
                    _fingerprints.Count > 0 ? new Dictionary<string, InboxSpecFingerprint>(_fingerprints, StringComparer.OrdinalIgnoreCase) : null,
                    statusNotesByTicketRef: null,
                    updatedRawByTicketRef: null,
                    _idPrefixes,
                    ct).ConfigureAwait(false);

                string refsLabel = string.Join(", ", group.AffectedTickets);
                if (result.AllSucceeded)
                {
                    RemoveSelectedAndAdvance();
                    RaiseToast(InboxToastKind.Success, $"Saved answer for {refsLabel}.", group.AffectedTickets.FirstOrDefault() ?? string.Empty);
                    GroupDecided?.Invoke(this, result);
                }
                else
                {
                    PruneSucceededItems(group, result);
                    int okCount = result.TicketResults.Count(r => r.Success);
                    InboxToastKind kind = okCount > 0 ? InboxToastKind.Warning : InboxToastKind.Error;
                    RaiseToast(kind, result.Message, group.AffectedTickets.FirstOrDefault() ?? string.Empty);
                    if (okCount > 0)
                    {
                        GroupDecided?.Invoke(this, result);
                    }
                }
                return result;
            }
            catch (Exception ex)
            {
                RaiseToast(InboxToastKind.Error, ex.Message, group.AffectedTickets.FirstOrDefault() ?? string.Empty);
                return new SharedQuestionDecisionResult { ShareKey = group.ShareKey };
            }
            finally
            {
                _isBusy = false;
                RaiseStateChanged();
            }
        }

        public async Task<VoiceDictationResult> DictateCustomAnswerAsync(string? languageHint = null, CancellationToken ct = default)
        {
            SharedQuizQuestionGroup? group = SelectedGroup;
            QuizQuestionItem? primary = group?.Items.FirstOrDefault();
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
                    primary?.Repo ?? string.Empty,
                    primary?.TicketId ?? string.Empty,
                    _customAnswerText,
                    languageHint,
                    ct).ConfigureAwait(false);

                if (result.Succeeded)
                {
                    _customAnswerText = InboxQuizHooks.MergeDictatedText(_customAnswerText, result.Text);
                    _selectedOptionIndex = -1;
                    _voiceStatusText = "Answer dictated (review before sending).";
                    RaiseToast(InboxToastKind.Info, "Dictated text inserted into custom answer.", primary?.TicketRef ?? string.Empty);
                }
                else if (result.Cancelled)
                {
                    _voiceStatusText = "Dictation cancelled.";
                }
                else
                {
                    _voiceStatusText = result.ErrorMessage ?? "Dictation failed.";
                    RaiseToast(InboxToastKind.Warning, _voiceStatusText, primary?.TicketRef ?? string.Empty);
                }
                return result;
            }
            finally
            {
                _isDictating = false;
                RaiseStateChanged();
            }
        }

        public async Task<InboxAiQuizEscalationResult> DiscussSelectedInAiQuizAsync(string? ticketRef = null, CancellationToken ct = default)
        {
            QuizQuestionItem? item = ResolveItem(ticketRef);
            if (item == null)
            {
                var empty = InboxAiQuizEscalationResult.Failed("No question ticket is selected.");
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
                    ContextSummary = SelectedGroup?.QuestionText ?? item.QuestionText,
                    SourceTab = InboxTabKind.Questions,
                },
                ct).ConfigureAwait(false);

            RaiseToast(
                result.Launched ? InboxToastKind.Info : InboxToastKind.Warning,
                result.Message.Length > 0 ? result.Message : (result.Launched ? $"Opened AI Quiz session for {item.TicketRef}." : "Could not open AI Quiz session."),
                item.TicketRef);
            return result;
        }

        public bool OpenTicketInWorkbench(string? ticketRef = null)
        {
            QuizQuestionItem? item = ResolveItem(ticketRef);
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

        private QuizQuestionItem? ResolveItem(string? ticketRef)
        {
            SharedQuizQuestionGroup? group = SelectedGroup;
            if (group == null || group.Items.Count == 0)
            {
                return null;
            }
            if (!string.IsNullOrWhiteSpace(ticketRef))
            {
                QuizQuestionItem? match = group.Items.FirstOrDefault(x => string.Equals(x.TicketRef, ticketRef.Trim(), StringComparison.OrdinalIgnoreCase));
                if (match != null)
                {
                    return match;
                }
            }
            return group.Items[0];
        }

        private void ApplySelection(int nextIndex)
        {
            _selectedIndex = nextIndex;
            // Section 4: never auto-select a recommended option.
            _selectedOptionIndex = -1;
            _customAnswerText = string.Empty;
            _reasonText = string.Empty;
            _voiceStatusText = string.Empty;
            CaptureSelectedFingerprints();
            SelectedGroupChanged?.Invoke(this, EventArgs.Empty);
            RaiseStateChanged();
        }

        private void RemoveSelectedAndAdvance()
        {
            if (_selectedIndex < 0 || _selectedIndex >= _groups.Count)
            {
                return;
            }
            _groups.RemoveAt(_selectedIndex);
            int nextIndex = _groups.Count == 0 ? -1 : Math.Min(_selectedIndex, _groups.Count - 1);
            ApplySelection(nextIndex);
        }

        private void PruneSucceededItems(SharedQuizQuestionGroup group, SharedQuestionDecisionResult result)
        {
            var succeededRefs = new HashSet<string>(
                result.TicketResults.Where(r => r.Success).Select(r => r.TicketRef),
                StringComparer.OrdinalIgnoreCase);
            if (succeededRefs.Count == 0)
            {
                return;
            }

            List<QuizQuestionItem> remainingItems = group.Items
                .Where(i => !succeededRefs.Contains(i.TicketRef))
                .ToList();
            List<string> remainingRefs = group.AffectedTickets
                .Where(r => !succeededRefs.Contains(r))
                .ToList();

            if (remainingItems.Count == 0)
            {
                RemoveSelectedAndAdvance();
                return;
            }

            _groups[_selectedIndex] = new SharedQuizQuestionGroup
            {
                ShareKey = group.ShareKey,
                QuestionText = group.QuestionText,
                Options = group.Options,
                AffectedTickets = remainingRefs,
                Items = remainingItems,
                MaxPriority = remainingItems.Max(x => x.Priority),
                OldestUtc = remainingItems.Where(x => x.UpdatedAtUtc.HasValue).Select(x => x.UpdatedAtUtc).OrderBy(x => x).FirstOrDefault(),
                MaxAgeDays = remainingItems.Max(x => x.AgeDays),
                TotalFreesCount = group.TotalFreesCount,
                UnblockChain = group.UnblockChain,
            };
            CaptureSelectedFingerprints();
            SelectedGroupChanged?.Invoke(this, EventArgs.Empty);
        }

        private void CaptureSelectedFingerprints()
        {
            _fingerprints.Clear();
            SharedQuizQuestionGroup? group = SelectedGroup;
            if (group == null)
            {
                return;
            }
            for (int i = 0; i < group.Items.Count; i++)
            {
                QuizQuestionItem item = group.Items[i];
                if (string.IsNullOrWhiteSpace(item.TicketRef) || string.IsNullOrWhiteSpace(item.SpecPath) || !File.Exists(item.SpecPath))
                {
                    continue;
                }
                try
                {
                    _fingerprints[item.TicketRef] = InboxQuizSpecWriter.CaptureFingerprint(item.SpecPath);
                }
                catch
                {
                    // Missing/unreadable fingerprint is surfaced cleanly during write-back.
                }
            }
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
    /// Interactive Questions surface built with <c>Sza.UiKit 0.19.1</c> controls: groups shared
    /// <c>Q:</c> questions on the left, shows every affected <c>&lt;repo&gt;:&lt;id&gt;</c> ticket
    /// chip via <see cref="KitChipStrip"/>, highlights <c>(Recommended)</c> options with non-color
    /// badge + tone cue, and never auto-answers without an explicit owner click.
    /// </summary>
    public sealed class InteractiveQuestionsTabView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InteractiveQuestionsTabController _controller;
        private readonly bool _ownsController;
        private readonly KitEmptyState _emptyState;
        private readonly KitSplit _split;
        private readonly QuestionGroupListElement _groupListElement;
        private readonly QuestionHeaderElement _headerElement;
        private readonly KitChipStrip _affectedTicketsStrip;
        private readonly QuestionOptionsListElement _optionsElement;
        private readonly KitTextBox _customAnswerBox;
        private readonly KitTextBox _reasonBox;
        private readonly KitCommandBar _commandBar;
        private bool _syncingBoxes;
        private bool _disposed;

        public InteractiveQuestionsTabView(
            PqKitHost host,
            InboxQuizDecisionService decisionService,
            InboxQuizHooks? hooks = null,
            IEnumerable<string>? idPrefixes = null,
            InteractiveQuestionsTabController? controller = null)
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
                _controller = new InteractiveQuestionsTabController(decisionService, hooks, idPrefixes);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Interactive questions");
            AutomationProperties.SetAutomationId(this, "pq.inbox.questions");

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No open questions waiting for an answer."),
                Visibility = Visibility.Visible,
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.inbox.questions.empty");

            _groupListElement = new QuestionGroupListElement(_host, _resolver, _controller);
            _headerElement = new QuestionHeaderElement(_host, _resolver, _controller);
            _affectedTicketsStrip = new KitChipStrip(BuildAffectedTicketChips);
            AutomationProperties.SetName(_affectedTicketsStrip, "Affected tickets");
            AutomationProperties.SetAutomationId(_affectedTicketsStrip, "pq.inbox.questions.affected");

            _optionsElement = new QuestionOptionsListElement(_host, _resolver, _controller);

            _customAnswerBox = new KitTextBox { Placeholder = "Custom answer (overrides selected option).." };
            AutomationProperties.SetName(_customAnswerBox, "Custom answer");
            AutomationProperties.SetAutomationId(_customAnswerBox, "pq.inbox.questions.custom-answer");

            _reasonBox = new KitTextBox { Placeholder = "Optional short reason.." };
            AutomationProperties.SetName(_reasonBox, "Optional answer reason");
            AutomationProperties.SetAutomationId(_reasonBox, "pq.inbox.questions.reason");

            var commands = new[]
            {
                new KitCommand("inbox.question.submit", "Answer ticket", async ctx =>
                {
                    _ = await _controller.SubmitAnswerAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "status.ok",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    LiveCaption = () => _controller.SubmitButtonCaption,
                    CanRun = _ => _controller.CanSubmitAnswer,
                    DisabledReason = _ => string.IsNullOrWhiteSpace(_controller.EffectiveAnswerText)
                        ? "Select an option or enter a custom answer first."
                        : "Busy.",
                    Description = "Write this answer immediately to every affected ticket shown above.",
                },
                new KitCommand("inbox.question.dictate", "Dictate", async ctx =>
                {
                    _ = await _controller.DictateCustomAnswerAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsDictating ? "Stop" : "Dictate",
                    Visible = () => _controller.IsVoiceDictationVisible,
                    CanRun = _ => _controller.IsVoiceDictationVisible && _controller.SelectedGroup != null && !_controller.IsBusy,
                    Description = "Dictate a custom answer without submitting automatically.",
                },
                new KitCommand("inbox.question.ai-quiz", "Discuss in AI Quiz session", async ctx =>
                {
                    _ = await _controller.DiscussSelectedInAiQuizAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.quiz",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsEscalateVisible,
                    CanRun = _ => _controller.SelectedGroup != null && !_controller.IsBusy,
                    Description = "Open a focused AI Quiz session for the ticket.",
                },
                new KitCommand("inbox.question.workbench", "Open Workbench", ctx =>
                {
                    _ = _controller.OpenTicketInWorkbench();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workbench",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.IsOpenWorkbenchVisible,
                    CanRun = _ => _controller.SelectedGroup != null,
                    Description = "Open the first affected ticket in the Ticket Workbench.",
                },
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(_commandBar, "Question actions");
            AutomationProperties.SetAutomationId(_commandBar, "pq.inbox.questions.actions");

            var topStack = new StackPanel { Orientation = Orientation.Vertical };
            topStack.Children.Add(_headerElement);
            topStack.Children.Add(_affectedTicketsStrip);

            var inputGrid = new Grid();
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.6, GridUnitType.Star) });
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(_customAnswerBox, 0);
            Grid.SetColumn(_reasonBox, 1);
            inputGrid.Children.Add(_customAnswerBox);
            inputGrid.Children.Add(_reasonBox);

            var bottomStack = new StackPanel { Orientation = Orientation.Vertical };
            bottomStack.Children.Add(inputGrid);
            bottomStack.Children.Add(_commandBar);

            var actionBarSurface = new KitBarSurface(hairlineAtTop: true)
            {
                Child = bottomStack,
            };

            var rightPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(topStack, Dock.Top);
            DockPanel.SetDock(actionBarSurface, Dock.Bottom);
            rightPane.Children.Add(topStack);
            rightPane.Children.Add(actionBarSurface);
            rightPane.Children.Add(_optionsElement);

            _split = new KitSplit
            {
                First = _groupListElement,
                Second = rightPane,
                Ratio = 0.36,
                SecondVisible = true,
                Visibility = Visibility.Collapsed,
            };

            Children.Add(_emptyState);
            Children.Add(_split);

            ApplySpacing();

            _customAnswerBox.TextChanged += OnInputBoxChanged;
            _reasonBox.TextChanged += OnInputBoxChanged;
            _controller.StateChanged += OnControllerStateChanged;
            _controller.SelectedGroupChanged += OnControllerGroupChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncAllUi();
        }

        public event EventHandler<InboxToastEventArgs>? ToastRaised
        {
            add => _controller.ToastRaised += value;
            remove => _controller.ToastRaised -= value;
        }

        public event EventHandler<SharedQuestionDecisionResult>? GroupDecided
        {
            add => _controller.GroupDecided += value;
            remove => _controller.GroupDecided -= value;
        }

        public InteractiveQuestionsTabController Controller => _controller;

        public void UpdateGroups(IReadOnlyList<SharedQuizQuestionGroup> groups)
        {
            _controller.SetGroups(groups);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _customAnswerBox.TextChanged -= OnInputBoxChanged;
            _reasonBox.TextChanged -= OnInputBoxChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.SelectedGroupChanged -= OnControllerGroupChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }

        private KitChip[] BuildAffectedTicketChips()
        {
            IReadOnlyList<QuestionTicketChipInfo> infoList = _controller.GetAffectedTicketChips();
            if (infoList.Count == 0)
            {
                return Array.Empty<KitChip>();
            }

            var chips = new KitChip[infoList.Count];
            for (int i = 0; i < infoList.Count; i++)
            {
                QuestionTicketChipInfo info = infoList[i];
                KitCommand? openCmd = _controller.IsOpenWorkbenchVisible
                    ? new KitCommand("inbox.question.chip." + info.TicketRef, info.TicketRef, ctx =>
                    {
                        _ = _controller.OpenTicketInWorkbench(info.TicketRef);
                        return Task.CompletedTask;
                    })
                    : null;

                chips[i] = new KitChip("chip-" + info.TicketRef, info.TicketRef, info.TicketRef)
                {
                    Tone = Tone.Info,
                    ToolTip = string.IsNullOrWhiteSpace(info.Title)
                        ? $"Answer applies to {info.TicketRef}."
                        : $"{info.TicketRef} - {info.Title}",
                    Command = openCmd,
                };
            }
            return chips;
        }

        private void OnInputBoxChanged(object sender, TextChangedEventArgs e)
        {
            if (_syncingBoxes)
            {
                return;
            }
            if (ReferenceEquals(sender, _customAnswerBox))
            {
                _controller.CustomAnswerText = _customAnswerBox.Text ?? string.Empty;
            }
            else if (ReferenceEquals(sender, _reasonBox))
            {
                _controller.ReasonText = _reasonBox.Text ?? string.Empty;
            }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnControllerGroupChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncAllUi);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _groupListElement.InvalidateVisual();
                _headerElement.InvalidateVisual();
                _optionsElement.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            Thickness margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _affectedTicketsStrip.Margin = new Thickness(gap, 0, gap, gap * 0.5);
            _customAnswerBox.Margin = margin;
            _reasonBox.Margin = margin;
            _commandBar.Margin = new Thickness(gap * 0.5, 0, gap * 0.5, gap * 0.5);
        }

        private void SyncAllUi()
        {
            bool hasGroups = _controller.Groups.Count > 0;
            _emptyState.Visibility = hasGroups ? Visibility.Collapsed : Visibility.Visible;
            _split.Visibility = hasGroups ? Visibility.Visible : Visibility.Collapsed;

            _syncingBoxes = true;
            try
            {
                SyncTextBox(_customAnswerBox, _controller.CustomAnswerText);
                SyncTextBox(_reasonBox, _controller.ReasonText);
            }
            finally
            {
                _syncingBoxes = false;
            }

            _groupListElement.InvalidateVisual();
            _headerElement.InvalidateVisual();
            _affectedTicketsStrip.Refresh();
            _optionsElement.InvalidateVisual();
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

    internal sealed class QuestionGroupListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InteractiveQuestionsTabController _controller;
        private double _scrollOffset;

        public QuestionGroupListElement(PqKitHost host, RichSurfacePaletteResolver resolver, InteractiveQuestionsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Waiting questions");
            AutomationProperties.SetAutomationId(this, "pq.inbox.questions.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -44 : 44));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double CardHeight => Math.Max(70.0, _host.Metrics().RowHeight * 2.6);
        private double CardGap => Math.Max(4.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            double stride = CardHeight + CardGap;
            int idx = (int)Math.Floor((y - CardGap) / stride);
            if (idx >= 0 && idx < _controller.Groups.Count)
            {
                _controller.SelectIndex(idx);
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _controller.Groups.Count;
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
            Brush? info = _resolver.ResolveBrush(this, "Info");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double cardH = CardHeight;
            double gap = CardGap;
            double totalH = gap + _controller.Groups.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double y = gap - _scrollOffset;
            double cardW = Math.Max(40, width - gap * 2);

            for (int i = 0; i < _controller.Groups.Count; i++)
            {
                SharedQuizQuestionGroup group = _controller.Groups[i];
                if (y + cardH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedIndex;
                    Rect rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? selPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    string badge = group.IsShared
                        ? string.Format(CultureInfo.InvariantCulture, "[SHARED x{0}] ", group.AffectedTickets.Count)
                        : string.Empty;
                    string meta = $"{badge}{SpecApprovalsTabController.FormatAgeBadge(group.MaxAgeDays)} | {SpecApprovalsTabController.FormatUnblockImpactBadge(group.TotalFreesCount)}";
                    FormattedText metaFt = new FormattedText(meta, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, group.IsShared ? info : (selected ? accent : textMuted), ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(metaFt, new Point(rect.X + gap, rect.Y + gap * 0.75));

                    FormattedText qFt = new FormattedText(group.QuestionText, _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 2,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(qFt, new Point(rect.X + gap, rect.Y + gap * 0.75 + metaFt.Height + 2));

                    string refsPreview = string.Join(", ", group.AffectedTickets);
                    FormattedText refsFt = new FormattedText(refsPreview, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                    {
                        MaxTextWidth = Math.Max(20, cardW - gap * 2),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(refsFt, new Point(rect.X + gap, Math.Max(rect.Y + gap, rect.Bottom - gap * 0.6 - refsFt.Height)));
                }
                y += cardH + gap;
            }
        }
    }

    internal sealed class QuestionHeaderElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InteractiveQuestionsTabController _controller;

        public QuestionHeaderElement(PqKitHost host, RichSurfacePaletteResolver resolver, InteractiveQuestionsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Selected question header");
            AutomationProperties.SetAutomationId(this, "pq.inbox.questions.header");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double h = Math.Max(54.0, m.LineHeight * 2.8 + m.Gap * 2);
            return new Size(double.IsInfinity(availableSize.Width) ? 400 : availableSize.Width, Math.Min(120.0, h));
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
            Brush? info = _resolver.ResolveBrush(this, "Info");
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            SharedQuizQuestionGroup? group = _controller.SelectedGroup;
            if (group == null)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double x = m.Gutter;
            double y = m.Gap;
            double contentW = Math.Max(40, width - m.Gutter * 2);

            string scopeLabel = group.IsShared
                ? string.Format(CultureInfo.InvariantCulture, "[SHARED x{0}] Answer applies to all {0} affected tickets below:", group.AffectedTickets.Count)
                : "Answer applies to the affected ticket below:";
            FormattedText scopeFt = new FormattedText(scopeLabel, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, group.IsShared ? info : textMuted, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(scopeFt, new Point(x, y));
            y += scopeFt.Height + 3;

            FormattedText qFt = new FormattedText(group.QuestionText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TitleTextSize, textPrimary, ppd)
            {
                MaxTextWidth = contentW,
                MaxLineCount = 2,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(qFt, new Point(x, y));

            _ = body;
        }
    }

    internal sealed class QuestionOptionsListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly InteractiveQuestionsTabController _controller;
        private double _scrollOffset;

        public QuestionOptionsListElement(PqKitHost host, RichSurfacePaletteResolver resolver, InteractiveQuestionsTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Question options");
            AutomationProperties.SetAutomationId(this, "pq.inbox.questions.options");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -40 : 40));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private double OptionHeight => Math.Max(58.0, _host.Metrics().RowHeight * 2.2);
        private double OptionGap => Math.Max(6.0, _host.Metrics().Gap);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            SharedQuizQuestionGroup? group = _controller.SelectedGroup;
            if (group == null || group.Options.Count == 0)
            {
                return;
            }
            double y = e.GetPosition(this).Y + _scrollOffset;
            double stride = OptionHeight + OptionGap;
            int idx = (int)Math.Floor((y - OptionGap) / stride);
            if (idx >= 0 && idx < group.Options.Count)
            {
                _controller.SelectOption(idx);
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            SharedQuizQuestionGroup? group = _controller.SelectedGroup;
            if (group == null || group.Options.Count == 0)
            {
                return;
            }
            int count = group.Options.Count;
            int current = _controller.SelectedOptionIndex;
            if (e.Key == Key.Down)
            {
                _controller.SelectOption(current < 0 ? 0 : Math.Min(count - 1, current + 1));
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                _controller.SelectOption(current <= 0 ? 0 : current - 1);
                e.Handled = true;
            }
            else if ((e.Key == Key.Space || e.Key == Key.Enter) && current < 0)
            {
                _controller.SelectOption(0);
                e.Handled = true;
            }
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
            Brush? success = _resolver.ResolveBrush(this, "Success");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Pen? borderPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? recPen = _resolver.CreatePen(this, "Success", Math.Max(1.25, m.BorderThickness));
            Pen? selPen = _resolver.CreatePen(this, "Accent", Math.Max(1.75, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            SharedQuizQuestionGroup? group = _controller.SelectedGroup;
            if (group == null)
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            if (group.Options.Count == 0)
            {
                FormattedText emptyFt = new FormattedText("No preset options listed. Enter a custom answer below.", _host.UiCulture, FlowDirection.LeftToRight, body, m.TextSize, textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(40, width - m.Gutter * 2),
                };
                dc.DrawText(emptyFt, new Point(m.Gutter, m.Gutter));
                return;
            }

            double optH = OptionHeight;
            double gap = OptionGap;
            double totalH = gap + group.Options.Count * (optH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            double y = gap - _scrollOffset;
            double optW = Math.Max(40, width - m.Gutter * 2);

            for (int i = 0; i < group.Options.Count; i++)
            {
                QuizQuestionOption opt = group.Options[i];
                if (y + optH >= 0 && y <= height)
                {
                    bool selected = i == _controller.SelectedOptionIndex;
                    Pen? pen = selected ? selPen : (opt.IsRecommended ? recPen : borderPen);
                    Rect rect = new Rect(m.Gutter, y, optW, optH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, pen, rect, m.CornerRadius, m.CornerRadius);

                    string cue = selected ? "[x] " : "[ ] ";
                    string badge = opt.IsRecommended ? "  (Recommended)" : string.Empty;
                    FormattedText labelFt = new FormattedText(cue + opt.Label, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, selected ? accent : textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20, optW - gap * 2 - (opt.IsRecommended ? 115 : 0)),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(labelFt, new Point(rect.X + gap, rect.Y + gap));

                    if (badge.Length > 0)
                    {
                        FormattedText recFt = new FormattedText("(Recommended)", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, success, ppd);
                        dc.DrawText(recFt, new Point(Math.Max(rect.X + gap, rect.Right - gap - recFt.Width), rect.Y + gap + 1));
                    }

                    string consequence = string.IsNullOrWhiteSpace(opt.Consequence) ? opt.RawText : opt.Consequence;
                    if (!string.IsNullOrWhiteSpace(consequence))
                    {
                        FormattedText conFt = new FormattedText(consequence, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                        {
                            MaxTextWidth = Math.Max(20, optW - gap * 2),
                            MaxLineCount = 2,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(conFt, new Point(rect.X + gap + 18, rect.Y + gap + labelFt.Height + 3));
                    }
                }
                y += optH + gap;
            }
        }
    }
#endif
}
