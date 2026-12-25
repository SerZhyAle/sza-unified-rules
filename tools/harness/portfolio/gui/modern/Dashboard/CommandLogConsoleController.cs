using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using PQShell.Modern.Data;
using PQShell.Modern.State;

namespace PQShell.Modern.Dashboard
{
    public enum CommandLogTone
    {
        Info = 0,
        Command = 1,
        Success = 2,
        Warning = 3,
        Error = 4
    }

    public sealed class CommandLogEntry
    {
        public DateTimeOffset Timestamp { get; set; }
        public CommandLogTone Tone { get; set; }
        public string Badge { get; set; } = "[INFO]";
        public string Message { get; set; } = string.Empty;
        public string FormattedLine { get; set; } = string.Empty;
    }

    /// <summary>
    /// Pure-.NET controller for the collapsible, bounded, ANSI-stripped command log console,
    /// persisting collapsed state and height inside <c>modern-ui-state.json</c>.
    /// </summary>
    public sealed class CommandLogConsoleController
    {
        public const int MaxEntries = 2000;
        public const int MaxChars = 200000;

        private readonly List<CommandLogEntry> _entries = new List<CommandLogEntry>();
        private readonly List<int> _matchingIndices = new List<int>();
        private readonly Func<(bool Collapsed, int Height)> _loadState;
        private readonly Action<bool, int> _saveState;
        private readonly object _gate = new object();

        private bool _isCollapsed;
        private int _expandedHeight = ModernUiStateStore.MinConsoleExpandedHeight;
        private int _totalChars;
        private string _searchQuery = string.Empty;

        public CommandLogConsoleController(
            Func<(bool Collapsed, int Height)>? loadState = null,
            Action<bool, int>? saveState = null)
        {
            _loadState = loadState ?? (() => (false, ModernUiStateStore.MinConsoleExpandedHeight));
            _saveState = saveState ?? ((_, _) => { });
            (bool collapsed, int height) = _loadState();
            _isCollapsed = collapsed;
            _expandedHeight = Math.Max(ModernUiStateStore.MinConsoleExpandedHeight, height);
        }

        public static CommandLogConsoleController CreateForStore(string? rootOverride = null)
        {
            return new CommandLogConsoleController(
                () =>
                {
                    ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
                    return (data.ConsoleCollapsed, data.ConsoleHeight);
                },
                (collapsed, height) =>
                {
                    ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
                    data.ConsoleCollapsed = collapsed;
                    data.ConsoleHeight = Math.Max(ModernUiStateStore.MinConsoleExpandedHeight, height);
                    ModernUiStateStore.Save(data, rootOverride);
                });
        }

        public bool IsCollapsed
        {
            get { lock (_gate) { return _isCollapsed; } }
        }

        public int ExpandedHeight
        {
            get { lock (_gate) { return _expandedHeight; } }
        }

        public int LineCount
        {
            get { lock (_gate) { return _entries.Count; } }
        }

        public IReadOnlyList<CommandLogEntry> Entries
        {
            get { lock (_gate) { return _entries.ToArray(); } }
        }

        public string SearchQuery
        {
            get { lock (_gate) { return _searchQuery; } }
        }

        public IReadOnlyList<int> MatchingIndices
        {
            get { lock (_gate) { return _matchingIndices.ToArray(); } }
        }

        public string HeaderCaption
        {
            get
            {
                lock (_gate)
                {
                    string state = _isCollapsed ? "collapsed, " : string.Empty;
                    return $"Command Log ({state}{_entries.Count} line{(_entries.Count == 1 ? string.Empty : "s")})";
                }
            }
        }

        public event EventHandler? LogChanged;
        public event EventHandler? LayoutChanged;

        public static string BadgeForTone(CommandLogTone tone)
        {
            return tone switch
            {
                CommandLogTone.Command => "[CMD]",
                CommandLogTone.Success => "[OK]",
                CommandLogTone.Warning => "[WARN]",
                CommandLogTone.Error => "[ERR]",
                _ => "[INFO]"
            };
        }

