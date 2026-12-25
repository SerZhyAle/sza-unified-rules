#nullable enable
// CANONR-1033 (child 3/6 of CANONR-0937): decoupled escalation, workbench, selective-session,
// build-launch, copy, and voice-dictation seams for the PQShell Modern Inbox, Approvals, and
// Interactive Quiz Workbench. Pure .NET: zero WPF, zero WinForms, zero network, zero file writes.
using System;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.InboxQuiz
{
    public enum InboxToastKind
    {
        Info = 0,
        Success = 1,
        Warning = 2,
        Error = 3,
    }

    public sealed class InboxToastEventArgs : EventArgs
    {
        public InboxToastEventArgs(InboxToastKind kind, string message, string ticketRef = "")
        {
            Kind = kind;
            Message = message ?? string.Empty;
            TicketRef = ticketRef ?? string.Empty;
        }

        public InboxToastKind Kind { get; }
        public string Message { get; }
        public string TicketRef { get; }
    }

    public sealed class InboxAiQuizEscalationRequest
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string ContextSummary { get; init; } = string.Empty;
        public InboxTabKind SourceTab { get; init; } = InboxTabKind.SpecApprovals;

        public string Target
        {
            get
            {
                string explicitRef = (TicketRef ?? string.Empty).Trim();
                if (explicitRef.Length > 0)
                {
                    return explicitRef;
                }
                string repo = (Repo ?? string.Empty).Trim();
                string id = (TicketId ?? string.Empty).Trim();
                if (repo.Length > 0 && id.Length > 0)
                {
                    return repo + ":" + id;
                }
                return id.Length > 0 ? id : repo;
            }
        }

        public string SlashCommand
        {
            get
            {
                string target = Target;
                return target.Length > 0 ? "/sq " + target : "/sq";
            }
        }
    }

    public sealed class InboxAiQuizEscalationResult
    {
        public bool Launched { get; init; }
        public bool UsedFallback { get; init; }
        public string SessionId { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;

        public static InboxAiQuizEscalationResult Succeeded(string message, string sessionId = "", bool usedFallback = false)
        {
            return new InboxAiQuizEscalationResult
            {
                Launched = true,
                UsedFallback = usedFallback,
                SessionId = sessionId ?? string.Empty,
                Message = message ?? string.Empty,
            };
        }

        public static InboxAiQuizEscalationResult Failed(string message)
        {
            return new InboxAiQuizEscalationResult
            {
                Launched = false,
                UsedFallback = false,
                SessionId = string.Empty,
                Message = message ?? "AI Quiz session could not be started.",
            };
        }
    }

    /// <summary>
    /// Launches a focused interactive AI Quiz session (<c>/sq &lt;repo&gt;:&lt;id&gt;</c>)
    /// for a specific inbox ticket without requiring manual terminal setup.
    /// </summary>
    public interface IInboxAiQuizEscalator
    {
        Task<InboxAiQuizEscalationResult> EscalateAsync(InboxAiQuizEscalationRequest request, CancellationToken ct = default);
    }

    public sealed class InboxBuildLaunchRequest
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string BuildHintPath { get; init; } = string.Empty;
        public ManualTestPlatform Platform { get; init; } = ManualTestPlatform.Other;
    }

    public sealed class InboxBuildLaunchResult
    {
        public bool Opened { get; init; }
        public string ResolvedPath { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;

        public static InboxBuildLaunchResult Succeeded(string resolvedPath, string message = "")
        {
            return new InboxBuildLaunchResult
            {
                Opened = true,
                ResolvedPath = resolvedPath ?? string.Empty,
                Message = string.IsNullOrWhiteSpace(message) ? (resolvedPath ?? "Opened.") : message,
            };
        }

        public static InboxBuildLaunchResult Failed(string message)
        {
            return new InboxBuildLaunchResult
            {
                Opened = false,
                ResolvedPath = string.Empty,
                Message = message ?? "Could not open build or folder.",
            };
        }
    }

    /// <summary>
    /// Opens the latest build artifact or containing app folder for a manual device check
    /// without running a publish or release flow.
    /// </summary>
    public interface IInboxBuildLauncher
    {
        Task<InboxBuildLaunchResult> OpenBuildOrFolderAsync(InboxBuildLaunchRequest request, CancellationToken ct = default);
    }

    /// <summary>
    /// Decoupled host integration bundle for Inbox &amp; Quiz views. Every unregistered seam
    /// reports <c>false</c> from its capability property so views hide unwired actions instead of
    /// rendering dead buttons.
    /// </summary>
    public sealed class InboxQuizHooks
    {
        public static InboxQuizHooks Empty { get; } = new InboxQuizHooks();

        public IInboxAiQuizEscalator? AiQuizEscalator { get; init; }
        public ITicketWorkbenchOpener? TicketWorkbenchOpener { get; init; }
        public ISelectiveSessionLauncher? SelectiveSessionLauncher { get; init; }
        public IVoiceInputProvider? VoiceInputProvider { get; init; }
        public IInboxBuildLauncher? BuildLauncher { get; init; }
        public Action<string>? CopyTextHandler { get; init; }

        public bool CanEscalateToAiQuiz => AiQuizEscalator != null;
        public bool CanOpenWorkbench => TicketWorkbenchOpener != null;
        public bool CanLaunchSelectiveSession => SelectiveSessionLauncher != null;
        public bool CanDictateVoice => VoiceInputProvider != null && VoiceInputProvider.IsAvailable;
        public bool CanLaunchBuild => BuildLauncher != null;
        public bool CanCopyText => CopyTextHandler != null;

        public async Task<InboxAiQuizEscalationResult> EscalateToAiQuizAsync(
            InboxAiQuizEscalationRequest request,
            CancellationToken ct = default)
        {
            if (request == null || request.Target.Length == 0)
            {
                return InboxAiQuizEscalationResult.Failed("Ticket reference is empty.");
            }
            if (AiQuizEscalator == null)
            {
                return InboxAiQuizEscalationResult.Failed("AI Quiz session launcher is not connected.");
            }
            try
            {
                InboxAiQuizEscalationResult? result = await AiQuizEscalator.EscalateAsync(request, ct).ConfigureAwait(false);
                return result ?? InboxAiQuizEscalationResult.Failed("AI Quiz session launcher returned no result.");
            }
            catch (OperationCanceledException)
            {
                return InboxAiQuizEscalationResult.Failed("Cancelled.");
            }
            catch (Exception ex)
            {
                return InboxAiQuizEscalationResult.Failed(ex.Message);
            }
        }

        public bool TryOpenWorkbench(string repoKey, string ticketId, string? specPath = null)
        {
            if (TicketWorkbenchOpener == null || string.IsNullOrWhiteSpace(ticketId))
            {
                return false;
            }
            return TicketWorkbenchOpener.OpenTicket((repoKey ?? string.Empty).Trim(), ticketId.Trim(), specPath);
        }

        public async Task<SelectiveSessionLaunchResult> LaunchSelectiveSessionAsync(
            SelectiveSessionRequest request,
            CancellationToken ct = default)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.Target))
            {
                return new SelectiveSessionLaunchResult { Launched = false, Message = "Ticket target is empty." };
            }
            if (SelectiveSessionLauncher == null)
            {
                return new SelectiveSessionLaunchResult { Launched = false, Message = "Selective session launcher is not connected." };
            }
            try
            {
                SelectiveSessionLaunchResult? result = await SelectiveSessionLauncher.LaunchAsync(request, ct).ConfigureAwait(false);
                return result ?? new SelectiveSessionLaunchResult { Launched = false, Message = "Selective session launcher returned no result." };
            }
            catch (OperationCanceledException)
            {
                return new SelectiveSessionLaunchResult { Launched = false, Message = "Cancelled." };
            }
            catch (Exception ex)
            {
                return new SelectiveSessionLaunchResult { Launched = false, Message = ex.Message };
            }
        }

        public async Task<InboxBuildLaunchResult> LaunchBuildOrFolderAsync(
            InboxBuildLaunchRequest request,
            CancellationToken ct = default)
        {
            if (request == null)
            {
                return InboxBuildLaunchResult.Failed("Build launch request is empty.");
            }
            if (BuildLauncher == null)
            {
                return InboxBuildLaunchResult.Failed("Build launcher is not connected.");
            }
            try
            {
                InboxBuildLaunchResult? result = await BuildLauncher.OpenBuildOrFolderAsync(request, ct).ConfigureAwait(false);
                return result ?? InboxBuildLaunchResult.Failed("Build launcher returned no result.");
            }
            catch (OperationCanceledException)
            {
                return InboxBuildLaunchResult.Failed("Cancelled.");
            }
            catch (Exception ex)
            {
                return InboxBuildLaunchResult.Failed(ex.Message);
            }
        }

        public async Task<VoiceDictationResult> DictateOnceAsync(
            string repoKey,
            string ticketId,
            string? existingText,
            string? languageHint = null,
            CancellationToken ct = default)
        {
            IVoiceInputProvider? provider = VoiceInputProvider;
            if (provider == null || !provider.IsAvailable)
            {
                return VoiceDictationResult.FromError("Voice input is not available.");
            }

            var request = new VoiceDictationRequest
            {
                ProjectKey = repoKey ?? string.Empty,
                SessionId = ticketId ?? string.Empty,
                LanguageHint = languageHint,
                ExistingPromptText = existingText ?? string.Empty,
            };

            try
            {
                VoiceDictationResult? result = await provider.CaptureOnceAsync(request, ct).ConfigureAwait(false);
                return result ?? VoiceDictationResult.FromError("Voice input returned no result.");
            }
            catch (OperationCanceledException)
            {
                return VoiceDictationResult.FromCancel();
            }
            catch (Exception ex)
            {
                return VoiceDictationResult.FromError(ex.Message);
            }
        }

        public void CancelVoiceDictation()
        {
            VoiceInputProvider?.CancelActiveCapture();
        }

        public bool CopyText(string? text)
        {
            if (CopyTextHandler == null || string.IsNullOrEmpty(text))
            {
                return false;
            }
            CopyTextHandler(text);
            return true;
        }

        /// <summary>
        /// Joins newly dictated text onto existing input wording without newlines or auto-submission.
        /// </summary>
        public static string MergeDictatedText(string? existing, string? dictated)
        {
            string cleanNew = (dictated ?? string.Empty).Replace("\r\n", " ").Replace('\r', ' ').Replace('\n', ' ').Trim();
            string cleanOld = (existing ?? string.Empty).Trim();
            if (cleanNew.Length == 0)
            {
                return cleanOld;
            }
            if (cleanOld.Length == 0)
            {
                return cleanNew;
            }
            return cleanOld + " " + cleanNew;
        }
    }
}
