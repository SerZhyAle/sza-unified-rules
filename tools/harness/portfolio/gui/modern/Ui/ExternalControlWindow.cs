#nullable enable
// CANONR-1022 (child 5/6 of CANONR-0943): non-modal Sza.UiKit External control window (WINDOW.md T1-T5),
// native WPF QR drawing over QrCodeMatrix using semantic ThemeResources tokens only, single instance
// bring-to-front, Escape closes, F1 context help, zero Save/Apply/OK, zero raw colors or hex literals.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.RemoteBridge;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    public sealed class ExternalControlWindow : IDisposable
    {
        public const string WindowId = "pqshell-external-control";
        public const string HelpSurfaceId = "dialog.external-control";
        public const int DefaultWidth = 720;
        public const int DefaultHeight = 600;
        public const int MinWidth = 560;
        public const int MinHeight = 480;

        private readonly PqKitHost _host;
        private readonly ExternalControlViewModel _viewModel;
        private readonly RichSurfacePaletteResolver _paletteResolver;
        private readonly Action? _openLogAction;
        private KitWindow? _window;
        private QrCodeVisualElement? _qrElement;
        private bool _disposed;

        public ExternalControlWindow(
            PqKitHost host,
            ExternalControlViewModel viewModel,
            Action? openLogAction = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _viewModel = viewModel ?? throw new ArgumentNullException(nameof(viewModel));
            _openLogAction = openLogAction;
            _paletteResolver = new RichSurfacePaletteResolver(_host);
        }

        public KitWindow? Window => _window;

        public KitWindow ShowOrActivate(IntPtr ownerHandle = default, bool focusT3 = false)
        {
            _viewModel.Refresh();
            if (_window != null)
            {
                if (_window.WindowState == WindowState.Minimized)
                {
                    _window.WindowState = WindowState.Normal;
                }
                _window.RefreshStatus();
                _window.Activate();
                if (focusT3)
                {
                    _window.Navigate(WindowId, _viewModel.IsPersonalMode ? "my-devices" : "t3");
                }
                return _window;
            }

            if (KitApp.Host == null)
            {
                var catalog = new KitCatalog("pqshell-external-control-host", new[] { CreateWindowSpec() }, Array.Empty<DialogScene>());
                KitApp.Ensure(_host, catalog);
            }

            WindowSpec spec = CreateWindowSpec();
            _window = KitApp.OpenWindow(spec, ownerHandle, WindowId, focusT3 ? (_viewModel.IsPersonalMode ? "my-devices" : "t3") : string.Empty);
            _window.Closed += (_, _) =>
            {
                _window = null;
                if (_viewModel.HasPendingOneActLink)
                {
                    _viewModel.CancelPairing();
                }
            };
            return _window;
        }

        public void CloseWindow()
        {
            if (_window == null) return;
            try
            {
                _window.Close();
            }
            catch
            {
                // Ignore already-closing window during shutdown.
            }
            _window = null;
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                WindowId,
                () => ExternalControlViewModel.WindowTitle,
                () => NavTree.Single(new PageNode(
                    WindowId,
                    ExternalControlViewModel.WindowTitle,
                    "status.locked")
                {
                    IdentityInk = "pq.shell",
                    Purpose = "Configure direct TLS listening, pair devices, control access grants, and inspect recent requests.",
                    HelpId = HelpSurfaceId,
                    Content = BuildSettingsPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = DefaultWidth,
                DefaultHeight = DefaultHeight,
                MinWidth = MinWidth,
                MinHeight = MinHeight,
                PlacementKey = WindowId,
                ContextKey = WindowId,
                HelpSurface = HelpSurfaceId,
                Searchable = false,
                FirstPage = WindowId,
                StatusLine = BuildStatusLine
            };
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            CloseWindow();
            _paletteResolver.Dispose();
        }

        private SettingsPage BuildSettingsPage()
        {
            var page = new SettingsPage
            {
                ShowRowCounts = false,
                RefreshEvery = TimeSpan.FromSeconds(1),
                Subscribe = onChange =>
                {
                    EventHandler handler = (_, _) =>
                    {
                        _qrElement?.SetMatrix(_viewModel.ActivePairing?.QrMatrix);
                        onChange();
                    };
                    _viewModel.StateChanged += handler;
                    return new SubscriptionHandle(() => _viewModel.StateChanged -= handler);
                },
                Groups = new[]
                {
                    BuildT2Group(),
                    BuildMyDevicesGroup(),
                    BuildT1Group(),
                    BuildT3Group(),
                    BuildT4Group(),
                    BuildT5Group(),
                    BuildAdvancedGroup()
                },
                Commands = new[]
                {
                    new KitCommand("close", "Close", ctx =>
                    {
                        ctx.Session.CloseWindow(null);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "nav.close",
                        Place = CommandPlace.Bar,
                        Description = "Close External control."
                    }
                }
            };

            return page;
        }

        private SettingGroup BuildMyDevicesGroup()
        {
            return new SettingGroup("my-devices", ExternalControlViewModel.MyDevicesTitle)
            {
                InitiallyOpen = true,
                Collapsible = true,
                VisibleWhen = () => _viewModel.IsPersonalMode,
                DynamicRows = BuildMyDevicesRows
            };
        }

        private SettingBase[] BuildMyDevicesRows()
        {
            var rows = new List<SettingBase>
            {
                new ActionSetting("my-devices-add", ExternalControlViewModel.AddDeviceLabel)
                {
                    Key = "my-devices-add",
                    Description = ExternalControlViewModel.LinkOptInNote,
                    Commands = new[]
                    {
                        new KitCommand("my-devices-add", ExternalControlViewModel.AddDeviceLabel, ctx =>
                        {
                            ExternalControlActionResult res = _viewModel.StartOneActLink(RemotePairingService.DefaultTtlSeconds);
                            if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                            {
                                ctx.Session.Notify(res.Message, Tone.Warning);
                            }
                            return ctx.Session.RefreshAsync();
                        })
                        {
                            Glyph = "action.add",
                            Rank = CommandRank.Primary,
                            Description = ExternalControlViewModel.LinkOptInNote
                        }
                    }
                }
            };

            ExternalControlPairingView? pairing = _viewModel.ActivePairing;
            if (pairing != null)
            {
                rows.Add(new InfoSetting("link-opt-in-note", ExternalControlViewModel.LinkScreenTitle)
                {
                    Key = "link-opt-in-note",
                    Value = () => _viewModel.ActivePairing?.OptInNotice ?? ExternalControlViewModel.LinkOptInNote,
                    Tone = () => Tone.Info
                });

                rows.Add(new CustomSetting("link-qr", ExternalControlViewModel.LinkQrLabel)
                {
                    Key = "link-qr",
                    Arrangement = CustomRowArrangement.Wide,
                    Description = "Windows may ask once to allow incoming connections on your network. Scan on your phone to link in one step.",
                    Create = () =>
                    {
                        var element = new QrCodeVisualElement(_paletteResolver, "link-qr");
                        element.SetMatrix(_viewModel.ActivePairing?.QrMatrix);
                        _qrElement = element;
                        return element;
                    }
                });

                rows.Add(new InfoSetting("pairing-token", "One-time token")
                {
                    Monospace = true,
                    LtrValue = true,
                    IsData = true,
                    Value = () =>
                    {
                        ExternalControlPairingView? active = _viewModel.ActivePairing;
                        if (active == null) return "Expired";
                        return active.Token + " (expires in " + active.RemainingSeconds.ToString(CultureInfo.InvariantCulture) + " s)";
                    }
                });

                rows.Add(new ActionSetting("link-screen", "Link actions")
                {
                    Key = "link-screen",
                    Commands = new[]
                    {
                        new KitCommand("copy-pairing-token", "Copy token", ctx =>
                        {
                            ExternalControlPairingView? active = _viewModel.ActivePairing;
                            if (active != null) CopyTextToClipboard(active.Token, "Pairing token copied.", ctx.Session);
                            return Task.CompletedTask;
                        }) { Glyph = "action.copy" },
                        new KitCommand("copy-pairing-uri", "Copy pairing link", ctx =>
                        {
                            ExternalControlPairingView? active = _viewModel.ActivePairing;
                            if (active != null) CopyTextToClipboard(active.PairingUri, "Pairing link copied.", ctx.Session);
                            return Task.CompletedTask;
                        }) { Glyph = "action.copy" },
                        new KitCommand("cancel-pairing", "Cancel", ctx =>
                        {
                            _viewModel.CancelPairing();
                            return ctx.Session.RefreshAsync();
                        }) { Glyph = "nav.close" }
                    }
                });
            }

            IReadOnlyList<ExternalControlDeviceSummary> deviceList = _viewModel.Devices;
            if (deviceList.Count == 0 && pairing == null)
            {
                rows.Add(new InfoSetting("my-devices-empty", "Devices")
                {
                    Key = "my-devices-empty",
                    Value = () => ExternalControlViewModel.MyDevicesEmptyText
                });
                return rows.ToArray();
            }

            for (int i = 0; i < deviceList.Count; i++)
            {
                ExternalControlDeviceSummary dev = deviceList[i];
                string devId = dev.DeviceId;
                string rowId = "my-device." + (i + 1).ToString(CultureInfo.InvariantCulture);
                string desc = dev.PersonalLinked
                    ? dev.StatusBadge
                    : (ExternalControlViewModel.UnmarkedDeviceHint + " | " + dev.StatusBadge + " | " + dev.SummaryLabel);

                rows.Add(new ActionSetting(rowId, dev.DeviceName)
                {
                    Key = rowId,
                    Description = desc,
                    Commands = new[]
                    {
                        new KitCommand(rowId + ".remove", ExternalControlViewModel.RemoveDeviceLabel, ctx =>
                        {
                            ExternalControlActionResult res = _viewModel.RemoveDevice(devId);
                            ctx.Session.Notify(res.Message, res.Succeeded ? Tone.Ok : Tone.Warning);
                            return ctx.Session.RefreshAsync();
                        })
                        {
                            Glyph = "action.delete",
                            Rank = CommandRank.Destructive,
                            Description = "Remove this device and drop its live connection immediately."
                        }
                    }
                });

                if (!dev.PersonalLinked)
                {
                    rows.Add(new ChoiceTableSetting(rowId + ".table", dev.DeviceName + " - Command access")
                    {
                        Key = rowId + ".table",
                        Read = () => BuildChoiceTableDataForGroups(_viewModel.GetVerbGroupsForDevice(devId)),
                        SelectCell = sel => HandleDeviceTableCellSelectionAsync(devId, sel)
                    });
                }
            }

            return rows.ToArray();
        }

        private SettingGroup BuildAdvancedGroup()
        {
            return new SettingGroup("advanced", "Advanced")
            {
                InitiallyOpen = false,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new ChoiceSetting("access-mode", ExternalControlViewModel.AccessModeTitle)
                    {
                        Key = "access-mode",
                        Description = ExternalControlViewModel.AccessModeNote,
                        Style = ChoiceStyle.DropDown,
                        HelpAnchor = "advanced",
                        Choices = () => new[]
                        {
                            new ChoiceItem("personal", ExternalControlViewModel.AccessModePersonalLabel)
                            {
                                AutomationId = "access-mode.personal"
                            },
                            new ChoiceItem("strict", ExternalControlViewModel.AccessModeStrictLabel)
                            {
                                AutomationId = "access-mode.strict"
                            }
                        },
                        Read = () => _viewModel.AccessMode == RemoteAccessMode.Strict ? "strict" : "personal",
                        Write = value =>
                        {
                            RemoteAccessMode target = string.Equals(value, "strict", StringComparison.OrdinalIgnoreCase)
                                ? RemoteAccessMode.Strict
                                : RemoteAccessMode.Personal;
                            ExternalControlActionResult res = _viewModel.SetAccessMode(target);
                            if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                            {
                                _window?.Session.Notify(res.Message, Tone.Warning);
                            }
                        },
                        DefaultValue = () => "personal"
                    }
                }
            };
        }

        private SettingGroup BuildT1Group()
        {
            var listenSwitch = new BoolSetting("switch", "Listen to commands from my other devices")
            {
                Key = "switch",
                Description = "Off until you turn it on. Only the devices you allow, and only what you allow.",
                HelpAnchor = "t1",
                Read = () => _viewModel.IsListeningEnabled,
                Write = enabled =>
                {
                    ExternalControlActionResult result = _viewModel.SetListeningEnabled(enabled);
                    if (!result.Succeeded && !string.IsNullOrWhiteSpace(result.Message))
                    {
                        _window?.Session.Notify(result.Message, Tone.Warning);
                    }
                },
                DefaultValue = () => false
            };

            var stateOffRow = new InfoSetting("state-off", "Status")
            {
                Key = "state-off",
                VisibleWhen = () => _viewModel.StateKey == ExternalControlStateKey.StateOff,
                Value = () => ExternalControlViewModel.StateOffText,
                Tone = () => Tone.Neutral
            };

            var stateReadyRow = new InfoSetting("state-ready", "Status")
            {
                Key = "state-ready",
                VisibleWhen = () => _viewModel.StateKey == ExternalControlStateKey.StateReady,
                Value = () => ExternalControlViewModel.StateReadyText,
                Tone = () => Tone.Ok
            };

            var stateOfflineRow = new InfoSetting("state-offline", "Status")
            {
                Key = "state-offline",
                VisibleWhen = () => _viewModel.StateKey == ExternalControlStateKey.StateOffline,
                Value = () => ExternalControlViewModel.StateOfflineText,
                Tone = () => Tone.Warning
            };

            var portRow = new NumberSetting("listen-port", "Listening port")
            {
                Description = "TCP port for direct TLS 1.2/1.3 connections (1024-65535). Forward this port on your router for remote access.",
                Minimum = 1024,
                Maximum = 65535,
                Increment = 1,
                Read = () => _viewModel.ListenPort >= 1024 ? _viewModel.ListenPort : 47831,
                Write = port =>
                {
                    ExternalControlActionResult res = _viewModel.SetListenPort(port);
                    if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                    {
                        _window?.Session.Notify(res.Message, Tone.Warning);
                    }
                },
                DefaultValue = () => 47831
            };

            var bindRow = new TextSetting("bind-address", "Bind address")
            {
                Placeholder = RemoteBridgeConfig.DefaultBindAddress,
                Monospace = true,
                LtrValue = true,
                Description = "Local interface address to listen on (127.0.0.1 for local only, or 0.0.0.0 for LAN/forwarded port).",
                Read = () => _viewModel.BindAddress,
                Write = val =>
                {
                    ExternalControlActionResult res = _viewModel.SetNetworkAddresses(val, _viewModel.PublicHost, _viewModel.LanAddress);
                    if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                    {
                        _window?.Session.Notify(res.Message, Tone.Warning);
                    }
                }
            };

            var publicHostRow = new TextSetting("public-host", "Static IP or hostname")
            {
                Placeholder = "home.example.net",
                Monospace = true,
                LtrValue = true,
                Description = "Optional dedicated static IP or hostname included in the TLS certificate and pairing QR.",
                Read = () => _viewModel.PublicHost,
                Write = val =>
                {
                    ExternalControlActionResult res = _viewModel.SetNetworkAddresses(_viewModel.BindAddress, val, _viewModel.LanAddress);
                    if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                    {
                        _window?.Session.Notify(res.Message, Tone.Warning);
                    }
                }
            };

            var lanRow = new TextSetting("lan-address", "LAN address")
            {
                Placeholder = "192.168.1.20",
                Monospace = true,
                LtrValue = true,
                Description = "Optional home network address included in the TLS certificate and pairing QR.",
                Read = () => _viewModel.LanAddress,
                Write = val =>
                {
                    ExternalControlActionResult res = _viewModel.SetNetworkAddresses(_viewModel.BindAddress, _viewModel.PublicHost, val);
                    if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                    {
                        _window?.Session.Notify(res.Message, Tone.Warning);
                    }
                }
            };

            var certFpRow = new InfoSetting("tls-fingerprint", "TLS certificate fingerprint")
            {
                Value = () => _viewModel.CertFingerprintDisplay,
                Monospace = true,
                LtrValue = true,
                IsData = true,
                Command = new KitCommand("copy-cert-fingerprint", "Copy", ctx =>
                {
                    string fp = _viewModel.CertSha256Fingerprint;
                    if (fp.Length == 0)
                    {
                        ctx.Session.Notify("No TLS certificate fingerprint yet.", Tone.Neutral);
                        return Task.CompletedTask;
                    }
                    CopyTextToClipboard(fp, "Fingerprint copied to clipboard.", ctx.Session);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Description = "Copy SHA-256 certificate fingerprint."
                }
            };

            var connsRow = new InfoSetting("active-connections", "Connections")
            {
                Value = () => _viewModel.ActiveConnectionsLine,
                IsData = true
            };

            var driveRow = new InfoSetting("drive-fallback", "Offline Drive fallback")
            {
                Value = () => _viewModel.DriveFallbackLine,
                Description = "Read-only status of the existing Drive ticket-inbox spool used while this PC sleeps."
            };

            return new SettingGroup("t1", "This device")
            {
                InitiallyOpen = !_viewModel.IsPersonalMode,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    listenSwitch,
                    stateOffRow,
                    stateReadyRow,
                    stateOfflineRow,
                    portRow,
                    bindRow,
                    publicHostRow,
                    lanRow,
                    certFpRow,
                    connsRow,
                    driveRow
                },
                HeaderCommands = new[]
                {
                    new KitCommand("rotate-cert", "Rotate certificate", ctx =>
                    {
                        ExternalControlActionResult res = _viewModel.RotateCertificate();
                        ctx.Session.Notify(res.Message, res.Succeeded ? Tone.Ok : Tone.Warning);
                        return ctx.Session.RefreshAsync();
                    })
                    {
                        Glyph = "action.refresh",
                        Place = CommandPlace.More,
                        Description = "Generate a new self-signed ECDSA P-256 TLS certificate."
                    }
                }
            };
        }

        private SettingGroup BuildT2Group()
        {
            return new SettingGroup("t2", "Waiting for your answer")
            {
                InitiallyOpen = true,
                Collapsible = false,
                HideWhenEmpty = true,
                VisibleWhen = () => _viewModel.HasPendingConsents && (!_viewModel.IsPersonalMode || _viewModel.HasUnmarkedDevices),
                DynamicRows = () =>
                {
                    IReadOnlyList<ExternalControlPendingConsentItem> items = _viewModel.PendingConsents;
                    if (items.Count == 0) return Array.Empty<SettingBase>();

                    var rows = new SettingBase[items.Count];
                    for (int i = 0; i < items.Count; i++)
                    {
                        ExternalControlPendingConsentItem item = items[i];
                        string consentId = item.ConsentId;
                        string detail = item.Title;
                        if (!string.IsNullOrEmpty(item.RedactedArgsSummary))
                        {
                            detail = detail + " (" + item.RedactedArgsSummary + ")";
                        }
                        detail = detail + " | " + item.PromptKind + " | " + item.PromptCountdown;

                        rows[i] = new ActionSetting("t2-consent-" + consentId, item.PromptTitle)
                        {
                            Description = detail,
                            Commands = new[]
                            {
                                new KitCommand("allow", "Allow", ctx =>
                                {
                                    _viewModel.AllowPendingConsent(consentId);
                                    return ctx.Session.RefreshAsync();
                                })
                                {
                                    Glyph = "status.ok",
                                    Rank = CommandRank.Normal,
                                    Description = "Allow this pending command."
                                },
                                new KitCommand("decline", "Decline", ctx =>
                                {
                                    _viewModel.DeclinePendingConsent(consentId);
                                    return ctx.Session.RefreshAsync();
                                })
                                {
                                    Glyph = "nav.close",
                                    Rank = CommandRank.Primary,
                                    Description = "Decline this pending command."
                                }
                            }
                        };
                    }
                    return rows;
                }
            };
        }

        private SettingGroup BuildT3Group()
        {
            var accessTable = new ChoiceTableSetting("t3-table", "Command access")
            {
                Key = "t3-table",
                VisibleWhen = () => _viewModel.IsListeningEnabled && _viewModel.Devices.Count > 0,
                Read = BuildChoiceTableData,
                SelectCell = HandleTableCellSelectionAsync
            };

            return new SettingGroup("t3", "Who can control this device")
            {
                InitiallyOpen = true,
                Collapsible = true,
                VisibleWhen = () => !_viewModel.IsPersonalMode,
                DynamicRows = () => BuildT3Rows(accessTable)
            };
        }

        private SettingBase[] BuildT3Rows(ChoiceTableSetting accessTable)
        {
            if (!_viewModel.IsListeningEnabled)
            {
                return new SettingBase[]
                {
                    new InfoSetting("t3-off", "Access")
                    {
                        Key = "t3-off",
                        Value = () => "Turn on listening to choose devices."
                    }
                };
            }

            var rows = new List<SettingBase>();
            rows.Add(new ActionSetting("pair-new-device", "Pair New Device..")
            {
                Description = "Generate a single-use 120 s pairing token and QR code for your phone.",
                Commands = new[]
                {
                    new KitCommand("pair-new-device", "Pair New Device..", ctx =>
                    {
                        ExternalControlActionResult res = _viewModel.StartPairing(RemotePairingService.DefaultTtlSeconds);
                        if (!res.Succeeded && !string.IsNullOrWhiteSpace(res.Message))
                        {
                            ctx.Session.Notify(res.Message, Tone.Warning);
                        }
                        return ctx.Session.RefreshAsync();
                    })
                    {
                        Glyph = "action.add",
                        Rank = CommandRank.Normal
                    }
                }
            });

            ExternalControlPairingView? pairing = _viewModel.ActivePairing;
            if (pairing != null)
            {
                rows.Add(new CustomSetting("pairing-qr", "Scan QR code")
                {
                    Arrangement = CustomRowArrangement.Wide,
                    Description = "Scan with the companion app to pair with pinned TLS certificate fingerprint.",
                    Create = () =>
                    {
                        var element = new QrCodeVisualElement(_paletteResolver);
                        element.SetMatrix(_viewModel.ActivePairing?.QrMatrix);
                        _qrElement = element;
                        return element;
                    }
                });

                rows.Add(new InfoSetting("pairing-token", "One-time token")
                {
                    Monospace = true,
                    LtrValue = true,
                    IsData = true,
                    Value = () =>
                    {
                        ExternalControlPairingView? active = _viewModel.ActivePairing;
                        if (active == null) return "Expired";
                        return active.Token + " (expires in " + active.RemainingSeconds.ToString(CultureInfo.InvariantCulture) + " s)";
                    }
                });

                rows.Add(new ActionSetting("pairing-actions", "Pairing actions")
                {
                    Commands = new[]
                    {
                        new KitCommand("copy-pairing-token", "Copy token", ctx =>
                        {
                            ExternalControlPairingView? active = _viewModel.ActivePairing;
                            if (active != null) CopyTextToClipboard(active.Token, "Pairing token copied.", ctx.Session);
                            return Task.CompletedTask;
                        }) { Glyph = "action.copy" },
                        new KitCommand("copy-pairing-uri", "Copy pairing link", ctx =>
                        {
                            ExternalControlPairingView? active = _viewModel.ActivePairing;
                            if (active != null) CopyTextToClipboard(active.PairingUri, "Pairing link copied.", ctx.Session);
                            return Task.CompletedTask;
                        }) { Glyph = "action.copy" },
                        new KitCommand("cancel-pairing", "Cancel pairing", ctx =>
                        {
                            _viewModel.CancelPairing();
                            return ctx.Session.RefreshAsync();
                        }) { Glyph = "nav.close" }
                    }
                });
            }

            IReadOnlyList<ExternalControlDeviceSummary> deviceList = _viewModel.Devices;
            if (deviceList.Count == 0)
            {
                rows.Add(new InfoSetting("t3-empty", "Paired devices")
                {
                    Key = "t3-empty",
                    Value = () => "No other device is paired yet. Click Pair New Device.. to add one."
                });
                return rows.ToArray();
            }

            rows.Add(new ChoiceSetting("t3-for", "Set up for")
            {
                Key = "t3-for",
                Style = ChoiceStyle.DropDown,
                Choices = () => BuildDeviceChoices(),
                Read = () => _viewModel.SelectedTargetId,
                Write = id => _viewModel.SelectTarget(id),
                DefaultValue = () => ExternalControlViewModel.AllDevicesPickerId
            });

            string selectedId = _viewModel.SelectedTargetId;
            if (!string.Equals(selectedId, ExternalControlViewModel.AllDevicesPickerId, StringComparison.Ordinal))
            {
                ExternalControlDeviceSummary? dev = deviceList.FirstOrDefault(
                    d => string.Equals(d.DeviceId, selectedId, StringComparison.Ordinal));
                if (dev != null)
                {
                    string devId = dev.DeviceId;
                    rows.Add(new ActionSetting("device-revoke", dev.DeviceName)
                    {
                        Description = dev.StatusBadge + " | " + dev.SummaryLabel + " | Key: " + dev.KeyFingerprintShort,
                        Commands = new[]
                        {
                            new KitCommand("revoke", "Revoke", ctx =>
                            {
                                ExternalControlActionResult res = _viewModel.RevokeDevice(devId);
                                ctx.Session.Notify(res.Message, res.Succeeded ? Tone.Ok : Tone.Warning);
                                return ctx.Session.RefreshAsync();
                            })
                            {
                                Glyph = "action.delete",
                                Rank = CommandRank.Destructive,
                                Description = "Immediately revoke this device and drop its live stream."
                            }
                        }
                    });
                }
            }

            rows.Add(new ActionSetting("risk-presets", "Quick presets")
            {
                Description = "Apply a permission tier preset to the selected device(s).",
                Commands = new[]
                {
                    new KitCommand("bulk-none", "No Access", async ctx =>
                    {
                        await ApplyGrantChangeWithConfirmAsync(_viewModel.ApplyRiskPreset(ExternalControlRiskPreset.NoAccess), () => _viewModel.ApplyRiskPreset(ExternalControlRiskPreset.NoAccess, true), ctx.Session).ConfigureAwait(false);
                    }),
                    new KitCommand("bulk-safe", "Read-only", async ctx =>
                    {
                        await ApplyGrantChangeWithConfirmAsync(_viewModel.ApplyRiskPreset(ExternalControlRiskPreset.ReadOnly), () => _viewModel.ApplyRiskPreset(ExternalControlRiskPreset.ReadOnly, true), ctx.Session).ConfigureAwait(false);
                    }),
                    new KitCommand("preset-everyday", "Everyday Control", async ctx =>
                    {
                        await ApplyGrantChangeWithConfirmAsync(_viewModel.ApplyRiskPreset(ExternalControlRiskPreset.EverydayControl), () => _viewModel.ApplyRiskPreset(ExternalControlRiskPreset.EverydayControl, true), ctx.Session).ConfigureAwait(false);
                    }),
                    new KitCommand("bulk-always", "High-Risk Control", async ctx =>
                    {
                        await ApplyGrantChangeWithConfirmAsync(_viewModel.ApplyRiskPreset(ExternalControlRiskPreset.HighRiskControl), () => _viewModel.ApplyRiskPreset(ExternalControlRiskPreset.HighRiskControl, true), ctx.Session).ConfigureAwait(false);
                    })
                }
            });

            if (_viewModel.CanUndo)
            {
                rows.Add(new ActionSetting("bulk-done", _viewModel.UndoSummary)
                {
                    Key = "bulk-done",
                    Commands = new[]
                    {
                        new KitCommand("undo", "Put it back", ctx =>
                        {
                            ExternalControlActionResult res = _viewModel.UndoLastGrantChange();
                            ctx.Session.Notify(res.Message, res.Succeeded ? Tone.Ok : Tone.Warning);
                            return ctx.Session.RefreshAsync();
                        })
                    }
                });
            }

            rows.Add(accessTable);
            return rows.ToArray();
        }

        private ChoiceItem[] BuildDeviceChoices()
        {
            IReadOnlyList<ExternalControlDeviceSummary> deviceList = _viewModel.Devices;
            var items = new List<ChoiceItem>(deviceList.Count + 1);
            items.Add(new ChoiceItem(
                ExternalControlViewModel.AllDevicesPickerId,
                string.Format(CultureInfo.InvariantCulture, "All devices ({0})", deviceList.Count))
            {
                AutomationId = ExternalControlViewModel.AllDevicesPickerId
            });

            for (int i = 0; i < deviceList.Count; i++)
            {
                ExternalControlDeviceSummary dev = deviceList[i];
                items.Add(new ChoiceItem(
                    dev.DeviceId,
                    dev.DeviceName + " - " + dev.StatusBadge + " - " + dev.SummaryLabel)
                {
                    AutomationId = "device." + (i + 1).ToString(CultureInfo.InvariantCulture)
                });
            }
            return items.ToArray();
        }

        private ChoiceTableData BuildChoiceTableData()
        {
            return BuildChoiceTableDataForGroups(_viewModel.GetVerbGroups());
        }

        private static ChoiceTableData BuildChoiceTableDataForGroups(IReadOnlyList<ExternalControlVerbGroup> vmGroups)
        {
            var columns = new ChoiceTableColumn[]
            {
                new ChoiceTableColumn("none", "Never", "No access") { AutomationId = "col-none" },
                new ChoiceTableColumn("ask", "Ask", "Ask each time") { AutomationId = "col-ask" },
                new ChoiceTableColumn("always", "Always", "Always allow") { AutomationId = "col-always" }
            };

            var groups = new List<ChoiceTableGroup>(vmGroups.Count);
            foreach (ExternalControlVerbGroup vg in vmGroups)
            {
                var tableRows = new List<ChoiceTableRow>(vg.Rows.Count);
                foreach (ExternalControlVerbRow vr in vg.Rows)
                {
                    tableRows.Add(new ChoiceTableRow(vr.RowId, vr.Caption)
                    {
                        SelectedColumnId = vr.SelectedColumnId,
                        Badge = vr.Badge,
                        BadgeTone = vr.IsMixed ? Tone.Warning : (vr.IsConfirmDevice ? Tone.Info : Tone.Neutral),
                        UnavailableColumns = vr.IsConfirmDevice ? new[] { "always" } : Array.Empty<string>(),
                        AutomationId = vr.AutomationId,
                        CellIdPrefix = vr.CellIdPrefix,
                        IsEnabled = true
                    });
                }

                groups.Add(new ChoiceTableGroup(vg.RiskClass, vg.Caption)
                {
                    SelectedColumnId = vg.SelectedColumnId,
                    Badge = vg.Badge,
                    BadgeTone = vg.IsMixed ? Tone.Warning : Tone.Neutral,
                    Selectable = true,
                    IsEnabled = true,
                    AutomationId = vg.AutomationId,
                    CellIdPrefix = vg.CellIdPrefix,
                    Rows = tableRows.ToArray()
                });
            }

            return new ChoiceTableData
            {
                CaptionHeading = "Command",
                CaptionHeadingAutomationId = "col-command",
                Columns = columns,
                Groups = groups.ToArray(),
                EmptyText = "No remote commands available."
            };
        }

        private async Task HandleTableCellSelectionAsync(ChoiceTableSelection selection)
        {
            if (!ExternalControlViewModel.TryColumnIdToLevel(selection.ColumnId, out RemoteGrantLevel level))
            {
                return;
            }

            if (selection.IsGroup)
            {
                ExternalControlGrantChangeResult first = _viewModel.SetClassGrant(selection.GroupId, level, elevationConfirmed: false);
                await ApplyGrantChangeWithConfirmAsync(
                    first,
                    () => _viewModel.SetClassGrant(selection.GroupId, level, elevationConfirmed: true),
                    selection.Session).ConfigureAwait(false);
            }
            else
            {
                ExternalControlGrantChangeResult first = _viewModel.SetVerbGrant(selection.RowId, level, elevationConfirmed: false);
                await ApplyGrantChangeWithConfirmAsync(
                    first,
                    () => _viewModel.SetVerbGrant(selection.RowId, level, elevationConfirmed: true),
                    selection.Session).ConfigureAwait(false);
            }
        }

        private async Task HandleDeviceTableCellSelectionAsync(string deviceId, ChoiceTableSelection selection)
        {
            if (!ExternalControlViewModel.TryColumnIdToLevel(selection.ColumnId, out RemoteGrantLevel level))
            {
                return;
            }

            if (selection.IsGroup)
            {
                ExternalControlGrantChangeResult first = _viewModel.SetClassGrantForDevice(deviceId, selection.GroupId, level, elevationConfirmed: false);
                await ApplyGrantChangeWithConfirmAsync(
                    first,
                    () => _viewModel.SetClassGrantForDevice(deviceId, selection.GroupId, level, elevationConfirmed: true),
                    selection.Session).ConfigureAwait(false);
            }
            else
            {
                ExternalControlGrantChangeResult first = _viewModel.SetVerbGrantForDevice(deviceId, selection.RowId, level, elevationConfirmed: false);
                await ApplyGrantChangeWithConfirmAsync(
                    first,
                    () => _viewModel.SetVerbGrantForDevice(deviceId, selection.RowId, level, elevationConfirmed: true),
                    selection.Session).ConfigureAwait(false);
            }
        }

        private async Task ApplyGrantChangeWithConfirmAsync(
            ExternalControlGrantChangeResult firstAttempt,
            Func<ExternalControlGrantChangeResult> confirmedAction,
            IPageSession session)
        {
            if (firstAttempt.NeedsConfirmation && firstAttempt.Confirmation != null)
            {
                ExternalControlElevationPrompt prompt = firstAttempt.Confirmation;
                var dialog = new QuestionDialog("always-confirm", prompt.Title, prompt.Body)
                {
                    Severity = Tone.Warning,
                    HelpSurface = HelpSurfaceId,
                    Answers = new[]
                    {
                        new DialogAnswer("cancel", prompt.CancelButtonLabel, AnswerRole.Cancel) { IsDefault = true },
                        new DialogAnswer("always", prompt.ConfirmButtonLabel, AnswerRole.Affirmative)
                    }
                };

                DialogOutcome outcome = await session.ShowAsync(dialog).ConfigureAwait(false);
                if (!outcome.IsAffirmative)
                {
                    await session.RefreshAsync().ConfigureAwait(false);
                    return;
                }

                ExternalControlGrantChangeResult applied = confirmedAction();
                if (!applied.Applied && !string.IsNullOrWhiteSpace(applied.ErrorMessage))
                {
                    session.Notify(applied.ErrorMessage, Tone.Danger);
                }
                else if (string.Equals(applied.Reason, "confirm-device-capped-at-ask", StringComparison.Ordinal))
                {
                    session.Notify("This command always asks on this device and cannot be set to Always.", Tone.Info);
                }
                await session.RefreshAsync().ConfigureAwait(false);
                return;
            }

            if (!firstAttempt.Applied && !string.IsNullOrWhiteSpace(firstAttempt.ErrorMessage))
            {
                session.Notify(firstAttempt.ErrorMessage, Tone.Danger);
            }
            else if (string.Equals(firstAttempt.Reason, "confirm-device-capped-at-ask", StringComparison.Ordinal))
            {
                session.Notify("This command always asks on this device and cannot be set to Always.", Tone.Info);
            }
            await session.RefreshAsync().ConfigureAwait(false);
        }

        private SettingGroup BuildT4Group()
        {
            IReadOnlyList<ExternalControlVerbGroup> accepted = _viewModel.GetAcceptedCommandGroups();
            var rows = new List<SettingBase>();
            foreach (ExternalControlVerbGroup group in accepted)
            {
                string summary = string.Join(", ", group.Rows.Select(r =>
                    r.IsConfirmDevice ? r.Caption + " (" + ExternalControlViewModel.AsksHereLabel + ")" : r.Caption));
                rows.Add(new InfoSetting(group.AcceptedAutomationId, group.Caption)
                {
                    Key = group.AcceptedAutomationId,
                    Value = () => summary
                });
            }

            return new SettingGroup("t4", "Commands this program accepts")
            {
                InitiallyOpen = false,
                Collapsible = true,
                Rows = rows.ToArray()
            };
        }

        private SettingGroup BuildT5Group()
        {
            return new SettingGroup("t5", "Recent requests")
            {
                InitiallyOpen = true,
                Collapsible = true,
                DynamicRows = BuildT5Rows,
                HeaderCommands = new[]
                {
                    new KitCommand("open-log", "Open the full log", async ctx =>
                    {
                        if (_openLogAction != null)
                        {
                            _openLogAction();
                            return;
                        }
                        var dlg = new ReportDialog("open-log", "External control audit log", "Recent remote and local setup requests.")
                        {
                            Width = DialogWidth.Wide,
                            HelpSurface = HelpSurfaceId,
                            Source = (sink, _) =>
                            {
                                sink.Add(new ReportSection("Audit log", new[]
                                {
                                    new ReportLine("Entries", _viewModel.GetFullAuditText(200)) { LabelAbove = true }
                                }));
                                return Task.CompletedTask;
                            },
                            CopyText = () => _viewModel.GetFullAuditText(200),
                            CopiedLine = "Audit log copied to clipboard.",
                            CopyFailedLine = "Could not copy audit log."
                        };
                        await ctx.Session.ShowAsync(dlg).ConfigureAwait(false);
                    })
                    {
                        Glyph = "action.report",
                        Place = CommandPlace.Bar,
                        Description = "Open the full local audit log."
                    }
                }
            };
        }

        private SettingBase[] BuildT5Rows()
        {
            var rows = new List<SettingBase>
            {
                new TextSetting("t5-filter", "Filter log")
                {
                    Placeholder = "Filter by device, command, or outcome..",
                    Read = () => _viewModel.AuditFilterText,
                    Write = text => _viewModel.SetAuditFilter(text)
                },
                new ChoiceSetting("t5-outcome", "Outcome")
                {
                    Style = ChoiceStyle.DropDown,
                    Choices = () => new[]
                    {
                        new ChoiceItem("all", "All outcomes"),
                        new ChoiceItem("done", "done"),
                        new ChoiceItem("notpermitted", "not allowed"),
                        new ChoiceItem("declined", "declined"),
                        new ChoiceItem("refused", "refused"),
                        new ChoiceItem("sealedfailed", "could not be opened"),
                        new ChoiceItem("failed", "failed")
                    },
                    Read = () => _viewModel.AuditOutcomeFilter,
                    Write = outcome => _viewModel.SetAuditFilter(_viewModel.AuditFilterText, outcome),
                    DefaultValue = () => ExternalControlViewModel.AllOutcomeFilter
                }
            };

            IReadOnlyList<ExternalControlAuditRow> entries = _viewModel.AuditEntries;
            if (entries.Count == 0)
            {
                rows.Add(new InfoSetting("t5-empty", "Requests")
                {
                    Key = "t5-empty",
                    Value = () => "No requests yet."
                });
                return rows.ToArray();
            }

            for (int i = 0; i < entries.Count; i++)
            {
                ExternalControlAuditRow entry = entries[i];
                Tone tone = entry.Outcome switch
                {
                    RemoteOutcome.Done => Tone.Ok,
                    RemoteOutcome.NotPermitted or RemoteOutcome.Refused or RemoteOutcome.Declined => Tone.Warning,
                    RemoteOutcome.SealedFailed or RemoteOutcome.Failed => Tone.Danger,
                    _ => Tone.Neutral
                };
                rows.Add(new InfoSetting("t5-row-" + (i + 1).ToString(CultureInfo.InvariantCulture), entry.OutcomeWord)
                {
                    Monospace = true,
                    Value = () => entry.FormattedLine,
                    Tone = () => tone
                });
            }
            return rows.ToArray();
        }

        private StatusLine BuildStatusLine()
        {
            Tone tone = _viewModel.StateKey switch
            {
                ExternalControlStateKey.StateReady => Tone.Ok,
                ExternalControlStateKey.StateOffline => Tone.Warning,
                _ => Tone.Neutral
            };
            string text = _viewModel.StateLine;
            if (!string.IsNullOrWhiteSpace(_viewModel.LastError))
            {
                text = text + " | " + _viewModel.LastError;
                tone = Tone.Warning;
            }
            return new StatusLine { Tone = tone, Text = text };
        }

        private static void CopyTextToClipboard(string text, string successMessage, IPageSession session)
        {
            try
            {
                Clipboard.SetText(text);
                session.Notify(successMessage, Tone.Ok);
            }
            catch (Exception ex)
            {
                session.Notify("Could not copy to clipboard: " + ex.Message, Tone.Warning);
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
    }

    internal sealed class QrCodeVisualElement : FrameworkElement
    {
        private readonly RichSurfacePaletteResolver _resolver;
        private QrCodeMatrix? _matrix;
        private bool _subscribed;

        public QrCodeVisualElement(RichSurfacePaletteResolver resolver, string automationId = "pairing-qr")
        {
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            AutomationProperties.SetAutomationId(this, string.IsNullOrWhiteSpace(automationId) ? "pairing-qr" : automationId);
            AutomationProperties.SetName(this, "Pairing QR code");
            SnapsToDevicePixels = true;
            MinWidth = 180;
            MinHeight = 180;
            MaxWidth = 280;
            MaxHeight = 280;
            HorizontalAlignment = HorizontalAlignment.Left;
            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
        }

        public void SetMatrix(QrCodeMatrix? matrix)
        {
            _matrix = matrix;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            double side = 220;
            if (!double.IsInfinity(availableSize.Width) && availableSize.Width > 0)
            {
                side = Math.Min(side, Math.Max(140, availableSize.Width));
            }
            return new Size(side, side);
        }

        protected override void OnRender(DrawingContext dc)
        {
            base.OnRender(dc);
            if (_matrix == null || _matrix.TotalSize <= 0) return;

            bool isDark = _resolver.Host.Palette().IsDark;
            bool isHighContrast = _resolver.Host.Palette().IsHighContrast;
            string bgRole;
            string fgRole;
            if (isHighContrast)
            {
                bgRole = "SurfaceWindow";
                fgRole = "TextPrimary";
            }
            else if (isDark)
            {
                // Keep quiet zone light and modules dark in Dark theme so phone cameras scan reliably.
                bgRole = "TextPrimary";
                fgRole = "SurfaceWindow";
            }
            else
            {
                bgRole = "SurfaceRaised";
                fgRole = "TextPrimary";
            }

            Brush? bgBrush = _resolver.ResolveBrush(this, bgRole);
            Brush? fgBrush = _resolver.ResolveBrush(this, fgRole);
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, _resolver.ResolveMetric("Border", 1.0)));

            double side = Math.Min(ActualWidth, ActualHeight);
            if (side <= 2) return;

            dc.DrawRectangle(bgBrush, borderPen, new Rect(0, 0, side, side));
            int total = _matrix.TotalSize;
            double moduleSize = side / total;

            for (int row = 0; row < total; row++)
            {
                for (int col = 0; col < total; col++)
                {
                    if (!_matrix.GetModuleWithQuietZone(row, col)) continue;
                    var rect = new Rect(col * moduleSize, row * moduleSize, moduleSize + 0.25, moduleSize + 0.25);
                    dc.DrawRectangle(fgBrush, null, rect);
                }
            }
        }

        private void OnLoaded(object sender, RoutedEventArgs e)
        {
            if (_subscribed) return;
            _subscribed = true;
            _resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            if (!_subscribed) return;
            _subscribed = false;
            _resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(InvalidateVisual));
        }
    }
}
