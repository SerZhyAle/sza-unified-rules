#nullable enable
using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace PQShell.Modern.Data
{
    /// <summary>
    /// The phone-ticket inbox watcher (watch-inbox.ps1) is a separate process; its machine-wide mutex tells
    /// whether it runs. Root and mutex name mirror lib/inbox-spool.ps1.
    /// </summary>
    public static class InboxWatcherProbe
    {
        public static string ResolveRoot()
        {
            string? root = Environment.GetEnvironmentVariable("SZA_INBOX_ROOT");
            if (string.IsNullOrWhiteSpace(root))
            {
                root = @"C:\GD\SZA\ticket-inbox";
            }
            return Path.GetFullPath(root).TrimEnd('\\', '/');
        }

        public static string LockName(string root)
        {
            byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(root.ToUpperInvariant()));
            return @"Global\SZA-inbox-watcher-" + Convert.ToHexString(hash).Substring(0, 16);
        }

        public static bool IsRunning()
        {
            try
            {
                if (!Mutex.TryOpenExisting(LockName(ResolveRoot()), out Mutex? held))
                {
                    return false;
                }
                held.Dispose();
                return true;
            }
            catch (UnauthorizedAccessException)
            {
                // The mutex exists, owned by another security context.
                return true;
            }
        }

        /// <summary>Starts the watcher without a window, as its scheduled task does. False: script not found.</summary>
        public static bool TryStart(string pqScriptPath)
        {
            string script = Path.Combine(Path.GetDirectoryName(pqScriptPath) ?? string.Empty, "watch-inbox.ps1");
            if (!File.Exists(script))
            {
                return false;
            }

            var start = new ProcessStartInfo("pwsh") { UseShellExecute = false, CreateNoWindow = true };
            start.ArgumentList.Add("-NoProfile");
            start.ArgumentList.Add("-File");
            start.ArgumentList.Add(script);
            using Process? process = Process.Start(start);
            return process != null;
        }
    }
}
