#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Kind of clickable portfolio reference detected inside terminal output.
    /// </summary>
    public enum TerminalReferenceKind
    {
        TicketId = 0,
        FilePath = 1
    }

    /// <summary>
    /// Immutable reference span detected in one line of terminal output.
    /// Carries both character offsets and display-column spans for wide CJK/emoji cells.
    /// </summary>
    public sealed class TerminalReferenceMatch : IEquatable<TerminalReferenceMatch>
    {
        public TerminalReferenceMatch(
            TerminalReferenceKind kind,
            string rawText,
            int startIndex,
            int length,
            int startColumn,
            int columnLength,
            string target,
            int? lineNumber = null,
            int? endLineNumber = null,
            int? columnNumber = null)
        {
            Kind = kind;
            RawText = rawText ?? string.Empty;
            StartIndex = Math.Max(0, startIndex);
            Length = Math.Max(0, length);
            StartColumn = Math.Max(0, startColumn);
            ColumnLength = Math.Max(1, columnLength);
            Target = target ?? string.Empty;
            LineNumber = lineNumber;
            EndLineNumber = endLineNumber;
            ColumnNumber = columnNumber;
        }

        public TerminalReferenceKind Kind { get; }
        public string RawText { get; }
        public int StartIndex { get; }
        public int Length { get; }
        public int EndIndex => StartIndex + Length;
        public int StartColumn { get; }
        public int ColumnLength { get; }
        public string Target { get; }
        public int? LineNumber { get; }
        public int? EndLineNumber { get; }
        public int? ColumnNumber { get; }

        public bool ContainsCharIndex(int charIndex)
        {
            return Length > 0 && charIndex >= StartIndex && charIndex < EndIndex;
        }

        public bool ContainsColumn(int column)
        {
            return column >= StartColumn && column < StartColumn + ColumnLength;
        }

        public bool Equals(TerminalReferenceMatch? other)
        {
            if (ReferenceEquals(this, other)) return true;
            if (other is null) return false;
            return Kind == other.Kind
                && string.Equals(RawText, other.RawText, StringComparison.Ordinal)
                && StartIndex == other.StartIndex
                && Length == other.Length
                && StartColumn == other.StartColumn
                && ColumnLength == other.ColumnLength
                && string.Equals(Target, other.Target, StringComparison.Ordinal)
                && LineNumber == other.LineNumber
                && EndLineNumber == other.EndLineNumber
                && ColumnNumber == other.ColumnNumber;
        }

        public override bool Equals(object? obj) => Equals(obj as TerminalReferenceMatch);

        public override int GetHashCode()
        {
            var hc = new HashCode();
            hc.Add(Kind);
            hc.Add(RawText, StringComparer.Ordinal);
            hc.Add(StartIndex);
            hc.Add(Length);
            hc.Add(StartColumn);
            hc.Add(ColumnLength);
            hc.Add(Target, StringComparer.Ordinal);
            hc.Add(LineNumber);
            hc.Add(EndLineNumber);
            hc.Add(ColumnNumber);
            return hc.ToHashCode();
        }

        public override string ToString()
        {
            return Kind == TerminalReferenceKind.TicketId
                ? $"Ticket:{Target}@{StartColumn}"
                : $"File:{Target}" + (LineNumber.HasValue ? $":{LineNumber.Value}" : string.Empty) + $"@{StartColumn}";
        }
    }

    /// <summary>
    /// Session context supplied when routing a clicked terminal reference.
    /// </summary>
    public sealed class TerminalReferenceContext
    {
        public string? SessionId { get; set; }
        public string? ProjectKey { get; set; }
        public string? WorkingDirectory { get; set; }
        public string? RepositoryRoot { get; set; }
        public long AbsoluteLineIndex { get; set; }
        public int Column { get; set; }
    }

    /// <summary>
    /// Outcome returned by an <see cref="ITerminalReferenceRouter"/>.
    /// </summary>
    public sealed class TerminalReferenceRouteResult
    {
        private TerminalReferenceRouteResult(bool handled, string handlerName, string? resolvedPath, string? message)
        {
            Handled = handled;
            HandlerName = handlerName;
            ResolvedPath = resolvedPath;
            Message = message;
        }

        public bool Handled { get; }
        public string HandlerName { get; }
        public string? ResolvedPath { get; }
        public string? Message { get; }

        public static TerminalReferenceRouteResult Success(string handlerName, string? resolvedPath = null, string? message = null)
        {
            return new TerminalReferenceRouteResult(
                true,
                string.IsNullOrWhiteSpace(handlerName) ? "handler" : handlerName.Trim(),
                resolvedPath,
                message);
        }

        public static TerminalReferenceRouteResult NotHandled(string handlerName, string message, string? resolvedPath = null)
        {
            return new TerminalReferenceRouteResult(
                false,
                string.IsNullOrWhiteSpace(handlerName) ? "none" : handlerName.Trim(),
                resolvedPath,
                message);
        }
    }

    /// <summary>
    /// Decoupled click router for ticket IDs and file references detected in terminal output.
    /// CANONR-0933 mounts Ticket Workbench through this contract when available.
    /// </summary>
    public interface ITerminalReferenceRouter
    {
        TerminalReferenceRouteResult Route(TerminalReferenceMatch reference, TerminalReferenceContext? context = null);
    }

    /// <summary>
    /// Safe shell opener abstraction so unit tests can verify routing without spawning OS apps.
    /// </summary>
    public interface ISafeShellFileOpener
    {
        bool TryOpenFile(string fullPath, int? lineNumber, int? columnNumber, out string? error);
    }

    /// <summary>
    /// Non-executing OS file opener for terminal reference fallback.
    /// Opens text/spec files via shell association, opens script files safely in Notepad
    /// (never executes them), and refuses dangerous binary/executable extensions and UNC paths.
    /// </summary>
    public sealed class ProcessShellFileOpener : ISafeShellFileOpener
    {
        private static readonly HashSet<string> BlockedExecutableExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".exe", ".com", ".msi", ".msp", ".scr", ".pif", ".lnk", ".hta",
            ".reg", ".cpl", ".msc", ".vbs", ".vbe", ".wsf", ".wsh", ".jse",
            ".dll", ".sys", ".jar", ".appref-ms"
        };

        private static readonly HashSet<string> ScriptExtensionsOpenInEditor = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".ps1", ".psm1", ".psd1", ".sh", ".bat", ".cmd", ".js", ".mjs", ".cjs", ".py"
        };

        private static readonly HashSet<string> SafeDirectOpenExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".md", ".markdown", ".txt", ".log", ".json", ".jsonl", ".xml", ".yaml", ".yml",
            ".toml", ".ini", ".cfg", ".conf", ".csv", ".tsv", ".html", ".htm", ".css",
            ".cs", ".vb", ".fs", ".csproj", ".vbproj", ".fsproj", ".sln", ".slnx", ".props",
            ".targets", ".xaml", ".axaml", ".c", ".h", ".cpp", ".hpp", ".go", ".rs", ".java",
            ".kt", ".kts", ".gradle", ".sql", ".ts", ".tsx", ".jsx", ".svg", ".png", ".jpg",
            ".jpeg", ".webp", ".pdf"
        };

        public static bool IsUncPath(string? path)
        {
            if (string.IsNullOrEmpty(path))
            {
                return false;
            }
            return path.StartsWith(@"\\", StringComparison.Ordinal)
                || path.StartsWith("//", StringComparison.Ordinal);
        }

        public static ProcessStartInfo? BuildOpenPlan(string fullPath, int? lineNumber, out string? error)
        {
            _ = lineNumber;
            if (string.IsNullOrWhiteSpace(fullPath))
            {
                error = "File path is empty.";
                return null;
            }

            if (fullPath.IndexOf('\0') >= 0)
            {
                error = "File path contains invalid control characters.";
                return null;
            }

            if (IsUncPath(fullPath))
            {
                error = "UNC network paths are blocked for safety.";
                return null;
            }

            if (!Path.IsPathRooted(fullPath))
            {
                error = "File path must be absolute before opening.";
                return null;
            }

            string normalized;
            try
            {
                normalized = Path.GetFullPath(fullPath);
            }
            catch (Exception ex)
            {
                error = $"Invalid file path: {ex.Message}";
                return null;
            }

            if (IsUncPath(normalized))
            {
                error = "UNC network paths are blocked for safety.";
                return null;
            }

            string ext = Path.GetExtension(normalized);
            if (BlockedExecutableExtensions.Contains(ext))
            {
                error = $"Opening executable or installer file '{ext}' directly is blocked for safety.";
                return null;
            }

            if (ScriptExtensionsOpenInEditor.Contains(ext))
            {
                error = null;
                var editorPsi = new ProcessStartInfo("notepad.exe")
                {
                    UseShellExecute = false
                };
                editorPsi.ArgumentList.Add(normalized);
                return editorPsi;
            }

            if (!string.IsNullOrEmpty(ext) && !SafeDirectOpenExtensions.Contains(ext))
            {
                error = $"File type '{ext}' is not in the safe open allowlist.";
                return null;
            }

            error = null;
            return new ProcessStartInfo(normalized)
            {
                UseShellExecute = true,
                Verb = "open"
            };
        }

        public bool TryOpenFile(string fullPath, int? lineNumber, int? columnNumber, out string? error)
        {
            _ = columnNumber;
            ProcessStartInfo? psi = BuildOpenPlan(fullPath, lineNumber, out error);
            if (psi == null)
            {
                return false;
            }

            if (!File.Exists(fullPath))
            {
                error = $"File not found: {fullPath}";
                return false;
            }

            try
            {
                using Process? process = Process.Start(psi);
                error = null;
                return true;
            }
            catch (Exception ex)
            {
                error = $"Failed to open file: {ex.Message}";
                return false;
            }
        }
    }

    /// <summary>
    /// Default <see cref="ITerminalReferenceRouter"/> that safely resolves and opens ticket specs
    /// and local source files until CANONR-0933 registers the Ticket Workbench handler.
    /// </summary>
    public sealed class DefaultTerminalReferenceRouter : ITerminalReferenceRouter
    {
        private const int MaxParentSearchDepth = 8;

        private readonly object _sync = new object();
        private readonly ISafeShellFileOpener _fileOpener;
        private readonly Func<string, TerminalReferenceContext?, string?>? _customTicketSpecResolver;
        private Func<string, TerminalReferenceContext?, TerminalReferenceRouteResult>? _ticketWorkbenchHandler;
        private Func<string, int?, int?, TerminalReferenceContext?, TerminalReferenceRouteResult>? _customFileHandler;

        public DefaultTerminalReferenceRouter(
            ISafeShellFileOpener? fileOpener = null,
            Func<string, TerminalReferenceContext?, string?>? ticketSpecResolver = null)
        {
            _fileOpener = fileOpener ?? new ProcessShellFileOpener();
            _customTicketSpecResolver = ticketSpecResolver;
        }

        public bool HasTicketWorkbenchHandler
        {
            get { lock (_sync) { return _ticketWorkbenchHandler != null; } }
        }

        public bool HasCustomFileHandler
        {
            get { lock (_sync) { return _customFileHandler != null; } }
        }

        /// <summary>
        /// Seam for CANONR-0933 to mount Ticket Workbench routing for clicked ticket IDs.
        /// </summary>
        public void RegisterTicketWorkbenchHandler(Func<string, TerminalReferenceContext?, TerminalReferenceRouteResult> handler)
        {
            if (handler == null) throw new ArgumentNullException(nameof(handler));
            lock (_sync)
            {
                _ticketWorkbenchHandler = handler;
            }
        }

        public void UnregisterTicketWorkbenchHandler()
        {
            lock (_sync)
            {
                _ticketWorkbenchHandler = null;
            }
        }

        public void RegisterFileHandler(Func<string, int?, int?, TerminalReferenceContext?, TerminalReferenceRouteResult> handler)
        {
            if (handler == null) throw new ArgumentNullException(nameof(handler));
            lock (_sync)
            {
                _customFileHandler = handler;
            }
        }

        public void UnregisterFileHandler()
        {
            lock (_sync)
            {
                _customFileHandler = null;
            }
        }

        public TerminalReferenceRouteResult Route(TerminalReferenceMatch reference, TerminalReferenceContext? context = null)
        {
            if (reference == null)
            {
                return TerminalReferenceRouteResult.NotHandled("default", "Reference is null.");
            }

            return reference.Kind == TerminalReferenceKind.TicketId
                ? RouteTicketId(reference, context)
                : RouteFilePath(reference, context);
        }

        public string? ResolveTicketSpecPath(string ticketId, TerminalReferenceContext? context = null)
        {
            if (string.IsNullOrWhiteSpace(ticketId))
            {
                return null;
            }

            string id = ticketId.Trim();
            if (id.IndexOfAny(new[] { '/', '\\', ':', '*', '?', '\0' }) >= 0 || id.Contains("..", StringComparison.Ordinal))
            {
                return null;
            }

            if (_customTicketSpecResolver != null)
            {
                string? custom = _customTicketSpecResolver(id, context);
                if (!string.IsNullOrWhiteSpace(custom) && !ProcessShellFileOpener.IsUncPath(custom))
                {
                    return custom;
                }
            }

            foreach (string root in EnumerateSearchRoots(context))
            {
                string? found = FindSpecFileInRepository(root, id);
                if (!string.IsNullOrWhiteSpace(found))
                {
                    return found;
                }
            }

            return null;
        }

        public string? ResolveSafeFilePath(string rawTarget, TerminalReferenceContext? context = null)
        {
            if (string.IsNullOrWhiteSpace(rawTarget))
            {
                return null;
            }

            string cleaned = rawTarget.Trim().Trim('"', '\'');
            if (cleaned.IndexOf('\0') >= 0)
            {
                return null;
            }

            if (cleaned.StartsWith("file:///", StringComparison.OrdinalIgnoreCase))
            {
                cleaned = cleaned.Substring("file:///".Length);
                cleaned = Uri.UnescapeDataString(cleaned);
            }
            else if (HasDisallowedScheme(cleaned))
            {
                return null;
            }

            if (ProcessShellFileOpener.IsUncPath(cleaned))
            {
                return null;
            }

            string osPath = cleaned.Replace('/', Path.DirectorySeparatorChar);
            if (ProcessShellFileOpener.IsUncPath(osPath))
            {
                return null;
            }

            if (Path.IsPathRooted(osPath))
            {
                try
                {
                    string full = Path.GetFullPath(osPath);
                    if (ProcessShellFileOpener.IsUncPath(full))
                    {
                        return null;
                    }
                    return File.Exists(full) ? full : null;
                }
                catch
                {
                    return null;
                }
            }

            foreach (string baseDir in EnumerateBaseDirectories(context))
            {
                try
                {
                    string candidate = Path.GetFullPath(Path.Combine(baseDir, osPath));
                    if (!ProcessShellFileOpener.IsUncPath(candidate) && File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
                catch
                {
                    // Continue searching remaining roots.
                }
            }

            return null;
        }

        private TerminalReferenceRouteResult RouteTicketId(TerminalReferenceMatch reference, TerminalReferenceContext? context)
        {
            Func<string, TerminalReferenceContext?, TerminalReferenceRouteResult>? workbench;
            lock (_sync)
            {
                workbench = _ticketWorkbenchHandler;
            }

            if (workbench != null)
            {
                TerminalReferenceRouteResult wbResult = workbench(reference.Target, context);
                if (wbResult.Handled)
                {
                    return wbResult;
                }
            }

            string? specPath = ResolveTicketSpecPath(reference.Target, context);
            if (string.IsNullOrWhiteSpace(specPath))
            {
                return TerminalReferenceRouteResult.NotHandled(
                    "default-ticket-spec",
                    $"Could not locate spec file for ticket '{reference.Target}'.");
            }

            if (_fileOpener.TryOpenFile(specPath, lineNumber: 1, columnNumber: null, out string? error))
            {
                return TerminalReferenceRouteResult.Success(
                    "default-ticket-spec",
                    specPath,
                    $"Opened spec file for '{reference.Target}'.");
            }

            return TerminalReferenceRouteResult.NotHandled(
                "default-ticket-spec",
                error ?? $"Failed to open spec file for '{reference.Target}'.",
                specPath);
        }

        private TerminalReferenceRouteResult RouteFilePath(TerminalReferenceMatch reference, TerminalReferenceContext? context)
        {
            string? resolved = ResolveSafeFilePath(reference.Target, context);
            Func<string, int?, int?, TerminalReferenceContext?, TerminalReferenceRouteResult>? customFile;
            lock (_sync)
            {
                customFile = _customFileHandler;
            }

            if (customFile != null && !string.IsNullOrWhiteSpace(resolved))
            {
                TerminalReferenceRouteResult handlerResult = customFile(resolved, reference.LineNumber, reference.ColumnNumber, context);
                if (handlerResult.Handled)
                {
                    return handlerResult;
                }
            }

            if (string.IsNullOrWhiteSpace(resolved))
            {
                if (ProcessShellFileOpener.IsUncPath(reference.Target))
                {
                    return TerminalReferenceRouteResult.NotHandled(
                        "default-file-open",
                        "UNC network paths are blocked for safety.");
                }
                return TerminalReferenceRouteResult.NotHandled(
                    "default-file-open",
                    $"Could not resolve local file '{reference.Target}'.");
            }

            if (_fileOpener.TryOpenFile(resolved, reference.LineNumber, reference.ColumnNumber, out string? error))
            {
                return TerminalReferenceRouteResult.Success(
                    "default-file-open",
                    resolved,
                    $"Opened file '{resolved}'.");
            }

            return TerminalReferenceRouteResult.NotHandled(
                "default-file-open",
                error ?? $"Failed to open file '{resolved}'.",
                resolved);
        }

        private static bool HasDisallowedScheme(string path)
        {
            int colonIdx = path.IndexOf(':');
            if (colonIdx <= 1)
            {
                return false;
            }
            return path.IndexOf("://", StringComparison.Ordinal) == colonIdx
                || path.StartsWith("mailto:", StringComparison.OrdinalIgnoreCase);
        }

        private static IEnumerable<string> EnumerateBaseDirectories(TerminalReferenceContext? context)
        {
            if (context != null)
            {
                if (!string.IsNullOrWhiteSpace(context.WorkingDirectory) && !ProcessShellFileOpener.IsUncPath(context.WorkingDirectory))
                {
                    yield return context.WorkingDirectory;
                }
                if (!string.IsNullOrWhiteSpace(context.RepositoryRoot)
                    && !ProcessShellFileOpener.IsUncPath(context.RepositoryRoot)
                    && !string.Equals(context.RepositoryRoot, context.WorkingDirectory, StringComparison.OrdinalIgnoreCase))
                {
                    yield return context.RepositoryRoot;
                }
            }
        }

        private static IEnumerable<string> EnumerateSearchRoots(TerminalReferenceContext? context)
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string start in EnumerateBaseDirectories(context))
            {
                string? current;
                try
                {
                    current = Path.GetFullPath(start);
                }
                catch
                {
                    continue;
                }

                for (int depth = 0; depth <= MaxParentSearchDepth && !string.IsNullOrEmpty(current); depth++)
                {
                    if (seen.Add(current))
                    {
                        yield return current;
                    }
                    DirectoryInfo? parent = Directory.GetParent(current);
                    current = parent?.FullName;
                }
            }
        }

        private static string? FindSpecFileInRepository(string repoRoot, string ticketId)
        {
            string planDir = Path.Combine(repoRoot, "PLAN");
            if (!Directory.Exists(planDir))
            {
                return null;
            }

            string[] searchDirs =
            {
                planDir,
                Path.Combine(planDir, "DONE"),
                Path.Combine(planDir, "archive")
            };

            foreach (string dir in searchDirs)
            {
                if (!Directory.Exists(dir))
                {
                    continue;
                }

                string exact = Path.Combine(dir, ticketId + ".md");
                if (File.Exists(exact))
                {
                    return exact;
                }

                try
                {
                    string? prefixed = PqFileEngineBridge.ListFiles(dir, ticketId + "_*.md", SearchOption.TopDirectoryOnly)
                        .OrderBy(p => p, StringComparer.OrdinalIgnoreCase)
                        .FirstOrDefault();
                    if (!string.IsNullOrWhiteSpace(prefixed))
                    {
                        return prefixed;
                    }
                }
                catch
                {
                    // Skip unreadable directory.
                }
            }

            return null;
        }
    }
}
