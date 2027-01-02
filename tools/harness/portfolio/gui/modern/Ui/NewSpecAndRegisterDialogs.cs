#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Terminal;
using PQShell.Modern.Voice;
using Sza.UiKit.Controls;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modern <c>Sza.UiKit</c> New Specification capture dialog supporting <c>KitDialogs</c>
    /// <see cref="EditorDialog"/> and modeless <see cref="WindowSpec"/> hosting. Preserves 0-100 /
    /// Auto complexity mapping, ticket type prefix/pin coupling, file attachments, clipboard paste,
    /// and exit-code-3 <c>-AllowClosedDuplicate</c> retry.
    /// </summary>
    public sealed class NewSpecDialog : IDisposable
    {
        private readonly IPortfolioDataService _dataService;
        private readonly NewSpecController _controller;
        private readonly IVoiceInputProvider _voiceProvider;
        private readonly bool _ownsVoiceProvider;
        private readonly string _defaultProjectKey;
        private readonly DraftSpecRequest? _prefill;
        private bool _pinTickedByType;
        private bool _offerAllowClosedDup;
        private bool _allowClosedDupChecked;
        private string _lastErrorFullText = string.Empty;
        private string? _lastSaveError;
        private string? _lastSuccessMessage;
        private bool _disposed;

        public NewSpecDialog(
            IPortfolioDataService dataService,
            string defaultProjectKey = "",
            IVoiceInputProvider? voiceInputProvider = null,
            DraftSpecRequest? prefill = null)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _prefill = prefill;
            string resolvedDefault = !string.IsNullOrWhiteSpace(defaultProjectKey)
                ? defaultProjectKey
                : (prefill?.ProjectKey ?? string.Empty);
            _defaultProjectKey = resolvedDefault.Trim();
            _controller = new NewSpecController();
            if (prefill?.Attachments != null)
            {
                foreach (string path in prefill.Attachments)
                {
                    if (!string.IsNullOrWhiteSpace(path))
                    {
                        _controller.TryAddAttachment(path, isPasted: false, out _);
                    }
                }
            }
            if (voiceInputProvider != null)
            {
                _voiceProvider = voiceInputProvider;
                _ownsVoiceProvider = false;
            }
            else
            {
                _voiceProvider = new DesktopVoiceInputProvider();
                _ownsVoiceProvider = true;
            }
        }

        public event EventHandler<string>? SpecDrafted;

        public EditorDialog CreateEditorDialog(IReadOnlyList<string> projectKeys)
        {
            string selectedProject = ResolveDefaultProject(projectKeys);
            (string selectedComplexity, int exactGrade, string selectedType, string slug, bool pin, string description) =
                ResolveInitialDraftValues();

            var groups = BuildGroups(
                projectKeys,
                () => selectedProject, v => selectedProject = v,
                () => selectedComplexity, v => selectedComplexity = v,
                () => exactGrade, v => exactGrade = v,
                () => selectedType, v =>
                {
                    selectedType = v;
                    if (Enum.TryParse(v, out NewSpecTicketType parsedType))
                    {
                        (slug, pin) = NewSpecController.ApplyTicketTypeChange(parsedType, slug, pin, ref _pinTickedByType);
                    }
                },
                () => slug, v => slug = v,
                () => pin, v => pin = v,
                () => description, v => description = v);

            var commands = new[]
            {
                new EditorCommand("newspec.dictate", "Dictate", async session =>
                {
                    string currentProject = session.Values.Get<string>("newspec.project") ?? selectedProject;
                    string currentDesc = session.Values.Get<string>("newspec.description") ?? description;
                    string? updated = await DictateIntoDescriptionAsync(
                        currentProject,
                        currentDesc,
                        session.Cancel,
                        (msg, tone) => session.Notify(msg, tone)).ConfigureAwait(true);
                    if (updated != null)
                    {
                        description = updated;
                        session.Values.SetValue("newspec.description", updated);
                    }
                    session.Refresh();
                })
                {
                    Glyph = "action.mic",
                    DisabledReason = _ => _voiceProvider.IsAvailable ? string.Empty : "Voice input is unavailable."
                },
                new EditorCommand("newspec.add-file", "Add file..", session =>
                {
                    AddFilesViaOpenDialog();
                    session.Refresh();
                    return Task.CompletedTask;
                }) { Glyph = "action.attach" },
                new EditorCommand("newspec.paste", "Paste image (Ctrl+V)", session =>
                {
                    PasteFromClipboard(session);
                    session.Refresh();
                    return Task.CompletedTask;
                }) { Glyph = "action.paste" },
                new EditorCommand("newspec.clear-attachments", "Clear files", session =>
                {
                    _controller.ClearAttachments();
                    session.Notify("Cleared attachments.", Tone.Neutral);
                    session.Refresh();
                    return Task.CompletedTask;
                }) { Glyph = "action.clear" },
                new EditorCommand("newspec.error-details", "View error details..", async session =>
                {
                    if (!string.IsNullOrEmpty(_lastErrorFullText))
                    {
                        await KitDialogs.ShowAsync(
                            Application.Current?.MainWindow,
                            CreateErrorDetailsDialog(_lastErrorFullText));
                    }
                    session.Refresh();
                })
                {
                    Glyph = "status.error",
                    DisabledReason = _ => string.IsNullOrEmpty(_lastErrorFullText) ? "No error details available." : string.Empty
                }
            };

            return new EditorDialog(
                OperationalDialogIds.NewSpec,
                "New Specification",
                groups,
                (draft, ct) => SaveAsync(
                    draft.Get<string>("newspec.project") ?? selectedProject,
                    draft.Get<string>("newspec.slug") ?? slug,
                    draft.Get<string>("newspec.description") ?? description,
                    draft.Get<string>("newspec.complexity") ?? selectedComplexity,
                    draft.IsChanged("newspec.grade") ? draft.Get<int>("newspec.grade") : exactGrade,
                    draft.IsChanged("newspec.pin") ? draft.Get<bool>("newspec.pin") : pin,
                    draft.IsChanged("newspec.allow-closed-dup") ? draft.Get<bool>("newspec.allow-closed-dup") : _allowClosedDupChecked,
                    ct))
            {
                SaveCaption = NewSpecController.CreateSpecificationCaption,
                Width = DialogWidth.Wide,
                Resizable = true,
                Commands = commands,
                HelpSurface = OperationalDialogIds.HelpNewSpec,
                InitialFocus = string.IsNullOrEmpty(selectedProject) ? "newspec.project" : "newspec.description"
            };
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                OperationalDialogIds.NewSpec,
                () => "New Specification",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.NewSpec,
                    "New Specification",
                    "action.add")
                {
                    Purpose = "Capture a new Draft ticket with optional complexity grade, attachments, and pasted screenshots.",
                    HelpId = OperationalDialogIds.HelpNewSpec,
                    Content = BuildModelessPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 800,
                DefaultHeight = 720,
                MinWidth = 620,
                MinHeight = 560,
                PlacementKey = OperationalDialogIds.NewSpec,
                ContextKey = OperationalDialogIds.NewSpec,
                HelpSurface = OperationalDialogIds.HelpNewSpec,
                Searchable = false,
                FirstPage = OperationalDialogIds.NewSpec
            };
        }

        private SettingsPage BuildModelessPage()
        {
            string selectedProject = _defaultProjectKey;
            (string selectedComplexity, int exactGrade, string selectedType, string slug, bool pin, string description) =
                ResolveInitialDraftValues();
            bool isSubmitting = false;
            KitAnswerRow? footerRow = null;
            KitWindow? attachedWindow = null;
            var projectKeys = new List<string>();
            bool loadingProjects = true;
            bool loadStarted = false;

            async Task LoadProjectsAsync(IPageSession session)
            {
                if (loadStarted) return;
                loadStarted = true;
                try
                {
                    // The file service reads the registry and queue before returning its task.
                    CancellationToken ct = session.Cancel;
                    var repos = await Task.Run(() => _dataService.GetRepositoriesAsync(ct), ct)
                        .ConfigureAwait(true);
                    ct.ThrowIfCancellationRequested();
                    projectKeys.AddRange(repos.Select(r => r.Key).Where(k => !string.IsNullOrWhiteSpace(k))
                        .Distinct(StringComparer.OrdinalIgnoreCase));
                    selectedProject = projectKeys.Count == 0 ? _defaultProjectKey : ResolveDefaultProject(projectKeys);
                }
                catch (OperationCanceledException) when (session.Cancel.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception ex)
                {
                    if (session.Cancel.IsCancellationRequested) return;
                    PqTraceLogListener.LogException("newspec.projects", ex);
                    session.Notify("Could not load projects. Enter the registered project key.", Tone.Warning);
                }
                loadingProjects = false;
                try
                {
                    RefreshFooter();
                    await session.RefreshAsync().ConfigureAwait(true);
                }
                catch (Exception ex)
                {
                    PqTraceLogListener.LogException("newspec.projects-refresh", ex);
                }
            }

            void RefreshFooter()
            {
                try
                {
                    footerRow?.Refresh();
                }
                catch (Exception footerEx)
                {
                    PqTraceLogListener.LogException("newspec.footer-refresh", footerEx);
                }
            }

            async Task SubmitModelessAsync(IPageSession? session)
            {
                if (isSubmitting || loadingProjects || session == null)
                {
                    return;
                }

                FlushActiveTextInput(attachedWindow);
                isSubmitting = true;
                RefreshFooter();
                bool scriptSucceeded = false;
                try
                {
                    DraftResult res = await SaveAsync(
                        selectedProject,
                        slug,
                        description,
                        selectedComplexity,
                        exactGrade,
                        pin,
                        _allowClosedDupChecked,
                        session.Cancel).ConfigureAwait(true);
                    if (ReferenceEquals(res, DraftResult.Applied))
                    {
                        scriptSucceeded = true;
                        string successMsg = _lastSuccessMessage ?? "Specification drafted.";
                        session.Notify(successMsg, Tone.Ok);
                        try
                        {
                            session.CloseWindow(true);
                        }
                        catch (Exception closeEx)
                        {
                            PqTraceLogListener.LogException("newspec.close", closeEx, "CloseWindow failed after spec-draft exit 0");
                        }
                    }
                    else
                    {
                        string msg = _lastSaveError ?? "Could not create specification.";
                        if (!string.IsNullOrEmpty(_lastErrorFullText)
                            && !msg.Contains("View error details..", StringComparison.Ordinal))
                        {
                            msg += " Use 'View error details..' for full output.";
                        }
                        session.Notify(msg, Tone.Danger);
                    }
                }
                catch (OperationCanceledException)
                {
                }
                catch (Exception ex)
                {
                    PqTraceLogListener.LogException("newspec.submit", ex);
                    if (!scriptSucceeded)
                    {
                        (string statusLine, string fullDetails) = NewSpecController.FormatUnexpectedError(
                            ex,
                            PqTraceLogListener.GetCurrentLogRelativePath());
                        _lastErrorFullText = fullDetails;
                        _lastSaveError = statusLine;
                        session.Notify(statusLine, Tone.Danger);
                    }
                }
                finally
                {
                    // Keep a successful draft locked even if closing its window failed.
                    isSubmitting = scriptSucceeded;
                    RefreshFooter();
                    try
                    {
                        if (!scriptSucceeded && !session.Cancel.IsCancellationRequested)
                        {
                            await session.RefreshAsync().ConfigureAwait(true);
                        }
                    }
                    catch (Exception refreshEx)
                    {
                        PqTraceLogListener.LogException("newspec.refresh", refreshEx);
                    }
                }
            }

            void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
            {
                if (e.Handled)
                {
                    return;
                }

                ModifierKeys mods = Keyboard.Modifiers;
                bool isEnter = e.Key == Key.Enter;
                bool isCtrl = (mods & ModifierKeys.Control) == ModifierKeys.Control;
                bool isAlt = (mods & ModifierKeys.Alt) == ModifierKeys.Alt;
                bool isShift = (mods & ModifierKeys.Shift) == ModifierKeys.Shift;
                if (!NewSpecController.IsSubmitShortcut(isEnter, isCtrl, isAlt, isShift))
                {
                    return;
                }

                e.Handled = true;
                _ = SubmitModelessAsync(attachedWindow?.Session);
            }

            FrameworkElement CreateFooterBar()
            {
                var footerCommands = new[]
                {
                    new KitCommand("newspec.confirm", NewSpecController.CreateSpecificationPrimaryCaption, async ctx =>
                    {
                        await SubmitModelessAsync(ctx.Session ?? attachedWindow?.Session).ConfigureAwait(true);
                    })
                    {
                        Glyph = "action.add",
                        Rank = CommandRank.Primary,
                        Shortcut = NewSpecController.SubmitShortcutText,
                        Hint = "Create Draft specification (Ctrl+Enter)",
                        Description = "Create the Draft specification (Ctrl+Enter).",
                        LiveCaption = () => isSubmitting
                            ? NewSpecController.CreatingSpecificationCaption
                            : NewSpecController.CreateSpecificationPrimaryCaption,
                        CanRun = _ => !isSubmitting && !loadingProjects
                    },
                    new KitCommand("newspec.cancel", NewSpecController.CancelCaption, ctx =>
                    {
                        (ctx.Session ?? attachedWindow?.Session)?.CloseWindow(false);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "nav.close",
                        Rank = CommandRank.Normal,
                        Shortcut = NewSpecController.CancelShortcutText,
                        Hint = "Close without creating (Esc)",
                        Description = "Close this window without creating a specification.",
                        CanRun = _ => !isSubmitting
                    }
                };

                KitBarSurface? footerSurface = null;
                footerRow = new KitAnswerRow(
                    footerCommands,
                    () => new CommandContext(
                        Array.Empty<string>(),
                        Array.Empty<object>(),
                        (attachedWindow?.Session ?? (footerSurface != null ? (Window.GetWindow(footerSurface) as KitWindow)?.Session : null))!));
                AutomationProperties.SetName(footerRow, "Specification actions");
                AutomationProperties.SetAutomationId(footerRow, "pq.newspec.footer.actions");

                footerSurface = new KitBarSurface(hairlineAtTop: true) { Child = footerRow };
                footerSurface.Loaded += async (_, _) =>
                {
                    KitWindow? win = Window.GetWindow(footerSurface) as KitWindow;
                    if (!ReferenceEquals(attachedWindow, win))
                    {
                        if (attachedWindow != null)
                        {
                            attachedWindow.PreviewKeyDown -= OnWindowPreviewKeyDown;
                        }
                        attachedWindow = win;
                        if (attachedWindow != null)
                        {
                            attachedWindow.PreviewKeyDown += OnWindowPreviewKeyDown;
                        }
                    }
                    RefreshFooter();
                    if (attachedWindow?.Session is IPageSession session)
                    {
                        await LoadProjectsAsync(session).ConfigureAwait(true);
                    }
                };
                footerSurface.Unloaded += (_, _) =>
                {
                    if (attachedWindow != null)
                    {
                        attachedWindow.PreviewKeyDown -= OnWindowPreviewKeyDown;
                        attachedWindow = null;
                    }
                };
                return footerSurface;
            }

            var addFile = new KitCommand("newspec.add-file", "Add file..", async ctx =>
            {
                AddFilesViaOpenDialog((msg, tone) => ctx.Session.Notify(msg, tone));
                await ctx.Session.RefreshAsync().ConfigureAwait(true);
            }) { Glyph = "action.attach", Place = CommandPlace.Bar };
            var paste = new KitCommand("newspec.paste", "Paste", async ctx =>
            {
                PasteFromClipboard(null, ctx.Session);
                await ctx.Session.RefreshAsync().ConfigureAwait(true);
            }) { Glyph = "action.paste", Place = CommandPlace.Bar, Hint = "Attach a screenshot or copied files" };

            var page = new SettingsPage
            {
                ShowRowCounts = false,
                Groups = BuildGroups(
                    projectKeys,
                    () => selectedProject, v => selectedProject = v,
                    () => selectedComplexity, v => selectedComplexity = v,
                    () => exactGrade, v => exactGrade = v,
                    () => selectedType, v =>
                    {
                        selectedType = v;
                        if (Enum.TryParse(v, out NewSpecTicketType parsedType))
                        {
                            (slug, pin) = NewSpecController.ApplyTicketTypeChange(parsedType, slug, pin, ref _pinTickedByType);
                        }
                    },
                    () => slug, v => slug = v,
                    () => pin, v => pin = v,
                    () => description, v => description = v,
                    () => loadingProjects, new[] { addFile, paste })
                    .Concat(new[]
                    {
                        new SettingGroup("newspec.actions", "Actions")
                        {
                            ShowHeader = false,
                            Collapsible = false,
                            InitiallyOpen = true,
                            Rows = new SettingBase[]
                            {
                                new CustomSetting("newspec.footer", string.Empty)
                                {
                                    Arrangement = CustomRowArrangement.Wide,
                                    Create = CreateFooterBar
                                }
                            }
                        }
                    })
                    .ToArray()
            };

            page.Commands = new[]
            {
                new KitCommand("newspec.create", NewSpecController.CreateSpecificationCaption, async ctx =>
                {
                    await SubmitModelessAsync(ctx.Session).ConfigureAwait(true);
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    Shortcut = NewSpecController.SubmitShortcutText,
                    Hint = "Create Draft specification (Ctrl+Enter)",
                    Description = "Create the Draft specification (Ctrl+Enter).",
                    LiveCaption = () => isSubmitting
                        ? NewSpecController.CreatingSpecificationCaption
                        : NewSpecController.CreateSpecificationCaption,
                    CanRun = _ => !isSubmitting && !loadingProjects
                },
                new KitCommand("newspec.dictate", "Dictate", async ctx =>
                {
                    string? updated = await DictateIntoDescriptionAsync(
                        selectedProject,
                        description,
                        ctx.Session.Cancel,
                        (msg, tone) => ctx.Session.Notify(msg, tone)).ConfigureAwait(true);
                    if (updated != null)
                    {
                        description = updated;
                    }
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _voiceProvider.IsAvailable,
                    Description = "Dictate task text and automatically attach the preserved audio clip."
                },
                addFile,
                paste,
                new KitCommand("newspec.clear-attachments", "Clear files", async ctx =>
                {
                    _controller.ClearAttachments();
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.More
                },
                new KitCommand("newspec.error-details", "View error details..", async ctx =>
                {
                    if (!string.IsNullOrEmpty(_lastErrorFullText))
                    {
                        await KitDialogs.ShowAsync(
                            Application.Current?.MainWindow,
                            CreateErrorDetailsDialog(_lastErrorFullText)).ConfigureAwait(true);
                    }
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "status.error",
                    Place = CommandPlace.More,
                    CanRun = _ => !string.IsNullOrEmpty(_lastErrorFullText),
                    DisabledReason = _ => string.IsNullOrEmpty(_lastErrorFullText) ? "No error details available." : string.Empty
                }
            };
            return page;
        }

        private SettingGroup[] BuildGroups(
            IReadOnlyList<string> projectKeys,
            Func<string> getProject, Action<string> setProject,
            Func<string> getComplexity, Action<string> setComplexity,
            Func<int> getGrade, Action<int> setGrade,
            Func<string> getType, Action<string> setType,
            Func<string> getSlug, Action<string> setSlug,
            Func<bool> getPin, Action<bool> setPin,
            Func<string> getDescription, Action<string> setDescription,
            Func<bool>? loadingProjects = null, KitCommand[]? attachmentCommands = null)
        {
            bool modeless = loadingProjects != null;
            bool HasProjects() => projectKeys.Count > 0;
            var projectRow = new ChoiceSetting("newspec.project", "Target project")
            {
                Style = ChoiceStyle.DropDown,
                Choices = () => projectKeys.Select(k => new ChoiceItem(k, k)).ToArray(),
                VisibleWhen = () => HasProjects() || loadingProjects?.Invoke() == true,
                EnabledWhen = () => loadingProjects?.Invoke() != true,
                Read = getProject,
                Write = setProject
            };
            var manualProject = new TextSetting(modeless ? "newspec.project.manual" : "newspec.project", "Target project")
            {
                Placeholder = "Registered project key",
                VisibleWhen = () => !HasProjects() && loadingProjects?.Invoke() != true,
                Read = getProject,
                Write = setProject
            };

            SettingBase[] projectRows = modeless
                ? new SettingBase[] { projectRow, manualProject }
                : new SettingBase[] { HasProjects() ? projectRow : manualProject };

            FrameworkElement CreateTypeRow()
            {
                KitAnswerRow? row = null;
                KitCommand TypeCommand(NewSpecTicketType type, string caption)
                {
                    string key = type.ToString();
                    return new KitCommand("newspec.type." + key, caption, async ctx =>
                    {
                        FlushActiveTextInput(Window.GetWindow(row!));
                        setType(key);
                        row?.Refresh();
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    })
                    {
                        Checked = () => getType() == key,
                        LiveCaption = () => getType() == key ? caption + " (selected)" : caption
                    };
                }

                var commands = new[]
                {
                    TypeCommand(NewSpecTicketType.Feature, "Feature"),
                    TypeCommand(NewSpecTicketType.Bug, "Bug"),
                    TypeCommand(NewSpecTicketType.Hotfix, "Hotfix")
                };
                row = new KitAnswerRow(commands, () => new CommandContext(
                    Array.Empty<string>(), Array.Empty<object>(), (row == null ? null : (Window.GetWindow(row) as KitWindow)?.Session)!));
                AutomationProperties.SetName(row, "Type");
                return row;
            }

            return new[]
            {
                new SettingGroup("newspec.meta", "Target & classification")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = projectRows.Concat(new SettingBase[]
                    {
                        new ChoiceSetting("newspec.complexity", "Complexity")
                        {
                            Style = ChoiceStyle.DropDown,
                            Choices = () => NewSpecController.ComplexityPresets
                                .Select(p => new ChoiceItem(p.Id, p.Caption))
                                .ToArray(),
                            Read = getComplexity,
                            Write = setComplexity,
                            DefaultValue = () => "auto"
                        },
                        new NumberSetting("newspec.grade", "Exact grade (0-100)")
                        {
                            Minimum = 0,
                            Maximum = 100,
                            Increment = 5,
                            EnabledWhen = () => string.Equals(getComplexity(), "exact", StringComparison.OrdinalIgnoreCase),
                            Read = getGrade,
                            Write = setGrade,
                            DefaultValue = () => 50
                        },
                        modeless ? new CustomSetting("newspec.type", "Type")
                        {
                            Arrangement = CustomRowArrangement.Wide,
                            Create = CreateTypeRow
                        } : new ChoiceSetting("newspec.type", "Type")
                        {
                            Style = ChoiceStyle.Radio,
                            Choices = () => new[]
                            {
                                new ChoiceItem(NewSpecTicketType.Feature.ToString(), "Feature / Task"),
                                new ChoiceItem(NewSpecTicketType.Bug.ToString(), "Bug / Defect (bugfix-)"),
                                new ChoiceItem(NewSpecTicketType.Hotfix.ToString(), "Urgent Blocker (hotfix-)")
                            },
                            Read = getType,
                            Write = setType,
                            DefaultValue = () => NewSpecTicketType.Feature.ToString()
                        },
                        new TextSetting("newspec.slug", "Short name (optional)")
                        {
                            Placeholder = "Spaces become hyphens. Leave blank for an automatic name.",
                            Monospace = true,
                            Read = getSlug,
                            Write = setSlug
                        },
                        new BoolSetting("newspec.pin", "Pin to top of queue")
                        {
                            Read = getPin,
                            Write = setPin,
                            DefaultValue = () => false
                        },
                        new BoolSetting("newspec.allow-closed-dup", "Create anyway (allow closed duplicate)")
                        {
                            VisibleWhen = () => _offerAllowClosedDup || _allowClosedDupChecked,
                            Read = () => _allowClosedDupChecked,
                            Write = v => _allowClosedDupChecked = v,
                            DefaultValue = () => false
                        }
                    }).ToArray()
                },
                new SettingGroup("newspec.body", "Description")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new TextSetting("newspec.description", "Task or problem description")
                        {
                            Placeholder = "Describe the goal or problem in your own words..",
                            Lines = 6,
                            Read = getDescription,
                            Write = setDescription
                        }
                    }
                },
                new SettingGroup("newspec.attachments", "Attachments (screenshots, audio, logs)")
                {
                    InitiallyOpen = true,
                    Collapsible = true,
                    Rows = (attachmentCommands == null ? Array.Empty<SettingBase>() : new SettingBase[]
                    {
                        new ActionSetting("newspec.attachments.actions", "Attach files")
                        {
                            Commands = attachmentCommands
                        }
                    }).Concat(new SettingBase[]
                    {
                        new InfoSetting("newspec.attachments.list", "Attached files")
                        {
                            Value = () => _controller.Attachments.Count == 0
                                ? "None attached."
                                : string.Join("; ", _controller.Attachments.Select(a => a.DisplayName)),
                            IsData = true
                        }
                    }).ToArray()
                }
            };
        }

        private static void FlushActiveTextInput(Window? window)
        {
            if (Keyboard.FocusedElement is TextBox focusedTextBox)
            {
                BindingOperations.GetBindingExpression(focusedTextBox, TextBox.TextProperty)?.UpdateSource();
            }
            if (window != null
                && Keyboard.FocusedElement is DependencyObject focused
                && ReferenceEquals(Window.GetWindow(focused), window))
            {
                Keyboard.ClearFocus();
            }
        }

        private async Task<DraftResult> SaveAsync(
            string? projectKey,
            string? slug,
            string? description,
            string? complexity,
            int grade,
            bool pin,
            bool allowClosedDuplicate,
            CancellationToken ct)
        {
            if (!_controller.TryBuildDraftRequest(
                projectKey,
                slug,
                description,
                complexity,
                grade,
                pin,
                allowClosedDuplicate,
                out DraftSpecRequest? request,
                out string? error))
            {
                bool invalidSlug = error?.StartsWith("Short name:", StringComparison.Ordinal) == true;
                string rowId = invalidSlug ? "newspec.slug"
                    : string.IsNullOrWhiteSpace(projectKey) ? "newspec.project" : "newspec.description";
                _lastErrorFullText = string.Empty;
                _lastSaveError = error ?? "Missing required fields.";
                return DraftResult.Refused(_lastSaveError, rowId);
            }

            PortfolioCliResult cliResult;
            try
            {
                cliResult = await _dataService.DraftSpecAsync(request!, ct).ConfigureAwait(true);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                PqTraceLogListener.LogException("newspec.draft", ex);
                (string statusLine, string fullDetails) = NewSpecController.FormatUnexpectedError(
                    ex,
                    PqTraceLogListener.GetCurrentLogRelativePath());
                _lastErrorFullText = fullDetails;
                _lastSaveError = statusLine;
                return DraftResult.Refused(statusLine, "newspec.description");
            }

            NewSpecSubmitOutcome outcome = NewSpecController.EvaluateSubmitResult(cliResult);
            if (outcome.Success)
            {
                _lastErrorFullText = string.Empty;
                _lastSaveError = null;
                _lastSuccessMessage = NewSpecController.FormatSuccessNotice(outcome.Message);
                try
                {
                    SpecDrafted?.Invoke(this, outcome.Message);
                }
                catch (Exception postSaveEx)
                {
                    PqTraceLogListener.LogException("newspec.post-save", postSaveEx, "SpecDrafted handler failed after spec-draft exit 0");
                }
                return DraftResult.Applied;
            }

            _lastErrorFullText = outcome.FullErrorText;
            _lastSaveError = outcome.Message;
            if (outcome.OfferAllowClosedDuplicate)
            {
                _offerAllowClosedDup = true;
                _allowClosedDupChecked = true;
            }
            return DraftResult.Refused(outcome.Message, "newspec.description");
        }

        private void AddFilesViaOpenDialog(Action<string, Tone>? notify = null)
        {
            var dlg = new OpenFileDialog
            {
                Title = "Attach files to the specification",
                Multiselect = true,
                CheckFileExists = true
            };
            if (dlg.ShowDialog() == true)
            {
                foreach (string file in dlg.FileNames)
                {
                    if (!_controller.TryAddAttachment(file, isPasted: false, out string? error))
                    {
                        notify?.Invoke(error ?? "Could not attach the file.", Tone.Warning);
                    }
                }
            }
        }

        private void PasteFromClipboard(IEditorSession? editorSession = null, IPageSession? pageSession = null)
        {
            void Notify(string msg, Tone tone)
            {
                if (editorSession != null) editorSession.Notify(msg, tone);
                else pageSession?.Notify(msg, tone);
            }

            try
            {
                if (Clipboard.ContainsImage())
                {
                    BitmapSource? image = Clipboard.GetImage();
                    if (image == null)
                    {
                        Notify("The clipboard image could not be read. Copy the screenshot again.", Tone.Warning);
                        return;
                    }
                    var encoder = new PngBitmapEncoder();
                    encoder.Frames.Add(BitmapFrame.Create(image));
                    using var ms = new MemoryStream();
                    encoder.Save(ms);
                    string saved = _controller.SavePastedPngBytes(ms.ToArray());
                    Notify($"Attached pasted screenshot: {Path.GetFileName(saved)}", Tone.Ok);
                }
                else if (Clipboard.ContainsFileDropList())
                {
                    foreach (string? file in Clipboard.GetFileDropList())
                    {
                        if (!string.IsNullOrWhiteSpace(file)
                            && !_controller.TryAddAttachment(file, isPasted: false, out string? error))
                        {
                            Notify(error ?? "Could not attach the copied file.", Tone.Warning);
                        }
                    }
                }
                else
                {
                    Notify("The clipboard has no image or file. Take a screenshot (Win+Shift+S) and try Paste again.", Tone.Warning);
                }
            }
            catch (Exception ex)
            {
                Notify($"The clipboard could not be read: {ex.Message}", Tone.Danger);
            }
        }

        private static ReportDialog CreateErrorDetailsDialog(string fullError)
        {
            return new ReportDialog("pq.dialog.newspec-error", "Error Details", "Full error output from specification capture.")
            {
                Severity = Tone.Danger,
                Width = DialogWidth.Wide,
                HelpSurface = OperationalDialogIds.HelpNewSpec,
                Sections = new[]
                {
                    new ReportSection("Details", new[]
                    {
                        new ReportLine("Output", fullError) { LabelAbove = true }
                    })
                },
                CopyText = () => fullError,
                CopiedLine = "Copied error details to clipboard.",
                CopyFailedLine = "Could not copy error details."
            };
        }

        private (string Complexity, int ExactGrade, string TicketType, string Slug, bool Pin, string Description) ResolveInitialDraftValues()
        {
            if (_prefill == null)
            {
                return ("auto", 50, NewSpecTicketType.Feature.ToString(), string.Empty, false, string.Empty);
            }

            string slug = (_prefill.Slug ?? string.Empty).Trim();
            string ticketType = slug.StartsWith("hotfix-", StringComparison.OrdinalIgnoreCase)
                ? NewSpecTicketType.Hotfix.ToString()
                : (slug.StartsWith("bugfix-", StringComparison.OrdinalIgnoreCase)
                    ? NewSpecTicketType.Bug.ToString()
                    : NewSpecTicketType.Feature.ToString());

            string complexity = "auto";
            int exactGrade = 50;
            string rawComplexity = (_prefill.Complexity ?? string.Empty).Trim();
            if (int.TryParse(rawComplexity, System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture, out int parsedGrade)
                && parsedGrade >= 0 && parsedGrade <= 100)
            {
                complexity = "exact";
                exactGrade = parsedGrade;
            }
            else if (string.Equals(rawComplexity, "light", StringComparison.OrdinalIgnoreCase))
            {
                complexity = "light";
            }
            else if (string.Equals(rawComplexity, "medium", StringComparison.OrdinalIgnoreCase))
            {
                complexity = "medium";
            }
            else if (string.Equals(rawComplexity, "hard", StringComparison.OrdinalIgnoreCase))
            {
                complexity = "hard";
            }

            return (complexity, exactGrade, ticketType, slug, _prefill.Pin, _prefill.TextContent ?? string.Empty);
        }

        private string ResolveDefaultProject(IReadOnlyList<string> projectKeys)
        {
            if (!string.IsNullOrEmpty(_defaultProjectKey))
            {
                string? match = projectKeys.FirstOrDefault(k => string.Equals(k, _defaultProjectKey, StringComparison.OrdinalIgnoreCase));
                if (match != null) return match;
            }
            return projectKeys.FirstOrDefault() ?? string.Empty;
        }

        private async Task<string?> DictateIntoDescriptionAsync(
            string? projectKey,
            string? existingDescription,
            CancellationToken ct,
            Action<string, Tone> notify)
        {
            if (!_voiceProvider.IsAvailable)
            {
                notify("Voice dictation is unavailable. Typing and attachments keep working.", Tone.Warning);
                return null;
            }

            var request = new VoiceDictationRequest
            {
                ProjectKey = (projectKey ?? string.Empty).Trim(),
                ExistingPromptText = existingDescription ?? string.Empty
            };

            VoiceDictationResult result = await _voiceProvider.CaptureOnceAsync(request, ct).ConfigureAwait(true);
            if (result.Cancelled)
            {
                notify("Dictation cancelled.", Tone.Neutral);
                return null;
            }

            NewSpecVoiceAttachmentOutcome outcome = _controller.ApplyDictatedTranscript(
                existingDescription,
                result.Text,
                result.AudioAttachmentPath);

            if (!result.Succeeded)
            {
                string warn = result.ErrorMessage ?? "Could not transcribe locally.";
                if (outcome.AudioAttached)
                {
                    notify($"{warn} Audio clip attached.", Tone.Warning);
                }
                else
                {
                    notify(warn, Tone.Warning);
                }
                return null;
            }

            if (outcome.AudioAttached)
            {
                notify($"Dictated text inserted and attached {Path.GetFileName(outcome.AudioPath ?? string.Empty)}.", Tone.Ok);
            }
            else if (!string.IsNullOrWhiteSpace(outcome.WarningMessage))
            {
                notify($"Dictated text inserted. {outcome.WarningMessage}", Tone.Warning);
            }
            else
            {
                notify("Dictated text inserted.", Tone.Ok);
            }

            return outcome.DescriptionUpdated ? outcome.DescriptionText : null;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _controller.CleanupPasteDir();
            if (_ownsVoiceProvider)
            {
                (_voiceProvider as IDisposable)?.Dispose();
            }
        }
    }

    /// <summary>
    /// Modern <c>Sza.UiKit</c> Register Project dialog built on <see cref="EditorDialog"/> and
    /// <see cref="WindowSpec"/> with all 6 plain-language permission modes and default-off auto-enable.
    /// </summary>
    public sealed class RegisterProjectDialog
    {
        private readonly IPortfolioDataService _dataService;
        private string _lastErrorFullText = string.Empty;
        private string? _lastSaveError;
        private string? _lastSuccessMessage;

        public RegisterProjectDialog(IPortfolioDataService dataService)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
        }

        public event EventHandler<string>? RepositoryRegistered;

        public EditorDialog CreateEditorDialog()
        {
            IReadOnlyList<PermissionModeOption> options = RegisterProjectController.GetPermissionModeOptions();
            string repoPath = string.Empty;
            string repoKey = string.Empty;
            string permissionMode = options[0].WireValue;
            bool enableNow = RegisterProjectController.DefaultEnableImmediately;

            var groups = BuildGroups(
                options,
                () => repoPath, v => repoPath = v,
                () => repoKey, v => repoKey = v,
                () => permissionMode, v => permissionMode = v,
                () => enableNow, v => enableNow = v);

            var commands = new[]
            {
                new EditorCommand("register.error-details", "View error details..", async session =>
                {
                    if (!string.IsNullOrEmpty(_lastErrorFullText))
                    {
                        await KitDialogs.ShowAsync(
                            Application.Current?.MainWindow,
                            CreateErrorDetailsDialog(_lastErrorFullText)).ConfigureAwait(true);
                    }
                    session.Refresh();
                })
                {
                    Glyph = "status.error",
                    DisabledReason = _ => string.IsNullOrEmpty(_lastErrorFullText) ? "No error details available." : string.Empty
                }
            };

            return new EditorDialog(
                OperationalDialogIds.RegisterProject,
                "Register Project",
                groups,
                (draft, ct) => SaveAsync(
                    draft.Get<string>("register.path") ?? repoPath,
                    draft.Get<string>("register.key") ?? repoKey,
                    draft.Get<string>("register.permission") ?? permissionMode,
                    draft.IsChanged("register.enable") ? draft.Get<bool>("register.enable") : enableNow,
                    ct))
            {
                SaveCaption = "Register",
                Width = DialogWidth.Medium,
                Resizable = true,
                Commands = commands,
                HelpSurface = OperationalDialogIds.HelpRegister,
                InitialFocus = "register.path"
            };
        }

        public WindowSpec CreateWindowSpec()
        {
            IReadOnlyList<PermissionModeOption> options = RegisterProjectController.GetPermissionModeOptions();
            string repoPath = string.Empty;
            string repoKey = string.Empty;
            string permissionMode = options[0].WireValue;
            bool enableNow = RegisterProjectController.DefaultEnableImmediately;

            return new WindowSpec(
                OperationalDialogIds.RegisterProject,
                () => "Register Project",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.RegisterProject,
                    "Register Project",
                    "action.register")
                {
                    Purpose = "Add an initialized project folder to your portfolio so you can monitor and run its tickets.",
                    HelpId = OperationalDialogIds.HelpRegister,
                    Content = () =>
                    {
                        var page = new SettingsPage
                        {
                            ShowRowCounts = false,
                            Groups = BuildGroups(
                                options,
                                () => repoPath, v => repoPath = v,
                                () => repoKey, v => repoKey = v,
                                () => permissionMode, v => permissionMode = v,
                                () => enableNow, v => enableNow = v)
                        };
                        page.Commands = new[]
                        {
                            new KitCommand("register.submit", "Register", async ctx =>
                            {
                                // Back on the window's thread: CloseWindow is thread-affine and throws from a pool thread.
                                bool scriptSucceeded = false;
                                try
                                {
                                    DraftResult res = await SaveAsync(repoPath, repoKey, permissionMode, enableNow, ctx.Session.Cancel).ConfigureAwait(true);
                                    if (ReferenceEquals(res, DraftResult.Applied))
                                    {
                                        scriptSucceeded = true;
                                        string successMsg = _lastSuccessMessage ?? "Project registered.";
                                        ctx.Session.Notify(successMsg, Tone.Ok);
                                        try
                                        {
                                            ctx.Session.CloseWindow(true);
                                        }
                                        catch (Exception closeEx)
                                        {
                                            PqTraceLogListener.LogException("register.close", closeEx, "CloseWindow failed after pq register exit 0");
                                        }
                                    }
                                    else
                                    {
                                        string msg = _lastSaveError ?? "Registration failed.";
                                        if (!string.IsNullOrEmpty(_lastErrorFullText)
                                            && !msg.Contains("View error details..", StringComparison.Ordinal))
                                        {
                                            msg += " Use 'View error details..' for full output.";
                                        }
                                        ctx.Session.Notify(msg, Tone.Danger);
                                        try
                                        {
                                            await ctx.Session.RefreshAsync().ConfigureAwait(true);
                                        }
                                        catch (Exception refreshEx)
                                        {
                                            PqTraceLogListener.LogException("register.refresh", refreshEx);
                                        }
                                    }
                                }
                                catch (OperationCanceledException)
                                {
                                }
                                catch (Exception ex)
                                {
                                    PqTraceLogListener.LogException("register.submit", ex);
                                    if (!scriptSucceeded)
                                    {
                                        (string statusLine, string fullDetails) = RegisterProjectController.FormatUnexpectedError(
                                            ex,
                                            PqTraceLogListener.GetCurrentLogRelativePath());
                                        _lastErrorFullText = fullDetails;
                                        _lastSaveError = statusLine;
                                        ctx.Session.Notify(statusLine, Tone.Danger);
                                    }
                                }
                            })
                            {
                                Glyph = "action.register",
                                Place = CommandPlace.Bar,
                                Rank = CommandRank.Primary
                            },
                            new KitCommand("register.error-details", "View error details..", async ctx =>
                            {
                                if (!string.IsNullOrEmpty(_lastErrorFullText))
                                {
                                    await KitDialogs.ShowAsync(
                                        Application.Current?.MainWindow,
                                        CreateErrorDetailsDialog(_lastErrorFullText)).ConfigureAwait(true);
                                }
                                await ctx.Session.RefreshAsync().ConfigureAwait(true);
                            })
                            {
                                Glyph = "status.error",
                                Place = CommandPlace.More,
                                CanRun = _ => !string.IsNullOrEmpty(_lastErrorFullText),
                                DisabledReason = _ => string.IsNullOrEmpty(_lastErrorFullText) ? "No error details available." : string.Empty
                            }
                        };
                        return page;
                    }
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 640,
                DefaultHeight = 490,
                MinWidth = 500,
                MinHeight = 430,
                PlacementKey = OperationalDialogIds.RegisterProject,
                ContextKey = OperationalDialogIds.RegisterProject,
                HelpSurface = OperationalDialogIds.HelpRegister,
                Searchable = false,
                FirstPage = OperationalDialogIds.RegisterProject
            };
        }

        private static SettingGroup[] BuildGroups(
            IReadOnlyList<PermissionModeOption> options,
            Func<string> getPath, Action<string> setPath,
            Func<string> getKey, Action<string> setKey,
            Func<string> getPerm, Action<string> setPerm,
            Func<bool> getEnable, Action<bool> setEnable)
        {
            return new[]
            {
                new SettingGroup("register.main", "Repository details")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Description = "Add an initialized project folder to your portfolio so you can monitor and run its tickets.",
                    Rows = new SettingBase[]
                    {
                        new PathSetting("register.path", "Repository folder")
                        {
                            PathKind = PathKind.Folder,
                            MustExist = true,
                            Read = getPath,
                            Write = setPath
                        },
                        new TextSetting("register.key", "Repository key (optional)")
                        {
                            Placeholder = "optional short name; auto-generated from folder name",
                            Monospace = true,
                            Read = getKey,
                            Write = setKey
                        },
                        new ChoiceSetting("register.permission", "Permission mode")
                        {
                            Style = ChoiceStyle.DropDown,
                            Choices = () => options.Select(o => new ChoiceItem(o.WireValue, o.DisplayText)).ToArray(),
                            Read = getPerm,
                            Write = setPerm,
                            DefaultValue = () => options[0].WireValue
                        },
                        new InfoSetting("register.permission-hint", "Selected mode")
                        {
                            Value = () =>
                            {
                                PermissionModeOption? opt = options.FirstOrDefault(o => string.Equals(o.WireValue, getPerm(), StringComparison.Ordinal));
                                return opt?.Description ?? string.Empty;
                            },
                            Tone = () =>
                            {
                                PermissionModeOption? opt = options.FirstOrDefault(o => string.Equals(o.WireValue, getPerm(), StringComparison.Ordinal));
                                return opt?.IsMostPermissive == true ? Tone.Warning : Tone.Neutral;
                            }
                        },
                        new BoolSetting("register.enable", "Start automatic ticket runs immediately after registering")
                        {
                            Description = "Left unchecked by default so health checks can inspect the project before automatic runs begin.",
                            Read = getEnable,
                            Write = setEnable,
                            DefaultValue = () => RegisterProjectController.DefaultEnableImmediately
                        }
                    }
                }
            };
        }

        private async Task<DraftResult> SaveAsync(
            string? repoPath,
            string? repoKey,
            string? permissionMode,
            bool enableNow,
            CancellationToken ct)
        {
            if (!RegisterProjectController.TryBuildRegisterArgs(
                repoPath,
                repoKey,
                permissionMode,
                enableNow,
                out string[] args,
                out string? validationError))
            {
                _lastSaveError = validationError ?? "Invalid folder path.";
                return DraftResult.Refused(_lastSaveError, "register.path");
            }

            PortfolioCliResult res;
            try
            {
                res = await _dataService.RunPqCommandAsync(args, ct).ConfigureAwait(true);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                PqTraceLogListener.LogException("register.run", ex);
                (string statusLine, string fullDetails) = RegisterProjectController.FormatUnexpectedError(
                    ex,
                    PqTraceLogListener.GetCurrentLogRelativePath());
                _lastErrorFullText = fullDetails;
                _lastSaveError = statusLine;
                return DraftResult.Refused(statusLine, "register.path");
            }

            if (res.Success)
            {
                _lastErrorFullText = string.Empty;
                _lastSaveError = null;
                string output = (res.Output ?? string.Empty).Trim();
                _lastSuccessMessage = RegisterProjectController.FormatSuccessNotice(output);
                try
                {
                    RepositoryRegistered?.Invoke(this, output);
                }
                catch (Exception postSaveEx)
                {
                    PqTraceLogListener.LogException("register.post-save", postSaveEx, "RepositoryRegistered handler failed after pq register exit 0");
                }
                return DraftResult.Applied;
            }

            string friendly = RegisterProjectController.FormatRegistrationError(res.Message);
            _lastErrorFullText = res.Message;
            _lastSaveError = friendly;
            return DraftResult.Refused(friendly, "register.path");
        }

        private static ReportDialog CreateErrorDetailsDialog(string fullError)
        {
            return new ReportDialog("pq.dialog.register-error", "Error Details", "Full error output from project registration.")
            {
                Severity = Tone.Danger,
                Width = DialogWidth.Wide,
                HelpSurface = OperationalDialogIds.HelpRegister,
                Sections = new[]
                {
                    new ReportSection("Details", new[]
                    {
                        new ReportLine("Output", fullError) { LabelAbove = true }
                    })
                },
                CopyText = () => fullError,
                CopiedLine = "Copied error details to clipboard.",
                CopyFailedLine = "Could not copy error details."
            };
        }
    }
}
