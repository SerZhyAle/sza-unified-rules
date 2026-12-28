#nullable enable
// CANONR-1052 (child 4/5 of CANONR-0940): grouped Lab target cards with filter chips,
// plain-language warning/retry banner, lease ownership details, Owner Hold toggle with inline
// note and foreign-live override confirmation, per-target lifecycle/health/screenshot actions,
// and quick Android Install & Launch dropdown for latest delivered builds.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_LAB_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Lab
{
    /// <summary>Filter chip categories for the grouped Lab target card list.</summary>
    public enum LabTargetFilter
    {
        All,
        AndroidDevices,
        Emulators,
        WindowsStages,
        Computers,
        BrowserProfiles,
    }

    /// <summary>Stable string serialization and display labels for <see cref="LabTargetFilter"/>.</summary>
    public static class LabTargetFilterHelper
    {
        public static readonly IReadOnlyList<LabTargetFilter> OrderedFilters = new[]
        {
            LabTargetFilter.All,
            LabTargetFilter.AndroidDevices,
            LabTargetFilter.Emulators,
            LabTargetFilter.WindowsStages,
            LabTargetFilter.Computers,
            LabTargetFilter.BrowserProfiles,
        };

        public static LabTargetFilter ParseToken(string? token)
        {
            string normalized = (token ?? string.Empty).Trim().ToLowerInvariant();
            return normalized switch
            {
                "android" or "androiddevices" or "phones" => LabTargetFilter.AndroidDevices,
                "emulators" or "emulator" or "avd" => LabTargetFilter.Emulators,
                "stages" or "windowsstages" or "windows" => LabTargetFilter.WindowsStages,
                "computers" or "computer" or "hosts" or "host" => LabTargetFilter.Computers,
                "browsers" or "browserprofiles" or "browser" => LabTargetFilter.BrowserProfiles,
                _ => LabTargetFilter.All,
            };
        }

        public static string ToToken(LabTargetFilter filter)
        {
            return filter switch
            {
                LabTargetFilter.AndroidDevices => "android",
                LabTargetFilter.Emulators => "emulators",
                LabTargetFilter.WindowsStages => "stages",
                LabTargetFilter.Computers => "computers",
                LabTargetFilter.BrowserProfiles => "browsers",
                _ => "all",
            };
        }

        public static string Label(LabTargetFilter filter)
        {
            return filter switch
            {
                LabTargetFilter.AndroidDevices => "Android Phones & Watches",
                LabTargetFilter.Emulators => "Emulators",
                LabTargetFilter.WindowsStages => "Windows Stages",
                LabTargetFilter.Computers => "Computers",
                LabTargetFilter.BrowserProfiles => "Browser Profiles",
                _ => "All",
            };
        }
    }

    /// <summary>Prompt payload shown before overriding a live foreign session lease.</summary>
    public sealed class LabForeignOverridePrompt
    {
        public string TargetKey { get; init; } = string.Empty;
        public string TargetDisplayName { get; init; } = string.Empty;
        public string ActionLabel { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
        public string ForeignHolderSummary { get; init; } = string.Empty;
    }

    /// <summary>Fail-closed confirmation gate invoked before overriding a live foreign lease.</summary>
    public interface ILabForeignOverrideConfirmer
    {
        Task<bool> ConfirmForeignOverrideAsync(LabForeignOverridePrompt prompt, CancellationToken ct = default);
    }

    /// <summary>View-model for one filter chip showing its count across the snapshot.</summary>
    public sealed class LabFilterChipViewModel
    {
        public LabTargetFilter Filter { get; init; }
        public string Label { get; init; } = string.Empty;
        public int Count { get; init; }
        public bool IsActive { get; init; }
        public LabTone Tone { get; init; } = LabThemeAdapter.ForFilterChip(false);
    }

    /// <summary>Warning/retry banner aggregated from passive source warnings and unreachable targets.</summary>
    public sealed class LabWarningBannerViewModel
    {
        public static readonly LabWarningBannerViewModel Empty = new LabWarningBannerViewModel();

        public bool IsVisible { get; init; }
        public LabTone Tone { get; init; } = LabThemeAdapter.ForWarningBanner();
        public string Headline { get; init; } = string.Empty;
        public IReadOnlyList<string> Lines { get; init; } = Array.Empty<string>();
        public bool RetrySuggested { get; init; }
    }

    /// <summary>Event raised when a card action completes.</summary>
    public sealed class LabTargetActionEventArgs : EventArgs
    {
        public LabTargetActionEventArgs(string actionName, string targetKey, bool succeeded, string message)
        {
            ActionName = actionName ?? string.Empty;
            TargetKey = targetKey ?? string.Empty;
            Succeeded = succeeded;
            Message = message ?? string.Empty;
        }

        public string ActionName { get; }
        public string TargetKey { get; }
        public bool Succeeded { get; }
        public string Message { get; }
    }

    /// <summary>View-model for a single target card with state badges, ownership, and action gating.</summary>
    public sealed class LabTargetCardViewModel
    {
        public LabTargetCard Card { get; init; } = new LabTargetCard();
        public string Key { get; init; } = string.Empty;
        public string DisplayName { get; init; } = string.Empty;
        public LabTargetGroup Group { get; init; }
        public string SpecsLine { get; init; } = string.Empty;
        public LabTone StateTone { get; init; } = LabThemeAdapter.ForTargetState(LabTargetState.Unknown);
        public LabTone LeaseTone { get; init; } = LabThemeAdapter.ForLeaseLiveness(LabLeaseLiveness.Free);
        public string LeaseOwnerLine { get; init; } = string.Empty;
        public string DiagnosticLine { get; init; } = string.Empty;
        public bool IsSelected { get; init; }
        public bool IsOwnerHoldActive { get; init; }
        public bool HasForeignLiveLease { get; init; }
        public bool CanWake { get; init; }
        public string WakeDisabledReason { get; init; } = string.Empty;
        public bool CanSleep { get; init; }
        public string SleepDisabledReason { get; init; } = string.Empty;
        public bool CanCheckHealth { get; init; }
        public string CheckHealthDisabledReason { get; init; } = string.Empty;
        public bool CanCaptureScreenshot { get; init; }
        public string CaptureDisabledReason { get; init; } = string.Empty;
        public bool CanInstallApk { get; init; }
        public string InstallApkDisabledReason { get; init; } = string.Empty;
        public bool SupportsApkDropdown { get; init; }
    }

    /// <summary>Ordered group section holding matching target cards.</summary>
    public sealed class LabTargetGroupSectionViewModel
    {
        public LabTargetGroup Group { get; init; }
        public string Title { get; init; } = string.Empty;
        public int Count { get; init; }
        public IReadOnlyList<LabTargetCardViewModel> Cards { get; init; } = Array.Empty<LabTargetCardViewModel>();
    }

    /// <summary>
    /// Pure-.NET controller for grouped Lab target cards, filter chips, warning/retry banner,
    /// Owner Hold note + foreign-live override confirmation, lifecycle actions, and APK dropdown.
    /// </summary>
    public sealed class LabTargetCardListController : IDisposable
    {
        public const string OwnerHoldCheckHealthReason = "Disabled while under Owner Hold - turn off Owner Hold first.";
        public const string OwnerHoldPlaceholderExample = "Testing manually";

        private static readonly LabTargetGroup[] OrderedGroups =
        {
            LabTargetGroup.AndroidDevices,
            LabTargetGroup.Emulators,
            LabTargetGroup.WindowsStages,
            LabTargetGroup.Computers,
            LabTargetGroup.BrowserProfiles,
        };

        private readonly ILabManagerFeed feed;
        private readonly ILabForeignOverrideConfirmer? overrideConfirmer;
        private readonly object gate = new object();

        private LabInventorySnapshot snapshot = new LabInventorySnapshot();
        private LabTargetFilter activeFilter;
        private string? selectedTargetKey;
        private string ownerHoldNoteInput = string.Empty;
        private bool isBusy;
        private string lastFeedbackText = string.Empty;
        private IReadOnlyList<LabFilterChipViewModel> filterChips = Array.Empty<LabFilterChipViewModel>();
        private IReadOnlyList<LabTargetGroupSectionViewModel> sections = Array.Empty<LabTargetGroupSectionViewModel>();
        private IReadOnlyList<LabTargetCardViewModel> visibleCards = Array.Empty<LabTargetCardViewModel>();
        private LabWarningBannerViewModel warningBanner = LabWarningBannerViewModel.Empty;
        private IReadOnlyList<LabDeliveredApkOption> deliveredApks = Array.Empty<LabDeliveredApkOption>();
        private string emptyStateMessage = "No lab targets discovered yet.";
        private int disposed;

        public LabTargetCardListController(
            ILabManagerFeed feed,
            ILabForeignOverrideConfirmer? overrideConfirmer = null,
            LabTargetFilter initialFilter = LabTargetFilter.All)
        {
            this.feed = feed ?? throw new ArgumentNullException(nameof(feed));
            this.overrideConfirmer = overrideConfirmer;
            activeFilter = initialFilter;
            this.feed.SnapshotUpdated += OnFeedSnapshotUpdated;
            ApplySnapshot(this.feed.LatestSnapshot, raiseEvents: false);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<LabTargetCard?>? SelectedTargetChanged;
        public event EventHandler<LabTargetFilter>? FilterChanged;
        public event EventHandler<LabTargetCard>? CaptureScreenshotRequested;
        public event EventHandler<LabTargetActionEventArgs>? ActionCompleted;

        public LabTargetFilter ActiveFilter
        {
            get { lock (gate) { return activeFilter; } }
        }

        public string OwnerHoldNoteInput
        {
            get { lock (gate) { return ownerHoldNoteInput; } }
        }

        public bool IsBusy
        {
            get { lock (gate) { return isBusy; } }
        }

        public string LastFeedbackText
        {
            get { lock (gate) { return lastFeedbackText; } }
        }

        public string EmptyStateMessage
        {
            get { lock (gate) { return emptyStateMessage; } }
        }

        public IReadOnlyList<LabFilterChipViewModel> FilterChips
        {
            get { lock (gate) { return filterChips; } }
        }

        public IReadOnlyList<LabTargetGroupSectionViewModel> Sections
        {
            get { lock (gate) { return sections; } }
        }

        public IReadOnlyList<LabTargetCardViewModel> VisibleCards
        {
            get { lock (gate) { return visibleCards; } }
        }

        public LabWarningBannerViewModel WarningBanner
        {
            get { lock (gate) { return warningBanner; } }
        }

        public IReadOnlyList<LabDeliveredApkOption> DeliveredApks
        {
            get { lock (gate) { return deliveredApks; } }
        }

        public LabTargetCardViewModel? SelectedCard
        {
            get
            {
                lock (gate)
                {
                    if (string.IsNullOrWhiteSpace(selectedTargetKey))
                    {
                        return null;
                    }

                    return visibleCards.FirstOrDefault(c =>
                        string.Equals(c.Key, selectedTargetKey, StringComparison.OrdinalIgnoreCase));
                }
            }
        }

        public void SetFilter(LabTargetFilter filter)
        {
            ThrowIfDisposed();
            LabTargetCard? prevSelected;
            LabTargetCard? nextSelected;
            bool changed;
            lock (gate)
            {
                changed = activeFilter != filter;
                if (!changed)
                {
                    return;
                }

                prevSelected = FindCardLocked(selectedTargetKey);
                activeFilter = filter;
                RebuildViewModelsLocked();
                nextSelected = FindCardLocked(selectedTargetKey);
            }

            FilterChanged?.Invoke(this, filter);
            if (!SameTarget(prevSelected, nextSelected))
            {
                SelectedTargetChanged?.Invoke(this, nextSelected);
            }

            RaiseStateChanged();
        }

        public void SetFilterToken(string? token)
        {
            SetFilter(LabTargetFilterHelper.ParseToken(token));
        }

        public void SetOwnerHoldNote(string? note)
        {
            string next = note ?? string.Empty;
            lock (gate)
            {
                ownerHoldNoteInput = next;
            }
        }

        public bool SelectTarget(string? targetKey)
        {
            ThrowIfDisposed();
            LabTargetCard? selectedCard;
            bool changed;
            lock (gate)
            {
                string? normalized = string.IsNullOrWhiteSpace(targetKey) ? null : targetKey.Trim();
                if (string.Equals(selectedTargetKey, normalized, StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                if (normalized != null &&
                    !visibleCards.Any(c => string.Equals(c.Key, normalized, StringComparison.OrdinalIgnoreCase)))
                {
                    return false;
                }

                selectedTargetKey = normalized;
                RebuildViewModelsLocked();
                selectedCard = FindCardLocked(selectedTargetKey);
                changed = true;
            }

            if (changed)
            {
                SelectedTargetChanged?.Invoke(this, selectedCard);
                RaiseStateChanged();
            }

            return changed;
        }

        public void SelectRelative(int delta)
        {
            ThrowIfDisposed();
            string? nextKey = null;
            lock (gate)
            {
                if (visibleCards.Count == 0)
                {
                    return;
                }

                int currentIdx = -1;
                for (int i = 0; i < visibleCards.Count; i++)
                {
                    if (string.Equals(visibleCards[i].Key, selectedTargetKey, StringComparison.OrdinalIgnoreCase))
                    {
                        currentIdx = i;
                        break;
                    }
                }

                int targetIdx = currentIdx < 0 ? 0 : Math.Clamp(currentIdx + delta, 0, visibleCards.Count - 1);
                nextKey = visibleCards[targetIdx].Key;
            }

            _ = SelectTarget(nextKey);
        }

        public void SelectFirst()
        {
            string? key;
            lock (gate)
            {
                key = visibleCards.Count > 0 ? visibleCards[0].Key : null;
            }

            if (key != null)
            {
                _ = SelectTarget(key);
            }
        }

        public void SelectLast()
        {
            string? key;
            lock (gate)
            {
                key = visibleCards.Count > 0 ? visibleCards[visibleCards.Count - 1].Key : null;
            }

            if (key != null)
            {
                _ = SelectTarget(key);
            }
        }

        public void RetryRefresh()
        {
            ThrowIfDisposed();
            LabInventorySnapshot refreshed = feed.RefreshNow();
            lock (gate)
            {
                lastFeedbackText = "Retried passive lab refresh.";
            }

            ApplySnapshot(refreshed, raiseEvents: true);
            RaiseActionCompleted("retry-refresh", string.Empty, true, "Retried passive lab refresh.");
        }

        public async Task<LabOwnerHoldResult> ToggleOwnerHoldAsync(
            string? targetKey = null,
            string? noteOverride = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                return RefusedHold(targetKey ?? string.Empty, "Select a lab target first.");
            }

            bool enabling = !vm.IsOwnerHoldActive;
            bool confirmedForeign = false;
            string effectiveNote;
            lock (gate)
            {
                effectiveNote = !string.IsNullOrWhiteSpace(noteOverride)
                    ? noteOverride.Trim()
                    : ownerHoldNoteInput.Trim();
            }

            if (enabling && vm.HasForeignLiveLease)
            {
                LabForeignOverridePrompt prompt = BuildOverridePrompt(vm, "enable Owner Hold");
                bool approved = await ConfirmForeignOverrideAsync(prompt, ct).ConfigureAwait(false);
                if (!approved)
                {
                    string declinedMsg = $"Cancelled Owner Hold override on '{vm.DisplayName}'. Active foreign lease was preserved.";
                    SetFeedback(declinedMsg);
                    RaiseActionCompleted("owner-hold", vm.Key, false, declinedMsg);
                    return RefusedHold(vm.Key, declinedMsg, requiresConfirmation: true);
                }

                confirmedForeign = true;
            }

            SetBusy(true);
            try
            {
                LabOwnerHoldResult result = await feed
                    .SetOwnerHoldAsync(
                        vm.Key,
                        enabling,
                        enabling && effectiveNote.Length > 0 ? effectiveNote : null,
                        confirmedForeign,
                        ct)
                    .ConfigureAwait(false);

                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (enabling ? $"Owner Hold enabled on '{vm.DisplayName}'." : $"Owner Hold removed from '{vm.DisplayName}'.");
                SetFeedback(message);
                ApplySnapshot(feed.LatestSnapshot, raiseEvents: false);
                RaiseActionCompleted("owner-hold", vm.Key, result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false);
            }
        }

        public async Task<LabActionResult> WakeTargetAsync(
            string? targetKey = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                return RefusedAction(targetKey ?? string.Empty, "Select a Windows stage first.");
            }

            if (vm.IsOwnerHoldActive)
            {
                string msg = $"'{vm.DisplayName}' is under Owner Hold. Turn off Owner Hold before waking it.";
                SetFeedback(msg);
                RaiseActionCompleted("wake", vm.Key, false, msg);
                return RefusedAction(vm.Key, msg, skippedOwnerHold: true);
            }

            if (!vm.Card.SupportsWakeSleep)
            {
                string msg = $"Wake / Start is not available for '{vm.DisplayName}'.";
                SetFeedback(msg);
                RaiseActionCompleted("wake", vm.Key, false, msg);
                return RefusedAction(vm.Key, msg);
            }

            bool confirmedForeign = false;
            if (vm.HasForeignLiveLease)
            {
                LabForeignOverridePrompt prompt = BuildOverridePrompt(vm, "wake/start");
                bool approved = await ConfirmForeignOverrideAsync(prompt, ct).ConfigureAwait(false);
                if (!approved)
                {
                    string declinedMsg = $"Cancelled Wake / Start on '{vm.DisplayName}'. Active foreign lease was preserved.";
                    SetFeedback(declinedMsg);
                    RaiseActionCompleted("wake", vm.Key, false, declinedMsg);
                    return RefusedAction(vm.Key, declinedMsg, requiresConfirmation: true);
                }

                confirmedForeign = true;
            }

            SetBusy(true);
            try
            {
                LabActionResult result = await feed.WakeStageAsync(vm.DisplayName, confirmedForeign, ct).ConfigureAwait(false);
                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok ? $"Started '{vm.DisplayName}'." : $"Could not start '{vm.DisplayName}'.");
                SetFeedback(message);
                ApplySnapshot(feed.LatestSnapshot, raiseEvents: false);
                RaiseActionCompleted("wake", vm.Key, result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false);
            }
        }

        public async Task<LabActionResult> SleepTargetAsync(
            string? targetKey = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                return RefusedAction(targetKey ?? string.Empty, "Select a Windows stage first.");
            }

            if (vm.IsOwnerHoldActive)
            {
                string msg = $"'{vm.DisplayName}' is under Owner Hold. Turn off Owner Hold before putting it to sleep.";
                SetFeedback(msg);
                RaiseActionCompleted("sleep", vm.Key, false, msg);
                return RefusedAction(vm.Key, msg, skippedOwnerHold: true);
            }

            if (!vm.Card.SupportsWakeSleep)
            {
                string msg = $"Save / Sleep is not available for '{vm.DisplayName}'.";
                SetFeedback(msg);
                RaiseActionCompleted("sleep", vm.Key, false, msg);
                return RefusedAction(vm.Key, msg);
            }

            SetBusy(true);
            try
            {
                LabActionResult result = await feed.SleepStageAsync(vm.DisplayName, ct).ConfigureAwait(false);
                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok ? $"Saved '{vm.DisplayName}'." : $"Could not save '{vm.DisplayName}'.");
                SetFeedback(message);
                ApplySnapshot(feed.LatestSnapshot, raiseEvents: false);
                RaiseActionCompleted("sleep", vm.Key, result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false);
            }
        }

        public async Task<LabStageHealthResult> CheckHealthAsync(
            string? targetKey = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = targetKey ?? string.Empty,
                    Message = "Select a Windows stage or computer first.",
                };
            }

            if (vm.IsOwnerHoldActive)
            {
                SetFeedback(OwnerHoldCheckHealthReason);
                RaiseActionCompleted("check-health", vm.Key, false, OwnerHoldCheckHealthReason);
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Skipped,
                    StageKey = vm.Key,
                    StageName = vm.DisplayName,
                    SkippedOwnerHold = true,
                    Message = OwnerHoldCheckHealthReason,
                };
            }

            if (vm.Group != LabTargetGroup.WindowsStages && vm.Group != LabTargetGroup.Computers)
            {
                string msg = $"Health checks apply to Windows stages and computers only ('{vm.DisplayName}').";
                SetFeedback(msg);
                RaiseActionCompleted("check-health", vm.Key, false, msg);
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = vm.Key,
                    StageName = vm.DisplayName,
                    Message = msg,
                };
            }

            SetBusy(true);
            try
            {
                LabStageHealthResult result = vm.Group == LabTargetGroup.Computers
                    ? await feed.CheckHostAsync(vm.DisplayName, ct).ConfigureAwait(false)
                    : await feed.CheckStageHealthAsync(vm.DisplayName, ct).ConfigureAwait(false);
                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok ? $"Health check passed for '{vm.DisplayName}'." : $"Health check failed for '{vm.DisplayName}'.");
                SetFeedback(message);
                ApplySnapshot(feed.LatestSnapshot, raiseEvents: false);
                RaiseActionCompleted("check-health", vm.Key, result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false);
            }
        }

        public bool RequestCaptureScreenshot(string? targetKey = null)
        {
            ThrowIfDisposed();
            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                SetFeedback("Select a running stage or online Android device to capture a screenshot.");
                RaiseStateChanged();
                return false;
            }

            _ = SelectTarget(vm.Key);
            CaptureScreenshotRequested?.Invoke(this, vm.Card);
            return true;
        }

        public async Task<LabApkInstallResult> InstallAndLaunchApkAsync(
            LabDeliveredApkOption apk,
            string? targetKey = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (apk == null || string.IsNullOrWhiteSpace(apk.ApkPath))
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    Message = "Select a valid delivered Android APK build first.",
                };
            }

            LabTargetCardViewModel? vm = ResolveCard(targetKey);
            if (vm == null)
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    ApkPath = apk.ApkPath,
                    Message = "Select an online Android device or emulator first.",
                };
            }

            if (!vm.SupportsApkDropdown || !vm.CanInstallApk)
            {
                string reason = !string.IsNullOrWhiteSpace(vm.InstallApkDisabledReason)
                    ? vm.InstallApkDisabledReason
                    : $"APK installation is not available for '{vm.DisplayName}'.";
                SetFeedback(reason);
                RaiseActionCompleted("install-apk", vm.Key, false, reason);
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    DeviceSerial = vm.Key,
                    ApkPath = apk.ApkPath,
                    PackageId = apk.PackageId,
                    Message = reason,
                };
            }

            SetBusy(true);
            try
            {
                LabApkInstallResult result = await feed
                    .InstallAndLaunchApkAsync(
                        vm.Key,
                        apk.ApkPath,
                        string.IsNullOrWhiteSpace(apk.PackageId) ? null : apk.PackageId,
                        allowOwnerHoldTarget: vm.IsOwnerHoldActive,
                        ct)
                    .ConfigureAwait(false);

                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok
                        ? $"Installed and launched {apk.ApkFileName} on '{vm.DisplayName}'."
                        : $"Could not install {apk.ApkFileName} on '{vm.DisplayName}'.");
                SetFeedback(message);
                RaiseActionCompleted("install-apk", vm.Key, result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false);
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            feed.SnapshotUpdated -= OnFeedSnapshotUpdated;
        }

        private void OnFeedSnapshotUpdated(object? sender, LabSnapshotUpdatedEventArgs e)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            ApplySnapshot(e.Snapshot, raiseEvents: true);
        }

        private void ApplySnapshot(LabInventorySnapshot nextSnapshot, bool raiseEvents)
        {
            LabTargetCard? prevSelected;
            LabTargetCard? nextSelected;
            lock (gate)
            {
                prevSelected = FindCardLocked(selectedTargetKey);
                snapshot = nextSnapshot ?? new LabInventorySnapshot();
                RebuildViewModelsLocked();
                nextSelected = FindCardLocked(selectedTargetKey);
            }

            if (raiseEvents)
            {
                if (!SameTarget(prevSelected, nextSelected))
                {
                    SelectedTargetChanged?.Invoke(this, nextSelected);
                }

                RaiseStateChanged();
            }
        }

        private void RebuildViewModelsLocked()
        {
            IReadOnlyList<LabTargetCard> allTargets = snapshot.Targets ?? Array.Empty<LabTargetCard>();
            deliveredApks = snapshot.DeliveredApks ?? Array.Empty<LabDeliveredApkOption>();

            var countsByGroup = new Dictionary<LabTargetGroup, int>();
            foreach (LabTargetGroup g in OrderedGroups)
            {
                countsByGroup[g] = 0;
            }

            foreach (LabTargetCard card in allTargets)
            {
                countsByGroup[card.Group] = countsByGroup.TryGetValue(card.Group, out int c) ? c + 1 : 1;
            }

            var chips = new List<LabFilterChipViewModel>(LabTargetFilterHelper.OrderedFilters.Count);
            foreach (LabTargetFilter f in LabTargetFilterHelper.OrderedFilters)
            {
                int count = f == LabTargetFilter.All
                    ? allTargets.Count
                    : countsByGroup.TryGetValue(FilterToGroup(f), out int c) ? c : 0;
                bool isActive = f == activeFilter;
                chips.Add(new LabFilterChipViewModel
                {
                    Filter = f,
                    Label = LabTargetFilterHelper.Label(f),
                    Count = count,
                    IsActive = isActive,
                    Tone = LabThemeAdapter.ForFilterChip(isActive),
                });
            }

            filterChips = chips.ToArray();

            var filtered = new List<LabTargetCard>(allTargets.Count);
            foreach (LabTargetCard card in allTargets)
            {
                if (activeFilter == LabTargetFilter.All || card.Group == FilterToGroup(activeFilter))
                {
                    filtered.Add(card);
                }
            }

            if (filtered.Count == 0)
            {
                selectedTargetKey = null;
            }
            else if (string.IsNullOrWhiteSpace(selectedTargetKey) ||
                     !filtered.Any(c => string.Equals(c.Key, selectedTargetKey, StringComparison.OrdinalIgnoreCase)))
            {
                selectedTargetKey = filtered[0].Key;
            }

            var builtSections = new List<LabTargetGroupSectionViewModel>(OrderedGroups.Length);
            var flatVisible = new List<LabTargetCardViewModel>(filtered.Count);

            foreach (LabTargetGroup group in OrderedGroups)
            {
                var groupCards = filtered
                    .Where(c => c.Group == group)
                    .OrderBy(c => c.DisplayName, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(c => c.Key, StringComparer.OrdinalIgnoreCase)
                    .ToList();
                if (groupCards.Count == 0)
                {
                    continue;
                }

                var vms = new LabTargetCardViewModel[groupCards.Count];
                for (int i = 0; i < groupCards.Count; i++)
                {
                    LabTargetCardViewModel vm = BuildCardViewModel(groupCards[i]);
                    vms[i] = vm;
                    flatVisible.Add(vm);
                }

                builtSections.Add(new LabTargetGroupSectionViewModel
                {
                    Group = group,
                    Title = LabThemeAdapter.GroupTitle(group),
                    Count = vms.Length,
                    Cards = vms,
                });
            }

            sections = builtSections.ToArray();
            visibleCards = flatVisible.ToArray();
            warningBanner = BuildWarningBanner(snapshot);

            if (visibleCards.Count == 0)
            {
                emptyStateMessage = activeFilter == LabTargetFilter.All
                    ? "No lab targets discovered. Check cables, adb, or stage.json and click Retry."
                    : string.Format(
                        CultureInfo.InvariantCulture,
                        "No targets match '{0}'.",
                        LabTargetFilterHelper.Label(activeFilter));
            }
            else
            {
                emptyStateMessage = string.Empty;
            }
        }

        private LabTargetCardViewModel BuildCardViewModel(LabTargetCard card)
        {
            LabLeaseInfo? lease = card.Lease;
            bool isOwnerHold = card.State == LabTargetState.OwnerHeld || (lease != null && lease.IsOwnerHold);
            bool hasForeignLive = lease != null && lease.Liveness == LabLeaseLiveness.ForeignLive;
            bool isSelected = !string.IsNullOrWhiteSpace(selectedTargetKey) &&
                              string.Equals(card.Key, selectedTargetKey, StringComparison.OrdinalIgnoreCase);

            bool isAvdOnly = card.Key.StartsWith("avd:", StringComparison.OrdinalIgnoreCase);
            bool isOfflineOrUnreach = card.State == LabTargetState.Offline || card.State == LabTargetState.Unreachable;

            bool canWake = card.SupportsWakeSleep && !isOwnerHold && !isBusy;
            string wakeReason = isOwnerHold
                ? "Disabled while under Owner Hold - turn off Owner Hold first."
                : (!card.SupportsWakeSleep ? "Not supported for this target type." : string.Empty);

            bool canSleep = card.SupportsWakeSleep && !isOwnerHold && !isBusy;
            string sleepReason = isOwnerHold
                ? "Disabled while under Owner Hold - turn off Owner Hold first."
                : (!card.SupportsWakeSleep ? "Not supported for this target type." : string.Empty);

            bool isHealthTarget = card.Group == LabTargetGroup.WindowsStages || card.Group == LabTargetGroup.Computers;
            bool canCheckHealth = isHealthTarget && !isOwnerHold && !isBusy;
            string healthReason = isOwnerHold
                ? OwnerHoldCheckHealthReason
                : (!isHealthTarget ? "Health checks apply to Windows stages and computers only." : string.Empty);

            bool canCapture = card.SupportsScreenshot &&
                              card.Group != LabTargetGroup.BrowserProfiles &&
                              card.State != LabTargetState.Sleeping &&
                              !isOfflineOrUnreach &&
                              !isAvdOnly &&
                              !isBusy;
            string captureReason;
            if (!card.SupportsScreenshot || card.Group == LabTargetGroup.BrowserProfiles)
            {
                captureReason = "Screenshot capture is not supported for this target.";
            }
            else if (card.State == LabTargetState.Sleeping)
            {
                captureReason = "Target is sleeping. Wake it first to capture a screenshot.";
            }
            else if (isOfflineOrUnreach)
            {
                captureReason = "Target is offline or unreachable. Check the connection and retry.";
            }
            else if (isAvdOnly)
            {
                captureReason = "Emulator is not running. Start it before capturing a screenshot.";
            }
            else
            {
                captureReason = string.Empty;
            }

            bool supportsApk = (card.Group == LabTargetGroup.AndroidDevices || card.Group == LabTargetGroup.Emulators) &&
                               card.SupportsApkInstall;
            bool canInstallApk = supportsApk &&
                                 !isOfflineOrUnreach &&
                                 !isAvdOnly &&
                                 !hasForeignLive &&
                                 deliveredApks.Count > 0 &&
                                 !isBusy;
            string apkReason = string.Empty;
            if (!supportsApk)
            {
                apkReason = "APK installation applies to Android devices and emulators only.";
            }
            else if (isOfflineOrUnreach || isAvdOnly)
            {
                apkReason = "Device is not online for APK installation.";
            }
            else if (hasForeignLive)
            {
                apkReason = "Device is held by another active session.";
            }
            else if (deliveredApks.Count == 0)
            {
                apkReason = "No delivered Android APK builds found under SZA_DELIVERY_ROOT.";
            }

            LabTargetState effectiveState = isOwnerHold ? LabTargetState.OwnerHeld : card.State;
            LabLeaseLiveness effectiveLiveness = lease?.Liveness ?? LabLeaseLiveness.Free;

            return new LabTargetCardViewModel
            {
                Card = card,
                Key = card.Key,
                DisplayName = string.IsNullOrWhiteSpace(card.DisplayName) ? card.Key : card.DisplayName,
                Group = card.Group,
                SpecsLine = LabThemeAdapter.FormatTargetSpecs(card),
                StateTone = LabThemeAdapter.ForTargetState(effectiveState),
                LeaseTone = LabThemeAdapter.ForLeaseLiveness(effectiveLiveness),
                LeaseOwnerLine = LabThemeAdapter.FormatLeaseSummary(lease),
                DiagnosticLine = card.Diagnostic ?? string.Empty,
                IsSelected = isSelected,
                IsOwnerHoldActive = isOwnerHold,
                HasForeignLiveLease = hasForeignLive,
                CanWake = canWake,
                WakeDisabledReason = wakeReason,
                CanSleep = canSleep,
                SleepDisabledReason = sleepReason,
                CanCheckHealth = canCheckHealth,
                CheckHealthDisabledReason = healthReason,
                CanCaptureScreenshot = canCapture,
                CaptureDisabledReason = captureReason,
                CanInstallApk = canInstallApk,
                InstallApkDisabledReason = apkReason,
                SupportsApkDropdown = supportsApk,
            };
        }

        private static LabWarningBannerViewModel BuildWarningBanner(LabInventorySnapshot snap)
        {
            var lines = new List<string>();
            bool retry = false;

            if (snap.Warnings != null)
            {
                foreach (LabWarning w in snap.Warnings)
                {
                    if (string.IsNullOrWhiteSpace(w.Message))
                    {
                        continue;
                    }

                    lines.Add(string.IsNullOrWhiteSpace(w.Source) ? w.Message : $"{w.Source}: {w.Message}");
                    if (w.RetrySuggested)
                    {
                        retry = true;
                    }
                }
            }

            if (snap.Targets != null)
            {
                foreach (LabTargetCard card in snap.Targets)
                {
                    if (card.State == LabTargetState.Offline || card.State == LabTargetState.Unreachable)
                    {
                        string detail = string.IsNullOrWhiteSpace(card.Diagnostic)
                            ? "Check cable, adb, or host connectivity and retry."
                            : card.Diagnostic;
                        lines.Add($"{card.DisplayName} ({LabThemeAdapter.ForTargetState(card.State).Badge}): {detail}");
                        retry = true;
                    }
                }
            }

            if (lines.Count == 0)
            {
                return LabWarningBannerViewModel.Empty;
            }

            return new LabWarningBannerViewModel
            {
                IsVisible = true,
                Tone = LabThemeAdapter.ForWarningBanner(),
                Headline = string.Format(CultureInfo.InvariantCulture, "{0} lab warning(s) detected", lines.Count),
                Lines = lines.ToArray(),
                RetrySuggested = retry,
            };
        }

        private static LabTargetGroup FilterToGroup(LabTargetFilter filter)
        {
            return filter switch
            {
                LabTargetFilter.AndroidDevices => LabTargetGroup.AndroidDevices,
                LabTargetFilter.Emulators => LabTargetGroup.Emulators,
                LabTargetFilter.WindowsStages => LabTargetGroup.WindowsStages,
                LabTargetFilter.Computers => LabTargetGroup.Computers,
                LabTargetFilter.BrowserProfiles => LabTargetGroup.BrowserProfiles,
                _ => LabTargetGroup.AndroidDevices,
            };
        }

        private LabTargetCardViewModel? ResolveCard(string? targetKey)
        {
            lock (gate)
            {
                string? key = !string.IsNullOrWhiteSpace(targetKey) ? targetKey.Trim() : selectedTargetKey;
                if (string.IsNullOrWhiteSpace(key))
                {
                    return null;
                }

                return visibleCards.FirstOrDefault(c => string.Equals(c.Key, key, StringComparison.OrdinalIgnoreCase));
            }
        }

        private LabTargetCard? FindCardLocked(string? key)
        {
            if (string.IsNullOrWhiteSpace(key))
            {
                return null;
            }

            return visibleCards
                .FirstOrDefault(c => string.Equals(c.Key, key, StringComparison.OrdinalIgnoreCase))
                ?.Card;
        }

        private static bool SameTarget(LabTargetCard? a, LabTargetCard? b)
        {
            if (a == null && b == null)
            {
                return true;
            }

            if (a == null || b == null)
            {
                return false;
            }

            return string.Equals(a.Key, b.Key, StringComparison.OrdinalIgnoreCase);
        }

        private static LabForeignOverridePrompt BuildOverridePrompt(LabTargetCardViewModel vm, string actionLabel)
        {
            string holderSummary = vm.LeaseOwnerLine;
            return new LabForeignOverridePrompt
            {
                TargetKey = vm.Key,
                TargetDisplayName = vm.DisplayName,
                ActionLabel = actionLabel,
                Title = "Override active foreign lease?",
                Message = $"'{vm.DisplayName}' is currently held by another active session. Confirm only if you intend to {actionLabel}.",
                Detail = holderSummary,
                ForeignHolderSummary = holderSummary,
            };
        }

        private async Task<bool> ConfirmForeignOverrideAsync(LabForeignOverridePrompt prompt, CancellationToken ct)
        {
            // Fail closed when no explicit confirmation dialog presenter is attached.
            if (overrideConfirmer == null)
            {
                return false;
            }

            return await overrideConfirmer.ConfirmForeignOverrideAsync(prompt, ct).ConfigureAwait(false);
        }

        private static LabOwnerHoldResult RefusedHold(string key, string message, bool requiresConfirmation = false)
        {
            return new LabOwnerHoldResult
            {
                Ok = false,
                Outcome = LabActionOutcome.Refused,
                TargetKey = key,
                RequiresForeignOverrideConfirmation = requiresConfirmation,
                Message = message,
            };
        }

        private static LabActionResult RefusedAction(
            string key,
            string message,
            bool skippedOwnerHold = false,
            bool requiresConfirmation = false)
        {
            return new LabActionResult
            {
                Ok = false,
                Outcome = skippedOwnerHold ? LabActionOutcome.Skipped : LabActionOutcome.Refused,
                TargetKey = key,
                SkippedOwnerHold = skippedOwnerHold,
                RequiresForeignOverrideConfirmation = requiresConfirmation,
                Message = message,
            };
        }

        private void SetBusy(bool busy)
        {
            lock (gate)
            {
                isBusy = busy;
                RebuildViewModelsLocked();
            }

            RaiseStateChanged();
        }

        private void SetFeedback(string message)
        {
            lock (gate)
            {
                lastFeedbackText = message ?? string.Empty;
            }
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private void RaiseActionCompleted(string actionName, string targetKey, bool succeeded, string message)
        {
            ActionCompleted?.Invoke(this, new LabTargetActionEventArgs(actionName, targetKey, succeeded, message));
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(LabTargetCardListController));
            }
        }
    }

