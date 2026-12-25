using System;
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

            var hostInfoGroup = new SettingGroup("host-info", "Host status")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new InfoSetting("uikit-package", "UI kit")
                    {
                        Value = () => "Sza.UiKit 0.19.1",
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
                Groups = new[] { appearanceGroup, hostInfoGroup },
                ShowRowCounts = true
            };
        }

        private static string BuildStatusText(PqKitHost host)
        {
            string contrast = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            return $"Theme: {contrast} | Density: {host.DensityMode}";
        }
    }
}
