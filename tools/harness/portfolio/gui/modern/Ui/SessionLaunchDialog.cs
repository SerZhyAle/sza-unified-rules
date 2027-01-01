#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Sessions;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Launch window of a manual session: agent, preset, own instructions, the filled prompt, the robot hold and the
    /// preflight findings. All decisions live in <see cref="SessionLaunchModel"/>; this class only draws them.
    /// </summary>
    public sealed class SessionLaunchDialog
    {
        public const string StartCaption = "Start session";
        public const string StartingCaption = "Starting..";

        private readonly SessionLaunchModel _model;
        private readonly Func<SessionLaunchRequest, CancellationToken, Task<SessionPreflightReport>> _preflight;
        private readonly Func<SessionLaunchPlan, SessionLaunchOutcome> _start;
        private KitAnswerRow? _footer;
        private KitWindow? _window;
        private string _presetName = string.Empty;
        private bool _presetForProject = true;
        private bool _starting;

        public SessionLaunchDialog(
            SessionLaunchModel model,
            Func<SessionLaunchRequest, CancellationToken, Task<SessionPreflightReport>> preflight,
            Func<SessionLaunchPlan, SessionLaunchOutcome> start)
        {
            _model = model ?? throw new ArgumentNullException(nameof(model));
            _preflight = preflight ?? throw new ArgumentNullException(nameof(preflight));
            _start = start ?? throw new ArgumentNullException(nameof(start));
        }

        /// <summary>The started session, or null while nothing was started (the window may be closed by then).</summary>
        public SessionLaunchOutcome? Outcome { get; private set; }

        public WindowSpec CreateWindowSpec()
        {
            string title = "Start session - " + _model.Target.DisplayName;
            return new WindowSpec(
                OperationalDialogIds.SessionLaunch,
                () => title,
                () => NavTree.Single(new PageNode(OperationalDialogIds.SessionLaunch, title, "action.add")
                {
                    Purpose = "Choose the agent and what it is asked to do. Nothing starts before you press Start session.",
                    HelpId = OperationalDialogIds.HelpSessionLaunch,
                    Content = BuildPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 820,
                DefaultHeight = 780,
                MinWidth = 620,
                MinHeight = 560,
                PlacementKey = OperationalDialogIds.SessionLaunch,
                ContextKey = OperationalDialogIds.SessionLaunch,
                HelpSurface = OperationalDialogIds.HelpSessionLaunch,
                Searchable = false,
                FirstPage = OperationalDialogIds.SessionLaunch
            };
        }

        private SettingsPage BuildPage()
        {
            return new SettingsPage
            {
                ShowRowCounts = false,
                Refresh = CheckAsync,
                AfterCommit = rowId => { _ = RefreshPageAsync(); },
                Groups = new[] { BuildSessionGroup(), BuildPromptGroup(), BuildCheckGroup(), BuildConsentGroup(), BuildPresetGroup(), BuildActionsGroup() }
            };
        }

        private SettingGroup BuildSessionGroup()
        {
            return new SettingGroup("launch.session", "Session")
            {
                InitiallyOpen = true,
                Collapsible = false,
                Rows = new SettingBase[]
                {
                    new ChoiceSetting("launch.agent", "Agent")
                    {
                        Style = ChoiceStyle.DropDown,
                        Choices = () => SessionRuntimes.All.Select(r => new ChoiceItem(r.ToString(), SessionRuntimes.DisplayName(r))).ToArray(),
                        Read = () => _model.Runtime.ToString(),
                        Write = value =>
                        {
                            if (Enum.TryParse(value, out SessionRuntimeKind runtime))
                            {
                                _model.SelectRuntime(runtime);
                            }
                        }
                    },
                    new ChoiceSetting("launch.preset", "Preset")
                    {
                        Style = ChoiceStyle.DropDown,
                        Choices = () => _model.Presets.Select(p => new ChoiceItem(p.Id, p.Name)).ToArray(),
                        Read = () => _model.Preset.Id,
                        Write = _model.SelectPreset
                    },
                    new InfoSetting("launch.preset.about", "What it does")
                    {
                        Value = () => _model.Preset.Description,
                        VisibleWhen = () => _model.Preset.Description.Length > 0
                    },
                    new TextSetting("launch.model", "Model (optional)")
                    {
                        Placeholder = "Leave blank for the agent's own default",
                        Monospace = true,
                        LtrValue = true,
                        MaxLength = 200,
                        VisibleWhen = () => _model.Runtime != SessionRuntimeKind.RobotPass,
                        Read = () => _model.Model,
                        Write = value => _model.Model = value
                    },
                    new ChoiceSetting("launch.effort", "Effort (optional)")
                    {
                        Style = ChoiceStyle.DropDown,
                        Choices = () => SessionLaunchModel.Efforts.Select(e => new ChoiceItem(e, e.Length == 0 ? "(Default)" : e)).ToArray(),
                        VisibleWhen = () => _model.Runtime != SessionRuntimeKind.RobotPass && _model.Runtime != SessionRuntimeKind.Gemini,
                        Read = () => SessionLaunchModel.Efforts.Contains(_model.Effort) ? _model.Effort : string.Empty,
                        Write = value => _model.Effort = value
                    },
                    new BoolSetting("launch.hold", "Hold robots on this project while this session runs")
                    {
                        Description = "A robot finishes the ticket it has and takes no new one here until the session ends.",
                        EnabledWhen = () => _model.Runtime != SessionRuntimeKind.RobotPass,
                        DisabledReason = () => "A robot pass is itself a robot; the hold does not apply.",
                        Read = () => _model.HoldRobots && _model.Runtime != SessionRuntimeKind.RobotPass,
                        Write = value => _model.HoldRobots = value
                    }
                }
            };
        }

        private SettingGroup BuildPromptGroup()
        {
            return new SettingGroup("launch.prompt", "Prompt")
            {
                InitiallyOpen = true,
                Collapsible = false,
                Rows = new SettingBase[]
                {
                    new TextSetting("launch.instructions", "Your instructions")
                    {
                        Lines = 4,
                        MaxLength = SessionCommandBuilder.MaxCustomPromptLength,
                        Placeholder = "Add extra instructions for this session (optional).",
                        VisibleWhen = () => _model.Runtime != SessionRuntimeKind.RobotPass,
                        Read = () => _model.CustomPrompt,
                        Write = value => _model.CustomPrompt = value
                    },
                    new InfoSetting("launch.prompt.text", "Prompt sent to the agent")
                    {
                        Value = _model.PromptText
                    },
                    new InfoSetting("launch.command", "Command")
                    {
                        Value = () => _model.CommandText(out _),
                        Tone = () =>
                        {
                            _ = _model.CommandText(out bool valid);
                            return valid ? Tone.Neutral : Tone.Danger;
                        },
                        Monospace = true,
                        LtrValue = true
                    }
                }
            };
        }

        private SettingGroup BuildCheckGroup()
        {
            return new SettingGroup("launch.check", "Check before the start")
            {
                InitiallyOpen = true,
                Collapsible = false,
                Rows = new SettingBase[]
                {
                    new InfoSetting("launch.check.summary", "Result")
                    {
                        Value = () => _model.Report?.Summary() ?? SessionLaunchModel.CheckingText,
                        Tone = () => _model.Report == null ? Tone.Neutral
                            : _model.Report.HasBlocking || (_model.Report.HasConflict && !_model.Report.AllowsParallel) ? Tone.Danger
                            : _model.Report.Findings.Any(f => f.Severity == SessionFindingSeverity.Warning) ? Tone.Warning
                            : Tone.Ok
                    }
                },
                DynamicRows = BuildFindingRows,
                Commands = new[]
                {
                    new KitCommand("launch.recheck", "Check again", ctx => ctx.Session.RefreshAsync())
                    {
                        Glyph = "action.refresh",
                        CanRun = _ => !_starting
                    },
                    new KitCommand("launch.switch", "Switch provider", ctx =>
                    {
                        if (_model.Report?.SuggestedRuntime is SessionRuntimeKind other)
                        {
                            _model.SelectRuntime(other);
                        }
                        return ctx.Session.RefreshAsync();
                    })
                    {
                        LiveCaption = () => _model.Report?.SuggestedRuntime is SessionRuntimeKind other
                            ? "Switch to " + SessionRuntimes.DisplayName(other)
                            : "Switch provider",
                        Visible = () => _model.Report?.SuggestedRuntime != null,
                        CanRun = _ => !_starting
                    }
                }
            };
        }

        private SettingBase[] BuildFindingRows()
        {
            IReadOnlyList<SessionFinding> findings = _model.Report?.Findings ?? Array.Empty<SessionFinding>();
            return findings.Select((finding, index) => (SettingBase)new InfoSetting(FindingRowId(finding, index), finding.Title)
            {
                Value = () => finding.Detail,
                Tone = () => finding.Severity == SessionFindingSeverity.Blocking ? Tone.Danger
                    : finding.Severity == SessionFindingSeverity.Warning ? Tone.Warning
                    : Tone.Neutral
            }).ToArray();
        }

        // A row keeps its first text for as long as its id lives, so another finding must be another id.
        private static string FindingRowId(SessionFinding finding, int index)
        {
            uint hash = 2166136261;
            foreach (char c in finding.Title + "\n" + finding.Detail)
            {
                hash = unchecked((hash ^ c) * 16777619);
            }
            return "launch.finding." + index + "." + hash.ToString("x8");
        }

        private SettingGroup BuildConsentGroup()
        {
            return new SettingGroup("launch.consent", "Your consent")
            {
                InitiallyOpen = true,
                Collapsible = false,
                VisibleWhen = () => NeedsParallelConsent() || _model.Report?.NeedsConfirmation == true,
                Rows = new SettingBase[]
                {
                    new BoolSetting("launch.parallel", "Proceed in parallel")
                    {
                        Description = "Start although other work is active in this project.",
                        VisibleWhen = NeedsParallelConsent,
                        Read = () => _model.ParallelAccepted,
                        Write = value => _model.ParallelAccepted = value
                    },
                    new BoolSetting("launch.confirm", "I understand this may start a one-way or continuous action and confirm launching it.")
                    {
                        VisibleWhen = () => _model.Report?.NeedsConfirmation == true,
                        Read = () => _model.Confirmed,
                        Write = value => _model.Confirmed = value
                    }
                }
            };
        }

        private bool NeedsParallelConsent()
        {
            return _model.Report != null && _model.Report.HasConflict && _model.Report.AllowsParallel;
        }

        private SettingGroup BuildPresetGroup()
        {
            return new SettingGroup("launch.save", "Save as preset")
            {
                InitiallyOpen = false,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new TextSetting("launch.save.name", "Preset name")
                    {
                        MaxLength = 80,
                        Placeholder = "Keeps the agent, the preset text and your instructions",
                        Read = () => _presetName,
                        Write = value => _presetName = value ?? string.Empty
                    },
                    new BoolSetting("launch.save.project", $"This project only ({_model.Target.RepoKey})")
                    {
                        Read = () => _presetForProject,
                        Write = value => _presetForProject = value
                    }
                },
                Commands = new[]
                {
                    new KitCommand("launch.save.run", "Save preset", ctx => EditPresetsAsync(ctx.Session, () =>
                    {
                        SessionPreset saved = _model.SavePreset(_presetName, _presetForProject);
                        _presetName = string.Empty;
                        return $"Saved preset '{saved.Name}'.";
                    }))
                    {
                        Glyph = "action.add",
                        CanRun = _ => !_starting
                    },
                    new KitCommand("launch.save.delete", "Delete this preset", ctx => EditPresetsAsync(ctx.Session, () =>
                    {
                        string name = _model.Preset.Name;
                        _model.DeletePreset();
                        return $"Deleted preset '{name}'.";
                    }))
                    {
                        Glyph = "action.clear",
                        CanRun = _ => !_starting && !_model.Preset.IsBuiltIn,
                        DisabledReason = _ => _model.Preset.IsBuiltIn ? "A built-in preset cannot be deleted." : string.Empty
                    }
                }
            };
        }

        private async Task EditPresetsAsync(IPageSession session, Func<string> edit)
        {
            FlushActiveTextInput();
            try
            {
                session.Notify(edit(), Tone.Ok);
            }
            catch (Exception ex)
            {
                session.Notify(ex.Message, Tone.Danger);
            }
            await session.RefreshAsync().ConfigureAwait(true);
        }

        private SettingGroup BuildActionsGroup()
        {
            return new SettingGroup("launch.actions", "Actions")
            {
                ShowHeader = false,
                Collapsible = false,
                InitiallyOpen = true,
                Rows = new SettingBase[]
                {
                    new CustomSetting("launch.footer", string.Empty)
                    {
                        Arrangement = CustomRowArrangement.Wide,
                        Create = CreateFooter
                    }
                }
            };
        }

        private FrameworkElement CreateFooter()
        {
            var commands = new[]
            {
                new KitCommand("launch.start", StartCaption, _ => StartAsync())
                {
                    Glyph = "action.add",
                    Rank = CommandRank.Primary,
                    Shortcut = "Ctrl+Enter",
                    Hint = "Start the session (Ctrl+Enter)",
                    Description = "Start the chosen agent in the Session Deck.",
                    LiveCaption = () => _starting ? StartingCaption : StartCaption,
                    CanRun = _ => !_starting && _model.StartBlockedReason().Length == 0,
                    DisabledReason = _ => _starting ? StartingCaption : _model.StartBlockedReason()
                },
                new KitCommand("launch.cancel", "Cancel", _ =>
                {
                    _window?.Session.CloseWindow(false);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Shortcut = "Esc",
                    Hint = "Close without starting (Esc)",
                    Description = "Close this window without starting a session.",
                    CanRun = _ => !_starting
                }
            };

            KitBarSurface? surface = null;
            _footer = new KitAnswerRow(
                commands,
                () => new CommandContext(
                    Array.Empty<string>(),
                    Array.Empty<object>(),
                    (_window?.Session ?? (surface != null ? (Window.GetWindow(surface) as KitWindow)?.Session : null))!));
            AutomationProperties.SetName(_footer, "Session start actions");
            AutomationProperties.SetAutomationId(_footer, "pq.session-launch.footer.actions");
            surface = new KitBarSurface(hairlineAtTop: true) { Child = _footer };
            surface.Loaded += (_, _) =>
            {
                Attach(Window.GetWindow(surface) as KitWindow);
                _footer?.Refresh();
            };
            surface.Unloaded += (_, _) => Attach(null);
            return surface;
        }

        private void Attach(KitWindow? window)
        {
            if (ReferenceEquals(_window, window))
            {
                return;
            }
            if (_window != null)
            {
                _window.PreviewKeyDown -= OnPreviewKeyDown;
            }
            _window = window;
            if (_window != null)
            {
                _window.PreviewKeyDown += OnPreviewKeyDown;
            }
        }

        private void OnPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (!e.Handled && e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.Control)
            {
                e.Handled = true;
                _ = StartAsync();
            }
        }

        /// <summary>Makes the preflight for the choices on screen; repeats it when they changed meanwhile.</summary>
        private async Task CheckAsync(CancellationToken ct)
        {
            int revision;
            do
            {
                revision = _model.Revision;
                SessionPreflightReport report = await _preflight(_model.CreateRequest(), ct).ConfigureAwait(true);
                ct.ThrowIfCancellationRequested();
                _model.AcceptReport(revision, report);
            }
            while (revision != _model.Revision);
            _footer?.Refresh();
        }

        private async Task RefreshPageAsync()
        {
            _footer?.Refresh();
            if (_window == null || _starting)
            {
                return;
            }
            try
            {
                await _window.Session.RefreshAsync().ConfigureAwait(true);
            }
            catch (OperationCanceledException)
            {
                // The window closed while the check was running.
            }
            catch (Exception ex)
            {
                PqTraceLogListener.LogException("session-launch.refresh", ex);
            }
            _footer?.Refresh();
        }

        private async Task StartAsync()
        {
            KitWindow? window = _window;
            if (_starting || window == null)
            {
                return;
            }

            FlushActiveTextInput();
            _starting = true;
            _footer?.Refresh();
            try
            {
                // The window may have been open for a while: what it says is checked once more at the start itself.
                await CheckAsync(window.Session.Cancel).ConfigureAwait(true);
                string reason = _model.StartBlockedReason();
                if (reason.Length > 0)
                {
                    window.Session.Notify(reason, Tone.Warning);
                    return;
                }

                SessionLaunchOutcome outcome = _start(_model.CreatePlan());
                if (!outcome.Launched)
                {
                    window.Session.Notify(outcome.Message, Tone.Danger);
                    return;
                }
                Outcome = outcome;
                window.Session.CloseWindow(true);
            }
            catch (OperationCanceledException)
            {
                // The window closed; nothing was started.
            }
            catch (Exception ex)
            {
                PqTraceLogListener.LogException("session-launch.start", ex);
                window.Session.Notify(ex.Message, Tone.Danger);
            }
            finally
            {
                _starting = false;
                if (Outcome == null)
                {
                    await RefreshPageAsync().ConfigureAwait(true);
                }
            }
        }

        // A text row commits when it loses the focus; a command run from the keyboard must not miss the last words.
        private void FlushActiveTextInput()
        {
            if (_window != null
                && Keyboard.FocusedElement is TextBox box
                && ReferenceEquals(Window.GetWindow(box), _window))
            {
                BindingOperations.GetBindingExpression(box, TextBox.TextProperty)?.UpdateSource();
                Keyboard.ClearFocus();
            }
        }
    }
}
