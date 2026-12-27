#define TRACE
#nullable enable
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using PQShell.Modern.State;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Thread-safe, size-capped <see cref="TraceListener"/> that appends <see cref="Sza.UiKit"/>
    /// and PQShell.Modern <see cref="Trace.TraceError(string)"/> diagnostics to a dated log file
    /// under the portfolio <c>log/</c> folder so command failures always leave a record on disk.
    /// </summary>
    public sealed class PqTraceLogListener : TraceListener
    {
        public const long DefaultMaxFileBytes = 2L * 1024L * 1024L;
        public const long MinMaxFileBytes = 256L;
        public const string LogFilePrefix = "pqshell-modern-";

        private static readonly object StaticSync = new object();
        private static PqTraceLogListener? _active;

        private readonly object _sync = new object();
        private readonly Func<DateTimeOffset> _utcNowProvider;
        private bool _disposed;

        public PqTraceLogListener(
            string? portfolioRootOverride = null,
            long maxFileBytes = DefaultMaxFileBytes,
            Func<DateTimeOffset>? utcNowProvider = null)
            : base("PqShellModernTraceLog")
        {
            PortfolioRoot = string.IsNullOrWhiteSpace(portfolioRootOverride)
                ? ModernUiStateStore.ResolvePortfolioRoot()
                : Path.GetFullPath(portfolioRootOverride);
            LogDirectory = Path.Combine(PortfolioRoot, "log");
            MaxFileBytes = Math.Max(MinMaxFileBytes, maxFileBytes);
            _utcNowProvider = utcNowProvider ?? (() => DateTimeOffset.UtcNow);
        }

        public string PortfolioRoot { get; }
        public string LogDirectory { get; }
        public long MaxFileBytes { get; }

        public string? LastErrorText { get; private set; }
        public string? LastLogFilePath { get; private set; }

        public static PqTraceLogListener? Active
        {
            get
            {
                lock (StaticSync)
                {
                    return _active;
                }
            }
        }

        public static PqTraceLogListener Install(
            string? portfolioRootOverride = null,
            long maxFileBytes = DefaultMaxFileBytes,
            Func<DateTimeOffset>? utcNowProvider = null)
        {
            var listener = new PqTraceLogListener(portfolioRootOverride, maxFileBytes, utcNowProvider);
            lock (StaticSync)
            {
                if (_active != null && !_active._disposed)
                {
                    Trace.Listeners.Remove(_active);
                }
                Trace.Listeners.Add(listener);
                _active = listener;
            }
            return listener;
        }

        public static string GetLogFileName(DateTimeOffset? utcNow = null)
        {
            DateTimeOffset ts = utcNow ?? DateTimeOffset.UtcNow;
            return $"{LogFilePrefix}{ts.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}.log";
        }

        public static string GetCurrentLogRelativePath(DateTimeOffset? utcNow = null)
        {
            return $"log/{GetLogFileName(utcNow)}";
        }

        public string GetCurrentLogFilePath(DateTimeOffset? utcNow = null)
        {
            return Path.Combine(LogDirectory, GetLogFileName(utcNow ?? _utcNowProvider()));
        }

        public static string FormatCommandFailedMessage(DateTimeOffset? utcNow = null)
        {
            return $"Action failed. See {GetCurrentLogRelativePath(utcNow)} in the portfolio folder for details.";
        }

        public static string FormatExceptionEntry(string commandId, Exception ex, string? context = null)
        {
            if (ex == null)
            {
                throw new ArgumentNullException(nameof(ex));
            }

            string safeId = string.IsNullOrWhiteSpace(commandId) ? "unknown" : commandId.Trim();
            var sb = new StringBuilder();
            sb.Append("Command ").Append(safeId);
            if (!string.IsNullOrWhiteSpace(context))
            {
                sb.Append(" (").Append(context.Trim()).Append(')');
            }
            sb.Append(": ").Append(ex.GetType().FullName ?? ex.GetType().Name)
              .Append(": ").Append(ex.Message);

            if (!string.IsNullOrWhiteSpace(ex.StackTrace))
            {
                sb.AppendLine();
                sb.Append(ex.StackTrace.TrimEnd());
            }

            Exception? inner = ex.InnerException;
            int depth = 0;
            while (inner != null && depth < 4)
            {
                depth++;
                sb.AppendLine();
                sb.Append("InnerException[").Append(depth).Append("]: ")
                  .Append(inner.GetType().FullName ?? inner.GetType().Name)
                  .Append(": ").Append(inner.Message);
                if (!string.IsNullOrWhiteSpace(inner.StackTrace))
                {
                    sb.AppendLine();
                    sb.Append(inner.StackTrace.TrimEnd());
                }
                inner = inner.InnerException;
            }

            return sb.ToString();
        }

        public static void LogException(string commandId, Exception ex, string? context = null)
        {
            if (ex == null)
            {
                return;
            }

            try
            {
                string entry = FormatExceptionEntry(commandId, ex, context);
                Trace.TraceError("{0}", entry);
            }
            catch
            {
                // Diagnostic logging must never interrupt UI or dialog completion paths.
            }
        }

        public override void TraceEvent(
            TraceEventCache? eventCache,
            string source,
            TraceEventType eventType,
            int id,
            string? message)
        {
            if (!ShouldRecord(eventType))
            {
                return;
            }

            AppendEntry(eventType.ToString().ToUpperInvariant(), message ?? string.Empty);
        }

        public override void TraceEvent(
            TraceEventCache? eventCache,
            string source,
            TraceEventType eventType,
            int id,
            string? format,
            params object?[]? args)
        {
            if (!ShouldRecord(eventType))
            {
                return;
            }

            string text = FormatTraceArgs(format, args);
            AppendEntry(eventType.ToString().ToUpperInvariant(), text);
        }

        public override void Fail(string? message)
        {
            AppendEntry("FAIL", message ?? string.Empty);
        }

        public override void Fail(string? message, string? detailMessage)
        {
            string combined = string.IsNullOrWhiteSpace(detailMessage)
                ? (message ?? string.Empty)
                : $"{message} | {detailMessage}";
            AppendEntry("FAIL", combined);
        }

        public override void Write(string? message)
        {
            // Intentionally ignored so routine Trace.Write chatter does not flood the error log.
        }

        public override void WriteLine(string? message)
        {
            // Intentionally ignored so routine Trace.WriteLine chatter does not flood the error log.
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && !_disposed)
            {
                _disposed = true;
                lock (StaticSync)
                {
                    Trace.Listeners.Remove(this);
                    if (ReferenceEquals(_active, this))
                    {
                        _active = null;
                    }
                }
            }
            base.Dispose(disposing);
        }

        private static bool ShouldRecord(TraceEventType eventType)
        {
            return eventType == TraceEventType.Error || eventType == TraceEventType.Critical;
        }

        private static string FormatTraceArgs(string? format, object?[]? args)
        {
            if (string.IsNullOrEmpty(format))
            {
                return string.Empty;
            }
            if (args == null || args.Length == 0)
            {
                return format;
            }
            try
            {
                return string.Format(CultureInfo.InvariantCulture, format, args);
            }
            catch (FormatException)
            {
                return format;
            }
        }

        private void AppendEntry(string level, string message)
        {
            if (_disposed)
            {
                return;
            }

            lock (_sync)
            {
                if (_disposed)
                {
                    return;
                }

                try
                {
                    DateTimeOffset now = _utcNowProvider();
                    string path = Path.Combine(LogDirectory, GetLogFileName(now));
                    string line = $"[{now.ToString("yyyy-MM-dd HH:mm:ss.fff", CultureInfo.InvariantCulture)}Z] [{level}] {message}{Environment.NewLine}";
                    LastErrorText = line.TrimEnd();
                    LastLogFilePath = path;

                    Directory.CreateDirectory(LogDirectory);

                    byte[] newBytes = Encoding.UTF8.GetBytes(line);
                    if (newBytes.Length > MaxFileBytes)
                    {
                        newBytes = TruncateUtf8ToCap(line, (int)MaxFileBytes);
                    }

                    long existingLength = File.Exists(path) ? new FileInfo(path).Length : 0L;
                    if (existingLength + newBytes.Length > MaxFileBytes)
                    {
                        byte[] existing = File.Exists(path) ? File.ReadAllBytes(path) : Array.Empty<byte>();
                        int halfCap = (int)Math.Max(0L, MaxFileBytes / 2L);
                        int tailBudget = Math.Min(halfCap, (int)Math.Max(0L, MaxFileBytes - newBytes.Length));
                        byte[] keptTail = SliceTailAtNewline(existing, tailBudget);

                        using var fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.Read);
                        if (keptTail.Length > 0)
                        {
                            fs.Write(keptTail, 0, keptTail.Length);
                        }
                        fs.Write(newBytes, 0, newBytes.Length);
                        fs.Flush();
                    }
                    else
                    {
                        using var fs = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.Read);
                        fs.Write(newBytes, 0, newBytes.Length);
                        fs.Flush();
                    }
                }
                catch
                {
                    // Never allow logging I/O failures to propagate into UI command handlers.
                }
            }
        }

        private static byte[] SliceTailAtNewline(byte[] data, int maxBytes)
        {
            if (data.Length == 0 || maxBytes <= 0)
            {
                return Array.Empty<byte>();
            }
            if (data.Length <= maxBytes)
            {
                return data;
            }

            int start = data.Length - maxBytes;
            int newlineIdx = Array.IndexOf(data, (byte)'\n', start);
            if (newlineIdx >= 0 && newlineIdx + 1 < data.Length)
            {
                start = newlineIdx + 1;
            }
            int length = data.Length - start;
            if (length <= 0)
            {
                return Array.Empty<byte>();
            }

            byte[] result = new byte[length];
            Buffer.BlockCopy(data, start, result, 0, length);
            return result;
        }

        private static byte[] TruncateUtf8ToCap(string text, int maxBytes)
        {
            byte[] suffix = Encoding.UTF8.GetBytes(Environment.NewLine);
            int bodyCap = Math.Max(0, maxBytes - suffix.Length);
            if (bodyCap == 0)
            {
                return suffix.Length <= maxBytes ? suffix : Array.Empty<byte>();
            }

            byte[] raw = Encoding.UTF8.GetBytes(text);
            int take = Math.Min(raw.Length, bodyCap);
            while (take > 0 && (raw[take - 1] & 0xC0) == 0x80)
            {
                take--;
            }
            if (take > 0 && raw[take - 1] >= 0xC0)
            {
                take--;
            }

            byte[] result = new byte[take + suffix.Length];
            Buffer.BlockCopy(raw, 0, result, 0, take);
            Buffer.BlockCopy(suffix, 0, result, take, suffix.Length);
            return result;
        }
    }
}
