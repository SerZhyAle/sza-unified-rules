#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Workbench
{
    public enum TicketActionKind
    {
        Pin = 0,
        Unpin = 1,
        Hold = 2,
        Release = 3,
        RunNow = 4,
        LaunchSelectiveSession = 5,
        OpenFolder = 6,
        CopyTicketId = 7,
        DictateVoiceNote = 8
    }

    /// <summary>Queue mutations the strip can request; the WPF host routes them through the dashboard coordinator.</summary>
    public interface ITicketQueueActions
    {
        Task<PortfolioCliResult> PinAsync(string repoKey, string ticketId, bool pin, CancellationToken ct);
        Task<PortfolioCliResult> HoldAsync(string target, bool hold, CancellationToken ct);
        Task<PortfolioCliResult> RunNowAsync(string target, CancellationToken ct);
    }

    /// <summary>Queue actions straight over <see cref="IPortfolioDataService"/>.</summary>
    public sealed class DataServiceTicketQueueActions : ITicketQueueActions
    {
        private readonly IPortfolioDataService _data;

        public DataServiceTicketQueueActions(IPortfolioDataService data)
        {
            _data = data ?? throw new ArgumentNullException(nameof(data));
        }

        public Task<PortfolioCliResult> PinAsync(string repoKey, string ticketId, bool pin, CancellationToken ct) => _data.PinTicketAsync(repoKey, ticketId, pin, ct);
        public Task<PortfolioCliResult> HoldAsync(string target, bool hold, CancellationToken ct) => _data.HoldTargetAsync(target, hold, ct);
        public Task<PortfolioCliResult> RunNowAsync(string target, CancellationToken ct) => _data.RunTicketNowAsync(target, ct);
    }

    /// <summary>Shell side effects (Explorer, clipboard) behind a seam so the strip stays headless.</summary>
    public interface ITicketShellServices
    {
        bool OpenFolder(string path);
        bool CopyText(string text);
    }

    public sealed class SelectiveSessionRequest
    {
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Target { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;
        public string WorkingDirectory { get; set; } = string.Empty;
    }

    public sealed class SelectiveSessionLaunchResult
    {
        public bool Launched { get; set; }
        public string Message { get; set; } = string.Empty;
    }

    /// <summary>Opens a selective agent session for one ticket: the terminal deck when present, else an external terminal.</summary>
    public interface ISelectiveSessionLauncher
    {
        Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct);
    }

    public sealed class TicketVoiceNoteRequest
    {
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;
    }

    public sealed class TicketVoiceNoteResult
    {
        public bool Saved { get; set; }
        public string Message { get; set; } = string.Empty;
    }

    /// <summary>Registered by the dictation feature (CANONR-0935); with none registered the strip shows no dictation button.</summary>
    public interface ITicketVoiceNoteProvider
    {
        Task<TicketVoiceNoteResult> RecordAsync(TicketVoiceNoteRequest request, CancellationToken ct);
    }

    public sealed class TicketActionItem
    {
        public TicketActionKind Kind { get; set; }
        public string Id { get; set; } = string.Empty;
        public string Label { get; set; } = string.Empty;
        public bool Enabled { get; set; }
        public string DisabledReason { get; set; } = string.Empty;
        public bool MutatesQueue { get; set; }
    }

    public sealed class TicketActionResult
    {
        public bool Success { get; set; }
        public string Message { get; set; } = string.Empty;
    }

    /// <summary>
    /// Command state of the ticket workbench action strip. An archived (read-only) ticket keeps Copy and Open Folder and
    /// disables every other action; a button with no backing seam is absent rather than dead.
    /// </summary>
    public sealed class TicketActionStripController
    {
        private readonly ITicketQueueActions _queue;
        private readonly ITicketShellServices _shell;
        private ISelectiveSessionLauncher? _launcher;
        private readonly ITicketVoiceNoteProvider? _voice;
        private TicketWorkbenchDocument? _document;
        private bool _pinned;
        private bool _held;
        private bool _busy;

        public TicketActionStripController(
            ITicketQueueActions queue,
            ITicketShellServices shell,
            ISelectiveSessionLauncher? launcher = null,
            ITicketVoiceNoteProvider? voice = null)
        {
            _queue = queue ?? throw new ArgumentNullException(nameof(queue));
            _shell = shell ?? throw new ArgumentNullException(nameof(shell));
            _launcher = launcher;
            _voice = voice;
        }

        public event EventHandler? StateChanged;

        public bool HasTicket => _document != null && _document.Metadata.TicketId.Length > 0;
        public bool IsBusy => _busy;
        public bool IsPinned => _pinned;
        public bool IsHeld => _held;
        public string TicketReference => _document?.Metadata.Target ?? string.Empty;

        public void SetTicket(TicketWorkbenchDocument? document)
        {
            _document = document;
            RaiseChanged();
        }

        /// <summary>Assigns or clears the selective session launcher after construction.</summary>
        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher)
        {
            _launcher = launcher;
            RaiseChanged();
        }

        /// <summary>The queue's current pin and hold flags for the loaded ticket, which decide Pin vs Unpin and Hold vs Release.</summary>
        public void SetQueueFlags(bool pinned, bool held)
        {
            _pinned = pinned;
            _held = held;
            RaiseChanged();
        }

        public IReadOnlyList<TicketActionItem> GetActions()
        {
            var list = new List<TicketActionItem>();
            bool has = HasTicket;
            bool readOnly = has && _document!.Metadata.IsReadOnly;
            string lockedReason = !has ? "No ticket is loaded." : readOnly ? "Archived ticket: " + _document!.Metadata.ReadOnlyReason : string.Empty;
            string busyReason = _busy ? "Another action is running." : string.Empty;
            string queueBlock = lockedReason.Length > 0 ? lockedReason : busyReason;

            list.Add(Item(_pinned ? TicketActionKind.Unpin : TicketActionKind.Pin, _pinned ? "Unpin" : "Pin", queueBlock, true));
            list.Add(Item(_held ? TicketActionKind.Release : TicketActionKind.Hold, _held ? "Release" : "Hold", queueBlock, true));
            list.Add(Item(TicketActionKind.RunNow, "Run Now", queueBlock, true));
            if (_launcher != null)
            {
                list.Add(Item(TicketActionKind.LaunchSelectiveSession, "Launch Selective Session", queueBlock, true));
            }
            list.Add(Item(TicketActionKind.OpenFolder, "Open Folder", has ? string.Empty : lockedReason, false));
            list.Add(Item(TicketActionKind.CopyTicketId, "Copy Ticket ID", has ? string.Empty : lockedReason, false));
            if (_voice != null)
            {
                list.Add(Item(TicketActionKind.DictateVoiceNote, "Dictate Voice Note", queueBlock, true));
            }
            return list;
        }

        public TicketActionItem? Find(TicketActionKind kind)
        {
            foreach (TicketActionItem item in GetActions())
            {
                if (item.Kind == kind) return item;
            }
            return null;
        }

        public async Task<TicketActionResult> ExecuteAsync(TicketActionKind kind, CancellationToken ct = default)
        {
            TicketActionItem? item = Find(kind);
            if (item == null) return Fail("Action is not available.");
            if (!item.Enabled) return Fail(item.DisabledReason.Length > 0 ? item.DisabledReason : "Action is disabled.");

            TicketHeaderMetadata meta = _document!.Metadata;
            string target = meta.Target;
            _busy = true;
            RaiseChanged();
            try
            {
                switch (kind)
                {
                    case TicketActionKind.Pin:
                    case TicketActionKind.Unpin:
                    {
                        bool pin = kind == TicketActionKind.Pin;
                        TicketActionResult r = FromCli(await _queue.PinAsync(meta.RepoKey, meta.TicketId, pin, ct).ConfigureAwait(false));
                        if (r.Success) _pinned = pin;
                        return r;
                    }
                    case TicketActionKind.Hold:
                    case TicketActionKind.Release:
                    {
                        bool hold = kind == TicketActionKind.Hold;
                        TicketActionResult r = FromCli(await _queue.HoldAsync(target, hold, ct).ConfigureAwait(false));
                        if (r.Success) _held = hold;
                        return r;
                    }
                    case TicketActionKind.RunNow:
                        return FromCli(await _queue.RunNowAsync(target, ct).ConfigureAwait(false));
                    case TicketActionKind.LaunchSelectiveSession:
                    {
                        SelectiveSessionLaunchResult res = await _launcher!.LaunchAsync(new SelectiveSessionRequest
                        {
                            RepoKey = meta.RepoKey,
                            TicketId = meta.TicketId,
                            Target = target,
                            SpecPath = _document.FilePath,
                            WorkingDirectory = _document.RepoRoot
                        }, ct).ConfigureAwait(false);
                        return new TicketActionResult { Success = res.Launched, Message = res.Message };
                    }
                    case TicketActionKind.OpenFolder:
                    {
                        string folder = SpecFolder(_document);
                        bool ok = folder.Length > 0 && _shell.OpenFolder(folder);
                        return new TicketActionResult { Success = ok, Message = ok ? folder : "The spec folder could not be opened." };
                    }
                    case TicketActionKind.CopyTicketId:
                    {
                        bool ok = _shell.CopyText(target);
                        return new TicketActionResult { Success = ok, Message = ok ? "Copied " + target : "The clipboard is not available." };
                    }
                    case TicketActionKind.DictateVoiceNote:
                    {
                        TicketVoiceNoteResult res = await _voice!.RecordAsync(new TicketVoiceNoteRequest
                        {
                            RepoKey = meta.RepoKey,
                            TicketId = meta.TicketId,
                            SpecPath = _document.FilePath
                        }, ct).ConfigureAwait(false);
                        return new TicketActionResult { Success = res.Saved, Message = res.Message };
                    }
                    default:
                        return Fail("Action is not available.");
                }
            }
            catch (OperationCanceledException)
            {
                return Fail("Cancelled.");
            }
            catch (Exception ex)
            {
                return Fail(ex.Message);
            }
            finally
            {
                _busy = false;
                RaiseChanged();
            }
        }

        public static string SpecFolder(TicketWorkbenchDocument? document)
        {
            if (document == null || string.IsNullOrEmpty(document.FilePath)) return string.Empty;
            return Path.GetDirectoryName(document.FilePath) ?? string.Empty;
        }

        private TicketActionItem Item(TicketActionKind kind, string label, string blockReason, bool mutates)
        {
            return new TicketActionItem
            {
                Kind = kind,
                Id = "ticket.action." + kind.ToString().ToLowerInvariant(),
                Label = label,
                Enabled = blockReason.Length == 0,
                DisabledReason = blockReason,
                MutatesQueue = mutates
            };
        }

        private static TicketActionResult FromCli(PortfolioCliResult res)
        {
            return new TicketActionResult { Success = res.Success, Message = res.Message };
        }

        private static TicketActionResult Fail(string message)
        {
            return new TicketActionResult { Success = false, Message = message };
        }

        private void RaiseChanged() => StateChanged?.Invoke(this, EventArgs.Empty);
    }
}
