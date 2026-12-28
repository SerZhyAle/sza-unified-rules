#nullable enable
// CANONR-1048 (child 2/5 of CANONR-0940): in-process feed seam and action result DTOs
// shared by PQShell.Modern Lab UI surfaces and RemoteBridge hooks with zero new listening
// network ports (invariant 11).
// Pure .NET, strictly declarative: zero WPF, zero network/sockets, zero file writes, zero processes.
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Lab
{
    /// <summary>Normalized outcome for safe lab lifecycle, hold, sweep, and install operations.</summary>
    public enum LabActionOutcome
    {
        Succeeded,
        Refused,
        Skipped,
        Failed,
        Cancelled,
    }

    /// <summary>Event payload published when the passive Lab inventory snapshot changes.</summary>
    public sealed class LabSnapshotUpdatedEventArgs : EventArgs
    {
        public LabSnapshotUpdatedEventArgs(
            LabInventorySnapshot snapshot,
            long sequence,
            string reason,
            DateTimeOffset updatedAt)
        {
            Snapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
            Sequence = sequence;
            Reason = reason ?? string.Empty;
            UpdatedAt = updatedAt;
        }

        public LabInventorySnapshot Snapshot { get; }
        public long Sequence { get; }
        public string Reason { get; }
        public DateTimeOffset UpdatedAt { get; }
    }

    /// <summary>Outcome of a single-target Wake or Sleep operation.</summary>
    public sealed class LabActionResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public string TargetKey { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public int ExitCode { get; init; }
        public string RawOutput { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool ViewerAttached { get; init; }
        public bool RequiresForeignOverrideConfirmation { get; init; }
        public bool SkippedOwnerHold { get; init; }
        public bool AlreadyInFlight { get; init; }
        public bool RetrySuggested { get; init; }
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>Request payload for toggling Owner Hold protection on a target lease key.</summary>
    public sealed class LabOwnerHoldRequest
    {
        public string TargetKey { get; init; } = string.Empty;
        public bool Enabled { get; init; }
        public string? Reason { get; init; }
        public bool ConfirmForeignOverride { get; init; }
    }

    /// <summary>Outcome of toggling Owner Hold protection on a target lease key.</summary>
    public sealed class LabOwnerHoldResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public string TargetKey { get; init; } = string.Empty;
        public bool IsOwnerHoldActive { get; init; }
        public string LeaseFilePath { get; init; } = string.Empty;
        public string Reason { get; init; } = string.Empty;
        public bool RequiresForeignOverrideConfirmation { get; init; }
        public bool OverrodeForeignLease { get; init; }
        public bool AlreadyInFlight { get; init; }
        public string Message { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>Outcome of an explicit user-triggered stale-lease sweep.</summary>
    public sealed class LabSweepStaleResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public IReadOnlyList<string> SweptKeys { get; init; } = Array.Empty<string>();
        public int SweptCount => SweptKeys.Count;
        public int ExitCode { get; init; }
        public bool AlreadyInFlight { get; init; }
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>Outcome of an on-demand Windows stage health check.</summary>
    public sealed class LabStageHealthResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public string StageKey { get; init; } = string.Empty;
        public string StageName { get; init; } = string.Empty;
        public bool IsReady { get; init; }
        public bool SkippedOwnerHold { get; init; }
        public bool ViewerAttached { get; init; }
        public bool AlreadyInFlight { get; init; }
        public LabStageProbeMetadata? Probe { get; init; }
        public int ExitCode { get; init; }
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>Per-target outcome reported by Rest All Idle Targets.</summary>
    public sealed class LabRestTargetItem
    {
        public string TargetKey { get; init; } = string.Empty;
        public bool Rested { get; init; }
        public bool SkippedLeased { get; init; }
        public bool ViewerAttached { get; init; }
        public string Detail { get; init; } = string.Empty;
    }

    /// <summary>Aggregate summary returned by Rest All Idle Targets.</summary>
    public sealed class LabRestAllResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public IReadOnlyList<string> RestedKeys { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> SkippedKeys { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> ViewerBlockedKeys { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> FailedKeys { get; init; } = Array.Empty<string>();
        public IReadOnlyList<LabRestTargetItem> Items { get; init; } = Array.Empty<LabRestTargetItem>();
        public int ExitCode { get; init; }
        public bool AlreadyInFlight { get; init; }
        public string Message { get; init; } = string.Empty;
        public string RawOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>Request payload for one-tap Android APK install and launch.</summary>
    public sealed class LabApkInstallRequest
    {
        public string DeviceSerial { get; init; } = string.Empty;
        public string ApkPath { get; init; } = string.Empty;
        public string? PackageId { get; init; }
        public bool AllowOwnerHoldTarget { get; init; }
    }

    /// <summary>Outcome of one-tap Android APK install and launch.</summary>
    public sealed class LabApkInstallResult
    {
        public bool Ok { get; init; }
        public LabActionOutcome Outcome { get; init; }
        public string DeviceSerial { get; init; } = string.Empty;
        public string ApkPath { get; init; } = string.Empty;
        public string PackageId { get; init; } = string.Empty;
        public bool Installed { get; init; }
        public bool Launched { get; init; }
        public int InstallExitCode { get; init; }
        public int LaunchExitCode { get; init; }
        public bool AlreadyInFlight { get; init; }
        public string Message { get; init; } = string.Empty;
        public string InstallOutput { get; init; } = string.Empty;
        public string LaunchOutput { get; init; } = string.Empty;
        public DateTimeOffset ExecutedAt { get; init; }
    }

    /// <summary>
    /// In-process seam exposing read-only passive lab inventory and safe, guarded lifecycle actions
    /// for both Lab UI surfaces and RemoteBridge hooks without opening any network listener.
    /// </summary>
    public interface ILabManagerFeed
    {
        string PortfolioRoot { get; }
        LabInventorySnapshot LatestSnapshot { get; }

        event EventHandler<LabSnapshotUpdatedEventArgs>? SnapshotUpdated;

        LabInventorySnapshot RefreshNow(DateTimeOffset? now = null);
        IReadOnlyDictionary<string, LabStageProbeMetadata> GetCachedStageProbes();

        Task<LabActionResult> WakeStageAsync(
            string stageNameOrKey,
            bool confirmForeignOverride = false,
            CancellationToken ct = default);

        Task<LabActionResult> SleepStageAsync(
            string stageNameOrKey,
            CancellationToken ct = default);

        Task<LabStageHealthResult> CheckStageHealthAsync(
            string stageNameOrKey,
            CancellationToken ct = default);

        Task<LabStageHealthResult> CheckHostAsync(
            string hostNameOrKey,
            CancellationToken ct = default);

        Task<LabRestAllResult> RestAllIdleTargetsAsync(
            CancellationToken ct = default);

        Task<LabOwnerHoldResult> SetOwnerHoldAsync(
            string targetKey,
            bool enabled,
            string? reason = null,
            bool confirmForeignOverride = false,
            CancellationToken ct = default);

        Task<LabSweepStaleResult> SweepStaleLeasesAsync(
            CancellationToken ct = default);

        Task<LabApkInstallResult> InstallAndLaunchApkAsync(
            string deviceSerial,
            string apkPath,
            string? packageId = null,
            bool allowOwnerHoldTarget = false,
            CancellationToken ct = default);
    }
}
