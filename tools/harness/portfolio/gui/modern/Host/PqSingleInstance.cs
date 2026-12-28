#nullable enable
// One panel per portfolio root: a hidden panel is found by the next launch, which asks it to show itself or to quit
// instead of starting a second tray icon and a second phone listener.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Threading;

namespace PQShell.Modern.Host
{
    public sealed class PqSingleInstance : IDisposable
    {
        private readonly Mutex _mutex;
        private readonly EventWaitHandle _show;
        private readonly EventWaitHandle _quit;
        private readonly string _pageRequest;
        private RegisteredWaitHandle? _showWait;
        private RegisteredWaitHandle? _quitWait;

        private PqSingleInstance(string portfolioRoot)
        {
            string full = Path.GetFullPath(portfolioRoot).TrimEnd('\\', '/').ToUpperInvariant();
            string name = @"Local\sza-pqshell-modern-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(full)), 0, 8);
            _mutex = new Mutex(false, name, out bool createdNew);
            IsFirst = createdNew;
            _show = new EventWaitHandle(false, EventResetMode.AutoReset, name + "-show");
            _quit = new EventWaitHandle(false, EventResetMode.AutoReset, name + "-quit");
            _pageRequest = Path.Combine(portfolioRoot, "pqshell-show.request");
        }

        public static PqSingleInstance Open(string portfolioRoot) => new PqSingleInstance(portfolioRoot);

        public bool IsFirst { get; }

        public void RequestShow(string? page)
        {
            if (!string.IsNullOrWhiteSpace(page))
            {
                try
                {
                    File.WriteAllText(_pageRequest, page);
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                    // The window still comes to the front, on the page it already shows.
                }
            }
            // Windows lets the running panel take the foreground only when the launched process hands it over.
            AllowSetForegroundWindow(-1);
            _show.Set();
        }

        public void RequestQuit() => _quit.Set();

        public void Listen(Dispatcher dispatcher, Action<string?> show, Action quit)
        {
            _showWait = ThreadPool.RegisterWaitForSingleObject(
                _show,
                (_, _) => dispatcher.BeginInvoke(new Action(() => show(TakePageRequest()))),
                null,
                Timeout.Infinite,
                executeOnlyOnce: false);
            _quitWait = ThreadPool.RegisterWaitForSingleObject(
                _quit,
                (_, _) => dispatcher.BeginInvoke(quit),
                null,
                Timeout.Infinite,
                executeOnlyOnce: false);
        }

        public void Dispose()
        {
            _showWait?.Unregister(null);
            _quitWait?.Unregister(null);
            _show.Dispose();
            _quit.Dispose();
            _mutex.Dispose();
        }

        private string? TakePageRequest()
        {
            try
            {
                if (!File.Exists(_pageRequest))
                {
                    return null;
                }
                string page = File.ReadAllText(_pageRequest).Trim();
                File.Delete(_pageRequest);
                return page;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return null;
            }
        }

        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(int processId);
    }
}
