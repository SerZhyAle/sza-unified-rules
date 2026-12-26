#nullable enable
// CANONR-1085 (child 3/5 of CANONR-0938): decoupled cross-surface navigation hooks for the
// PQShell Release Preparation and Build Delivery Command Center.
// Pure .NET: zero WPF, zero Terminal/Workbench/RemoteBridge assembly dependencies, zero network ports,
// zero file writes, zero auto-probe timers, zero subprocess launches.
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    public enum ReleaseNavigationActionKind
    {
        OpenGuidedReleaseSession,
        OpenTicketWorkbench,
        OpenReleaseNotes,
        NotifyAndroidDelivery,
    }

    /// <summary>Request payload handed to the attended interactive session deck hook after Owner Go approval.</summary>
    public sealed class GuidedReleaseSessionRequest
    {
        public string ProjectKey { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
        public string RepoPath { get; init; } = string.Empty;
        public IReadOnlyList<string> Channels { get; init; } = Array.Empty<string>();
        public string PreflightVerdict { get; init; } = string.Empty;
        public string OwnerNote { get; init; } = string.Empty;
        public string Prompt { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public ReleaseGoApprovalRecord? ApprovalRecord { get; init; }
    }

    /// <summary>Target ticket payload handed to Ticket Workbench or fallback spec opener.</summary>
    public sealed class ReleaseTicketTarget
    {
        public string RepoKey { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;

        public string TargetKey
        {
            get
            {
                string repo = (RepoKey ?? string.Empty).Trim();
                string ticket = (TicketId ?? string.Empty).Trim();
                if (repo.Length > 0 && ticket.Length > 0)
                {
                    return string.Concat(repo, ":", ticket);
                }

                return ticket.Length > 0 ? ticket : repo;
            }
        }
    }

    /// <summary>Target release-notes file or repository location handed to the viewer/opener hook.</summary>
    public sealed class ReleaseNotesTarget
    {
        public string RepoKey { get; init; } = string.Empty;
        public string RepoPath { get; init; } = string.Empty;
        public string FilePath { get; init; } = string.Empty;
        public string Version { get; init; } = string.Empty;
    }

    /// <summary>Outcome returned by a Release Center cross-surface navigation hook.</summary>
    public sealed class ReleaseHookResult
    {
        public bool Handled { get; init; }
        public bool UsedFallback { get; init; }
        public bool Rejected { get; init; }
        public string Message { get; init; } = string.Empty;

        public static ReleaseHookResult Success(string message = "") =>
            new ReleaseHookResult
            {
                Handled = true,
                UsedFallback = false,
                Rejected = false,
                Message = message ?? string.Empty,
            };

        public static ReleaseHookResult Fallback(string message = "") =>
            new ReleaseHookResult
            {
                Handled = true,
                UsedFallback = true,
                Rejected = false,
                Message = message ?? string.Empty,
            };

        public static ReleaseHookResult Unavailable(string message) =>
            new ReleaseHookResult
            {
                Handled = false,
                UsedFallback = false,
                Rejected = false,
                Message = message ?? string.Empty,
            };

        public static ReleaseHookResult Reject(string message) =>
            new ReleaseHookResult
            {
                Handled = false,
                UsedFallback = false,
                Rejected = true,
                Message = message ?? string.Empty,
            };
    }

    /// <summary>
    /// Decoupled cross-surface navigation callback seam connecting the Release Center to
    /// Terminal Deck / selective session launcher, Ticket Workbench, release-notes opener,
    /// and in-process RemoteBridge build delivery notifications.
    /// </summary>
    public sealed class ReleaseCenterNavigationHooks
    {
        public static ReleaseCenterNavigationHooks Empty { get; } = new ReleaseCenterNavigationHooks();

        public Func<GuidedReleaseSessionRequest, CancellationToken, Task<ReleaseHookResult>>? OpenGuidedReleaseSessionHandler { get; init; }
        public Func<GuidedReleaseSessionRequest, CancellationToken, Task<ReleaseHookResult>>? FallbackOpenGuidedReleaseSessionHandler { get; init; }
        public Func<ReleaseTicketTarget, ReleaseHookResult>? OpenTicketWorkbenchHandler { get; init; }
        public Func<ReleaseTicketTarget, ReleaseHookResult>? FallbackOpenSpecHandler { get; init; }
        public Func<ReleaseNotesTarget, ReleaseHookResult>? OpenReleaseNotesHandler { get; init; }
        public Func<ReleaseNotesTarget, ReleaseHookResult>? FallbackOpenReleaseNotesHandler { get; init; }
        public Func<ReleaseDeliveryResult, ReleaseHookResult>? NotifyAndroidDeliveryHandler { get; init; }

        public bool CanOpenGuidedReleaseSession =>
            OpenGuidedReleaseSessionHandler != null || FallbackOpenGuidedReleaseSessionHandler != null;

        public bool CanOpenTicketWorkbench =>
            OpenTicketWorkbenchHandler != null || FallbackOpenSpecHandler != null;

        public bool CanOpenReleaseNotes =>
            OpenReleaseNotesHandler != null || FallbackOpenReleaseNotesHandler != null;

        public bool CanNotifyAndroidDelivery =>
            NotifyAndroidDeliveryHandler != null;

        public bool CanInvoke(ReleaseNavigationActionKind kind)
        {
            return kind switch
            {
                ReleaseNavigationActionKind.OpenGuidedReleaseSession => CanOpenGuidedReleaseSession,
                ReleaseNavigationActionKind.OpenTicketWorkbench => CanOpenTicketWorkbench,
                ReleaseNavigationActionKind.OpenReleaseNotes => CanOpenReleaseNotes,
                ReleaseNavigationActionKind.NotifyAndroidDelivery => CanNotifyAndroidDelivery,
                _ => false,
            };
        }

        /// <summary>
        /// Defense-in-depth wrapper: refuses guided session launch unless backed by a valid
        /// PASS-preflight ApprovalRecord whose exact project key and version match the request.
        /// </summary>
        public async Task<ReleaseHookResult> OpenGuidedReleaseSessionAsync(
            GuidedReleaseSessionRequest? request,
            CancellationToken ct = default)
        {
            if (ct.IsCancellationRequested)
            {
                return ReleaseHookResult.Unavailable("Guided release session launch was cancelled.");
            }

            if (request == null)
            {
                return ReleaseHookResult.Reject("Guided release session request is required.");
            }

            ReleaseGoApprovalRecord? approval = request.ApprovalRecord;
            if (approval == null)
            {
                return ReleaseHookResult.Reject("Guided release session requires an audited Owner Go approval record.");
            }

            string projectKey = (request.ProjectKey ?? string.Empty).Trim();
            string version = (request.Version ?? string.Empty).Trim();
            if (projectKey.Length == 0 || version.Length == 0)
            {
                return ReleaseHookResult.Reject("Guided release session requires exact project key and version.");
            }

            if (!string.Equals(projectKey, approval.ProjectKey, StringComparison.Ordinal))
            {
                return ReleaseHookResult.Reject(
                    $"Session project key '{projectKey}' does not match approval record '{approval.ProjectKey}'.");
            }

            if (!string.Equals(version, approval.Version, StringComparison.Ordinal))
            {
                return ReleaseHookResult.Reject(
                    $"Session version '{version}' does not match approval record '{approval.Version}'.");
            }

            if (!string.Equals(approval.PreflightVerdict, ReleaseGoGateService.RequiredPreflightVerdict, StringComparison.Ordinal))
            {
                return ReleaseHookResult.Reject(
                    $"Guided release session requires PASS preflight verdict (got '{approval.PreflightVerdict}').");
            }

            if (string.IsNullOrWhiteSpace(request.Prompt))
            {
                return ReleaseHookResult.Reject("Guided release session prompt cannot be empty.");
            }

            if (!CanOpenGuidedReleaseSession)
            {
                return ReleaseHookResult.Unavailable("Guided release session launcher is not connected.");
            }

            string? primaryError = null;
            if (OpenGuidedReleaseSessionHandler != null)
            {
                try
                {
                    ReleaseHookResult? primaryResult = await OpenGuidedReleaseSessionHandler(request, ct).ConfigureAwait(false);
                    if (primaryResult != null && primaryResult.Handled)
                    {
                        return primaryResult;
                    }

                    if (primaryResult != null && primaryResult.Rejected)
                    {
                        return primaryResult;
                    }

                    primaryError = primaryResult?.Message;
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return ReleaseHookResult.Unavailable("Guided release session launch was cancelled.");
                }
                catch (Exception ex)
                {
                    primaryError = ex.Message;
                }
            }

            if (FallbackOpenGuidedReleaseSessionHandler != null)
            {
                try
                {
                    ReleaseHookResult? fallbackResult = await FallbackOpenGuidedReleaseSessionHandler(request, ct).ConfigureAwait(false);
                    if (fallbackResult != null && fallbackResult.Handled)
                    {
                        return ReleaseHookResult.Fallback(fallbackResult.Message);
                    }

                    return fallbackResult ?? ReleaseHookResult.Unavailable("Fallback guided release launcher did not handle the request.");
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return ReleaseHookResult.Unavailable("Guided release session launch was cancelled.");
                }
                catch (Exception ex)
                {
                    return ReleaseHookResult.Unavailable($"Fallback guided release launcher failed: {ex.Message}");
                }
            }

            return ReleaseHookResult.Unavailable(
                string.IsNullOrWhiteSpace(primaryError)
                    ? "Guided release session launcher did not handle the request."
                    : primaryError);
        }

        public ReleaseHookResult OpenTicketWorkbench(ReleaseTicketTarget? target)
        {
            if (target == null ||
                (string.IsNullOrWhiteSpace(target.TicketId) && string.IsNullOrWhiteSpace(target.SpecPath)))
            {
                return ReleaseHookResult.Unavailable("Ticket target is empty.");
            }

            return InvokeWithFallback(
                target,
                OpenTicketWorkbenchHandler,
                FallbackOpenSpecHandler,
                "Ticket Workbench is not connected.");
        }

        public ReleaseHookResult OpenReleaseNotes(ReleaseNotesTarget? target)
        {
            if (target == null ||
                (string.IsNullOrWhiteSpace(target.FilePath) && string.IsNullOrWhiteSpace(target.RepoPath)))
            {
                return ReleaseHookResult.Unavailable("Release notes target is empty.");
            }

            if (HasControlCharacters(target.FilePath) || HasControlCharacters(target.RepoPath))
            {
                return ReleaseHookResult.Reject("Release notes target contains invalid control characters.");
            }

            return InvokeWithFallback(
                target,
                OpenReleaseNotesHandler,
                FallbackOpenReleaseNotesHandler,
                "Release notes viewer is not connected.");
        }

        /// <summary>Publishes a completed private build delivery event in-process when the bridge hook is connected.</summary>
        public ReleaseHookResult NotifyAndroidDelivery(ReleaseDeliveryResult? delivery)
        {
            if (delivery == null)
            {
                return ReleaseHookResult.Reject("Build delivery payload is required.");
            }

            if (!delivery.Ok || !delivery.Delivered)
            {
                return ReleaseHookResult.Reject("Cannot notify Android companion for an incomplete or failed delivery.");
            }

            if (string.IsNullOrWhiteSpace(delivery.ProjectKey) || string.IsNullOrWhiteSpace(delivery.Version))
            {
                return ReleaseHookResult.Reject("Build delivery notification requires project key and version.");
            }

            Func<ReleaseDeliveryResult, ReleaseHookResult>? handler = NotifyAndroidDeliveryHandler;
            if (handler == null)
            {
                return ReleaseHookResult.Unavailable("Android delivery notification bridge is not connected.");
            }

            try
            {
                ReleaseHookResult? result = handler(delivery);
                return result ?? ReleaseHookResult.Unavailable("Android delivery notification handler returned no result.");
            }
            catch (Exception ex)
            {
                return ReleaseHookResult.Unavailable($"Android delivery notification failed: {ex.Message}");
            }
        }

        private static ReleaseHookResult InvokeWithFallback<T>(
            T payload,
            Func<T, ReleaseHookResult>? primary,
            Func<T, ReleaseHookResult>? fallback,
            string unavailableMessage)
        {
            string? primaryError = null;
            if (primary != null)
            {
                try
                {
                    ReleaseHookResult? result = primary(payload);
                    if (result != null && result.Handled)
                    {
                        return result;
                    }

                    if (result != null && result.Rejected)
                    {
                        return result;
                    }

                    primaryError = result?.Message;
                }
                catch (Exception ex)
                {
                    primaryError = ex.Message;
                }
            }

            if (fallback != null)
            {
                try
                {
                    ReleaseHookResult? fbResult = fallback(payload);
                    if (fbResult != null && fbResult.Handled)
                    {
                        return ReleaseHookResult.Fallback(fbResult.Message);
                    }

                    return fbResult ?? ReleaseHookResult.Unavailable(unavailableMessage);
                }
                catch (Exception ex)
                {
                    return ReleaseHookResult.Unavailable($"Fallback handler failed: {ex.Message}");
                }
            }

            return ReleaseHookResult.Unavailable(
                string.IsNullOrWhiteSpace(primaryError) ? unavailableMessage : primaryError);
        }

        private static bool HasControlCharacters(string? value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return false;
            }

            for (int i = 0; i < value.Length; i++)
            {
                if (value[i] < 0x20 || value[i] == 0x7F)
                {
                    return true;
                }
            }

            return false;
        }
    }
}
