#nullable enable
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.Voice
{
    /// <summary>
    /// Adapter implementing <see cref="ITicketVoiceNoteProvider"/> for the Ticket Workbench
    /// action strip (CANONR-0933 / CANONR-0997). Preserves the recorded WAV clip inside the
    /// ticket's <c>attachments/</c> folder while refusing archived/read-only tickets.
    /// </summary>
    public sealed class ModernTicketVoiceNoteProvider : ITicketVoiceNoteProvider
    {
        private readonly IVoiceInputProvider _voiceProvider;
        private readonly TicketAttachmentIntakeService _intakeService;

        public ModernTicketVoiceNoteProvider(
            IVoiceInputProvider voiceProvider,
            TicketAttachmentIntakeService? intakeService = null)
        {
            _voiceProvider = voiceProvider ?? throw new ArgumentNullException(nameof(voiceProvider));
            _intakeService = intakeService ?? new TicketAttachmentIntakeService();
        }

        public async Task<TicketVoiceNoteResult> RecordAsync(
            TicketVoiceNoteRequest request,
            CancellationToken ct)
        {
            if (request == null)
            {
                return new TicketVoiceNoteResult
                {
                    Saved = false,
                    Message = "Voice note request was empty."
                };
            }

            if (!string.IsNullOrWhiteSpace(request.SpecPath) && File.Exists(request.SpecPath))
            {
                TicketWorkbenchDocument precheckDoc = TicketWorkbenchDocumentReader.Load(
                    request.SpecPath,
                    repoKey: request.RepoKey,
                    ticketId: request.TicketId);
                if (precheckDoc.Metadata.IsReadOnly)
                {
                    string reason = string.IsNullOrWhiteSpace(precheckDoc.Metadata.ReadOnlyReason)
                        ? "Ticket is read-only."
                        : precheckDoc.Metadata.ReadOnlyReason;
                    return new TicketVoiceNoteResult
                    {
                        Saved = false,
                        Message = $"Archived ticket: {reason}"
                    };
                }
            }

            var dictationRequest = new VoiceDictationRequest
            {
                ProjectKey = request.RepoKey ?? string.Empty,
                SessionId = request.TicketId ?? string.Empty
            };

            VoiceDictationResult result = await _voiceProvider.CaptureOnceAsync(dictationRequest, ct).ConfigureAwait(false);
            if (result.Cancelled)
            {
                return new TicketVoiceNoteResult
                {
                    Saved = false,
                    Message = "Voice note cancelled."
                };
            }

            if (!result.Succeeded)
            {
                return new TicketVoiceNoteResult
                {
                    Saved = false,
                    Message = result.ErrorMessage ?? "Voice note capture failed."
                };
            }

            string audioPath = result.AudioAttachmentPath ?? string.Empty;
            string verbatim = (result.Text ?? string.Empty).Trim();

            if (!string.IsNullOrWhiteSpace(request.SpecPath) && File.Exists(request.SpecPath))
            {
                TicketWorkbenchDocument doc = TicketWorkbenchDocumentReader.Load(
                    request.SpecPath,
                    repoKey: request.RepoKey,
                    ticketId: request.TicketId);
                if (doc.Metadata.IsReadOnly)
                {
                    return new TicketVoiceNoteResult
                    {
                        Saved = false,
                        Message = $"Archived ticket: {doc.Metadata.ReadOnlyReason}"
                    };
                }

                if (!string.IsNullOrWhiteSpace(audioPath) && File.Exists(audioPath))
                {
                    TicketAttachmentIntakeResult import = _intakeService.ImportFiles(doc, new[] { audioPath });
                    if (!import.Success)
                    {
                        return new TicketVoiceNoteResult
                        {
                            Saved = false,
                            Message = import.Message
                        };
                    }

                    string summary = verbatim.Length > 0
                        ? $"Attached voice note ({Path.GetFileName(audioPath)}): {verbatim}"
                        : $"Attached voice note ({Path.GetFileName(audioPath)}).";
                    return new TicketVoiceNoteResult
                    {
                        Saved = true,
                        Message = summary
                    };
                }
            }

            string fallbackMessage = verbatim.Length > 0
                ? $"Voice note recorded: {verbatim}"
                : (!string.IsNullOrWhiteSpace(audioPath)
                    ? $"Voice note recorded: {Path.GetFileName(audioPath)}"
                    : "Voice note recorded.");
            return new TicketVoiceNoteResult
            {
                Saved = true,
                Message = fallbackMessage
            };
        }
    }

    /// <summary>
    /// Reusable adapter implementing <see cref="IModernRemarksVoiceService"/> for Quiz/Approval
    /// remarks boxes (CANONR-0937). Inserts spoken wording verbatim into the target text field
    /// without ever creating a separate unrelated ticket.
    /// </summary>
    public sealed class ModernRemarksVoiceService : IModernRemarksVoiceService, IDisposable
    {
        private readonly IVoiceInputProvider _voiceProvider;
        private bool _disposed;

        public ModernRemarksVoiceService(IVoiceInputProvider voiceProvider)
        {
            _voiceProvider = voiceProvider ?? throw new ArgumentNullException(nameof(voiceProvider));
            _voiceProvider.AvailabilityChanged += OnProviderAvailabilityChanged;
        }

        public bool IsAvailable => _voiceProvider.IsAvailable;

        public event EventHandler<bool>? AvailabilityChanged;

        public async Task<ModernRemarksVoiceResult> DictateRemarksAsync(
            ModernRemarksVoiceRequest request,
            CancellationToken cancellationToken = default)
        {
            if (request == null)
            {
                return new ModernRemarksVoiceResult
                {
                    Succeeded = false,
                    ErrorMessage = "Remarks dictation request was empty."
                };
            }

            if (!_voiceProvider.IsAvailable)
            {
                return new ModernRemarksVoiceResult
                {
                    Succeeded = false,
                    MergedText = request.ExistingText ?? string.Empty,
                    ErrorMessage = "Voice input provider is unavailable."
                };
            }

            var dictationRequest = new VoiceDictationRequest
            {
                SessionId = request.TargetId ?? string.Empty,
                ProjectKey = request.ProjectKey ?? string.Empty,
                LanguageHint = request.LanguageHint,
                ExistingPromptText = request.ExistingText ?? string.Empty
            };

            VoiceDictationResult result = await _voiceProvider.CaptureOnceAsync(dictationRequest, cancellationToken).ConfigureAwait(false);
            if (result.Cancelled)
            {
                return new ModernRemarksVoiceResult
                {
                    Succeeded = false,
                    Cancelled = true,
                    MergedText = request.ExistingText ?? string.Empty
                };
            }

            if (!result.Succeeded)
            {
                return new ModernRemarksVoiceResult
                {
                    Succeeded = false,
                    MergedText = request.ExistingText ?? string.Empty,
                    PreservedAudioPath = result.AudioAttachmentPath,
                    ErrorMessage = result.ErrorMessage ?? "Dictation failed."
                };
            }

            string verbatim = result.Text ?? string.Empty;
            string merged = ModernVoiceTextMerger.MergeInlineText(request.ExistingText, verbatim);
            return new ModernRemarksVoiceResult
            {
                Succeeded = true,
                VerbatimText = verbatim,
                MergedText = merged,
                PreservedAudioPath = result.AudioAttachmentPath,
                DetectedLanguage = result.DetectedLanguage
            };
        }

        public void CancelActiveDictation()
        {
            _voiceProvider.CancelActiveCapture();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _voiceProvider.AvailabilityChanged -= OnProviderAvailabilityChanged;
        }

        private void OnProviderAvailabilityChanged(object? sender, bool available)
        {
            AvailabilityChanged?.Invoke(this, available);
        }
    }
}