        public void Append(string? message, CommandLogTone tone = CommandLogTone.Info)
        {
            string clean = FilePortfolioDataService.StripAnsi(message).TrimEnd();
            if (clean.Length == 0)
            {
                return;
            }

            string[] lines = clean.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            DateTimeOffset now = DateTimeOffset.Now;
            string stamp = now.ToString("HH:mm:ss", CultureInfo.InvariantCulture);
            string badge = BadgeForTone(tone);

            lock (_gate)
            {
                foreach (string rawLine in lines)
                {
                    string text = rawLine.TrimEnd();
                    string formatted = $"[{stamp}] {badge} {text}";
                    _entries.Add(new CommandLogEntry
                    {
                        Timestamp = now,
                        Tone = tone,
                        Badge = badge,
                        Message = text,
                        FormattedLine = formatted
                    });
                    _totalChars += formatted.Length + 1;
                }

                TrimLocked();
                RecomputeSearchMatchesLocked();
            }

            LogChanged?.Invoke(this, EventArgs.Empty);
        }

        public void AppendCliResult(string commandLabel, PortfolioCliResult? result)
        {
            string label = string.IsNullOrWhiteSpace(commandLabel) ? "pq" : commandLabel.Trim();
            if (result == null)
            {
                Append($"{label}: no result returned.", CommandLogTone.Error);
                return;
            }

            if (result.Success)
            {
                string body = FilePortfolioDataService.StripAnsi(result.Output).Trim();
                Append(string.IsNullOrEmpty(body) ? $"{label}: done (exit 0)" : $"{label}: {body}", CommandLogTone.Success);
            }
            else
            {
                string body = FilePortfolioDataService.StripAnsi(result.Message).Trim();
                string detail = string.IsNullOrEmpty(body) ? "failed" : body;
                Append($"{label} failed (exit {result.ExitCode}): {detail}", CommandLogTone.Error);
            }
        }

        public void ToggleCollapsed()
        {
            SetCollapsed(!IsCollapsed, persist: true);
        }

        public void SetCollapsed(bool collapsed, bool persist = true)
        {
            int height;
            lock (_gate)
            {
                if (_isCollapsed == collapsed)
                {
                    return;
                }
                _isCollapsed = collapsed;
                height = _expandedHeight;
            }

            if (persist)
            {
                _saveState(collapsed, height);
            }
            LayoutChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetExpandedHeight(int height, bool persist = true)
        {
            int clamped = Math.Max(ModernUiStateStore.MinConsoleExpandedHeight, height);
            bool collapsed;
            lock (_gate)
            {
                if (_expandedHeight == clamped)
                {
                    return;
                }
                _expandedHeight = clamped;
                collapsed = _isCollapsed;
            }

            if (persist)
            {
                _saveState(collapsed, clamped);
            }
            LayoutChanged?.Invoke(this, EventArgs.Empty);
        }

        public void Clear()
        {
            lock (_gate)
            {
                _entries.Clear();
                _matchingIndices.Clear();
                _totalChars = 0;
            }
            LogChanged?.Invoke(this, EventArgs.Empty);
        }

        public int Search(string? query)
        {
            lock (_gate)
            {
                _searchQuery = query ?? string.Empty;
                RecomputeSearchMatchesLocked();
                return _matchingIndices.Count;
            }
        }

        public IReadOnlyList<CommandLogEntry> GetTailEntries(int maxCount)
        {
            if (maxCount <= 0)
            {
                return Array.Empty<CommandLogEntry>();
            }
            lock (_gate)
            {
                if (_entries.Count <= maxCount)
                {
                    return _entries.ToArray();
                }
                return _entries.Skip(_entries.Count - maxCount).ToArray();
            }
        }

        public string FormatCopyText()
        {
            lock (_gate)
            {
                var sb = new StringBuilder(_totalChars);
                foreach (CommandLogEntry entry in _entries)
                {
                    sb.AppendLine(entry.FormattedLine);
                }
                return sb.ToString();
            }
        }

        private void TrimLocked()
        {
            while (_entries.Count > MaxEntries || (_totalChars > MaxChars && _entries.Count > 1))
            {
                _totalChars -= _entries[0].FormattedLine.Length + 1;
                _entries.RemoveAt(0);
            }
            if (_totalChars < 0)
            {
                _totalChars = 0;
            }
        }

        private void RecomputeSearchMatchesLocked()
        {
            _matchingIndices.Clear();
            if (string.IsNullOrWhiteSpace(_searchQuery))
            {
                return;
            }

            for (int i = 0; i < _entries.Count; i++)
            {
                if (_entries[i].FormattedLine.IndexOf(_searchQuery, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    _matchingIndices.Add(i);
                }
            }
        }
    }
}
