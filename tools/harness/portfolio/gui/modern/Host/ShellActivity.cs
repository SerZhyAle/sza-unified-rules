#nullable enable
using System;
using System.Windows;
using System.Windows.Threading;
using PQShell.Modern.Notifications;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Whether anybody is looking at the panel. A window that is minimized or hidden in the tray reads nothing for
    /// its own sake: WPF still calls it visible when minimized and its timers go on ticking, so every periodic read
    /// asks here first. Without <see cref="Watch"/> (tests, headless host) the panel counts as on screen.
    /// </summary>
    public static class ShellActivity
    {
        private static volatile bool _onScreen = true;
        private static DispatcherTimer? _timer;

        public static bool OnScreen => _onScreen;

        /// <summary>True while a paired phone is served: it needs data with no window.</summary>
        public static Func<bool> RemoteReader { get; set; } = () => false;

        /// <summary>True while desktop notifications are on: they report most of all with no window.</summary>
        public static Func<bool> AlertReader { get; set; } = () => false;

        /// <summary>A gate for one background feed, see <see cref="FeedDue"/>.</summary>
        public static Func<bool> Feed(TimeSpan hiddenEvery)
        {
            long lastTick = 0;
            return () => FeedDue(ref lastTick, hiddenEvery);
        }

        public static void Watch(Dispatcher dispatcher)
        {
            if (_timer != null) return;
            _timer = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => Look(), dispatcher);
        }

        private static void Look()
        {
            Application? app = Application.Current;
            if (app == null) return;
            bool seen = false;
            foreach (Window window in app.Windows)
            {
                if (window.IsVisible && window.WindowState != WindowState.Minimized)
                {
                    seen = true;
                    break;
                }
            }
            _onScreen = seen;
        }

        /// <summary>
        /// For a background feed: every tick while on screen; with no window once per <paramref name="hiddenEvery"/>
        /// for a phone, slower for notifications alone, and nothing at all without either.
        /// </summary>
        public static bool FeedDue(ref long lastTick, TimeSpan hiddenEvery)
        {
            if (_onScreen) return true;
            TimeSpan? pace = PanelNotificationService.HiddenFeedPace(RemoteReader(), AlertReader(), hiddenEvery);
            if (pace == null) return false;
            long now = Environment.TickCount64;
            if (now - lastTick < (long)pace.Value.TotalMilliseconds) return false;
            lastTick = now;
            return true;
        }
    }
}
