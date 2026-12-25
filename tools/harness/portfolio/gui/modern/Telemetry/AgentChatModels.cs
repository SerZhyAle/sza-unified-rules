#nullable enable
// CANONR-1056 (child 3/5 of CANONR-0942): pure-.NET read-only Agent-Chat monitor DTOs,
// stream/validity enums, 13 store kinds, evidence badge formatting, and trust-rule metadata.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero color literals.
using System;
using System.Collections.Generic;
using System.Globalization;

namespace PQShell.Modern.Telemetry
{
    public enum AgentChatStreamKind
    {
        Progress = 0,
        Finding = 1
    }

    public enum AgentChatValidityState
    {
        Active = 0,
        Expired = 1,
        ScopeChanged = 2,
        ScopeMissing = 3,
        NotApplicable = 4
    }

    public static class AgentChatKinds
    {
        public static readonly IReadOnlyList<string> All = Array.AsReadOnly(new[]
        {
            "session",
            "phase",
            "lock",
            "wait",
            "ticket",
            "status",
            "verdict",
            "check",
            "build",
            "device",
            "abandon",
            "heartbeat",
            "note"
        });

        private static readonly HashSet<string> KnownSet = new HashSet<string>(All, StringComparer.OrdinalIgnoreCase);

        public static bool IsKnown(string? kind)
        {
            if (string.IsNullOrWhiteSpace(kind))
            {
                return false;
            }

            return KnownSet.Contains(kind.Trim());
        }

        public static string Normalize(string? kind)
        {
            if (string.IsNullOrWhiteSpace(kind))
            {
                return string.Empty;
            }

            string trimmed = kind.Trim().ToLowerInvariant();
            return KnownSet.Contains(trimmed) ? trimmed : string.Empty;
        }
    }

    public sealed class AgentChatEvidence
    {
        public string Command { get; init; } = string.Empty;
        public int? ExitCode { get; init; }
        public string Artifact { get; init; } = string.Empty;

        public bool HasEvidence =>
            !string.IsNullOrWhiteSpace(Command) ||
            ExitCode.HasValue ||
            !string.IsNullOrWhiteSpace(Artifact);

        public string StatusBadge
        {
            get
            {
                if (ExitCode.HasValue)
                {
                    return ExitCode.Value == 0
                        ? "PASS (exit 0)"
                        : string.Concat("FAIL (exit ", ExitCode.Value.ToString(CultureInfo.InvariantCulture), ")");
                }

                return HasEvidence ? "Recorded (no exit code)" : "No evidence";
            }
        }

        public string FormattedSummary
        {
            get
            {
                if (!HasEvidence)
                {
                    return StatusBadge;
                }

                var parts = new List<string>(3);
                if (!string.IsNullOrWhiteSpace(Command))
                {
                    parts.Add(Command.Trim());
                }

                parts.Add(StatusBadge);

                if (!string.IsNullOrWhiteSpace(Artifact))
                {
                    parts.Add(Artifact.Trim());
                }

                return string.Join(" | ", parts);
            }
        }
    }

    public sealed class AgentChatMessage
    {
        public AgentChatStreamKind Stream { get; init; }
        public DateTimeOffset TimestampUtc { get; init; }
        public string AgentId { get; init; } = string.Empty;
        public string AgentName { get; init; } = string.Empty;
        public string AgentRole { get; init; } = string.Empty;
        public string AgentRuntime { get; init; } = string.Empty;
        public string AgentModel { get; init; } = string.Empty;
        public string AgentInstance { get; init; } = string.Empty;
        public string Kind { get; init; } = string.Empty;
        public string Ticket { get; init; } = string.Empty;
        public string Phase { get; init; } = string.Empty;
        public IReadOnlyList<string> Domains { get; init; } = Array.Empty<string>();
        public string Note { get; init; } = string.Empty;
        public string FindingTopic { get; init; } = string.Empty;
        public IReadOnlyList<string> ScopePaths { get; init; } = Array.Empty<string>();
        public int? TtlMinutes { get; init; }
        public DateTimeOffset? ExpiresAtUtc { get; init; }
        public TimeSpan? RemainingValidity { get; init; }
        public AgentChatValidityState ValidityState { get; init; } = AgentChatValidityState.NotApplicable;
        public string ValidityReason { get; init; } = string.Empty;
        public AgentChatEvidence? Evidence { get; init; }
        public string Device { get; init; } = string.Empty;
        public string FilePath { get; init; } = string.Empty;
        public string FileName { get; init; } = string.Empty;

        public bool IsActiveFinding =>
            Stream == AgentChatStreamKind.Finding &&
            ValidityState == AgentChatValidityState.Active;

        public string ValidityBadge => ValidityState switch
        {
            AgentChatValidityState.Active => "Active",
            AgentChatValidityState.Expired => "Expired",
            AgentChatValidityState.ScopeChanged => "Scope changed",
            AgentChatValidityState.ScopeMissing => "Scope missing",
            _ => "-"
        };

        public string RemainingValidityLabel
        {
            get
            {
                if (Stream != AgentChatStreamKind.Finding)
                {
                    return string.Empty;
                }

                if (ValidityState == AgentChatValidityState.Expired)
                {
                    return "Expired";
                }

                if (!RemainingValidity.HasValue)
                {
                    return string.Empty;
                }

                TimeSpan remaining = RemainingValidity.Value;
                if (remaining <= TimeSpan.Zero)
                {
                    return "Expired";
                }

                if (remaining.TotalMinutes < 1.0)
                {
                    return "<1m";
                }

                int totalMinutes = (int)Math.Floor(remaining.TotalMinutes);
                if (totalMinutes < 60)
                {
                    return string.Concat(totalMinutes.ToString(CultureInfo.InvariantCulture), "m");
                }

                int hours = totalMinutes / 60;
                int minutes = totalMinutes % 60;
                return string.Format(CultureInfo.InvariantCulture, "{0}h{1:00}m", hours, minutes);
            }
        }
    }

    public sealed class AgentChatFilter
    {
        public static readonly AgentChatFilter Default = new AgentChatFilter();

        public string RepoKey { get; init; } = string.Empty;
        public AgentChatStreamKind? Stream { get; init; }
        public string? Ticket { get; init; }
        public string? Agent { get; init; }
        public string? Kind { get; init; }
        public bool IncludeExpired { get; init; }
    }

    public sealed class AgentChatSnapshot
    {
        public const string DefaultTrustNotice =
            "Agent chat is descriptive only - it never grants locks, leases, or permissions, and cannot replace fresh verification evidence.";

        public string RepoKey { get; init; } = string.Empty;
        public string RepoRootPath { get; init; } = string.Empty;
        public string ChatRootPath { get; init; } = string.Empty;
        public DateTimeOffset EvaluatedAtUtc { get; init; }
        public AgentChatFilter AppliedFilter { get; init; } = AgentChatFilter.Default;
        public IReadOnlyList<AgentChatMessage> Messages { get; init; } = Array.Empty<AgentChatMessage>();
        public IReadOnlyList<string> AvailableTickets { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> AvailableAgents { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> AvailableKinds { get; init; } = Array.Empty<string>();
        public int ActiveFindingCount { get; init; }
        public int TotalActiveFindingCount { get; init; }
        public int TotalMessageCount { get; init; }
        public int SkippedFileCount { get; init; }
        public bool ChatDirectoryExists { get; init; }
        public string TrustNotice { get; init; } = DefaultTrustNotice;
    }
}
