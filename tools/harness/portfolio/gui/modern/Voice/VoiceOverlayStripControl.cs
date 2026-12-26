#nullable enable
using System;
using System.Diagnostics;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;
#if !PQSHELL_VOICE_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Voice
{
    /// <summary>
    /// Pure-.NET controller for the compact desktop voice recording overlay strip:
    /// live audio level bar, pause-excluded mm:ss timer, Auto/Russian/Ukrainian/English selector,
    /// Pause/Resume, Cancel, Finish, and plain-language mic-settings fallback.
    /// </summary>
    public sealed class VoiceOverlayStripController : IDisposable
    {
        private readonly DesktopVoiceInputProvider _provider;
        private readonly Action<string>? _uriLauncher;
        private readonly object _sync = new object();
        private ModernVoiceCaptureState _state;
        private ModernVoiceLanguageMode _languageMode;
        private double _audioLevel;
        private double _peakLevel;
        private TimeSpan _elapsed;
        private string _statusMessage = "Ready to record.";
        private ModernVoiceMicDiagnostic? _micDiagnostic;
        private bool _disposed;

        public VoiceOverlayStripController(
            DesktopVoiceInputProvider provider,
            Action<string>? uriLauncher = null)
        {
            _provider = provider ?? throw new ArgumentNullException(nameof(provider));
            _uriLauncher = uriLauncher;
            _state = _provider.CurrentCaptureState;
            _languageMode = _provider.CurrentLanguageMode;
            _micDiagnostic = _provider.LastMicDiagnostic;

            _provider.CaptureStateChanged += OnProviderCaptureStateChanged;
            _provider.AudioLevelChanged += OnProviderAudioLevelChanged;
        }

        public DesktopVoiceInputProvider Provider => _provider;

        public ModernVoiceCaptureState State
        {
            get { lock (_sync) { return _state; } }
        }

        public ModernVoiceLanguageMode LanguageMode
        {
            get { lock (_sync) { return _languageMode; } }
        }

        public string LanguageDisplayName => ModernVoiceMetadata.GetLanguageDisplayName(LanguageMode);

        public double AudioLevel
        {
            get { lock (_sync) { return _audioLevel; } }
        }

        public double PeakLevel
        {
            get { lock (_sync) { return _peakLevel; } }
        }

        public TimeSpan Elapsed
        {
            get { lock (_sync) { return _elapsed; } }
        }

        public string ElapsedText
        {
            get
            {
                TimeSpan e = Elapsed;
                if (e < TimeSpan.Zero) e = TimeSpan.Zero;
                return string.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}", (int)e.TotalMinutes, e.Seconds);
            }
        }

        public string StateCueText
        {
            get
            {
                ModernVoiceCaptureState s = State;
                ModernVoiceMicDiagnostic? diag = MicDiagnostic;
                if (s == ModernVoiceCaptureState.Error && diag != null && !diag.IsReady)
                {
                    return diag.Health switch
                    {
                        ModernVoiceMicHealth.PermissionDenied => "MIC BLOCKED",
                        ModernVoiceMicHealth.NoMicrophone => "NO MIC",
                        ModernVoiceMicHealth.DeviceBusy => "MIC BUSY",
                        _ => "MIC ERROR"
                    };
                }
                return s switch
                {
                    ModernVoiceCaptureState.Recording => "REC",
                    ModernVoiceCaptureState.Paused => "PAUSED",
                    ModernVoiceCaptureState.Transcribing => "TRANSCRIBING..",
                    ModernVoiceCaptureState.Completed => "DONE",
                    ModernVoiceCaptureState.Cancelled => "CANCELLED",
                    ModernVoiceCaptureState.Error => "ERROR",
                    _ => "READY"
                };
            }
        }

        public string StatusMessage
        {
            get { lock (_sync) { return _statusMessage; } }
        }

        public ModernVoiceMicDiagnostic? MicDiagnostic
        {
            get { lock (_sync) { return _micDiagnostic?.Clone(); } }
        }

        public bool ShowMicFallback
        {
            get
            {
                lock (_sync)
                {
                    return _micDiagnostic != null && !_micDiagnostic.IsReady;
                }
            }
        }

        public string PrivacySettingsUri
        {
            get
            {
                lock (_sync)
                {
                    return string.IsNullOrWhiteSpace(_micDiagnostic?.PrivacySettingsUri)
                        ? ModernVoiceMicDiagnostic.WindowsMicrophonePrivacyUri
                        : _micDiagnostic!.PrivacySettingsUri;
                }
            }
        }

        public bool CanPauseOrResume
        {
            get
            {
                ModernVoiceCaptureState s = State;
                return s == ModernVoiceCaptureState.Recording || s == ModernVoiceCaptureState.Paused;
            }
        }

        public bool CanCancel
        {
            get
            {
                ModernVoiceCaptureState s = State;
                return s == ModernVoiceCaptureState.Recording
                    || s == ModernVoiceCaptureState.Paused
                    || s == ModernVoiceCaptureState.Transcribing;
            }
        }

        public bool CanFinish
        {
            get
            {
                ModernVoiceCaptureState s = State;
                return s == ModernVoiceCaptureState.Recording || s == ModernVoiceCaptureState.Paused;
            }
        }

        public event EventHandler? Changed;
        public event EventHandler<VoiceDictationResult>? Completed;
        public event EventHandler? Cancelled;
        public event EventHandler<string>? MicSettingsRequested;

        public void SelectLanguage(ModernVoiceLanguageMode mode)
        {
            lock (_sync)
            {
                _languageMode = mode;
            }
            _provider.SetLanguageMode(mode);
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public ModernVoiceLanguageMode CycleLanguage()
        {
            ModernVoiceLanguageMode next = LanguageMode switch
            {
                ModernVoiceLanguageMode.Auto => ModernVoiceLanguageMode.Russian,
                ModernVoiceLanguageMode.Russian => ModernVoiceLanguageMode.Ukrainian,
                ModernVoiceLanguageMode.Ukrainian => ModernVoiceLanguageMode.English,
                _ => ModernVoiceLanguageMode.Auto
            };
            SelectLanguage(next);
            return next;
        }

        public bool StartCapture()
        {
            bool started = _provider.StartCapture(LanguageMode);
            ApplyMicDiagnostic(_provider.LastMicDiagnostic);
            if (!started)
            {
                ModernVoiceMicDiagnostic? diag = MicDiagnostic;
                lock (_sync)
                {
                    _state = ModernVoiceCaptureState.Error;
                    _statusMessage = diag?.GuidanceMessage ?? "Microphone is unavailable.";
                }
                Changed?.Invoke(this, EventArgs.Empty);
            }
            return started;
        }

        public void TogglePauseResume()
        {
            ModernVoiceCaptureState s = State;
            if (s == ModernVoiceCaptureState.Recording)
            {
                _provider.PauseCapture();
                lock (_sync)
                {
                    _state = ModernVoiceCaptureState.Paused;
                    _audioLevel = 0.0;
                    _statusMessage = "Paused.";
                }
                Changed?.Invoke(this, EventArgs.Empty);
            }
            else if (s == ModernVoiceCaptureState.Paused)
            {
                _provider.ResumeCapture();
                lock (_sync)
                {
                    _state = ModernVoiceCaptureState.Recording;
                    _statusMessage = "Listening..";
                }
                Changed?.Invoke(this, EventArgs.Empty);
            }
        }

        public void Cancel()
        {
            _provider.CancelActiveCapture();
            lock (_sync)
            {
                _state = ModernVoiceCaptureState.Cancelled;
                _audioLevel = 0.0;
                _peakLevel = 0.0;
                _elapsed = TimeSpan.Zero;
                _statusMessage = "Cancelled.";
            }
            Changed?.Invoke(this, EventArgs.Empty);
            Cancelled?.Invoke(this, EventArgs.Empty);
        }

        public async Task<VoiceDictationResult> FinishAsync(CancellationToken cancellationToken = default)
        {
            VoiceDictationResult result = await _provider.FinishActiveCaptureAsync(cancellationToken).ConfigureAwait(false);
            lock (_sync)
            {
                _audioLevel = 0.0;
                if (result.Cancelled)
                {
                    _state = ModernVoiceCaptureState.Cancelled;
                    _statusMessage = "Cancelled.";
                }
                else if (result.Succeeded)
                {
                    _state = ModernVoiceCaptureState.Completed;
                    _statusMessage = "Transcript ready.";
                }
                else
                {
                    _state = ModernVoiceCaptureState.Error;
                    _statusMessage = result.ErrorMessage ?? "Transcription failed; original audio is preserved.";
                }
            }
            Changed?.Invoke(this, EventArgs.Empty);
            if (result.Cancelled)
            {
                Cancelled?.Invoke(this, EventArgs.Empty);
            }
            else
            {
                Completed?.Invoke(this, result);
            }
            return result;
        }

        public void ApplyMicDiagnostic(ModernVoiceMicDiagnostic? diagnostic)
        {
            lock (_sync)
            {
                _micDiagnostic = diagnostic?.Clone();
                if (diagnostic != null && !diagnostic.IsReady)
                {
                    _statusMessage = diagnostic.GuidanceMessage;
                }
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void OpenMicPrivacySettings()
        {
            string uri = PrivacySettingsUri;
            MicSettingsRequested?.Invoke(this, uri);
            if (_uriLauncher != null)
            {
                _uriLauncher(uri);
                return;
            }
            try
            {
                Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true });
            }
            catch
            {
                // Fallback URI launch must never crash the recording strip.
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _provider.CaptureStateChanged -= OnProviderCaptureStateChanged;
            _provider.AudioLevelChanged -= OnProviderAudioLevelChanged;
        }

        private void OnProviderCaptureStateChanged(object? sender, ModernVoiceCaptureStateEventArgs e)
        {
            lock (_sync)
            {
                _state = e.CurrentState;
                _elapsed = e.Elapsed;
                if (!string.IsNullOrWhiteSpace(e.Message))
                {
                    _statusMessage = e.Message;
                }
                if (e.CurrentState == ModernVoiceCaptureState.Error)
                {
                    _micDiagnostic = _provider.LastMicDiagnostic;
                }
                if (e.CurrentState != ModernVoiceCaptureState.Recording)
                {
                    _audioLevel = 0.0;
                }
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }

        private void OnProviderAudioLevelChanged(object? sender, ModernVoiceAudioLevelEventArgs e)
        {
            lock (_sync)
            {
                _audioLevel = Math.Clamp(e.RmsLevel, 0.0, 1.0);
                _peakLevel = Math.Clamp(e.PeakLevel, 0.0, 1.0);
                _elapsed = e.Elapsed;
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_VOICE_CORE_ONLY
    /// <summary>
    /// Compact <c>Sza.UiKit</c> recording overlay strip with live audio level bar, elapsed timer,
    /// Auto/Russian/Ukrainian/English selector, Pause/Resume, Cancel, Finish, and plain-language
    /// microphone privacy settings fallback. Zero raw colors or hex literals (W2/W3/W8 compliant).
    /// </summary>
    public sealed class VoiceOverlayStripControl : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly VoiceOverlayStripController _controller;
        private readonly bool _ownsController;
        private readonly VoiceOverlayMeterElement _meterElement;
        private readonly KitCommandBar _commandBar;
        private bool _disposed;

        public VoiceOverlayStripControl(
            PqKitHost host,
            DesktopVoiceInputProvider provider,
            VoiceOverlayStripController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (provider == null) throw new ArgumentNullException(nameof(provider));

            _resolver = new RichSurfacePaletteResolver(_host);
            if (controller != null)
            {
                _controller = controller;
                _ownsController = false;
            }
            else
            {
                _controller = new VoiceOverlayStripController(provider);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;

            AutomationProperties.SetName(this, "Voice recording strip");
            AutomationProperties.SetAutomationId(this, "pqshell.voice.overlay-strip");

            _meterElement = new VoiceOverlayMeterElement(_host, _resolver, _controller);

            var commands = new[]
            {
                new KitCommand("voice.strip.language", "Language", ctx => Task.CompletedTask)
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.LanguageDisplayName,
                    Submenu = BuildLanguageSubmenu,
                    Description = "Select speech recognition language (Auto, Russian, Ukrainian, English)."
                },
                new KitCommand("voice.strip.pause-resume", "Pause", ctx =>
                {
                    _controller.TogglePauseResume();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.pause",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.State == ModernVoiceCaptureState.Paused ? "Resume" : "Pause",
                    CanRun = _ => _controller.CanPauseOrResume,
                    Description = "Pause or resume the active recording."
                },
                new KitCommand("voice.strip.cancel", "Cancel", ctx =>
                {
                    _controller.Cancel();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanCancel,
                    Description = "Cancel and discard the current recording."
                },
                new KitCommand("voice.strip.finish", "Finish", async ctx =>
                {
                    _ = await _controller.FinishAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "status.ok",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => _controller.CanFinish,
                    Description = "Stop recording and transcribe locally while preserving the audio clip."
                },
                new KitCommand("voice.strip.mic-settings", "Mic settings..", ctx =>
                {
                    _controller.OpenMicPrivacySettings();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "app.settings",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.ShowMicFallback,
                    Description = "Open Windows microphone privacy settings (typing and attachments keep working)."
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_commandBar, "Voice recording actions");
            AutomationProperties.SetAutomationId(_commandBar, "pqshell.voice.overlay-strip.actions");

            DockPanel.SetDock(_commandBar, Dock.Right);
            Children.Add(_commandBar);
            Children.Add(_meterElement);

            ApplyMetrics();

            _controller.Changed += OnControllerChanged;
            _resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
        }

        public VoiceOverlayStripController Controller => _controller;

        private KitCommand[] BuildLanguageSubmenu()
        {
            return new[]
            {
                BuildLanguageChoice("voice.lang.auto", "Auto", ModernVoiceLanguageMode.Auto),
                BuildLanguageChoice("voice.lang.ru", "Russian", ModernVoiceLanguageMode.Russian),
                BuildLanguageChoice("voice.lang.uk", "Ukrainian", ModernVoiceLanguageMode.Ukrainian),
                BuildLanguageChoice("voice.lang.en", "English", ModernVoiceLanguageMode.English)
            };
        }

        private KitCommand BuildLanguageChoice(string id, string label, ModernVoiceLanguageMode mode)
        {
            return new KitCommand(id, label, ctx =>
            {
                _controller.SelectLanguage(mode);
                return Task.CompletedTask;
            })
            {
                Checked = () => _controller.LanguageMode == mode
            };
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w > 1.0 && h > 1.0)
            {
                Brush? bg = _resolver.ResolveBrush(this, "SurfaceRaised");
                if (bg != null)
                {
                    dc.DrawRectangle(bg, null, new Rect(0, 0, w, h));
                }
                Pen? borderPen = _resolver.CreatePen(this, "Border", 1.0);
                if (borderPen != null)
                {
                    dc.DrawLine(borderPen, new Point(0, 0.5), new Point(w, 0.5));
                    dc.DrawLine(borderPen, new Point(0, h - 0.5), new Point(w, h - 0.5));
                }
            }
            base.OnRender(dc);
        }

        private void ApplyMetrics()
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            MinHeight = Math.Max(36.0, m.ControlHeight + m.Gap * 2.0);
            _meterElement.Margin = new Thickness(m.Gap, m.Gap * 0.5, m.Gap * 0.5, m.Gap * 0.5);
            _commandBar.Margin = new Thickness(0, m.Gap * 0.25, m.Gap * 0.5, m.Gap * 0.25);
            InvalidateVisual();
            _meterElement.InvalidateVisual();
        }

        private void OnControllerChanged(object? sender, EventArgs e)
        {
            RunOnUiThread(() =>
            {
                _meterElement.InvalidateVisual();
                _commandBar.Refresh();
            });
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUiThread(ApplyMetrics);
        }

        private void RunOnUiThread(Action action)
        {
            if (_disposed) return;
            if (Dispatcher.CheckAccess()) action();
            else _ = Dispatcher.BeginInvoke(action);
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _controller.Changed -= OnControllerChanged;
            _resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }
    }

    internal sealed class VoiceOverlayMeterElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly VoiceOverlayStripController _controller;

        public VoiceOverlayMeterElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            VoiceOverlayStripController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            MinWidth = 220.0;
            VerticalAlignment = VerticalAlignment.Center;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Voice recording level and timer");
            AutomationProperties.SetAutomationId(this, "pqshell.voice.overlay-strip.meter");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            return new Size(Math.Max(220.0, m.TextSize * 18.0), Math.Max(28.0, m.RowHeight + 6.0));
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w <= 4.0 || h <= 4.0)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var tf = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var tfRegular = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            string cue = _controller.StateCueText;
            string timer = _controller.ElapsedText;
            string status = _controller.StatusMessage;

            Brush? primaryBrush = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? mutedBrush = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accentBrush = _resolver.ResolveBrush(this, _controller.State == ModernVoiceCaptureState.Error ? "Danger" : "Accent");
            Brush? trackBrush = _resolver.ResolveBrush(this, "SurfaceSunken");

            var ftCue = new FormattedText(cue, _host.UiCulture, FlowDirection.LeftToRight, tf, Math.Max(10.0, m.SmallTextSize), accentBrush ?? primaryBrush, ppd);
            var ftTimer = new FormattedText(timer, _host.UiCulture, FlowDirection.LeftToRight, tfRegular, Math.Max(10.0, m.SmallTextSize), primaryBrush, ppd);

            double x = 2.0;
            double topY = 2.0;
            dc.DrawText(ftCue, new Point(x, topY));
            x += ftCue.Width + m.Gap;

            dc.DrawText(ftTimer, new Point(x, topY));
            x += ftTimer.Width + m.Gap;

            double barWidth = Math.Max(48.0, w - x - 4.0);
            double barHeight = 8.0;
            double barY = topY + Math.Max(1.0, (ftCue.Height - barHeight) * 0.5);
            if (trackBrush != null)
            {
                dc.DrawRoundedRectangle(trackBrush, null, new Rect(x, barY, barWidth, barHeight), 2.0, 2.0);
            }
            double levelWidth = barWidth * Math.Clamp(_controller.AudioLevel, 0.0, 1.0);
            if (levelWidth > 1.0 && accentBrush != null)
            {
                dc.DrawRoundedRectangle(accentBrush, null, new Rect(x, barY, levelWidth, barHeight), 2.0, 2.0);
            }
            double peakX = x + barWidth * Math.Clamp(_controller.PeakLevel, 0.0, 1.0);
            if (_controller.PeakLevel > 0.02 && primaryBrush != null)
            {
                dc.DrawRectangle(primaryBrush, null, new Rect(Math.Min(peakX, x + barWidth - 1.5), barY - 1.0, 1.5, barHeight + 2.0));
            }

            if (!string.IsNullOrWhiteSpace(status))
            {
                double line2Y = topY + Math.Max(ftCue.Height, barHeight) + 2.0;
                var ftStatus = new FormattedText(status, _host.UiCulture, FlowDirection.LeftToRight, tfRegular, Math.Max(9.5, m.SmallTextSize - 0.5), mutedBrush ?? primaryBrush, ppd)
                {
                    MaxTextWidth = Math.Max(40.0, w - 4.0),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(ftStatus, new Point(2.0, line2Y));
            }

            AutomationProperties.SetName(this, $"{cue} {timer}. {status}");
        }
    }
#endif
}
