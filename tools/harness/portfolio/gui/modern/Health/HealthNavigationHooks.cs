#nullable enable
// CANONR-1039 (child 3/5 of CANONR-0939): decoupled cross-surface action hook seam and
// strict http:// / https:// URL allowlist validator for the PQShell Portfolio Health Hub.
// Pure .NET: zero WPF, zero network/socket APIs, zero file writes, zero product literals.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Health
{
    public enum HealthActionKind
    {
        OpenTicket,
        OpenDraftSpecDialog,
        LaunchAiSession,
        TriggerNightlyCheck,
        OpenExternalUrl,
    }

    public enum HealthAiSessionKind
    {
        FixNightlyFailure,
        DraftPublicReply,
    }

    /// <summary>Target ticket for opening inside Ticket Workbench or a fallback spec viewer.</summary>
    public sealed class HealthTicketTarget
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

    /// <summary>Request payload for launching an interactive AI fix or draft-only reply session.</summary>
    public sealed class HealthAiSessionRequest
    {
        public HealthAiSessionKind Kind { get; init; }
        public string RepoKey { get; init; } = string.Empty;
        public string WorkingDirectory { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Prompt { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string SourceUrl { get; init; } = string.Empty;
        public string ProductChannel { get; init; } = string.Empty;
        public bool DraftOnly { get; init; } = true;
        public bool ForbidAutoPost { get; init; } = true;
    }

    /// <summary>Request payload for triggering a project's nightly check through the launcher hook.</summary>
    public sealed class HealthNightlyCheckRequest
    {
        public string RepoKey { get; init; } = string.Empty;
        public string RepoPath { get; init; } = string.Empty;
        public string ResultFilePath { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
    }

    /// <summary>Validation outcome for an external source URL before shell launch.</summary>
    public sealed class HealthUrlValidationResult
    {
        public bool IsValid { get; init; }
        public string NormalizedUrl { get; init; } = string.Empty;
        public string Scheme { get; init; } = string.Empty;
        public string RejectionReason { get; init; } = string.Empty;

        public static HealthUrlValidationResult Valid(string normalizedUrl, string scheme) =>
            new HealthUrlValidationResult
            {
                IsValid = true,
                NormalizedUrl = normalizedUrl,
                Scheme = scheme,
            };

        public static HealthUrlValidationResult Invalid(string reason, string scheme = "") =>
            new HealthUrlValidationResult
            {
                IsValid = false,
                RejectionReason = reason,
                Scheme = scheme,
            };
    }

    /// <summary>Outcome of invoking a decoupled Health Hub navigation hook.</summary>
    public sealed class HealthHookResult
    {
        public bool Handled { get; init; }
        public bool UsedFallback { get; init; }
        public bool Rejected { get; init; }
        public string Message { get; init; } = string.Empty;

        public static HealthHookResult Success(string message = "") =>
            new HealthHookResult
            {
                Handled = true,
                UsedFallback = false,
                Rejected = false,
                Message = message,
            };

        public static HealthHookResult Fallback(string message) =>
            new HealthHookResult
            {
                Handled = true,
                UsedFallback = true,
                Rejected = false,
                Message = message,
            };

        public static HealthHookResult Unavailable(string message) =>
            new HealthHookResult
            {
                Handled = false,
                UsedFallback = false,
                Rejected = false,
                Message = message,
            };

        public static HealthHookResult Reject(string message) =>
            new HealthHookResult
            {
                Handled = false,
                UsedFallback = false,
                Rejected = true,
                Message = message,
            };
    }

    /// <summary>Strict allowlist validator permitting only well-formed http:// and https:// URLs.</summary>
    public static class HealthSourceUrlValidator
    {
        private static readonly Regex SchemePrefixRegex = new Regex(
            @"^(?<scheme>[A-Za-z][A-Za-z0-9+.\-]*):",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static HealthUrlValidationResult Validate(string? rawUrl)
        {
            if (string.IsNullOrWhiteSpace(rawUrl))
            {
                return HealthUrlValidationResult.Invalid("Source URL is empty.");
            }

            string trimmed = rawUrl.Trim();
            string candidateScheme = ExtractSchemePrefix(trimmed);
            bool hasDisallowedScheme = candidateScheme.Length > 0 &&
                !IsAllowedScheme(candidateScheme);

            if (hasDisallowedScheme)
            {
                return HealthUrlValidationResult.Invalid(
                    $"URL scheme '{candidateScheme}' is not allowed. Only http:// and https:// URLs may be opened.",
                    candidateScheme);
            }

            for (int i = 0; i < trimmed.Length; i++)
            {
                char ch = trimmed[i];
                if (ch < 0x20 || ch == 0x7F || char.IsWhiteSpace(ch))
                {
                    return HealthUrlValidationResult.Invalid(
                        "Source URL contains disallowed whitespace or control characters.");
                }
            }

            if (trimmed.IndexOf('\\') >= 0)
            {
                return HealthUrlValidationResult.Invalid(
                    "Source URL contains disallowed backslash characters.");
            }

            if (!Uri.TryCreate(trimmed, UriKind.Absolute, out Uri? uri))
            {
                return HealthUrlValidationResult.Invalid("Source URL is malformed.");
            }

            string scheme = uri.Scheme.ToLowerInvariant();
            if (!IsAllowedScheme(scheme))
            {
                return HealthUrlValidationResult.Invalid(
                    $"URL scheme '{uri.Scheme}' is not allowed. Only http:// and https:// URLs may be opened.",
                    scheme);
            }

            if (uri.IsFile || uri.IsUnc || string.IsNullOrWhiteSpace(uri.Host) || uri.HostNameType == UriHostNameType.Unknown)
            {
                return HealthUrlValidationResult.Invalid("Source URL must include a valid host name.", scheme);
            }

            if (!string.IsNullOrEmpty(uri.UserInfo))
            {
                return HealthUrlValidationResult.Invalid("Source URL must not contain embedded credentials.", scheme);
            }

            return HealthUrlValidationResult.Valid(uri.AbsoluteUri, scheme);
        }

        private static bool IsAllowedScheme(string scheme) =>
            string.Equals(scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase);

        private static string ExtractSchemePrefix(string text)
        {
            Match match = SchemePrefixRegex.Match(text);
            return match.Success ? match.Groups["scheme"].Value.ToLowerInvariant() : string.Empty;
        }
    }

    /// <summary>
    /// Decoupled cross-surface navigation hook seam so the Health Hub ships cleanly without
    /// hard dependencies on sibling waves (Ticket Workbench, Session Deck, Build Launcher).
    /// </summary>
    public sealed class HealthNavigationHooks
    {
        public static HealthNavigationHooks Empty { get; } = new HealthNavigationHooks();

        public Func<HealthTicketTarget, HealthHookResult>? OpenTicketHandler { get; init; }
        public Func<HealthTicketTarget, HealthHookResult>? FallbackOpenSpecHandler { get; init; }
        public Func<DraftSpecRequest, HealthHookResult>? OpenDraftSpecDialogHandler { get; init; }
        public Func<HealthAiSessionRequest, HealthHookResult>? LaunchAiSessionHandler { get; init; }
        public Func<HealthAiSessionRequest, HealthHookResult>? FallbackLaunchAiSessionHandler { get; init; }
        public Func<HealthNightlyCheckRequest, HealthHookResult>? TriggerNightlyCheckHandler { get; init; }
        public Func<HealthNightlyCheckRequest, HealthHookResult>? FallbackTriggerNightlyCheckHandler { get; init; }
        public Func<string, HealthHookResult>? OpenExternalUrlHandler { get; init; }
        public bool UseDefaultShellUrlOpener { get; init; } = true;

        public bool CanOpenTicket => OpenTicketHandler != null || FallbackOpenSpecHandler != null;
        public bool CanOpenDraftSpecDialog => OpenDraftSpecDialogHandler != null;
        public bool CanLaunchAiSession => LaunchAiSessionHandler != null || FallbackLaunchAiSessionHandler != null;
        public bool CanTriggerNightlyCheck => TriggerNightlyCheckHandler != null || FallbackTriggerNightlyCheckHandler != null;
        public bool CanOpenExternalUrl => OpenExternalUrlHandler != null || UseDefaultShellUrlOpener;

        public bool CanInvoke(HealthActionKind kind)
        {
            return kind switch
            {
                HealthActionKind.OpenTicket => CanOpenTicket,
                HealthActionKind.OpenDraftSpecDialog => CanOpenDraftSpecDialog,
                HealthActionKind.LaunchAiSession => CanLaunchAiSession,
                HealthActionKind.TriggerNightlyCheck => CanTriggerNightlyCheck,
                HealthActionKind.OpenExternalUrl => CanOpenExternalUrl,
                _ => false,
            };
        }

        public HealthHookResult OpenTicket(HealthTicketTarget? target)
        {
            if (target == null ||
                (string.IsNullOrWhiteSpace(target.TicketId) && string.IsNullOrWhiteSpace(target.SpecPath)))
            {
                return HealthHookResult.Unavailable("Ticket target is empty.");
            }

            return InvokeWithFallback(
                target,
                OpenTicketHandler,
                FallbackOpenSpecHandler,
                "Ticket Workbench is not available yet.");
        }

        public HealthHookResult OpenDraftSpecDialog(DraftSpecRequest? request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.TextContent))
            {
                return HealthHookResult.Unavailable("Draft specification payload is empty.");
            }

            if (OpenDraftSpecDialogHandler == null)
            {
                return HealthHookResult.Unavailable("New Spec dialog is not available yet.");
            }

            HealthHookResult? result = OpenDraftSpecDialogHandler(request);
            return result ?? HealthHookResult.Unavailable("New Spec dialog handler did not handle the request.");
        }

        public HealthHookResult LaunchAiSession(HealthAiSessionRequest? request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.Prompt))
            {
                return HealthHookResult.Unavailable("AI session prompt is empty.");
            }

            if (request.Kind == HealthAiSessionKind.DraftPublicReply &&
                (!request.DraftOnly || !request.ForbidAutoPost))
            {
                return HealthHookResult.Reject(
                    "Draft reply sessions must remain draft-only with automatic posting forbidden.");
            }

            return InvokeWithFallback(
                request,
                LaunchAiSessionHandler,
                FallbackLaunchAiSessionHandler,
                "AI session launcher is not available yet.");
        }

        public HealthHookResult TriggerNightlyCheck(HealthNightlyCheckRequest? request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.RepoKey))
            {
                return HealthHookResult.Unavailable("Nightly check target repository is empty.");
            }

            return InvokeWithFallback(
                request,
                TriggerNightlyCheckHandler,
                FallbackTriggerNightlyCheckHandler,
                "Nightly check launcher is not available yet.");
        }

        public HealthHookResult OpenExternalUrl(string? rawUrl)
        {
            HealthUrlValidationResult validation = HealthSourceUrlValidator.Validate(rawUrl);
            if (!validation.IsValid)
            {
                return HealthHookResult.Reject(validation.RejectionReason);
            }

            if (OpenExternalUrlHandler != null)
            {
                HealthHookResult? result = OpenExternalUrlHandler(validation.NormalizedUrl);
                return result ?? HealthHookResult.Unavailable("External URL handler did not handle the request.");
            }

            if (!UseDefaultShellUrlOpener)
            {
                return HealthHookResult.Unavailable("External URL opener is disabled.");
            }

            try
            {
                var startInfo = new ProcessStartInfo(validation.NormalizedUrl)
                {
                    UseShellExecute = true,
                };
                Process.Start(startInfo);
                return HealthHookResult.Success($"Opened {validation.NormalizedUrl}.");
            }
            catch (Win32Exception ex)
            {
                return HealthHookResult.Unavailable($"Could not open source URL: {ex.Message}");
            }
            catch (InvalidOperationException ex)
            {
                return HealthHookResult.Unavailable($"Could not open source URL: {ex.Message}");
            }
        }

        private static HealthHookResult InvokeWithFallback<T>(
            T payload,
            Func<T, HealthHookResult>? primary,
            Func<T, HealthHookResult>? fallback,
            string unavailableMessage)
        {
            if (primary != null)
            {
                HealthHookResult? result = primary(payload);
                if (result != null && result.Handled)
                {
                    return result;
                }
            }

            if (fallback != null)
            {
                HealthHookResult? fbResult = fallback(payload);
                if (fbResult != null && fbResult.Handled)
                {
                    return HealthHookResult.Fallback(fbResult.Message);
                }

                return fbResult ?? HealthHookResult.Unavailable(unavailableMessage);
            }

            return HealthHookResult.Unavailable(unavailableMessage);
        }
    }
}
