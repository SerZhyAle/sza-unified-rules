using System;
using System.Threading.Tasks;
using PQShell.Modern.Host;
using PQShell.Modern.State;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Declarative bootstrap shell specification built solely from public <see cref="Sza.UiKit.Model"/> types.
    /// </summary>
    public static class BootstrapShellSpec
    {
        public const string MainWindowId = "pqshell-main";
        public const string AppearancePageId = "appearance";

        public static KitCatalog CreateCatalog(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            return new KitCatalog(
                "pqshell-modern",
                new[] { CreateMainWindowSpec(host) },
                Array.Empty<DialogScene>());
        }

        public static WindowSpec CreateMainWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }

            return new WindowSpec(
                MainWindowId,
                () => "PQShell",
                () => BuildNavTree(host))
            {
                Kind = WindowKind.Shell,
                Modal = false,
                DefaultWidth = 1120,
                DefaultHeight = 720,
                MinWidth = 760,
                MinHeight = 480,
                PlacementKey = "main",
                ContextKey = MainWindowId,
                HelpSurface = "pqshell-main",
                Searchable = true,
                FirstPage = AppearancePageId,
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Neutral,
                    Text = BuildStatusText(host)
                }
            };
        }

        private static NavTree BuildNavTree(PqKitHost host)
        {
            var appearanceNode = new PageNode(AppearancePageId, "Appearance", "app.settings")
            {
                IdentityInk = "pq.shell",
                Purpose = "Configure theme, display density, and verify the modern desktop host.",
                HelpId = "module." + AppearancePageId,
                Content = () => BuildAppearancePage(host)
            };

            return new NavTree
            {
                Sections = new[]
                {
                    new NavSection("shell", "Shell")
                    {
                        Collapsible = true,
                        InitiallyOpen = true,
                        Entries = new NavEntry[] { appearanceNode }
                    }
                }
            };
        }

        public static SettingsPage BuildAppearancePage(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }

            var themeChoice = new ChoiceSetting("theme-mode", "Theme")
            {
                Description = "Follow Windows light/dark setting or force a theme immediately.",
                Style = ChoiceStyle.DropDown,
                Choices = () => new[]
                {
                    new ChoiceItem(ModernUiStateStore.ThemeSystem, "Follow Windows"),
                    new ChoiceItem(ModernUiStateStore.ThemeLight, "Light"),
                    new ChoiceItem(ModernUiStateStore.ThemeDark, "Dark")
                },
                Read = () => host.ThemeMode,
                Write = value => host.SetThemeMode(value),
                DefaultValue = () => ModernUiStateStore.ThemeSystem
            };

            var densityChoice = new ChoiceSetting("density-mode", "Layout density")
            {
                Description = "Switch between compact operator spacing and comfortable spacing.",
                Style = ChoiceStyle.DropDown,
                Choices = () => new[]
                {
                    new ChoiceItem(ModernUiStateStore.DensityCompact, "Compact (operator default)"),
                    new ChoiceItem(ModernUiStateStore.DensityComfortable, "Comfortable")
                },
                Read = () => host.DensityMode,
                Write = value => host.SetDensityMode(value),
                DefaultValue = () => ModernUiStateStore.DensityCompact
            };

            var autoRefreshBool = new BoolSetting("auto-refresh", "Auto refresh")
            {
                Description = "Automatically refresh portfolio status when files change.",
                Read = () => host.AutoRefresh,
                Write = value => host.SetAutoRefresh(value),
                DefaultValue = () => true
            };

            var appearanceGroup = new SettingGroup("appearance", "Appearance")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    themeChoice,
                    densityChoice,
                    autoRefreshBool
                }
            };

            var notificationsGroup = new SettingGroup("notifications", "Desktop notifications")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new BoolSetting("notifications.enabled", "Show desktop notifications")
                    {
                        Description = "Report a stalled worker, a provider limit, a red night run, a delivered build and a waiting session, also while the window is hidden in the tray.",
                        HelpAnchor = "notifications",
                        Read = () => host.Notifications.Enabled,
                        Write = value => host.SetNotifications(host.Notifications with { Enabled = value }),
                        DefaultValue = () => true
                    },
                    new BoolSetting("notifications.mute-non-critical", "Critical only")
                    {
                        Description = "Show stalled workers and red night runs; keep the rest in the command log.",
                        EnabledWhen = () => host.Notifications.Enabled,
                        Read = () => host.Notifications.MuteNonCritical,
                        Write = value => host.SetNotifications(host.Notifications with { MuteNonCritical = value }),
                        DefaultValue = () => false
                    },
                    new BoolSetting("notifications.quiet-hours", "Quiet hours")
                    {
                        Description = "Show nothing between the two hours below, critical notifications included.",
                        EnabledWhen = () => host.Notifications.Enabled,
                        Read = () => host.Notifications.QuietHoursEnabled,
                        Write = value => host.SetNotifications(host.Notifications with { QuietHoursEnabled = value }),
                        DefaultValue = () => false
                    },
                    new NumberSetting("notifications.quiet-start", "Quiet hours start (hour)")
                    {
                        Minimum = 0,
                        Maximum = 23,
                        Increment = 1,
                        EnabledWhen = () => host.Notifications.Enabled && host.Notifications.QuietHoursEnabled,
                        Read = () => host.Notifications.QuietStartHour,
                        Write = value => host.SetNotifications(host.Notifications with { QuietStartHour = value }),
                        DefaultValue = () => ModernUiStateStore.DefaultQuietStartHour
                    },
                    new NumberSetting("notifications.quiet-end", "Quiet hours end (hour)")
                    {
                        Description = "An end before the start means the next morning.",
                        Minimum = 0,
                        Maximum = 23,
                        Increment = 1,
                        EnabledWhen = () => host.Notifications.Enabled && host.Notifications.QuietHoursEnabled,
                        Read = () => host.Notifications.QuietEndHour,
                        Write = value => host.SetNotifications(host.Notifications with { QuietEndHour = value }),
                        DefaultValue = () => ModernUiStateStore.DefaultQuietEndHour
                    }
                }
            };

            var externalControlGroup = new SettingGroup("external-control", "External control")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new BoolSetting("switch", "Listen to commands from my other devices")
                    {
                        Key = "switch",
                        Description = "Off until you turn it on. Only the devices you allow, and only what you allow.",
                        HelpAnchor = "external-control",
                        Read = () => host.IsExternalControlEnabled,
                        Write = value => host.SetExternalControlEnabledFromSettings(value),
                        DefaultValue = () => false
                    },
                    new ActionSetting("open", "External control")
                    {
                        Key = "open",
                        Description = "Configure listening port, pair devices, manage permissions, and inspect recent requests.",
                        Commands = new[]
                        {
                            new KitCommand("open", "Open External control", _ =>
                            {
                                host.OpenExternalControl(focusT3: false);
                                return Task.CompletedTask;
                            })
                            {
                                Glyph = "status.locked",
                                Description = "Open the External control window."
                            }
                        }
                    }
                }
            };

            var terminalGroup = new SettingGroup("terminal-settings", "Terminal & Session Deck")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new BoolSetting("terminal.host-workers-in-deck", "Host robot workers in Session Deck")
                    {
                        Description = "Open newly started robot workers inside the Session Deck by default. Turn off to launch them in external console windows; Pop out remains one click away on any tab.",
                        Read = () => host.HostWorkersInDeck,
                        Write = value => host.SetHostWorkersInDeck(value),
                        DefaultValue = () => ModernUiStateStore.DefaultHostWorkersInDeck
                    },
                    new NumberSetting("terminal.scrollback-lines", "Scrollback limit (lines)")
                    {
                        Description = "Maximum retained scrollback lines per terminal tab (default 10,000).",
                        Minimum = ModernUiStateStore.MinTerminalScrollbackLines,
                        Maximum = ModernUiStateStore.MaxTerminalScrollbackLines,
                        Increment = 1000,
                        Read = () => host.TerminalScrollbackLines,
                        Write = value => host.SetTerminalScrollbackLines(value),
                        DefaultValue = () => ModernUiStateStore.DefaultTerminalScrollbackLines
                    },
                    new BoolSetting("terminal.waiting-input-alerts", "Waiting-for-input alerts")
                    {
                        Description = "Show a clickable notification when a background terminal tab pauses waiting for input.",
                        Read = () => host.TerminalWaitingInputAlerts,
                        Write = value => host.SetTerminalWaitingInputAlerts(value),
                        DefaultValue = () => ModernUiStateStore.DefaultTerminalWaitingInputAlerts
                    },
                    new BoolSetting("terminal.waiting-input-chime", "Waiting-for-input chime")
                    {
                        Description = "Play a subtle sound when a background terminal tab raises a waiting-for-input alert.",
                        EnabledWhen = () => host.TerminalWaitingInputAlerts,
                        Read = () => host.TerminalWaitingInputChime,
                        Write = value => host.SetTerminalWaitingInputChime(value),
                        DefaultValue = () => ModernUiStateStore.DefaultTerminalWaitingInputChime
                    }
                }
            };

            var voiceGroup = new SettingGroup("voice-settings", "Voice dictation")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new BoolSetting("voice.hotkey-enabled", "Enable in-app dictation hotkey")
                    {
                        Description = "Press the hotkey inside PQShell to dictate into the active Session Deck prompt or open New Specification.",
                        Read = () => host.VoiceHotkeyEnabled,
                        Write = value => host.SetVoiceHotkeyEnabled(value),
                        DefaultValue = () => ModernUiStateStore.DefaultVoiceHotkeyEnabled
                    },
                    new TextSetting("voice.hotkey-spec", "Dictation hotkey")
                    {
                        Description = "Combination using Ctrl, Alt, or Shift plus a key (for example, Ctrl+Shift+V).",
                        Placeholder = ModernUiStateStore.DefaultVoiceHotkeySpec,
                        EnabledWhen = () => host.VoiceHotkeyEnabled,
                        Read = () => host.VoiceHotkeySpec,
                        Write = value => host.SetVoiceHotkeySpec(value),
                        DefaultValue = () => ModernUiStateStore.DefaultVoiceHotkeySpec
                    }
                }
            };

            var observatoryGroup = new SettingGroup("observatory-settings", "Worker Observatory")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new ChoiceSetting("observatory.view-mode", "Default view")
                    {
                        Description = "Choose whether Worker Observatory opens to the live tile wall or one of the table views.",
                        Style = ChoiceStyle.DropDown,
                        Choices = () => new[]
                        {
                            new ChoiceItem(ModernUiStateStore.ObservatoryViewTiles, "Live Observatory (tiles)"),
                            new ChoiceItem(ModernUiStateStore.ObservatoryViewWorkers, "Active Workers table"),
                            new ChoiceItem(ModernUiStateStore.ObservatoryViewRecentPasses, "Recent Passes table")
                        },
                        Read = () => host.ObservatoryViewMode,
                        Write = value => host.SetObservatoryViewMode(value),
                        DefaultValue = () => ModernUiStateStore.ObservatoryViewTiles
                    },
                    new BoolSetting("observatory.raw-details", "Show raw details by default")
                    {
                        Description = "Start worker cards in concise mode (off) or expanded raw details mode (on).",
                        Read = () => host.ObservatoryRawDetailsDefault,
                        Write = value => host.SetObservatoryRawDetailsDefault(value),
                        DefaultValue = () => ModernUiStateStore.DefaultObservatoryRawDetailsDefault
                    },
                    new BoolSetting("observatory.recent-strip-collapsed", "Collapse Recently Finished strip")
                    {
                        Description = "Keep the 10-minute Recently Finished strip collapsed until expanded.",
                        Read = () => host.ObservatoryRecentStripCollapsed,
                        Write = value => host.SetObservatoryRecentStripCollapsed(value),
                        DefaultValue = () => ModernUiStateStore.DefaultObservatoryRecentStripCollapsed
                    },
                    new NumberSetting("observatory.quiet-warning-seconds", "Quiet warning threshold (seconds)")
                    {
                        Description = "Advisory delay before a silent worker card shifts to [QUIET] amber warning state (default 180 s).",
                        Minimum = ModernUiStateStore.MinObservatoryQuietWarningSeconds,
                        Maximum = ModernUiStateStore.MaxObservatoryQuietWarningSeconds,
                        Increment = 15,
                        Read = () => host.ObservatoryQuietWarningSeconds,
                        Write = value => host.SetObservatoryQuietWarningSeconds(value),
                        DefaultValue = () => ModernUiStateStore.DefaultObservatoryQuietWarningSeconds
                    }
                }
            };

            var antivirusGroup = new SettingGroup("antivirus", "Windows antivirus")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new ActionSetting("antivirus.exclusions", "Microsoft Defender exclusions")
                    {
                        Key = "antivirus.exclusions",
                        Description = "Microsoft Defender stops scanning PQShell's own program files. Windows asks for administrator permission.",
                        HelpAnchor = "antivirus",
                        Commands = new[]
                        {
                            new KitCommand("antivirus.add", "Add to exclusions", ctx => ChangeAntivirusExclusionAsync(AntivirusExclusion.AddAction, ctx.Session))
                            {
                                Glyph = "action.add",
                                Description = "Show the PQShell files and add them to the Microsoft Defender exclusions."
                            },
                            new KitCommand("antivirus.remove", "Remove from exclusions", ctx => ChangeAntivirusExclusionAsync(AntivirusExclusion.RemoveAction, ctx.Session))
                            {
                                Glyph = "action.delete",
                                Description = "Let Microsoft Defender scan the PQShell files again."
                            }
                        }
                    }
                }
            };

            var hostInfoGroup = new SettingGroup("host-info", "Host status")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new InfoSetting("uikit-package", "UI kit")
                    {
                        Value = () => "Sza.UiKit 26.1227.1748",
                        IsData = true
                    },
                    new InfoSetting("dpi-awareness", "DPI awareness")
                    {
                        Value = () => "PerMonitorV2",
                        IsData = true
                    },
                    new InfoSetting("high-contrast", "High contrast")
                    {
                        Value = () => host.IsHighContrast ? "Active (system contrast palette)" : "Off"
                    },
                    new InfoSetting("state-file", "Settings file")
                    {
                        Value = () => host.StateFilePath,
                        LtrValue = true,
                        Monospace = true,
                        IsData = true
                    }
                }
            };

            return new SettingsPage
            {
                Subscribe = onChange =>
                {
                    EventHandler handler = (_, _) => onChange();
                    host.ExternalControlChanged += handler;
                    return new SubscriptionHandle(() => host.ExternalControlChanged -= handler);
                },
                Groups = new[] { appearanceGroup, notificationsGroup, externalControlGroup, terminalGroup, voiceGroup, observatoryGroup, antivirusGroup, hostInfoGroup },
                ShowRowCounts = true
            };
        }

        private static async Task ChangeAntivirusExclusionAsync(string action, IPageSession session)
        {
            var exclusion = new AntivirusExclusion();
            if (exclusion.Targets.Paths.Count == 0)
            {
                session.Notify("No PQShell program file was found next to this program.", Tone.Warning);
                return;
            }

            bool add = action == AntivirusExclusion.AddAction;
            string files = string.Join(Environment.NewLine, exclusion.Targets.Paths);
            var dialog = new QuestionDialog(
                "antivirus-confirm",
                add ? "Add PQShell to the antivirus exclusions?" : "Remove PQShell from the antivirus exclusions?",
                (add ? "Microsoft Defender will no longer check these files:" : "Microsoft Defender will check these files again:")
                    + Environment.NewLine + files + Environment.NewLine + Environment.NewLine
                    + "Windows will ask for administrator permission.")
            {
                Severity = add ? Tone.Warning : Tone.Info,
                HelpSurface = "module." + AppearancePageId,
                Answers = new[]
                {
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true },
                    new DialogAnswer(action, add ? "Add" : "Remove", AnswerRole.Affirmative)
                }
            };
            DialogOutcome outcome = await session.ShowAsync(dialog).ConfigureAwait(true);
            if (!outcome.IsAffirmative)
            {
                return;
            }

            int? exitCode = await Task.Run(() => exclusion.RunElevatedFromSettings(action)).ConfigureAwait(true);
            switch (exitCode)
            {
                case 0:
                    session.Notify(add ? "PQShell is in the Microsoft Defender exclusions." : "PQShell is no longer in the Microsoft Defender exclusions.", Tone.Ok);
                    break;
                case null:
                    session.Notify("Nothing changed: administrator permission was not given.", Tone.Info);
                    break;
                case 11:
                    session.Notify("Microsoft Defender is not the active antivirus on this computer.", Tone.Warning);
                    break;
                default:
                    session.Notify("Microsoft Defender did not apply the change. Tamper protection or a policy may block it.", Tone.Danger);
                    break;
            }
        }

        private sealed class SubscriptionHandle : IDisposable
        {
            private Action? _dispose;

            public SubscriptionHandle(Action dispose)
            {
                _dispose = dispose;
            }

            public void Dispose()
            {
                Action? action = _dispose;
                _dispose = null;
                action?.Invoke();
            }
        }

        private static string BuildStatusText(PqKitHost host)
        {
            string contrast = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            return $"Theme: {contrast} | Density: {host.DensityMode}";
        }
    }
}
