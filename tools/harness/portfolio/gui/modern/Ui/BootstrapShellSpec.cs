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
                Groups = new[] { appearanceGroup, externalControlGroup, terminalGroup, voiceGroup, observatoryGroup, hostInfoGroup },
                ShowRowCounts = true
            };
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
