#nullable enable
// The panel's notification-area icon. The window hides there on close and on minimize, so the phone bridge keeps
// running; the icon shows whether the phone can be answered and its menu jumps straight to any page.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    public sealed class PqTrayController : IDisposable
    {
        private const int IconSide = 32;
        private static readonly TimeSpan PaintEvery = TimeSpan.FromSeconds(3);
        private static readonly TimeSpan RereadEvery = TimeSpan.FromSeconds(30);

        private readonly ModernShellWindow _shell;
        private readonly KitWindow _window;
        private readonly KitTrayIcon _tray;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly DispatcherTimer _timer;
        private readonly PqNotificationPresenter _notifications;
        private DateTime _readAt = DateTime.UtcNow;
        private string _painted = string.Empty;
        private bool _exitRequested;
        private bool _disposed;

        public PqTrayController(ModernShellWindow shell, PqKitHost host, KitWindow window)
        {
            _shell = shell ?? throw new ArgumentNullException(nameof(shell));
            _window = window ?? throw new ArgumentNullException(nameof(window));
            _resolver = new RichSurfacePaletteResolver(host ?? throw new ArgumentNullException(nameof(host)));
            _resolver.ThemeOrScaleChanged += OnThemeChanged;

            _tray = new KitTrayIcon
            {
                Commands = BuildCommands,
                DefaultCommandId = "tray.open"
            };
            _tray.Click += OnTrayClick;
            _tray.DoubleClick += OnTrayClick;

            _shell.CloseToTrayPolicy = () => !_exitRequested;
            _window.StateChanged += OnWindowStateChanged;

            _timer = new DispatcherTimer { Interval = PaintEvery };
            _timer.Tick += OnTick;

            Paint();
            _tray.Visible = true;
            _notifications = new PqNotificationPresenter(_shell, host, _tray, _window.Dispatcher);
            _timer.Start();
        }

        /// <summary>Close the panel for real; the close button only hides it.</summary>
        public void Exit()
        {
            _exitRequested = true;
            // A page holding a draft asks before it closes, and that question needs a visible owner.
            _shell.ShowMainWindow();
            _window.Close();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _timer.Stop();
            _timer.Tick -= OnTick;
            _window.StateChanged -= OnWindowStateChanged;
            _resolver.ThemeOrScaleChanged -= OnThemeChanged;
            _resolver.Dispose();
            _notifications.Dispose();
            _tray.Dispose();
        }

        private void OnTrayClick(object? sender, EventArgs e) => _shell.ShowMainWindow();

        private void OnWindowStateChanged(object? sender, EventArgs e)
        {
            if (_window.WindowState == WindowState.Minimized)
            {
                _window.Hide();
            }
        }

        private void OnThemeChanged(object? sender, EventArgs e)
        {
            _painted = string.Empty;
            Paint();
        }

        private void OnTick(object? sender, EventArgs e)
        {
            // Nothing else rereads the portfolio while the window is hidden.
            if (DateTime.UtcNow - _readAt >= RereadEvery)
            {
                _readAt = DateTime.UtcNow;
                _ = _shell.RefreshStatusSnapshotAsync();
            }
            Paint();
        }

        private string PhoneText()
        {
            if (_shell.RemoteBridge.IsListening)
            {
                return "Phone: " + _shell.RemoteBridge.FormatShellStatusBadge();
            }
            return _shell.RemoteBridge.IsEnabled ? "Phone: not listening" : "Phone: off";
        }

        private void Paint()
        {
            if (_disposed)
            {
                return;
            }

            bool listening = _shell.RemoteBridge.IsListening;
            PortfolioStopState stop = _shell.CachedStopState;
            bool held = stop.Paused || stop.GlobalStopPresent;
            string role = !listening && _shell.RemoteBridge.IsEnabled ? "Danger"
                : held ? "Warning"
                : listening ? "Success"
                : "TextMuted";

            string state = stop.GlobalStopPresent ? " | Stopping" : stop.Paused ? " | Paused" : string.Empty;
            _tray.ToolTip = string.Format(
                CultureInfo.InvariantCulture,
                "PQShell - {0} | Workers: {1}{2}",
                PhoneText(),
                _shell.CachedAliveWorkerCount,
                state);

            string key = role + (listening ? "+phone" : string.Empty);
            if (string.Equals(key, _painted, StringComparison.Ordinal))
            {
                return;
            }
            _painted = key;
            using Stream icon = DrawIcon(role, listening);
            _tray.SetIcon(icon);
        }

        // A disc in the state colour; a handset on it means the phone is being answered.
        private Stream DrawIcon(string role, bool listening)
        {
            Brush? fill = _resolver.ResolveBrush(null, role);
            Brush? mark = _resolver.ResolveBrush(null, "SurfaceWindow");

            var visual = new DrawingVisual();
            using (DrawingContext dc = visual.RenderOpen())
            {
                dc.DrawEllipse(fill, null, new Point(16, 16), 15, 15);
                if (listening)
                {
                    dc.DrawRoundedRectangle(mark, null, new Rect(10, 6, 12, 20), 3, 3);
                    dc.DrawRectangle(fill, null, new Rect(12, 9, 8, 12));
                }
            }

            var bitmap = new RenderTargetBitmap(IconSide, IconSide, 96, 96, PixelFormats.Pbgra32);
            bitmap.Render(visual);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var png = new MemoryStream();
            encoder.Save(png);
            byte[] image = png.ToArray();

            // A one-frame .ico: the 6-byte header, one 16-byte directory entry, then the PNG.
            var ico = new MemoryStream();
            var writer = new BinaryWriter(ico);
            writer.Write((ushort)0);
            writer.Write((ushort)1);
            writer.Write((ushort)1);
            writer.Write((byte)IconSide);
            writer.Write((byte)IconSide);
            writer.Write((byte)0);
            writer.Write((byte)0);
            writer.Write((ushort)1);
            writer.Write((ushort)32);
            writer.Write(image.Length);
            writer.Write(22);
            writer.Write(image);
            writer.Flush();
            ico.Position = 0;
            return ico;
        }

        private IReadOnlyList<KitCommand> BuildCommands()
        {
            var commands = new List<KitCommand>
            {
                new KitCommand("tray.open", "Open PQShell", _ => Run(_shell.ShowMainWindow)) { Glyph = "action.open" }
            };

            bool firstPage = true;
            foreach (IPqPanelModule module in _shell.Registry.Modules)
            {
                if (!module.SupportsTabHost)
                {
                    continue;
                }
                string id = module.Id;
                commands.Add(new KitCommand("tray.page." + id, module.Title, _ => Run(() =>
                {
                    _shell.ShowMainWindow();
                    _shell.NavigateToModule(id);
                }))
                {
                    Glyph = module.IconId,
                    StartsGroup = firstPage
                });
                firstPage = false;
            }

            commands.Add(new KitCommand("tray.phone", PhoneText(), _ => Run(() => _shell.OpenExternalControlWindow()))
            {
                Glyph = "status.locked",
                StartsGroup = true
            });

            bool paused = _shell.CachedStopState.Paused;
            commands.Add(new KitCommand("tray.pause", paused ? "Resume workers" : "Pause workers", async _ =>
            {
                if (paused)
                {
                    await _shell.ActionCoordinator.ResumeAsync().ConfigureAwait(true);
                }
                else
                {
                    await _shell.ActionCoordinator.PauseAsync().ConfigureAwait(true);
                }
                await RereadAsync().ConfigureAwait(true);
            })
            {
                Glyph = paused ? "action.play" : "action.pause"
            });
            commands.Add(new KitCommand("tray.stop-all", "Stop all", _ => StopAllAsync("drain"))
            {
                Glyph = "action.stop"
            });
            commands.Add(new KitCommand("tray.abort-all", "Abort all", _ => StopAllAsync("halt"))
            {
                Glyph = "action.stop",
                Confirm = _ => DashboardUiHelpers.BuildStopConfirmDialog(
                    "tray.abort-all.confirm",
                    "Abort all workers",
                    "Abort every worker now? Each running pass is cut off without finishing.",
                    "halt",
                    destructive: true,
                    confirmCaption: "Abort all")
            });

            commands.Add(new KitCommand("tray.exit", "Exit PQShell", _ => Run(Exit)) { StartsGroup = true });
            return commands;
        }

        private async Task StopAllAsync(string level)
        {
            await _shell.ActionCoordinator.StopPortfolioAsync(level).ConfigureAwait(true);
            await RereadAsync().ConfigureAwait(true);
        }

        private async Task RereadAsync()
        {
            _readAt = DateTime.UtcNow;
            await _shell.RefreshStatusSnapshotAsync().ConfigureAwait(true);
            Paint();
        }

        private static Task Run(Action action)
        {
            action();
            return Task.CompletedTask;
        }
    }
}
