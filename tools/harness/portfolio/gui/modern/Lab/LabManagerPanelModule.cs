#nullable enable
// CANONR-1053 (child 5/5 of CANONR-0940): modular Lab Manager panel implementing
// IPqPanelModule for both docked Tab and independent TearOffWindow hosting, pure-.NET
// shell/nav lease & owner-hold badge formatter, and in-process RemoteBridge lab hook adapter.
// Cleanly stops timers and auto-preview when closed so idle background activity drops to zero.
// Zero raw WPF control instantiations (W2), zero hardcoded hex/color literals (W3),
// zero WinForms (W8), zero listening network ports (invariant 11).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_LAB_CORE_ONLY
using System.Windows;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Lab
{
    public enum LabBadgeVisualTone
    {
        Neutral = 0,
        Info = 1,
        Warning = 2,
    }

    /// <summary>
    /// Formatted live summary of lab lease, owner-hold, and stale-lease counts for the
    /// navigation rail badge, main shell status line, and tear-off window status bar.
    /// </summary>
    public sealed class LabShellBadgeSnapshot
    {
        public int ActiveLeaseCount { get; init; }
        public int OwnerHoldCount { get; init; }
        public int StaleLeaseCount { get; init; }
        public int TotalBusyCount { get; init; }
        public string NavBadgeText { get; init; } = string.Empty;
        public string StatusSegmentText { get; init; } = "Lab: Idle";
        public string CommandCaption { get; init; } = "Lab Manager";
        public LabBadgeVisualTone VisualTone { get; init; } = LabBadgeVisualTone.Neutral;
    }

    /// <summary>
    /// Pure-.NET formatter summarizing live lab lease and owner-hold counts without waking stages.
    /// </summary>
    public static class LabShellBadgeFormatter
    {
        public static LabShellBadgeSnapshot Format(LabInventorySnapshot? snapshot)
        {
            int activeLeases = 0;
            int ownerHolds = 0;
            int staleLeases = 0;

            if (snapshot != null)
            {
                staleLeases = Math.Max(0, snapshot.StaleLeaseCount);
                if (snapshot.AllLeases != null)
                {
                    foreach (LabLeaseInfo lease in snapshot.AllLeases)
                    {
                        if (lease == null || lease.Liveness == LabLeaseLiveness.Free)
                        {
                            continue;
                        }

                        if (lease.IsOwnerHold || lease.Liveness == LabLeaseLiveness.OwnerHold)
                        {
                            ownerHolds++;
                        }
                        else if (lease.IsStale || lease.Liveness == LabLeaseLiveness.ForeignStale)
                        {
                            // Counted in StaleLeaseCount via snapshot.StaleLeases.
                        }
                        else if (lease.Liveness == LabLeaseLiveness.Mine ||
                                 lease.Liveness == LabLeaseLiveness.ForeignLive ||
                                 lease.Liveness == LabLeaseLiveness.Undetermined)
                        {
                            activeLeases++;
                        }
                    }
                }
            }

            int totalBusy = activeLeases + ownerHolds;

            string navBadgeText;
            if (ownerHolds > 0 && activeLeases > 0)
            {
                navBadgeText = string.Format(CultureInfo.InvariantCulture, "{0} ({1}H)", totalBusy, ownerHolds);
            }
            else if (ownerHolds > 0)
            {
                navBadgeText = string.Format(CultureInfo.InvariantCulture, "{0}H", ownerHolds);
            }
            else if (activeLeases > 0)
            {
                navBadgeText = activeLeases.ToString(CultureInfo.InvariantCulture);
            }
            else if (staleLeases > 0)
            {
                navBadgeText = "!";
            }
            else
            {
                navBadgeText = string.Empty;
            }

            var parts = new List<string>(3);
            if (activeLeases > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} leased", activeLeases));
            }
            if (ownerHolds > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} hold", ownerHolds));
            }
            if (staleLeases > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} stale", staleLeases));
            }

            string statusSegment = parts.Count == 0
                ? "Lab: Idle"
                : "Lab: " + string.Join(", ", parts);
            string commandCaption = parts.Count == 0 ? "Lab Manager" : statusSegment;

            LabBadgeVisualTone tone;
            if (ownerHolds > 0 || staleLeases > 0)
            {
                tone = LabBadgeVisualTone.Warning;
            }
            else if (activeLeases > 0)
            {
                tone = LabBadgeVisualTone.Info;
            }
            else
            {
                tone = LabBadgeVisualTone.Neutral;
            }

            return new LabShellBadgeSnapshot
            {
                ActiveLeaseCount = activeLeases,
                OwnerHoldCount = ownerHolds,
                StaleLeaseCount = staleLeases,
                TotalBusyCount = totalBusy,
                NavBadgeText = navBadgeText,
                StatusSegmentText = statusSegment,
                CommandCaption = commandCaption,
                VisualTone = tone,
            };
        }
    }

    /// <summary>Normalized outcome kind returned by <see cref="LabRemoteHookAdapter"/>.</summary>
    public enum LabRemoteOutcomeKind
    {
        Done = 0,
        BadArgument = 1,
        Refused = 2,
        Busy = 3,
        Failed = 4,
    }

    /// <summary>Pure-.NET result payload returned by <see cref="LabRemoteHookAdapter"/>.</summary>
    public sealed class LabRemoteHookResult
    {
        public LabRemoteHookResult(LabRemoteOutcomeKind outcome, string reason, string? dataJson = null)
        {
            Outcome = outcome;
            Reason = reason ?? string.Empty;
            DataJson = dataJson;
        }

        public LabRemoteOutcomeKind Outcome { get; }
        public string Reason { get; }
        public string? DataJson { get; }
        public bool Ok => Outcome == LabRemoteOutcomeKind.Done;

        public static LabRemoteHookResult Done(string? dataJson = null, string reason = "ok")
            => new LabRemoteHookResult(LabRemoteOutcomeKind.Done, reason, dataJson);

        public static LabRemoteHookResult Fail(LabRemoteOutcomeKind outcome, string reason, string? dataJson = null)
            => new LabRemoteHookResult(outcome, reason, dataJson);
    }

    /// <summary>
    /// In-process adapter connecting <see cref="ILabManagerFeed"/> and <see cref="LabScreenshotService"/>
    /// to RemoteBridge lab hooks without opening any listening network ports (invariant 11).
    /// Payloads stay compatible with Android <c>TestLabWireParser</c>.
    /// </summary>
    public sealed class LabRemoteHookAdapter
    {
        public const int DefaultMaxScreenshotBytes = 4 * 1024 * 1024;

        private static readonly JsonSerializerOptions JsonOptions = new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            WriteIndented = false,
        };

        private readonly ILabManagerFeed _feed;
        private readonly LabScreenshotService _screenshotService;
        private readonly int _maxScreenshotBytes;

        public LabRemoteHookAdapter(
            ILabManagerFeed feed,
            LabScreenshotService screenshotService,
            int maxScreenshotBytes = DefaultMaxScreenshotBytes)
        {
            _feed = feed ?? throw new ArgumentNullException(nameof(feed));
            _screenshotService = screenshotService ?? throw new ArgumentNullException(nameof(screenshotService));
            _maxScreenshotBytes = maxScreenshotBytes > 0 ? maxScreenshotBytes : DefaultMaxScreenshotBytes;
        }

        public async Task<LabRemoteHookResult> WakeStageAsync(string stageName, CancellationToken ct = default)
        {
            string trimmed = (stageName ?? string.Empty).Trim();
            if (trimmed.Length == 0)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.BadArgument, "missing-arg-stage");
            }

            // Remote callers never auto-override active foreign sessions.
            LabActionResult res = await _feed
                .WakeStageAsync(trimmed, confirmForeignOverride: false, ct)
                .ConfigureAwait(false);
            string json = JsonSerializer.Serialize(new
            {
                stage = trimmed,
                targetKey = string.IsNullOrWhiteSpace(res.TargetKey) ? trimmed : res.TargetKey,
                state = res.Ok ? "running" : (res.SkippedOwnerHold ? "owner-held" : "unknown"),
                outcome = res.Outcome.ToString().ToLowerInvariant(),
                skippedOwnerHold = res.SkippedOwnerHold,
                viewerAttached = res.ViewerAttached,
                requiresForeignOverrideConfirmation = res.RequiresForeignOverrideConfirmation,
                alreadyInFlight = res.AlreadyInFlight,
                exitCode = res.ExitCode,
                message = res.Message,
            }, JsonOptions);

            return MapActionResult(res, json);
        }

        public async Task<LabRemoteHookResult> SleepStageAsync(string stageName, CancellationToken ct = default)
        {
            string trimmed = (stageName ?? string.Empty).Trim();
            if (trimmed.Length == 0)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.BadArgument, "missing-arg-stage");
            }

            LabActionResult res = await _feed.SleepStageAsync(trimmed, ct).ConfigureAwait(false);
            string json = JsonSerializer.Serialize(new
            {
                stage = trimmed,
                targetKey = string.IsNullOrWhiteSpace(res.TargetKey) ? trimmed : res.TargetKey,
                state = res.Ok ? "sleeping" : (res.SkippedOwnerHold ? "owner-held" : "unknown"),
                outcome = res.Outcome.ToString().ToLowerInvariant(),
                skippedOwnerHold = res.SkippedOwnerHold,
                viewerAttached = res.ViewerAttached,
                requiresForeignOverrideConfirmation = res.RequiresForeignOverrideConfirmation,
                alreadyInFlight = res.AlreadyInFlight,
                exitCode = res.ExitCode,
                message = res.Message,
            }, JsonOptions);

            return MapActionResult(res, json);
        }

        public async Task<LabRemoteHookResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
        {
            string trimmed = (target ?? string.Empty).Trim();
            if (trimmed.Length == 0)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.BadArgument, "missing-arg-target");
            }

            LabTargetCard? card = FindTargetCard(_feed.LatestSnapshot, trimmed);
            if (card == null)
            {
                LabInventorySnapshot refreshed = _feed.RefreshNow();
                card = FindTargetCard(refreshed, trimmed);
            }

            if (card == null)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Busy, "target-missing");
            }

            // Strictly non-waking capture for remote requests.
            LabScreenshotResult shot = await _screenshotService
                .CaptureAsync(card, isManualOwnerCapture: false, ct)
                .ConfigureAwait(false);

            if (!shot.Ok)
            {
                if (shot.SecureWindow)
                {
                    string secureJson = JsonSerializer.Serialize(new
                    {
                        target = card.Key,
                        targetKey = card.Key,
                        displayName = card.DisplayName,
                        secureWindow = true,
                        error = shot.ErrorMessage,
                        message = shot.ErrorMessage,
                    }, JsonOptions);
                    return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "secure-window", secureJson);
                }

                if (shot.AlreadyInFlight)
                {
                    return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Busy, "capture-in-flight");
                }

                if (shot.Cancelled)
                {
                    return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "cancelled");
                }

                string errReason = shot.ObservedTargetState == LabTargetState.Sleeping
                    ? "target-sleeping"
                    : "screenshot-failed";
                string errJson = JsonSerializer.Serialize(new
                {
                    target = card.Key,
                    targetKey = card.Key,
                    displayName = card.DisplayName,
                    state = shot.ObservedTargetState?.ToString().ToLowerInvariant() ?? string.Empty,
                    error = shot.ErrorMessage,
                    message = shot.ErrorMessage,
                    retrySuggested = shot.RetrySuggested,
                }, JsonOptions);
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, errReason, errJson);
            }

            string? imageBase64 = null;
            long sizeBytes = shot.Metadata?.FileSizeBytes ?? 0;
            bool base64Omitted = false;

            if (!string.IsNullOrWhiteSpace(shot.ImagePath) && File.Exists(shot.ImagePath))
            {
                try
                {
                    var info = new FileInfo(shot.ImagePath);
                    sizeBytes = info.Length;
                    if (info.Length > 0 && info.Length <= _maxScreenshotBytes)
                    {
                        using var stream = new FileStream(
                            shot.ImagePath,
                            FileMode.Open,
                            FileAccess.Read,
                            FileShare.ReadWrite | FileShare.Delete);
                        var bytes = new byte[info.Length];
                        int offset = 0;
                        while (offset < bytes.Length)
                        {
                            int read = stream.Read(bytes, offset, bytes.Length - offset);
                            if (read <= 0)
                            {
                                break;
                            }
                            offset += read;
                        }

                        imageBase64 = offset == bytes.Length
                            ? Convert.ToBase64String(bytes)
                            : Convert.ToBase64String(bytes, 0, offset);
                    }
                    else if (info.Length > _maxScreenshotBytes)
                    {
                        base64Omitted = true;
                    }
                }
                catch (IOException)
                {
                    base64Omitted = true;
                }
                catch (UnauthorizedAccessException)
                {
                    base64Omitted = true;
                }
            }

            string json = JsonSerializer.Serialize(new
            {
                target = card.Key,
                targetKey = card.Key,
                displayName = card.DisplayName,
                imagePath = shot.ImagePath,
                mimeType = "image/png",
                width = shot.Metadata?.PixelWidth ?? 0,
                height = shot.Metadata?.PixelHeight ?? 0,
                sizeBytes,
                capturedAtUtc = shot.CapturedAt.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture),
                secureWindow = false,
                imageBase64,
                imageBase64Omitted = base64Omitted,
                summary = shot.Metadata?.FormatSummary() ?? string.Empty,
            }, JsonOptions);

            return LabRemoteHookResult.Done(json);
        }

        public Task<LabRemoteHookResult> ListLabAsync(
            IReadOnlyDictionary<string, string>? args = null,
            CancellationToken ct = default)
        {
            _ = ct;
            bool cached = false;
            string groupRaw = string.Empty;
            if (args != null)
            {
                if (args.TryGetValue("cached", out string? cachedVal) &&
                    string.Equals(cachedVal?.Trim(), "true", StringComparison.OrdinalIgnoreCase))
                {
                    cached = true;
                }
                if (args.TryGetValue("group", out string? groupVal) && !string.IsNullOrWhiteSpace(groupVal))
                {
                    groupRaw = groupVal.Trim();
                }
                else if (args.TryGetValue("kind", out string? kindVal) && !string.IsNullOrWhiteSpace(kindVal))
                {
                    groupRaw = kindVal.Trim();
                }
            }

            LabInventorySnapshot snapshot = cached ? _feed.LatestSnapshot : _feed.RefreshNow();
            LabShellBadgeSnapshot badge = LabShellBadgeFormatter.Format(snapshot);
            IEnumerable<LabTargetCard> targetsQuery = snapshot.Targets ?? Array.Empty<LabTargetCard>();
            if (groupRaw.Length > 0 && !string.Equals(groupRaw, "all", StringComparison.OrdinalIgnoreCase))
            {
                LabTargetGroup? wanted = ParseGroupFilter(groupRaw);
                if (wanted.HasValue)
                {
                    targetsQuery = targetsQuery.Where(t => t.Group == wanted.Value);
                }
            }

            var targets = targetsQuery.Select(t => new
            {
                id = t.Key,
                key = t.Key,
                displayName = t.DisplayName,
                name = t.DisplayName,
                group = FormatWireGroup(t.Group),
                kind = FormatWireGroup(t.Group),
                state = FormatWireState(t.State),
                ownerHold = t.State == LabTargetState.OwnerHeld || t.Lease?.IsOwnerHold == true,
                ownerHoldNote = t.Lease?.IsOwnerHold == true ? t.Lease.Reason : string.Empty,
                supportsWakeSleep = t.SupportsWakeSleep,
                supportsScreenshot = t.SupportsScreenshot,
                isPersonalDevice = t.Group == LabTargetGroup.AndroidDevices,
                resolution = t.Resolution,
                displayScale = t.DisplayScale,
                freeDiskText = t.FreeDiskText,
                role = t.Role,
                note = t.Note,
                allowRestart = t.AllowRestart,
                readOnlyFolders = t.ReadOnlyFolders,
                deviceModel = t.DeviceModel,
                osVersion = t.OsVersion,
                batteryPercent = t.BatteryPercent,
                diagnostic = t.Diagnostic,
                lease = t.Lease == null || t.Lease.Liveness == LabLeaseLiveness.Free
                    ? null
                    : new
                    {
                        key = t.Lease.Key,
                        sessionId = t.Lease.SessionId,
                        holder = t.Lease.Holder,
                        project = t.Lease.Project,
                        reason = t.Lease.Reason,
                        claimedAt = t.Lease.ClaimedAt?.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture) ?? string.Empty,
                        ageMinutes = Math.Round(t.Lease.AgeMinutes, 1),
                        isStale = t.Lease.IsStale,
                        isOwnerHold = t.Lease.IsOwnerHold,
                    },
            }).ToArray();

            var resourceTokens = (snapshot.Tokens ?? Array.Empty<LabResourceTokenSummary>()).Select(r => new
            {
                poolName = r.Token,
                name = r.Token,
                heldCount = r.HeldCount,
                capacity = r.Capacity,
                staleCount = r.StaleCount,
            }).ToArray();

            var warnings = (snapshot.Warnings ?? Array.Empty<LabWarning>()).Select(w => new
            {
                source = w.Source,
                code = w.Code,
                message = w.Message,
                retrySuggested = w.RetrySuggested,
            }).ToArray();

            string json = JsonSerializer.Serialize(new
            {
                capturedAtUtc = snapshot.CapturedAt.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture),
                activeLeaseCount = badge.ActiveLeaseCount,
                ownerHoldCount = badge.OwnerHoldCount,
                staleLeaseCount = badge.StaleLeaseCount,
                targets,
                resourceTokens,
                warnings,
            }, JsonOptions);

            return Task.FromResult(LabRemoteHookResult.Done(json));
        }

        public async Task<LabRemoteHookResult> SetLabHoldAsync(
            string target,
            bool holdOn,
            string? note = null,
            CancellationToken ct = default)
        {
            string trimmed = (target ?? string.Empty).Trim();
            if (trimmed.Length == 0)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.BadArgument, "missing-arg-target");
            }

            string? trimmedNote = string.IsNullOrWhiteSpace(note) ? null : note.Trim();
            LabOwnerHoldResult res = await _feed
                .SetOwnerHoldAsync(trimmed, holdOn, trimmedNote, confirmForeignOverride: false, ct)
                .ConfigureAwait(false);

            string json = JsonSerializer.Serialize(new
            {
                target = string.IsNullOrWhiteSpace(res.TargetKey) ? trimmed : res.TargetKey,
                key = string.IsNullOrWhiteSpace(res.TargetKey) ? trimmed : res.TargetKey,
                ownerHold = res.IsOwnerHoldActive,
                isOwnerHoldActive = res.IsOwnerHoldActive,
                note = res.Reason,
                reason = res.Reason,
                requiresForeignOverrideConfirmation = res.RequiresForeignOverrideConfirmation,
                alreadyInFlight = res.AlreadyInFlight,
                message = res.Message,
            }, JsonOptions);

            if (res.Ok)
            {
                return LabRemoteHookResult.Done(json);
            }

            if (res.AlreadyInFlight)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Busy, "operation-in-flight", json);
            }

            if (res.RequiresForeignOverrideConfirmation)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "foreign-lease-active", json);
            }

            return LabRemoteHookResult.Fail(
                res.Outcome == LabActionOutcome.Failed ? LabRemoteOutcomeKind.Failed : LabRemoteOutcomeKind.Refused,
                res.Outcome == LabActionOutcome.Failed ? "hold-failed" : "hold-refused",
                json);
        }

        private static LabRemoteHookResult MapActionResult(LabActionResult res, string json)
        {
            if (res.Ok)
            {
                return LabRemoteHookResult.Done(json);
            }

            if (res.AlreadyInFlight)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Busy, "operation-in-flight", json);
            }

            if (res.SkippedOwnerHold)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "owner-hold-active", json);
            }

            if (res.RequiresForeignOverrideConfirmation)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "foreign-lease-active", json);
            }

            if (res.Outcome == LabActionOutcome.Failed)
            {
                return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Failed, "lab-action-failed", json);
            }

            return LabRemoteHookResult.Fail(LabRemoteOutcomeKind.Refused, "lab-action-refused", json);
        }

        private static LabTargetCard? FindTargetCard(LabInventorySnapshot? snap, string needle)
        {
            if (snap?.Targets == null || snap.Targets.Count == 0)
            {
                return null;
            }

            return snap.Targets.FirstOrDefault(t =>
                string.Equals(t.Key, needle, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(t.DisplayName, needle, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(t.SshAlias, needle, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(t.VmName, needle, StringComparison.OrdinalIgnoreCase));
        }

        private static LabTargetGroup? ParseGroupFilter(string raw)
        {
            string normalized = raw.Trim().ToLowerInvariant();
            return normalized switch
            {
                "android" or "androiddevices" or "android-devices" or "phones" => LabTargetGroup.AndroidDevices,
                "emulators" or "emulator" or "avd" => LabTargetGroup.Emulators,
                "stages" or "windowsstages" or "windows-stages" or "windows" => LabTargetGroup.WindowsStages,
                "computers" or "computer" or "hosts" or "host" => LabTargetGroup.Computers,
                "browsers" or "browserprofiles" or "browser-profiles" or "browser" => LabTargetGroup.BrowserProfiles,
                _ => null,
            };
        }

        private static string FormatWireGroup(LabTargetGroup group)
        {
            return group switch
            {
                LabTargetGroup.AndroidDevices => "android-device",
                LabTargetGroup.Emulators => "emulator",
                LabTargetGroup.WindowsStages => "windows-stage",
                LabTargetGroup.Computers => "computer",
                LabTargetGroup.BrowserProfiles => "browser-profile",
                _ => group.ToString().ToLowerInvariant(),
            };
        }

        private static string FormatWireState(LabTargetState state)
        {
            return state switch
            {
                LabTargetState.OwnerHeld => "owner-held",
                _ => state.ToString().ToLowerInvariant(),
            };
        }
    }

#if !PQSHELL_LAB_CORE_ONLY
    /// <summary>
    /// Modular Test Lab, Devices, and Stage Control Center surface hosting <see cref="LabManagerView"/>
    /// in either a docked shell tab or an independent tear-off window.
    /// Deliberately does NOT persist AutoPreviewEnabled so opt-in 5 s preview always starts OFF.
    /// </summary>
    public sealed class LabManagerPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public LabManagerView View { get; }
            public LabPreviewController PreviewController { get; }
            public Window? HostWindow { get; set; }
            public EventHandler? OnWindowActivated { get; set; }
            public EventHandler? OnWindowDeactivated { get; set; }
            public EventHandler? OnWindowClosed { get; set; }
            public bool IsLoaded { get; set; }

            public HostSlotViews(LabManagerView view, LabPreviewController previewController)
            {
                View = view;
                PreviewController = previewController;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly LabCoordinator _coordinator;
        private readonly bool _ownsCoordinator;
        private readonly LabScreenshotService _screenshotService;
        private readonly bool _ownsScreenshotService;
        private readonly LabRemoteHookAdapter _remoteHookAdapter;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly Action<string, bool>? _reportStatus;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private int _loadedSlotCount;
        private bool _syncingPreferences;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public LabManagerPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            string portfolioRoot,
            string? devicesScriptsDir = null,
            LabCoordinator? coordinator = null,
            LabScreenshotService? screenshotService = null,
            Action<string, bool>? reportStatus = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _reportStatus = reportStatus;

            string safeRoot = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ModernUiStateStore.ResolvePortfolioRoot()
                : Path.GetFullPath(portfolioRoot);
            string scriptsDir = devicesScriptsDir?.Trim() ?? string.Empty;

            if (coordinator != null)
            {
                _coordinator = coordinator;
                _ownsCoordinator = false;
            }
            else
            {
                var reader = new LabInventoryReader();
                var controlService = new LabControlService(
                    new LabControlServiceOptions
                    {
                        PortfolioRoot = safeRoot,
                        DevicesScriptsDir = scriptsDir,
                    },
                    reader: reader);
                _coordinator = new LabCoordinator(
                    new LabCoordinatorOptions
                    {
                        PortfolioRoot = safeRoot,
                    },
                    controlService,
                    reader);
                _ownsCoordinator = true;
            }

            if (screenshotService != null)
            {
                _screenshotService = screenshotService;
                _ownsScreenshotService = false;
            }
            else
            {
                _screenshotService = new LabScreenshotService(new LabScreenshotServiceOptions
                {
                    PortfolioRoot = safeRoot,
                    DevicesScriptsDir = scriptsDir,
                });
                _ownsScreenshotService = true;
            }

            _remoteHookAdapter = new LabRemoteHookAdapter(_coordinator, _screenshotService);
            _resolver = new RichSurfacePaletteResolver(_host);

            _host.LabSettingsChanged += OnHostLabSettingsChanged;
        }

        public string Id => _descriptor.Id;
        public string Title => _descriptor.Title;
        public string IconId => _descriptor.IconId;
        public string HelpTopicKey => _descriptor.HelpTopicKey;
        public string SectionId => _descriptor.SectionId;
        public string SectionTitle => _descriptor.SectionTitle;
        public string IdentityInk => _descriptor.IdentityInk;
        public string Purpose => _descriptor.Purpose;
        public int Order => _descriptor.Order;
        public PqModuleHostMode SupportedHostModes => _descriptor.SupportedHostModes;
        public bool SupportsTabHost => _descriptor.SupportsTabHost;
        public bool SupportsTearOffWindow => _descriptor.SupportsTearOffWindow;
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public ILabManagerFeed Feed => _coordinator;
        public LabCoordinator Coordinator => _coordinator;
        public LabScreenshotService ScreenshotService => _screenshotService;
        public LabRemoteHookAdapter RemoteHookAdapter => _remoteHookAdapter;

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }
                _tearOffContent ??= BuildPage();
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }
            _tabContent ??= BuildPage();
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            if (!SupportsTearOffWindow)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
            }

            string windowId = "pqshell-module-" + Id;
            return new WindowSpec(
                windowId,
                () => $"PQShell - {Title}",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection(SectionId, SectionTitle)
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(Id, Title, IconId)
                                {
                                    IdentityInk = IdentityInk,
                                    Purpose = Purpose,
                                    HelpId = HelpTopicKey,
                                    Badge = () => LabShellBadgeFormatter.Format(_coordinator.LatestSnapshot).NavBadgeText,
                                    BadgeTone = () => ToKitBadgeTone(LabShellBadgeFormatter.Format(_coordinator.LatestSnapshot).VisualTone),
                                    Content = () => GetOrCreateContent(PqModuleHostMode.TearOffWindow)
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = Math.Max(1180, _descriptor.DefaultTearOffWidth),
                DefaultHeight = Math.Max(760, _descriptor.DefaultTearOffHeight),
                MinWidth = _descriptor.MinTearOffWidth,
                MinHeight = _descriptor.MinTearOffHeight,
                PlacementKey = "module." + Id,
                ContextKey = "module." + Id,
                HelpSurface = HelpTopicKey,
                Searchable = true,
                FirstPage = Id,
                StatusLine = () => BuildTearOffStatusLine(host)
            };
        }

        public void ResetView()
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                DisposeSlot(_slotViews[i]);
            }
            _slotViews.Clear();
            _loadedSlotCount = 0;
            _coordinator.Stop();
            _tabContent = null;
            _tearOffContent = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _host.LabSettingsChanged -= OnHostLabSettingsChanged;
            ResetView();
            _resolver.Dispose();
            if (_ownsScreenshotService)
            {
                _screenshotService.Dispose();
            }
            if (_ownsCoordinator)
            {
                _coordinator.Dispose();
            }
        }

        private PageContent BuildPage()
        {
            return new CustomPage
            {
                Create = _ => BuildHostElement(),
                Commands = Array.Empty<KitCommand>()
            };
        }

        private FrameworkElement BuildHostElement()
        {
            var previewController = new LabPreviewController(
                _screenshotService,
                new LabPreviewControllerOptions
                {
                    OwnsScreenshotService = false,
                    InitialPaneVisible = _host.LabPreviewPaneVisible,
                    InitialWindowActive = true,
                });

            LabTargetFilter initialFilter = LabTargetFilterHelper.ParseToken(_host.LabGroupFilter);
            var view = new LabManagerView(
                _host,
                _resolver,
                _coordinator,
                previewController,
                overrideConfirmer: null,
                initialFilter: initialFilter,
                initialPreviewPaneVisible: _host.LabPreviewPaneVisible,
                initialPreviewPaneWidth: _host.LabPreviewPaneWidth,
                initialSelectedTargetKey: _host.LabSelectedTargetKey);

            var slot = new HostSlotViews(view, previewController);
            _slotViews.Add(slot);

            view.Controller.FilterChanged += OnSlotFilterChanged;
            view.Controller.PreviewPaneVisibilityChanged += OnSlotPreviewVisibilityChanged;
            view.Controller.PreviewPaneWidthChanged += OnSlotPreviewWidthChanged;
            view.Controller.SelectedTargetChanged += OnSlotSelectedTargetChanged;
            view.Controller.StatusFeedbackRaised += OnSlotStatusFeedbackRaised;

            view.Loaded += (_, _) => HandleSlotLoaded(slot);
            view.Unloaded += (_, _) => HandleSlotUnloaded(slot);

            return view;
        }

        private void HandleSlotLoaded(HostSlotViews slot)
        {
            if (_disposed || slot.IsLoaded)
            {
                return;
            }

            slot.IsLoaded = true;
            _loadedSlotCount++;

            Window? win = Window.GetWindow(slot.View);
            if (win != null && !ReferenceEquals(slot.HostWindow, win))
            {
                DetachWindowHandlers(slot);
                slot.HostWindow = win;
                slot.OnWindowActivated = (_, _) => slot.View.Controller.SetWindowActive(true);
                slot.OnWindowDeactivated = (_, _) => slot.View.Controller.SetWindowActive(false);
                slot.OnWindowClosed = (_, _) => HandleSlotClosed(slot);
                win.Activated += slot.OnWindowActivated;
                win.Deactivated += slot.OnWindowDeactivated;
                win.Closed += slot.OnWindowClosed;
                slot.View.Controller.SetWindowActive(win.IsActive);
            }

            try
            {
                _ = _coordinator.RefreshIfChanged();
                _coordinator.Start();
                _coordinator.TriggerAndroidRefreshBackground();
            }
            catch
            {
                // Passive refresh must never fail opening the Lab Manager view.
            }
        }

        private void HandleSlotUnloaded(HostSlotViews slot)
        {
            if (!slot.IsLoaded)
            {
                return;
            }

            slot.IsLoaded = false;
            DetachWindowHandlers(slot);
            slot.View.Controller.NotifyClosed();
            _loadedSlotCount = Math.Max(0, _loadedSlotCount - 1);
            if (_loadedSlotCount == 0)
            {
                _coordinator.Stop();
            }
        }

        private void HandleSlotClosed(HostSlotViews slot)
        {
            DetachWindowHandlers(slot);
            slot.View.Controller.NotifyClosed();
            if (slot.IsLoaded)
            {
                slot.IsLoaded = false;
                _loadedSlotCount = Math.Max(0, _loadedSlotCount - 1);
            }
            if (_loadedSlotCount == 0)
            {
                _coordinator.Stop();
            }
        }

        private void DisposeSlot(HostSlotViews slot)
        {
            DetachWindowHandlers(slot);
            slot.View.Controller.FilterChanged -= OnSlotFilterChanged;
            slot.View.Controller.PreviewPaneVisibilityChanged -= OnSlotPreviewVisibilityChanged;
            slot.View.Controller.PreviewPaneWidthChanged -= OnSlotPreviewWidthChanged;
            slot.View.Controller.SelectedTargetChanged -= OnSlotSelectedTargetChanged;
            slot.View.Controller.StatusFeedbackRaised -= OnSlotStatusFeedbackRaised;
            slot.View.Controller.NotifyClosed();
            slot.View.Dispose();
            slot.PreviewController.Dispose();
        }

        private static void DetachWindowHandlers(HostSlotViews slot)
        {
            Window? win = slot.HostWindow;
            if (win != null)
            {
                if (slot.OnWindowActivated != null)
                {
                    win.Activated -= slot.OnWindowActivated;
                }
                if (slot.OnWindowDeactivated != null)
                {
                    win.Deactivated -= slot.OnWindowDeactivated;
                }
                if (slot.OnWindowClosed != null)
                {
                    win.Closed -= slot.OnWindowClosed;
                }
            }
            slot.OnWindowActivated = null;
            slot.OnWindowDeactivated = null;
            slot.OnWindowClosed = null;
            slot.HostWindow = null;
        }

        private void OnSlotFilterChanged(object? sender, LabTargetFilter filter)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                _host.SetLabGroupFilter(LabTargetFilterHelper.ToToken(filter), persist: true);
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnSlotPreviewVisibilityChanged(object? sender, bool visible)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                _host.SetLabPreviewPaneVisible(visible, persist: true);
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnSlotPreviewWidthChanged(object? sender, int width)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                _host.SetLabPreviewPaneWidth(width, persist: true);
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnSlotSelectedTargetChanged(object? sender, LabTargetCard? target)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                _host.SetLabSelectedTargetKey(target?.Key ?? string.Empty, persist: true);
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnSlotStatusFeedbackRaised(object? sender, string message)
        {
            if (!string.IsNullOrWhiteSpace(message))
            {
                _reportStatus?.Invoke(message, true);
            }
        }

        private void OnHostLabSettingsChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                LabTargetFilter filter = LabTargetFilterHelper.ParseToken(_host.LabGroupFilter);
                for (int i = 0; i < _slotViews.Count; i++)
                {
                    LabManagerViewController ctrl = _slotViews[i].View.Controller;
                    ctrl.CardList.SetFilter(filter);
                    ctrl.SetPreviewPaneVisible(_host.LabPreviewPaneVisible);
                    ctrl.SetPreviewPaneWidth(_host.LabPreviewPaneWidth);
                    if (!string.IsNullOrWhiteSpace(_host.LabSelectedTargetKey))
                    {
                        _ = ctrl.CardList.SelectTarget(_host.LabSelectedTargetKey);
                    }
                }
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            LabInventorySnapshot snap = _coordinator.LatestSnapshot;
            LabShellBadgeSnapshot badge = LabShellBadgeFormatter.Format(snap);
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            int targets = snap.Targets?.Count ?? 0;

            return new StatusLine
            {
                Tone = ToKitBadgeTone(badge.VisualTone),
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | {1} | Targets: {2} | Theme: {3} | Density: {4}",
                    Title,
                    badge.StatusSegmentText,
                    targets,
                    theme,
                    host.DensityMode)
            };
        }

        private static Tone ToKitBadgeTone(LabBadgeVisualTone visualTone)
        {
            return visualTone switch
            {
                LabBadgeVisualTone.Warning => Tone.Warning,
                LabBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral
            };
        }
    }
#endif
}
