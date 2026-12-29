#nullable enable
using System;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Current state of an attached <see cref="IVoiceInputProvider"/>.
    /// </summary>
    public enum VoiceInputState
    {
        Unavailable = 0,
        Idle = 1,
        Listening = 2,
        Transcribing = 3,
        Error = 4
    }

    /// <summary>
    /// Request passed to <see cref="IVoiceInputProvider.CaptureOnceAsync"/>.
    /// </summary>
    public sealed class VoiceDictationRequest
    {
        public string SessionId { get; set; } = string.Empty;
        public string ProjectKey { get; set; } = string.Empty;
        public string? LanguageHint { get; set; }
        public string ExistingPromptText { get; set; } = string.Empty;
    }

    /// <summary>
    /// Result returned by <see cref="IVoiceInputProvider.CaptureOnceAsync"/>.
    /// </summary>
    public sealed class VoiceDictationResult
    {
        private VoiceDictationResult(
            bool succeeded,
            bool cancelled,
            string text,
            string? audioAttachmentPath,
            string? detectedLanguage,
            string? errorMessage)
        {
            Succeeded = succeeded;
            Cancelled = cancelled;
            Text = text;
            AudioAttachmentPath = audioAttachmentPath;
            DetectedLanguage = detectedLanguage;
            ErrorMessage = errorMessage;
        }

        public bool Succeeded { get; }
        public bool Cancelled { get; }
        public string Text { get; }
        public string? AudioAttachmentPath { get; }
        public string? DetectedLanguage { get; }
        public string? ErrorMessage { get; }

        public static VoiceDictationResult FromText(
            string text,
            string? audioAttachmentPath = null,
            string? detectedLanguage = null)
        {
            return new VoiceDictationResult(true, false, text ?? string.Empty, audioAttachmentPath, detectedLanguage, null);
        }

        public static VoiceDictationResult FromCancel()
        {
            return new VoiceDictationResult(false, true, string.Empty, null, null, null);
        }

        public static VoiceDictationResult FromError(string message)
        {
            return new VoiceDictationResult(false, false, string.Empty, null, null, message ?? "Dictation failed.");
        }
    }

    public sealed class VoiceDictationStatusEventArgs : EventArgs
    {
        public VoiceDictationStatusEventArgs(
            VoiceInputState state,
            double audioLevel = 0.0,
            TimeSpan elapsed = default,
            string? partialText = null,
            string? message = null)
        {
            State = state;
            AudioLevel = Math.Clamp(audioLevel, 0.0, 1.0);
            Elapsed = elapsed;
            PartialText = partialText;
            Message = message;
        }

        public VoiceInputState State { get; }
        public double AudioLevel { get; }
        public TimeSpan Elapsed { get; }
        public string? PartialText { get; }
        public string? Message { get; }
    }

    /// <summary>
    /// Decoupled voice dictation hook consumed by <see cref="TerminalVoiceReplyBar"/>.
    /// Desktop voice capture (CANONR-0935) registers an implementation here; when none is
    /// registered or available, the voice reply bar stays completely hidden.
    /// </summary>
    public interface IVoiceInputProvider
    {
        string ProviderId { get; }
        string DisplayName { get; }
        bool IsAvailable { get; }

        event EventHandler<bool>? AvailabilityChanged;
        event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;

        Task<VoiceDictationResult> CaptureOnceAsync(VoiceDictationRequest request, CancellationToken cancellationToken = default);
        void CancelActiveCapture();
    }

    public sealed class TerminalVoicePromptInsertedEventArgs : EventArgs
    {
        public TerminalVoicePromptInsertedEventArgs(
            string insertedText,
            string combinedPromptText,
            string? audioAttachmentPath)
        {
            InsertedText = insertedText;
            CombinedPromptText = combinedPromptText;
            AutoSubmitted = false;
            AudioAttachmentPath = audioAttachmentPath;
        }

        public string InsertedText { get; }
        public string CombinedPromptText { get; }
        public bool AutoSubmitted { get; }
        public string? AudioAttachmentPath { get; }
    }

    public sealed class TerminalVoicePromptSubmittedEventArgs : EventArgs
    {
        public TerminalVoicePromptSubmittedEventArgs(string text, string sessionId)
        {
            Text = text;
            SessionId = sessionId;
        }

        public string Text { get; }
        public string SessionId { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the optional voice reply bar beside the active terminal prompt.
    /// Stays hidden when no available <see cref="IVoiceInputProvider"/> is registered and never
    /// auto-submits dictated text.
    /// </summary>
    public sealed class TerminalVoiceReplyController : IDisposable
    {
        private readonly object _sync = new object();
        private IVoiceInputProvider? _provider;
        private TerminalSession? _session;
        private VoiceInputState _state = VoiceInputState.Unavailable;
        private string _promptText = string.Empty;
        private string _statusText = string.Empty;
        private bool _isHostBackedSession;
        private string _lastDeliveryMode = string.Empty;
        private string _deliveryFeedbackText = string.Empty;
        private bool _disposed;

        public TerminalVoiceReplyController(TerminalSession? session = null, IVoiceInputProvider? provider = null)
        {
            _session = session;
            if (provider != null)
            {
                RegisterProvider(provider);
            }
        }

        public IVoiceInputProvider? Provider
        {
            get { lock (_sync) { return _provider; } }
        }

        public TerminalSession? AttachedSession
        {
            get { lock (_sync) { return _session; } }
        }

        public VoiceInputState State
        {
            get { lock (_sync) { return _state; } }
        }

        public string PromptText
        {
            get { lock (_sync) { return _promptText; } }
            set
            {
                string next = value ?? string.Empty;
                bool changed;
                lock (_sync)
                {
                    changed = !string.Equals(_promptText, next, StringComparison.Ordinal);
                    _promptText = next;
                }
                if (changed)
                {
                    PromptTextChanged?.Invoke(this, next);
                }
            }
        }

        public string StatusText
        {
            get { lock (_sync) { return _statusText; } }
        }

        public bool IsVoiceButtonVisible
        {
            get
            {
                lock (_sync)
                {
                    return _provider != null && _provider.IsAvailable;
                }
            }
        }

        public bool IsHostBackedSession
        {
            get
            {
                lock (_sync)
                {
                    return _isHostBackedSession;
                }
            }
        }

        public bool IsBarVisible
        {
            get
            {
                lock (_sync)
                {
                    return (_provider != null && _provider.IsAvailable) || _isHostBackedSession;
                }
            }
        }

        public string LastDeliveryMode
        {
            get
            {
                lock (_sync)
                {
                    return _lastDeliveryMode;
                }
            }
        }

        public string DeliveryFeedbackText
        {
            get
            {
                lock (_sync)
                {
                    return _deliveryFeedbackText;
                }
            }
        }

        public event EventHandler<bool>? VisibilityChanged;
        public event EventHandler<bool>? BarVisibilityChanged;
        public event EventHandler<VoiceInputState>? StateChanged;
        public event EventHandler<string>? PromptTextChanged;
        public event EventHandler<string>? DeliveryFeedbackChanged;
        public event EventHandler<TerminalVoicePromptInsertedEventArgs>? DictatedTextInserted;
        public event EventHandler<TerminalVoicePromptSubmittedEventArgs>? PromptSubmitted;

        public static string FormatDeliveryFeedback(
            bool ok,
            string? deliveryMode,
            string? reason = null,
            string? error = null)
        {
            string mode = (deliveryMode ?? string.Empty).Trim();
            if (ok)
            {
                return mode.Length > 0 ? $"Delivered ({mode})" : "Delivered";
            }

            string detail = !string.IsNullOrWhiteSpace(reason)
                ? reason.Trim()
                : (!string.IsNullOrWhiteSpace(error) ? error.Trim() : "error");
            return $"Delivery failed ({detail})";
        }

        public void SetHostBackedMode(bool isHostBacked)
        {
            bool wasBarVisible;
            bool isBarVisible;
            lock (_sync)
            {
                wasBarVisible = (_provider != null && _provider.IsAvailable) || _isHostBackedSession;
                _isHostBackedSession = isHostBacked;
                isBarVisible = (_provider != null && _provider.IsAvailable) || _isHostBackedSession;
                if (!isHostBacked)
                {
                    _lastDeliveryMode = string.Empty;
                    _deliveryFeedbackText = string.Empty;
                }
            }

            if (wasBarVisible != isBarVisible)
            {
                BarVisibilityChanged?.Invoke(this, isBarVisible);
            }
        }

        public void ReportDeliveryFeedback(
            bool ok,
            string? deliveryMode,
            string? reason = null,
            string? error = null)
        {
            string formatted = FormatDeliveryFeedback(ok, deliveryMode, reason, error);
            string mode = (deliveryMode ?? string.Empty).Trim();
            lock (_sync)
            {
                _lastDeliveryMode = mode;
                _deliveryFeedbackText = formatted;
                if (_state != VoiceInputState.Listening && _state != VoiceInputState.Transcribing)
                {
                    _statusText = formatted;
                }
            }

            DeliveryFeedbackChanged?.Invoke(this, formatted);
        }

        public void ClearDeliveryFeedback()
        {
            bool changed;
            lock (_sync)
            {
                changed = _lastDeliveryMode.Length > 0 || _deliveryFeedbackText.Length > 0;
                _lastDeliveryMode = string.Empty;
                _deliveryFeedbackText = string.Empty;
            }

            if (changed)
            {
                DeliveryFeedbackChanged?.Invoke(this, string.Empty);
            }
        }

        public static string SanitizeDictatedTextForPrompt(string? rawText)
        {
            if (string.IsNullOrWhiteSpace(rawText))
            {
                return string.Empty;
            }

            string noNewlines = rawText
                .Replace("\r\n", " ", StringComparison.Ordinal)
                .Replace('\r', ' ')
                .Replace('\n', ' ');

            var sb = new System.Text.StringBuilder(noNewlines.Length);
            bool lastWasSpace = false;
            for (int i = 0; i < noNewlines.Length; i++)
            {
                char ch = noNewlines[i];
                if (ch == ' ' || ch == '\t')
                {
                    if (!lastWasSpace && sb.Length > 0)
                    {
                        sb.Append(' ');
                        lastWasSpace = true;
                    }
                }
                else
                {
                    sb.Append(ch);
                    lastWasSpace = false;
                }
            }

            return sb.ToString().Trim();
        }

        public void RegisterProvider(IVoiceInputProvider? provider)
        {
            IVoiceInputProvider? oldProvider;
            bool wasVisible;
            bool isVisible;
            bool wasBarVisible;
            bool isBarVisible;
            VoiceInputState nextState;

            lock (_sync)
            {
                oldProvider = _provider;
                wasVisible = oldProvider != null && oldProvider.IsAvailable;
                wasBarVisible = wasVisible || _isHostBackedSession;
                if (ReferenceEquals(oldProvider, provider))
                {
                    return;
                }

                if (oldProvider != null)
                {
                    oldProvider.AvailabilityChanged -= OnProviderAvailabilityChanged;
                    oldProvider.StatusChanged -= OnProviderStatusChanged;
                }

                _provider = provider;
                if (provider != null)
                {
                    provider.AvailabilityChanged += OnProviderAvailabilityChanged;
                    provider.StatusChanged += OnProviderStatusChanged;
                    isVisible = provider.IsAvailable;
                    nextState = isVisible ? VoiceInputState.Idle : VoiceInputState.Unavailable;
                    _statusText = _deliveryFeedbackText;
                }
                else
                {
                    isVisible = false;
                    nextState = VoiceInputState.Unavailable;
                    _statusText = _deliveryFeedbackText;
                }

                isBarVisible = isVisible || _isHostBackedSession;
                _state = nextState;
            }

            if (wasVisible != isVisible)
            {
                VisibilityChanged?.Invoke(this, isVisible);
            }
            if (wasBarVisible != isBarVisible)
            {
                BarVisibilityChanged?.Invoke(this, isBarVisible);
            }
            StateChanged?.Invoke(this, nextState);
        }

        public void UnregisterProvider()
        {
            RegisterProvider(null);
        }

        public void AttachSession(TerminalSession? session)
        {
            lock (_sync)
            {
                _session = session;
            }
        }

        /// <summary>
        /// Starts one dictation capture (or cancels if already listening) and inserts sanitized
        /// text into <see cref="PromptText"/> without ever auto-submitting to the PTY.
        /// </summary>
        public async Task<VoiceDictationResult> StartOrStopDictationAsync(
            string? languageHint = null,
            CancellationToken cancellationToken = default)
        {
            IVoiceInputProvider? provider;
            TerminalSession? session;
            string existing;
            bool isListening;

            lock (_sync)
            {
                provider = _provider;
                session = _session;
                existing = _promptText;
                isListening = _state == VoiceInputState.Listening;
            }

            if (provider == null || !provider.IsAvailable)
            {
                return VoiceDictationResult.FromError("Voice input provider is not registered.");
            }

            if (isListening)
            {
                provider.CancelActiveCapture();
                UpdateState(VoiceInputState.Idle, "Cancelled.");
                return VoiceDictationResult.FromCancel();
            }

            var request = new VoiceDictationRequest
            {
                SessionId = session?.SessionId ?? string.Empty,
                ProjectKey = session?.Metadata.ProjectKey ?? string.Empty,
                LanguageHint = languageHint,
                ExistingPromptText = existing
            };

            UpdateState(VoiceInputState.Listening, "Listening..");

            VoiceDictationResult result;
            try
            {
                result = await provider.CaptureOnceAsync(request, cancellationToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                UpdateState(VoiceInputState.Idle, "Cancelled.");
                return VoiceDictationResult.FromCancel();
            }
            catch (Exception ex)
            {
                UpdateState(VoiceInputState.Error, ex.Message);
                return VoiceDictationResult.FromError(ex.Message);
            }

            if (result.Cancelled)
            {
                UpdateState(VoiceInputState.Idle, "Cancelled.");
                return result;
            }

            if (!result.Succeeded)
            {
                UpdateState(VoiceInputState.Error, result.ErrorMessage ?? "Dictation failed.");
                return result;
            }

            string sanitized = SanitizeDictatedTextForPrompt(result.Text);
            string combined = string.Empty;
            if (sanitized.Length > 0)
            {
                lock (_sync)
                {
                    combined = string.IsNullOrWhiteSpace(_promptText)
                        ? sanitized
                        : _promptText.TrimEnd() + " " + sanitized;
                    _promptText = combined;
                }

                PromptTextChanged?.Invoke(this, combined);
                DictatedTextInserted?.Invoke(
                    this,
                    new TerminalVoicePromptInsertedEventArgs(sanitized, combined, result.AudioAttachmentPath));
            }

            UpdateState(provider.IsAvailable ? VoiceInputState.Idle : VoiceInputState.Unavailable, "Ready to send.");
            return result;
        }

        /// <summary>
        /// Inserts sanitized dictated text directly into the attached session input stream as a draft
        /// without appending Enter or newline characters.
        /// </summary>
        public bool InsertDictatedTextIntoSessionWithoutSubmit(string? rawText)
        {
            string sanitized = SanitizeDictatedTextForPrompt(rawText);
            if (sanitized.Length == 0)
            {
                return false;
            }

            TerminalSession? session;
            lock (_sync)
            {
                session = _session;
            }

            if (session == null || !session.IsAlive)
            {
                return false;
            }

            session.WriteInput(sanitized, source: "voice-draft");
            DictatedTextInserted?.Invoke(this, new TerminalVoicePromptInsertedEventArgs(sanitized, sanitized, null));
            return true;
        }

        /// <summary>
        /// Explicitly submits the current draft prompt (appending CR) when the user clicks Send or presses Enter.
        /// </summary>
        public bool SubmitPrompt()
        {
            string text;
            TerminalSession? session;
            lock (_sync)
            {
                text = _promptText;
                session = _session;
                if (string.IsNullOrWhiteSpace(text) || session == null || !session.IsAlive)
                {
                    return false;
                }
                _promptText = string.Empty;
            }

            session.WriteInput(text + "\r", source: "voice-bar-submit");
            PromptTextChanged?.Invoke(this, string.Empty);
            PromptSubmitted?.Invoke(this, new TerminalVoicePromptSubmittedEventArgs(text, session.SessionId));
            return true;
        }

        public void ClearPrompt()
        {
            PromptText = string.Empty;
        }

        public void Dispose()
        {
            lock (_sync)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
            }
            UnregisterProvider();
        }

        private void OnProviderAvailabilityChanged(object? sender, bool isAvailable)
        {
            VoiceInputState nextState = isAvailable ? VoiceInputState.Idle : VoiceInputState.Unavailable;
            bool wasBarVisible;
            bool isBarVisible;
            lock (_sync)
            {
                wasBarVisible = (_state != VoiceInputState.Unavailable) || _isHostBackedSession;
                isBarVisible = isAvailable || _isHostBackedSession;
            }
            UpdateState(nextState, _deliveryFeedbackText);
            VisibilityChanged?.Invoke(this, isAvailable);
            if (wasBarVisible != isBarVisible)
            {
                BarVisibilityChanged?.Invoke(this, isBarVisible);
            }
        }

        private void OnProviderStatusChanged(object? sender, VoiceDictationStatusEventArgs e)
        {
            string status = e.Message ?? e.PartialText ?? string.Empty;
            UpdateState(e.State, status);
        }

        private void UpdateState(VoiceInputState state, string statusText)
        {
            bool changed;
            lock (_sync)
            {
                changed = _state != state;
                _state = state;
                _statusText = statusText ?? string.Empty;
            }
            if (changed)
            {
                StateChanged?.Invoke(this, state);
            }
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Compact voice reply bar docked beside the active terminal prompt.
    /// Completely collapsed whenever no available <see cref="IVoiceInputProvider"/> is registered
    /// (zero dead or placeholder buttons). Dictated text populates the editable prompt box and is
    /// never auto-submitted until the user clicks Send or presses Enter.
    /// </summary>
    public sealed class TerminalVoiceReplyBar : DockPanel, IDisposable
    {
        private readonly TerminalThemePalette _palette;
        private readonly TerminalVoiceReplyController _controller;
        private readonly KitTextBox _promptBox;
        private readonly TerminalVoiceStatusElement _statusElement;
        private readonly KitCommandBar _commandBar;
        private bool _updatingText;
        private bool _disposed;

        public TerminalVoiceReplyBar(
            TerminalThemePalette palette,
            TerminalSession? session = null,
            IVoiceInputProvider? provider = null)
        {
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _controller = new TerminalVoiceReplyController(session, provider);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            Visibility = _controller.IsBarVisible ? Visibility.Visible : Visibility.Collapsed;

            AutomationProperties.SetName(this, "Terminal voice reply bar");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.voicebar");

            _promptBox = new KitTextBox
            {
                Placeholder = "Dictated reply (review before sending).."
            };
            AutomationProperties.SetName(_promptBox, "Dictated terminal reply");
            AutomationProperties.SetAutomationId(_promptBox, "pqshell.terminal.voice.prompt");

            _statusElement = new TerminalVoiceStatusElement(_palette);

            var commands = new[]
            {
                new KitCommand("term.voice.dictate", "Dictate", async ctx =>
                {
                    _ = ctx;
                    _ = await _controller.StartOrStopDictationAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.State == VoiceInputState.Listening ? "Stop" : "Dictate",
                    CanRun = _ => _controller.IsVoiceButtonVisible,
                    Description = "Dictate text into the reply box without sending automatically."
                },
                new KitCommand("term.voice.send", "Send", ctx =>
                {
                    _ = ctx;
                    _ = _controller.SubmitPrompt();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.next",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.PromptText),
                    Description = "Send the reviewed reply to the active terminal session."
                },
                new KitCommand("term.voice.clear", "Clear", _ =>
                {
                    _controller.ClearPrompt();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.PromptText)
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_commandBar, "Terminal voice reply actions");
            AutomationProperties.SetAutomationId(_commandBar, "pqshell.terminal.voice.actions");

            DockPanel.SetDock(_commandBar, Dock.Right);
            DockPanel.SetDock(_statusElement, Dock.Right);
            Children.Add(_commandBar);
            Children.Add(_statusElement);
            Children.Add(_promptBox);

            ApplyMetricsAndTheme();

            _promptBox.TextChanged += OnPromptBoxTextChanged;
            _promptBox.PreviewKeyDown += OnPromptBoxPreviewKeyDown;
            _controller.VisibilityChanged += OnControllerVisibilityChanged;
            _controller.BarVisibilityChanged += OnControllerBarVisibilityChanged;
            _controller.StateChanged += OnControllerStateChanged;
            _controller.PromptTextChanged += OnControllerPromptTextChanged;
            _controller.DeliveryFeedbackChanged += OnControllerDeliveryFeedbackChanged;
            _palette.Changed += OnPaletteChanged;
        }

        public TerminalVoiceReplyController Controller => _controller;
        public bool IsVoiceButtonVisible => _controller.IsVoiceButtonVisible;

        public void RegisterProvider(IVoiceInputProvider? provider)
        {
            _controller.RegisterProvider(provider);
        }

        public void AttachSession(TerminalSession? session)
        {
            _controller.AttachSession(session);
        }

        public void SetHostBackedMode(bool isHostBacked)
        {
            _controller.SetHostBackedMode(isHostBacked);
            RunOnUiThread(() =>
            {
                _promptBox.Placeholder = isHostBacked
                    ? "Message host session (review before sending).."
                    : "Dictated reply (review before sending)..";
            });
        }

        public void ReportDeliveryFeedback(
            bool ok,
            string? deliveryMode,
            string? reason = null,
            string? error = null)
        {
            _controller.ReportDeliveryFeedback(ok, deliveryMode, reason, error);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _promptBox.TextChanged -= OnPromptBoxTextChanged;
            _promptBox.PreviewKeyDown -= OnPromptBoxPreviewKeyDown;
            _controller.VisibilityChanged -= OnControllerVisibilityChanged;
            _controller.BarVisibilityChanged -= OnControllerBarVisibilityChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _controller.PromptTextChanged -= OnControllerPromptTextChanged;
            _controller.DeliveryFeedbackChanged -= OnControllerDeliveryFeedbackChanged;
            _palette.Changed -= OnPaletteChanged;
            _controller.Dispose();
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w > 1.0 && h > 1.0)
            {
                dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.SearchBarBackground), null, new Rect(0, 0, w, h));
                double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
                double yTop = TerminalMetricsSnapshot.SnapToDevicePixels(0.5, ppd);
                dc.DrawLine(_palette.SearchBarBorderPen, new Point(0, yTop), new Point(w, yTop));
            }
            base.OnRender(dc);
        }

        private void ApplyMetricsAndTheme()
        {
            TerminalMetricsSnapshot m = _palette.Metrics;
            double gap = m.SearchBarGap;
            MinHeight = m.SearchBarHeight;
            _promptBox.Margin = new Thickness(gap, gap * 0.5, gap * 0.5, gap * 0.5);
            _statusElement.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _commandBar.Margin = new Thickness(0, gap * 0.25, gap * 0.5, gap * 0.25);
            InvalidateVisual();
            _statusElement.InvalidateVisual();
        }

        private void OnPromptBoxTextChanged(object sender, TextChangedEventArgs e)
        {
            if (_updatingText)
            {
                return;
            }
            _controller.PromptText = _promptBox.Text ?? string.Empty;
            _commandBar.Refresh();
        }

        private void OnPromptBoxPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Shift) == 0)
            {
                if (_controller.SubmitPrompt())
                {
                    e.Handled = true;
                }
            }
            else if (e.Key == Key.Escape)
            {
                _controller.ClearPrompt();
                e.Handled = true;
            }
        }

        private void OnControllerVisibilityChanged(object? sender, bool isVisible)
        {
            _ = isVisible;
            RunOnUiThread(() =>
            {
                Visibility = _controller.IsBarVisible ? Visibility.Visible : Visibility.Collapsed;
                _commandBar.Refresh();
            });
        }

        private void OnControllerBarVisibilityChanged(object? sender, bool isBarVisible)
        {
            RunOnUiThread(() =>
            {
                Visibility = isBarVisible ? Visibility.Visible : Visibility.Collapsed;
                _commandBar.Refresh();
            });
        }

        private void OnControllerDeliveryFeedbackChanged(object? sender, string feedback)
        {
            RunOnUiThread(() =>
            {
                _statusElement.StatusText = feedback;
                _commandBar.Refresh();
            });
        }

        private void OnControllerStateChanged(object? sender, VoiceInputState state)
        {
            _ = state;
            RunOnUiThread(() =>
            {
                _statusElement.StatusText = _controller.StatusText;
                _commandBar.Refresh();
            });
        }

        private void OnControllerPromptTextChanged(object? sender, string text)
        {
            RunOnUiThread(() =>
            {
                if (!string.Equals(_promptBox.Text, text, StringComparison.Ordinal))
                {
                    _updatingText = true;
                    try
                    {
                        _promptBox.Text = text;
                        _promptBox.CaretIndex = text.Length;
                    }
                    finally
                    {
                        _updatingText = false;
                    }
                }
                _commandBar.Refresh();
            });
        }

        private void OnPaletteChanged(object? sender, EventArgs e)
        {
            RunOnUiThread(ApplyMetricsAndTheme);
        }

        private void RunOnUiThread(Action action)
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

    internal sealed class TerminalVoiceStatusElement : FrameworkElement
    {
        private readonly TerminalThemePalette _palette;
        private string _statusText = string.Empty;

        public TerminalVoiceStatusElement(TerminalThemePalette palette)
        {
            _palette = palette;
            MinWidth = 64.0;
            VerticalAlignment = VerticalAlignment.Center;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Voice reply status");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.voice.status");
        }

        public string StatusText
        {
            get => _statusText;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_statusText, next, StringComparison.Ordinal))
                {
                    _statusText = next;
                    AutomationProperties.SetName(this, string.IsNullOrEmpty(_statusText) ? "Voice reply status" : _statusText);
                    InvalidateVisual();
                }
            }
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            TerminalMetricsSnapshot m = _palette.Metrics;
            return new Size(Math.Max(64.0, m.FontSize * 6.0), Math.Max(18.0, m.LineHeight));
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (string.IsNullOrEmpty(_statusText))
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            TerminalMetricsSnapshot m = _palette.Metrics;
            var tf = new Typeface(new FontFamily("Segoe UI Variable Text, Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Brush brush = _palette.GetChromeBrush(TerminalChromeToken.MutedForeground);
            var ft = new FormattedText(
                _statusText,
                CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                tf,
                Math.Max(10.0, m.FontSize - 1.0),
                brush,
                ppd);

            double x = Math.Max(0.0, ActualWidth - ft.Width - 4.0);
            double y = Math.Max(0.0, (ActualHeight - ft.Height) * 0.5);
            dc.DrawText(ft, new Point(TerminalMetricsSnapshot.SnapToDevicePixels(x, ppd), TerminalMetricsSnapshot.SnapToDevicePixels(y, ppd)));
        }
    }
#endif
}