#if !PQSHELL_LAB_CORE_ONLY
    /// <summary>Sza.UiKit QuestionDialog presenter confirming overrides of active foreign leases.</summary>
    public sealed class LabForeignOverrideDialogConfirmer : ILabForeignOverrideConfirmer
    {
        private readonly Func<Window?>? ownerProvider;

        public LabForeignOverrideDialogConfirmer(Func<Window?>? ownerProvider = null)
        {
            this.ownerProvider = ownerProvider;
        }

        public static QuestionDialog CreateQuestionDialog(LabForeignOverridePrompt prompt)
        {
            return new QuestionDialog(
                "pqshell-lab-foreign-override",
                prompt.Title,
                prompt.Message)
            {
                Detail = prompt.Detail,
                Severity = Tone.Warning,
                Modal = true,
                Width = DialogWidth.Medium,
                Answers = new[]
                {
                    new DialogAnswer("override", "Override and proceed", AnswerRole.Destructive)
                    {
                        Glyph = LabThemeAdapter.GlyphWarning,
                    },
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel)
                    {
                        Glyph = LabThemeAdapter.GlyphClose,
                        IsDefault = true,
                    },
                },
            };
        }

        public Task<bool> ConfirmForeignOverrideAsync(LabForeignOverridePrompt prompt, CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            QuestionDialog dialog = CreateQuestionDialog(prompt);
            Window? owner = ownerProvider?.Invoke();
            IntPtr hwnd = owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;
            DialogOutcome outcome = KitDialogs.Show(hwnd, dialog);
            bool confirmed = outcome != null && string.Equals(outcome.AnswerId, "override", StringComparison.Ordinal);
            return Task.FromResult(confirmed);
        }
    }

    internal sealed class LabWarningBannerElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private LabWarningBannerViewModel model = LabWarningBannerViewModel.Empty;

        public LabWarningBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host;
            this.resolver = resolver;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Lab warnings banner");
            AutomationProperties.SetAutomationId(this, "pq.lab.warnings-banner");
        }

        public void Update(LabWarningBannerViewModel? nextModel)
        {
            model = nextModel ?? LabWarningBannerViewModel.Empty;
            Visibility = model.IsVisible ? Visibility.Visible : Visibility.Collapsed;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (!model.IsVisible)
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 480.0 : availableSize.Width;
            int shown = Math.Min(model.Lines.Count, 3);
            double lineH = Math.Max(16.0, m.SmallTextSize + 4.0);
            double height = m.Gap * 2 + lineH * (1 + shown);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (!model.IsVisible || ActualWidth <= 4 || ActualHeight <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            LabTone tone = model.Tone;
            Brush? fill = resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = resolver.ResolveBrush(this, tone.InkRole);
            Pen? border = resolver.CreatePen(this, tone.BorderRole, m.BorderThickness);
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");

            dc.DrawRoundedRectangle(fill, border, new Rect(m.Gap, m.Gap * 0.5, Math.Max(10, ActualWidth - m.Gap * 2), Math.Max(10, ActualHeight - m.Gap)), m.CornerRadius, m.CornerRadius);

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double x = m.Gap * 2;
            double y = m.Gap;
            double maxW = Math.Max(20.0, ActualWidth - m.Gap * 4);
            double lineH = Math.Max(16.0, m.SmallTextSize + 4.0);

            var headFt = new FormattedText(tone.Badge + " " + model.Headline, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = maxW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(headFt, new Point(x, y));
            y += lineH;

            int shown = Math.Min(model.Lines.Count, 3);
            for (int i = 0; i < shown; i++)
            {
                var lineFt = new FormattedText("- " + model.Lines[i], host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
                {
                    MaxTextWidth = maxW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(lineFt, new Point(x, y));
                y += lineH;
            }
        }
    }

    internal sealed class LabTargetCardCanvasElement : FrameworkElement
    {
        private sealed class HitRow
        {
            public double Top;
            public double Bottom;
            public string TargetKey = string.Empty;
        }

        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly LabTargetCardListController controller;
        private readonly List<HitRow> hitRows = new List<HitRow>();
        private double scrollOffset;

        public LabTargetCardCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            LabTargetCardListController controller)
        {
            this.host = host;
            this.resolver = resolver;
            this.controller = controller;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Grouped lab target cards");
            AutomationProperties.SetAutomationId(this, "pq.lab.targets.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                scrollOffset = Math.Max(0, scrollOffset + (e.Delta > 0 ? -48 : 48));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
        }

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + scrollOffset;
            for (int i = 0; i < hitRows.Count; i++)
            {
                if (y >= hitRows[i].Top && y <= hitRows[i].Bottom)
                {
                    _ = controller.SelectTarget(hitRows[i].TargetKey);
                    break;
                }
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Down) { controller.SelectRelative(1); e.Handled = true; }
            else if (e.Key == Key.Up) { controller.SelectRelative(-1); e.Handled = true; }
            else if (e.Key == Key.Home) { controller.SelectFirst(); e.Handled = true; }
            else if (e.Key == Key.End) { controller.SelectLast(); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 4 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? bg = resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(this, "TextMuted");
            Pen? borderPen = resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? selPen = resolver.CreatePen(this, "Accent", Math.Max(1.5, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<LabTargetGroupSectionViewModel> sections = controller.Sections;
            hitRows.Clear();

            double gap = Math.Max(4.0, m.Gap);
            double headerH = Math.Max(22.0, m.SmallTextSize + 10.0);
            double cardH = Math.Max(74.0, m.RowHeight * 2.8);
            double cardW = Math.Max(40.0, width - gap * 2);

            double totalH = gap;
            foreach (LabTargetGroupSectionViewModel s in sections)
            {
                totalH += headerH + s.Cards.Count * (cardH + gap) + gap * 0.5;
            }

            scrollOffset = Math.Clamp(scrollOffset, 0, Math.Max(0, totalH - height));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double docY = gap;
            foreach (LabTargetGroupSectionViewModel section in sections)
            {
                double drawHeadY = docY - scrollOffset;
                if (drawHeadY + headerH >= 0 && drawHeadY <= height)
                {
                    string heading = string.Format(CultureInfo.InvariantCulture, "{0} ({1})", section.Title, section.Count);
                    var headFt = new FormattedText(heading, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textMuted, ppd)
                    {
                        MaxTextWidth = cardW,
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis,
                    };
                    dc.DrawText(headFt, new Point(gap, drawHeadY + 2));
                }

                docY += headerH;

                foreach (LabTargetCardViewModel vm in section.Cards)
                {
                    hitRows.Add(new HitRow { Top = docY, Bottom = docY + cardH, TargetKey = vm.Key });
                    double drawY = docY - scrollOffset;
                    if (drawY + cardH >= 0 && drawY <= height)
                    {
                        var cardRect = new Rect(gap, drawY, cardW, cardH);
                        dc.DrawRoundedRectangle(vm.IsSelected ? selBg : cardBg, vm.IsSelected ? selPen : borderPen, cardRect, m.CornerRadius, m.CornerRadius);

                        // State badge pill (top right).
                        LabTone stTone = vm.StateTone;
                        Brush? pillFill = resolver.ResolveBrush(this, stTone.FillRole);
                        Brush? pillInk = resolver.ResolveBrush(this, stTone.InkRole);
                        Pen? pillBorder = resolver.CreatePen(this, stTone.BorderRole, m.BorderThickness);
                        var badgeFt = new FormattedText(stTone.Badge, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, pillInk, ppd);
                        double pillH = Math.Max(18.0, m.SmallTextSize + 5.0);
                        double pillW = badgeFt.Width + gap * 1.6;
                        double pillX = Math.Max(cardRect.X + gap, cardRect.Right - gap - pillW);
                        double pillY = cardRect.Y + gap * 0.7;
                        dc.DrawRoundedRectangle(pillFill, pillBorder, new Rect(pillX, pillY, pillW, pillH), m.CornerRadius, m.CornerRadius);
                        dc.DrawText(badgeFt, new Point(pillX + gap * 0.8, pillY + (pillH - badgeFt.Height) / 2.0));

                        // Target identity.
                        double titleMaxW = Math.Max(20.0, pillX - cardRect.X - gap * 2);
                        var nameFt = new FormattedText(vm.DisplayName, host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd)
                        {
                            MaxTextWidth = titleMaxW,
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(nameFt, new Point(cardRect.X + gap, cardRect.Y + gap * 0.7));

                        // Transport & specs.
                        double innerY = cardRect.Y + gap * 0.7 + Math.Max(pillH, nameFt.Height) + 2;
                        string specText = string.IsNullOrWhiteSpace(vm.SpecsLine) ? vm.Key : vm.SpecsLine;
                        var specFt = new FormattedText(specText, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                        {
                            MaxTextWidth = Math.Max(20.0, cardW - gap * 2),
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(specFt, new Point(cardRect.X + gap, innerY));
                        innerY += specFt.Height + 2;

                        // Lease ownership line paired with semantic non-color ink.
                        Brush? leaseInk = resolver.ResolveBrush(this, vm.LeaseTone.InkRole);
                        var leaseFt = new FormattedText(vm.LeaseOwnerLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, leaseInk, ppd)
                        {
                            MaxTextWidth = Math.Max(20.0, cardW - gap * 2),
                            MaxLineCount = 1,
                            Trimming = TextTrimming.CharacterEllipsis,
                        };
                        dc.DrawText(leaseFt, new Point(cardRect.X + gap, innerY));

                        if (!string.IsNullOrWhiteSpace(vm.DiagnosticLine) && innerY + leaseFt.Height + 14 < cardRect.Bottom)
                        {
                            var diagFt = new FormattedText(vm.DiagnosticLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                            {
                                MaxTextWidth = Math.Max(20.0, cardW - gap * 2),
                                MaxLineCount = 1,
                                Trimming = TextTrimming.CharacterEllipsis,
                            };
                            dc.DrawText(diagFt, new Point(cardRect.X + gap, innerY + leaseFt.Height + 1));
                        }
                    }

                    docY += cardH + gap;
                }

                docY += gap * 0.5;
            }
        }
    }

    /// <summary>WPF + Sza.UiKit 0.19.1 grouped target cards list with filter chips and per-target controls.</summary>
    public sealed class LabTargetCardListControl : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly ILabManagerFeed? feed;
        private readonly LabTargetCardListController controller;
        private readonly bool ownsController;
        private readonly KitChipStrip filterStrip;
        private readonly LabWarningBannerElement warningBanner;
        private readonly KitCommandBar warningRetryBar;
        private readonly DockPanel warningDock;
        private readonly KitEmptyState emptyState;
        private readonly LabTargetCardCanvasElement cardCanvas;
        private readonly KitTextBox ownerHoldNoteBox;
        private readonly KitCommandBar actionBar;
        private bool syncingNote;
        private bool disposed;

        public LabTargetCardListControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ILabManagerFeed feed,
            ILabForeignOverrideConfirmer? overrideConfirmer = null,
            LabTargetFilter initialFilter = LabTargetFilter.All,
            LabTargetCardListController? controller = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.feed = feed;

            if (controller != null)
            {
                this.controller = controller;
                ownsController = false;
            }
            else
            {
                ILabForeignOverrideConfirmer confirmer = overrideConfirmer ?? new LabForeignOverrideDialogConfirmer(() => Window.GetWindow(this));
                this.controller = new LabTargetCardListController(feed, confirmer, initialFilter);
                ownsController = true;
            }

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Lab targets");
            AutomationProperties.SetAutomationId(this, "pq.lab.targets");

            filterStrip = new KitChipStrip(BuildFilterChips);
            AutomationProperties.SetName(filterStrip, "Lab target group filters");
            AutomationProperties.SetAutomationId(filterStrip, "pq.lab.targets.filters");

            var filterSurface = new KitBarSurface(hairlineAtTop: false) { Child = filterStrip };
            DockPanel.SetDock(filterSurface, Dock.Top);
            Children.Add(filterSurface);

            warningBanner = new LabWarningBannerElement(this.host, this.resolver);
            warningRetryBar = new KitCommandBar(
                new[]
                {
                    new KitCommand("lab.warnings.retry", "Retry", ctx =>
                    {
                        this.controller.RetryRefresh();
                        if (this.feed is LabCoordinator coord)
                        {
                            coord.TriggerAndroidRefreshBackground();
                        }
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = LabThemeAdapter.GlyphRefresh,
                        Place = CommandPlace.Bar,
                        Description = "Retry passive refresh of offline devices or unreadable lab sources.",
                    },
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(warningRetryBar, "Retry lab warnings");
            AutomationProperties.SetAutomationId(warningRetryBar, "pq.lab.warnings.retry");

            warningDock = new DockPanel { LastChildFill = true, Visibility = Visibility.Collapsed };
            DockPanel.SetDock(warningRetryBar, Dock.Right);
            warningDock.Children.Add(warningRetryBar);
            warningDock.Children.Add(warningBanner);
            DockPanel.SetDock(warningDock, Dock.Top);
            Children.Add(warningDock);

            ownerHoldNoteBox = new KitTextBox
            {
                Placeholder = "Owner Hold note (for example, Testing manually)..",
            };
            AutomationProperties.SetName(ownerHoldNoteBox, "Owner Hold note");
            AutomationProperties.SetAutomationId(ownerHoldNoteBox, "pq.lab.targets.owner-hold-note");
            ownerHoldNoteBox.TextChanged += OnOwnerHoldNoteChanged;

            var commands = new[]
            {
                new KitCommand("lab.target.owner-hold", "Owner Hold", async ctx =>
                {
                    _ = await this.controller.ToggleOwnerHoldAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphLocked,
                    Place = CommandPlace.Bar,
                    Checked = () => this.controller.SelectedCard?.IsOwnerHoldActive == true,
                    CanRun = _ => this.controller.SelectedCard != null && !this.controller.IsBusy,
                    LiveCaption = () => this.controller.SelectedCard?.IsOwnerHoldActive == true ? "Release Owner Hold" : "Owner Hold",
                    Description = "Protect the selected target from automated runs using the optional inline note.",
                },
                new KitCommand("lab.target.wake", "Wake / Start", async ctx =>
                {
                    _ = await this.controller.WakeTargetAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphPlay,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedCard?.CanWake == true,
                    DisabledReason = _ => this.controller.SelectedCard?.WakeDisabledReason ?? "Select a Windows stage first.",
                    Description = "Start or wake the selected Windows stage.",
                },
                new KitCommand("lab.target.sleep", "Save / Sleep", async ctx =>
                {
                    _ = await this.controller.SleepTargetAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphSleep,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedCard?.CanSleep == true,
                    DisabledReason = _ => this.controller.SelectedCard?.SleepDisabledReason ?? "Select a Windows stage first.",
                    Description = "Save the selected Windows stage VM to reclaim host memory.",
                },
                new KitCommand("lab.target.health", "Check Health", async ctx =>
                {
                    _ = await this.controller.CheckHealthAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphDoctor,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedCard?.CanCheckHealth == true,
                    DisabledReason = _ => this.controller.SelectedCard?.CheckHealthDisabledReason ?? "Select a Windows stage or computer first.",
                    Description = "Run a live health check on the selected Windows stage or computer (disabled under Owner Hold).",
                },
                new KitCommand("lab.target.screenshot", "Capture Screenshot", ctx =>
                {
                    _ = this.controller.RequestCaptureScreenshot();
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphScreenshot,
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => this.controller.SelectedCard?.CanCaptureScreenshot == true,
                    DisabledReason = _ => this.controller.SelectedCard?.CaptureDisabledReason ?? "Select a reachable target first.",
                    Description = "Capture a live screenshot from the selected target without waking sleeping stages.",
                },
                new KitCommand("lab.target.install-apk", "Install & Launch", ctx => Task.CompletedTask)
                {
                    Glyph = LabThemeAdapter.GlyphApk,
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedCard?.SupportsApkDropdown == true,
                    CanRun = _ => this.controller.SelectedCard?.CanInstallApk == true,
                    DisabledReason = _ => this.controller.SelectedCard?.InstallApkDisabledReason ?? "No delivered Android build available.",
                    Submenu = BuildInstallApkSubmenu,
                    Description = "Install and launch the latest delivered APK build for an Android project.",
                },
            };

            actionBar = new KitCommandBar(
                commands,
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(actionBar, "Selected lab target actions");
            AutomationProperties.SetAutomationId(actionBar, "pq.lab.targets.actions");

            var bottomStack = new StackPanel { Orientation = Orientation.Vertical };
            bottomStack.Children.Add(ownerHoldNoteBox);
            bottomStack.Children.Add(actionBar);

            var bottomSurface = new KitBarSurface(hairlineAtTop: true) { Child = bottomStack };
            DockPanel.SetDock(bottomSurface, Dock.Bottom);
            Children.Add(bottomSurface);

            emptyState = new KitEmptyState
            {
                State = new EmptyState(this.controller.EmptyStateMessage),
                Visibility = Visibility.Collapsed,
            };
            AutomationProperties.SetAutomationId(emptyState, "pq.lab.targets.empty");

            cardCanvas = new LabTargetCardCanvasElement(this.host, this.resolver, this.controller);
            var body = new Grid();
            body.Children.Add(cardCanvas);
            body.Children.Add(emptyState);
            Children.Add(body);

            this.controller.StateChanged += OnControllerStateChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public LabTargetCardListController Controller => controller;

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            ownerHoldNoteBox.TextChanged -= OnOwnerHoldNoteChanged;
            controller.StateChanged -= OnControllerStateChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            if (ownsController)
            {
                controller.Dispose();
            }
        }

        private KitChip[] BuildFilterChips()
        {
            IReadOnlyList<LabFilterChipViewModel> chipModels = controller.FilterChips;
            var chips = new KitChip[chipModels.Count];
            for (int i = 0; i < chipModels.Count; i++)
            {
                LabFilterChipViewModel vm = chipModels[i];
                LabTargetFilter target = vm.Filter;
                string prefix = vm.IsActive ? "[x] " : string.Empty;
                string text = string.Format(CultureInfo.InvariantCulture, "{0}{1} ({2})", prefix, vm.Label, vm.Count);
                chips[i] = new KitChip("lab-filter-" + LabTargetFilterHelper.ToToken(vm.Filter), string.Empty, text)
                {
                    Tone = vm.IsActive ? Tone.Info : Tone.Neutral,
                    ToolTip = "Show " + vm.Label,
                    Command = new KitCommand("lab.filter." + LabTargetFilterHelper.ToToken(vm.Filter), text, ctx =>
                    {
                        controller.SetFilter(target);
                        return Task.CompletedTask;
                    }),
                };
            }

            return chips;
        }

        private KitCommand[] BuildInstallApkSubmenu()
        {
            IReadOnlyList<LabDeliveredApkOption> apks = controller.DeliveredApks;
            if (apks.Count == 0)
            {
                return Array.Empty<KitCommand>();
            }

            var items = new KitCommand[apks.Count];
            for (int i = 0; i < apks.Count; i++)
            {
                LabDeliveredApkOption apk = apks[i];
                string caption = string.IsNullOrWhiteSpace(apk.Version)
                    ? $"{apk.RepoKey}: {apk.ApkFileName}"
                    : $"{apk.RepoKey} ({apk.Version}): {apk.ApkFileName}";
                items[i] = new KitCommand("lab.install." + i, caption, async ctx =>
                {
                    _ = await controller.InstallAndLaunchApkAsync(apk).ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphPlay,
                    Description = string.IsNullOrWhiteSpace(apk.PackageId)
                        ? apk.ApkPath
                        : $"{apk.PackageId} - {apk.ApkPath}",
                };
            }

            return items;
        }

        private void OnOwnerHoldNoteChanged(object sender, TextChangedEventArgs e)
        {
            if (syncingNote)
            {
                return;
            }

            controller.SetOwnerHoldNote(ownerHoldNoteBox.Text);
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                warningBanner.InvalidateMeasure();
                warningBanner.InvalidateVisual();
                cardCanvas.InvalidateVisual();
                filterStrip.Refresh();
            });
        }

        private void SyncView()
        {
            filterStrip.Refresh();
            LabWarningBannerViewModel bannerModel = controller.WarningBanner;
            warningBanner.Update(bannerModel);
            warningDock.Visibility = bannerModel.IsVisible ? Visibility.Visible : Visibility.Collapsed;
            warningRetryBar.Refresh();

            bool hasCards = controller.VisibleCards.Count > 0;
            emptyState.State = new EmptyState(controller.EmptyStateMessage);
            emptyState.Visibility = hasCards ? Visibility.Collapsed : Visibility.Visible;
            cardCanvas.Visibility = hasCards ? Visibility.Visible : Visibility.Collapsed;
            cardCanvas.InvalidateVisual();

            syncingNote = true;
            try
            {
                string desired = controller.OwnerHoldNoteInput;
                if (!string.Equals(ownerHoldNoteBox.Text, desired, StringComparison.Ordinal))
                {
                    ownerHoldNoteBox.Text = desired;
                    ownerHoldNoteBox.CaretIndex = desired.Length;
                }
            }
            finally
            {
                syncingNote = false;
            }

            actionBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (disposed)
            {
                return;
            }

            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }
    }
#endif
}
