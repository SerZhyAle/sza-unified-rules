#nullable enable
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Workbench
{
    public enum TicketWorkbenchViewMode
    {
        Preview = 0,
        Split = 1,
        Edit = 2
    }

    public sealed class TicketEditorFindMatch
    {
        public int StartOffset { get; init; }
        public int Length { get; init; }
        public int LineNumber { get; init; }
        public int ColumnNumber { get; init; }
        public string LinePreview { get; init; } = string.Empty;
    }

    /// <summary>
    /// Headless plain-text editor controller for ticket specifications: Undo/Redo history stack,
    /// dirty state tracking, Preview/Edit/Split view mode toggle, incremental Find navigation,
    /// status-header guard status, and conflict-aware save coordination.
    /// </summary>
    public sealed class TicketEditorController
    {
        private readonly List<string> _undoStack = new List<string>();
        private readonly List<string> _redoStack = new List<string>();
        private readonly List<TicketEditorFindMatch> _findMatches = new List<TicketEditorFindMatch>();

        private string _baselineText = string.Empty;
        private string _text = string.Empty;
        private bool _preserveRawLineEndings;

        public TicketEditorController(int maxHistoryDepth = 200)
        {
            MaxHistoryDepth = Math.Max(1, maxHistoryDepth);
        }

        public TicketWorkbenchDocument? Document { get; private set; }
        public string Text => _text;
        public TicketWorkbenchViewMode ViewMode { get; private set; } = TicketWorkbenchViewMode.Split;
        public bool IsReadOnly => Document?.Metadata.IsReadOnly ?? true;
        public bool IsDirty => Document != null && !string.Equals(_text, _baselineText, StringComparison.Ordinal);
        public bool CanUndo => _undoStack.Count > 0;
        public bool CanRedo => _redoStack.Count > 0;
        public int UndoDepth => _undoStack.Count;
        public int RedoDepth => _redoStack.Count;
        public int MaxHistoryDepth { get; }

        public string FindQuery { get; private set; } = string.Empty;
        public bool FindCaseSensitive { get; private set; }
        public IReadOnlyList<TicketEditorFindMatch> FindMatches => _findMatches;
        public int ActiveFindMatchIndex { get; private set; } = -1;
        public int FindMatchCount => _findMatches.Count;
        public TicketEditorFindMatch? ActiveFindMatch =>
            ActiveFindMatchIndex >= 0 && ActiveFindMatchIndex < _findMatches.Count
                ? _findMatches[ActiveFindMatchIndex]
                : null;

        public TicketStatusEditCheckResult StatusEditCheck { get; private set; } = new TicketStatusEditCheckResult();
        public TicketSaveConflict? ActiveConflict { get; private set; }

        public event EventHandler? StateChanged;

        public void LoadDocument(TicketWorkbenchDocument document, TicketWorkbenchViewMode? preferredViewMode = null)
        {
            Document = document ?? throw new ArgumentNullException(nameof(document));
            _preserveRawLineEndings = document.Fingerprint.LineEndingStyle == TicketLineEndingStyle.Mixed;
            string initialText = _preserveRawLineEndings ? document.RawText : document.NormalizedText;

            _baselineText = initialText;
            _text = initialText;
            _undoStack.Clear();
            _redoStack.Clear();
            ActiveConflict = null;

            if (preferredViewMode.HasValue)
            {
                ViewMode = preferredViewMode.Value;
            }
            else if (document.Metadata.IsReadOnly)
            {
                ViewMode = TicketWorkbenchViewMode.Preview;
            }

            RefreshStatusEditCheck();
            RefreshFindMatches(resetActiveIndex: true);
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        public bool ApplyEdit(string newText)
        {
            if (Document == null || IsReadOnly)
            {
                return false;
            }

            string candidate = PrepareEditorText(newText);
            if (string.Equals(candidate, _text, StringComparison.Ordinal))
            {
                return false;
            }

            PushUndo(_text);
            _redoStack.Clear();
            _text = candidate;

            RefreshStatusEditCheck();
            RefreshFindMatches(resetActiveIndex: true);
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool Undo()
        {
            if (Document == null || IsReadOnly || _undoStack.Count == 0)
            {
                return false;
            }

            int last = _undoStack.Count - 1;
            string previous = _undoStack[last];
            _undoStack.RemoveAt(last);
            _redoStack.Add(_text);
            _text = previous;

            RefreshStatusEditCheck();
            RefreshFindMatches(resetActiveIndex: true);
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool Redo()
        {
            if (Document == null || IsReadOnly || _redoStack.Count == 0)
            {
                return false;
            }

            int last = _redoStack.Count - 1;
            string next = _redoStack[last];
            _redoStack.RemoveAt(last);
            PushUndo(_text);
            _text = next;

            RefreshStatusEditCheck();
            RefreshFindMatches(resetActiveIndex: true);
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public void SetViewMode(TicketWorkbenchViewMode mode)
        {
            if (ViewMode == mode)
            {
                return;
            }
            ViewMode = mode;
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        public TicketWorkbenchViewMode CycleViewMode()
        {
            TicketWorkbenchViewMode next = ViewMode switch
            {
                TicketWorkbenchViewMode.Preview => TicketWorkbenchViewMode.Split,
                TicketWorkbenchViewMode.Split => TicketWorkbenchViewMode.Edit,
                _ => TicketWorkbenchViewMode.Preview
            };
            ViewMode = next;
            StateChanged?.Invoke(this, EventArgs.Empty);
            return next;
        }

        public int Find(string? query, bool caseSensitive = false)
        {
            FindQuery = query ?? string.Empty;
            FindCaseSensitive = caseSensitive;
            RefreshFindMatches(resetActiveIndex: true);
            StateChanged?.Invoke(this, EventArgs.Empty);
            return _findMatches.Count;
        }

        public TicketEditorFindMatch? FindNext()
        {
            if (_findMatches.Count == 0)
            {
                return null;
            }

            ActiveFindMatchIndex = (ActiveFindMatchIndex + 1) % _findMatches.Count;
            StateChanged?.Invoke(this, EventArgs.Empty);
            return _findMatches[ActiveFindMatchIndex];
        }

        public TicketEditorFindMatch? FindPrevious()
        {
            if (_findMatches.Count == 0)
            {
                return null;
            }

            ActiveFindMatchIndex = ActiveFindMatchIndex <= 0 ? _findMatches.Count - 1 : ActiveFindMatchIndex - 1;
            StateChanged?.Invoke(this, EventArgs.Empty);
            return _findMatches[ActiveFindMatchIndex];
        }

        public void ClearFind()
        {
            if (string.IsNullOrEmpty(FindQuery) && _findMatches.Count == 0 && ActiveFindMatchIndex == -1)
            {
                return;
            }
            FindQuery = string.Empty;
            _findMatches.Clear();
            ActiveFindMatchIndex = -1;
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        public bool RevertStatusHeaderEdit()
        {
            if (Document == null)
            {
                return false;
            }
            string reverted = TicketStatusEditGuard.RevertStatusHeaderLine(Document.RawText, _text);
            return ApplyEdit(reverted);
        }

        public TicketSaveResult Save(
            TicketFilePersistenceService persistenceService,
            bool allowOverwriteOnConflict = false,
            DateOnly? referenceDate = null)
        {
            if (persistenceService == null)
            {
                throw new ArgumentNullException(nameof(persistenceService));
            }
            if (Document == null)
            {
                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.Failed,
                    Message = "No ticket document is loaded."
                };
            }

            TicketSaveResult result = persistenceService.Save(
                Document,
                _text,
                allowOverwriteOnConflict: allowOverwriteOnConflict,
                allowStatusHeaderEdit: false,
                referenceDate: referenceDate);

            if (result.Outcome == TicketSaveOutcome.Saved && result.UpdatedDocument != null)
            {
                Document = result.UpdatedDocument;
                _preserveRawLineEndings = Document.Fingerprint.LineEndingStyle == TicketLineEndingStyle.Mixed;
                _baselineText = _preserveRawLineEndings ? Document.RawText : Document.NormalizedText;
                _text = _baselineText;
                ActiveConflict = null;
                RefreshStatusEditCheck();
                RefreshFindMatches(resetActiveIndex: false);
            }
            else if (result.Outcome == TicketSaveOutcome.ConflictDetected && result.Conflict != null)
            {
                ActiveConflict = result.Conflict;
            }

            StateChanged?.Invoke(this, EventArgs.Empty);
            return result;
        }

        public TicketConflictResolutionResult ResolveConflict(
            TicketFilePersistenceService persistenceService,
            TicketConflictResolution resolution,
            DateTimeOffset? timestampUtc = null,
            DateOnly? referenceDate = null)
        {
            if (persistenceService == null)
            {
                throw new ArgumentNullException(nameof(persistenceService));
            }
            if (Document == null || ActiveConflict == null)
            {
                return new TicketConflictResolutionResult
                {
                    Resolution = resolution,
                    Success = false,
                    Message = "No active save conflict to resolve."
                };
            }

            TicketConflictResolutionResult result = persistenceService.ResolveConflict(
                Document,
                ActiveConflict,
                resolution,
                timestampUtc: timestampUtc,
                referenceDate: referenceDate);

            if (resolution == TicketConflictResolution.ReloadFromDisk && result.Success && result.ReloadedDocument != null)
            {
                LoadDocument(result.ReloadedDocument, preferredViewMode: ViewMode);
                return result;
            }

            if (resolution == TicketConflictResolution.OverwriteDeliberately && result.Success && result.ReloadedDocument != null)
            {
                Document = result.ReloadedDocument;
                _preserveRawLineEndings = Document.Fingerprint.LineEndingStyle == TicketLineEndingStyle.Mixed;
                _baselineText = _preserveRawLineEndings ? Document.RawText : Document.NormalizedText;
                _text = _baselineText;
                ActiveConflict = null;
                RefreshStatusEditCheck();
                RefreshFindMatches(resetActiveIndex: false);
            }

            StateChanged?.Invoke(this, EventArgs.Empty);
            return result;
        }

        private string PrepareEditorText(string? input)
        {
            string value = input ?? string.Empty;
            return _preserveRawLineEndings ? value : TicketWorkbenchDocumentReader.NormalizeToLf(value);
        }

        private void PushUndo(string snapshot)
        {
            _undoStack.Add(snapshot);
            if (_undoStack.Count > MaxHistoryDepth)
            {
                _undoStack.RemoveAt(0);
            }
        }

        private void RefreshStatusEditCheck()
        {
            StatusEditCheck = Document == null
                ? new TicketStatusEditCheckResult()
                : TicketStatusEditGuard.Inspect(Document.RawText, _text);
        }

        private void RefreshFindMatches(bool resetActiveIndex)
        {
            int previousIndex = ActiveFindMatchIndex;
            _findMatches.Clear();

            if (string.IsNullOrEmpty(FindQuery) || string.IsNullOrEmpty(_text))
            {
                ActiveFindMatchIndex = -1;
                return;
            }

            StringComparison comparison = FindCaseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
            int lineNumber = 1;
            int lineStart = 0;
            int scanPos = 0;

            while (scanPos < _text.Length)
            {
                int hit = _text.IndexOf(FindQuery, scanPos, comparison);
                if (hit < 0)
                {
                    break;
                }

                for (int i = scanPos; i < hit; i++)
                {
                    if (_text[i] == '\n')
                    {
                        lineNumber++;
                        lineStart = i + 1;
                    }
                }

                int lineEnd = _text.IndexOf('\n', hit);
                if (lineEnd < 0)
                {
                    lineEnd = _text.Length;
                }
                int previewLen = lineEnd - lineStart;
                string preview = _text.Substring(lineStart, previewLen).TrimEnd('\r');

                _findMatches.Add(new TicketEditorFindMatch
                {
                    StartOffset = hit,
                    Length = FindQuery.Length,
                    LineNumber = lineNumber,
                    ColumnNumber = (hit - lineStart) + 1,
                    LinePreview = preview
                });

                scanPos = hit + Math.Max(1, FindQuery.Length);
            }

            if (_findMatches.Count == 0)
            {
                ActiveFindMatchIndex = -1;
            }
            else if (resetActiveIndex || previousIndex < 0)
            {
                ActiveFindMatchIndex = 0;
            }
            else
            {
                ActiveFindMatchIndex = Math.Min(previousIndex, _findMatches.Count - 1);
            }
        }
    }
}
