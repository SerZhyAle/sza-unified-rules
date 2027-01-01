#nullable enable
// CANONR-1583: desktop notification rules, ported from the classic panel's NotificationService.vb.
// Pure .NET - no WPF, no file access, no timer - so the fast test suite compiles this file on its own.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using PQShell.Modern.Data;
using PQShell.Modern.Health;
using PQShell.Modern.Modules;
using PQShell.Modern.Observatory;
using PQShell.Modern.Releases;
using PQShell.Modern.State;

namespace PQShell.Modern.Notifications
{
    /// <summary>Notification kinds; the order decides which one leads when several arrive together.</summary>
    public enum PanelAlertKind
    {
        WorkerStall = 0,
        ProviderLimit = 1,
        RedNightly = 2,
        BuildDelivered = 3,
        SessionWaiting = 4
    }

    public sealed class PanelAlert
    {
        public string Key { get; init; } = string.Empty;
        public PanelAlertKind Kind { get; init; }
        public string Title { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public string SessionId { get; init; } = string.Empty;
        public bool IsCritical => PanelNotificationService.IsCriticalKind(Kind);

        /// <summary>Which switch kept it off the screen; empty when it is to be shown.</summary>
        public string HeldBackBy { get; internal set; } = string.Empty;
    }

    public sealed class PanelBalloon
    {
        public string Title { get; init; } = string.Empty;
        public string Text { get; init; } = string.Empty;
        /// <summary>The alert a click on the balloon opens.</summary>
        public PanelAlert Target { get; init; } = new PanelAlert();
    }

    /// <summary>
    /// Turns feed readings into notifications: one per event until the event clears. Every Observe method returns only
    /// the alerts that are new in this reading; an alert held back by a switch is returned too, with the switch named,
    /// and counts as seen. Safe to call from any thread.
    /// </summary>
    public sealed class PanelNotificationService
    {
        public const int WorkerStallMinutes = 15;

        public const string HeldBackOff = "notifications are off";
        public const string HeldBackQuietHours = "quiet hours";
        public const string HeldBackMuted = "non-critical notifications are muted";

        /// <summary>How often a background feed ticks for notifications alone, with no window on screen.</summary>
        public static readonly TimeSpan HiddenFeedEvery = TimeSpan.FromMinutes(1);

        /// <summary>A probe hold lapses for a moment before the next probe renews it; that is not a cleared limit.</summary>
        public static readonly TimeSpan LimitClearGrace = TimeSpan.FromMinutes(5);

        private sealed class ActiveAlert
        {
            public PanelAlertKind Kind;
            public DateTimeOffset LastSeen;
        }

        private readonly object _gate = new object();
        private readonly Func<NotificationPreferencesRecord> _settings;
        private readonly Func<DateTimeOffset> _clock;
        private readonly Dictionary<string, ActiveAlert> _active =
            new Dictionary<string, ActiveAlert>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, string> _knownBuilds =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _announcedBuilds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        public PanelNotificationService(Func<NotificationPreferencesRecord> settings, Func<DateTimeOffset>? clock = null)
        {
            _settings = settings ?? throw new ArgumentNullException(nameof(settings));
            _clock = clock ?? (() => DateTimeOffset.Now);
        }

        public static bool IsCriticalKind(PanelAlertKind kind) =>
            kind == PanelAlertKind.WorkerStall || kind == PanelAlertKind.RedNightly;

        public static string WorkerStallKey(int slot, string? ticket) =>
            string.Concat("stall:", slot.ToString(CultureInfo.InvariantCulture), ":", Clean(ticket, "unknown"));

        public static string ProviderLimitKey(string? provider) => "limit:" + Clean(provider, "unknown");

        public static string NightlyKey(string? repo) => "nightly:" + Clean(repo, "portfolio");

        public static string DeliveryKey(string? repo, string? version) =>
            string.Concat("delivery:", Clean(repo, "portfolio"), ":", Clean(version, "unknown"));

        public static string WaitingSessionKey(string? sessionId) => "waiting:" + Clean(sessionId, "unknown");

        public static string ExtractBuildVersion(string? lastBuild)
        {
            string[] parts = (lastBuild ?? string.Empty).Split(
                new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            return parts.Length > 0 ? parts[0].Trim() : string.Empty;
        }

        public static bool IsInQuietHours(int localHour, int startHour, int endHour)
        {
            int hour = ModernUiStateStore.NormalizeHour(localHour);
            int start = ModernUiStateStore.NormalizeHour(startHour);
            int end = ModernUiStateStore.NormalizeHour(endHour);
            if (start == end)
            {
                return false;
            }
            return start < end ? hour >= start && hour < end : hour >= start || hour < end;
        }

        /// <summary>The switch that keeps an alert off the screen, or an empty string.</summary>
        public static string HeldBackReason(bool critical, NotificationPreferencesRecord settings, int localHour)
        {
            if (!settings.Enabled)
            {
                return HeldBackOff;
            }
            if (settings.QuietHoursEnabled && IsInQuietHours(localHour, settings.QuietStartHour, settings.QuietEndHour))
            {
                return string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} {1:00}:00-{2:00}:00",
                    HeldBackQuietHours,
                    ModernUiStateStore.NormalizeHour(settings.QuietStartHour),
                    ModernUiStateStore.NormalizeHour(settings.QuietEndHour));
            }
            return settings.MuteNonCritical && !critical ? HeldBackMuted : string.Empty;
        }

        /// <summary>
        /// The pace of a background feed with no window on screen: the phone's own, the slow one of notifications, or
        /// none at all when nobody reads it.
        /// </summary>
        public static TimeSpan? HiddenFeedPace(bool phoneReads, bool notificationsOn, TimeSpan phoneEvery)
        {
            if (phoneReads)
            {
                return phoneEvery;
            }
            return notificationsOn ? HiddenFeedEvery : null;
        }

        /// <summary>The page a click opens; the limits window is a dialog, not a page, and keeps its own id.</summary>
        public static string TargetSurface(PanelAlertKind kind)
        {
            return kind switch
            {
                PanelAlertKind.WorkerStall => PqSurfaceIds.WorkerObservatory,
                PanelAlertKind.ProviderLimit => PQShell.Modern.Dialogs.OperationalDialogIds.ProviderLimits,
                PanelAlertKind.BuildDelivered => PqSurfaceIds.Releases,
                PanelAlertKind.RedNightly => PqSurfaceIds.HealthHub,
                _ => PqSurfaceIds.TerminalDeck
            };
        }

        public static string FormatLogLine(PanelAlert alert)
        {
            return alert.HeldBackBy.Length == 0
                ? $"Notification shown: {alert.Title}."
                : $"Notification held back ({alert.HeldBackBy}): {alert.Title}.";
        }

        /// <summary>One balloon for the alerts of one reading: the most important leads and takes the click.</summary>
        public static PanelBalloon? Compose(IReadOnlyList<PanelAlert> alerts)
        {
            List<PanelAlert> shown = alerts
                .Where(a => a.HeldBackBy.Length == 0)
                .OrderByDescending(a => a.IsCritical)
                .ThenBy(a => a.Kind)
                .ToList();
            if (shown.Count == 0)
            {
                return null;
            }
            string text = shown[0].Message;
            if (shown.Count > 1)
            {
                text += " Also: " + string.Join("; ", shown.Skip(1).Select(a => a.Title)) + ".";
            }
            return new PanelBalloon { Title = shown[0].Title, Text = text, Target = shown[0] };
        }

        public IReadOnlyList<PanelAlert> ObserveWorkers(IEnumerable<WorkerCardSnapshot> workers)
        {
            var found = new List<PanelAlert>();
            foreach (WorkerCardSnapshot worker in workers)
            {
                if (worker.AlertLevel == ObservatoryAlertLevel.Normal
                    || !worker.LastActivityAge.HasValue
                    || worker.LastActivityAge.Value.TotalMinutes < WorkerStallMinutes)
                {
                    continue;
                }
                string repo = Clean(worker.Repo, string.Empty);
                string ticket = Clean(worker.TicketId, repo.Length > 0 ? repo : "idle");
                string target = repo.Length > 0 && ticket != repo ? repo + ":" + ticket : ticket;
                int minutes = (int)worker.LastActivityAge.Value.TotalMinutes;
                found.Add(new PanelAlert
                {
                    Key = WorkerStallKey(worker.Slot, ticket),
                    Kind = PanelAlertKind.WorkerStall,
                    Title = $"Worker {worker.Slot} stalled",
                    Message = $"{target} has no activity for {minutes} min. Click to inspect workers."
                });
            }
            return Settle(PanelAlertKind.WorkerStall, found);
        }

        public IReadOnlyList<PanelAlert> ObserveProviders(IEnumerable<PortfolioProviderItem> providers)
        {
            var found = new List<PanelAlert>();
            foreach (PortfolioProviderItem provider in providers)
            {
                string name = Clean(provider.Agent, string.Empty);
                if (!provider.Held || name.Length == 0)
                {
                    continue;
                }
                string detail = !provider.HoldUntil.HasValue
                    ? "limit hold active"
                    : string.Concat(
                        provider.HoldKind == "probe" ? "probe " : "until ",
                        provider.HoldUntil.Value.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture));
                found.Add(new PanelAlert
                {
                    Key = ProviderLimitKey(name),
                    Kind = PanelAlertKind.ProviderLimit,
                    Title = $"Provider limit: {name}",
                    Message = $"{name} is held ({detail}). Click to open Limits."
                });
            }
            return Settle(PanelAlertKind.ProviderLimit, found);
        }

        public IReadOnlyList<PanelAlert> ObserveNightly(IReadOnlyCollection<NightlyProjectRow> rows)
        {
            if (rows.Count == 0)
            {
                return Array.Empty<PanelAlert>();
            }
            var found = new List<PanelAlert>();
            var unread = new List<string>();
            foreach (NightlyProjectRow row in rows)
            {
                string repo = Clean(row.RepoKey, string.Empty);
                if (row.State == NightlyRunState.Unreadable)
                {
                    unread.Add(NightlyKey(repo));
                }
                else if (row.State == NightlyRunState.Red && repo.Length > 0)
                {
                    found.Add(new PanelAlert
                    {
                        Key = NightlyKey(repo),
                        Kind = PanelAlertKind.RedNightly,
                        Title = $"Red nightly: {repo}",
                        Message = $"Nightly check is red for '{repo}'. Click to open Health."
                    });
                }
            }
            return Settle(PanelAlertKind.RedNightly, found, unread);
        }

        /// <summary>The first readable reading of each project is its silent baseline.</summary>
        public IReadOnlyList<PanelAlert> ObserveReleases(IEnumerable<ReleaseProjectMatrixRow> rows)
        {
            var found = new List<PanelAlert>();
            lock (_gate)
            {
                foreach (ReleaseProjectMatrixRow row in rows)
                {
                    string repo = Clean(row.Key, string.Empty);
                    if (repo.Length == 0 || row.ErrorText.Length > 0)
                    {
                        continue;
                    }
                    string version = ExtractBuildVersion(row.LastBuild);
                    if (!_knownBuilds.TryGetValue(repo, out string? known))
                    {
                        _knownBuilds[repo] = version;
                        continue;
                    }
                    if (version.Length == 0 || string.Equals(known, version, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }
                    _knownBuilds[repo] = version;
                    string key = DeliveryKey(repo, version);
                    if (_announcedBuilds.Add(key))
                    {
                        found.Add(new PanelAlert
                        {
                            Key = key,
                            Kind = PanelAlertKind.BuildDelivered,
                            Title = $"Build delivered: {repo}",
                            Message = $"Release build {version} is ready for '{repo}'. Click to open Releases."
                        });
                    }
                }
            }
            return ApplySwitches(found);
        }

        public IReadOnlyList<PanelAlert> ObserveWaitingSession(string sessionId, string title, string message)
        {
            var alert = new PanelAlert
            {
                Key = WaitingSessionKey(sessionId),
                Kind = PanelAlertKind.SessionWaiting,
                Title = $"Session waiting: {Clean(title, sessionId)}",
                Message = message,
                SessionId = sessionId
            };
            lock (_gate)
            {
                if (!_active.TryAdd(alert.Key, new ActiveAlert { Kind = alert.Kind, LastSeen = _clock() }))
                {
                    return Array.Empty<PanelAlert>();
                }
            }
            return ApplySwitches(new List<PanelAlert> { alert });
        }

        public void ClearWaitingSession(string sessionId)
        {
            lock (_gate)
            {
                _active.Remove(WaitingSessionKey(sessionId));
            }
        }

        // Drops the alerts of this kind that are over and keeps the ones not seen before.
        private IReadOnlyList<PanelAlert> Settle(
            PanelAlertKind kind, List<PanelAlert> found, IReadOnlyCollection<string>? unread = null)
        {
            var fresh = new List<PanelAlert>();
            DateTimeOffset now = _clock();
            TimeSpan grace = kind == PanelAlertKind.ProviderLimit ? LimitClearGrace : TimeSpan.Zero;
            lock (_gate)
            {
                var present = new HashSet<string>(found.Select(a => a.Key), StringComparer.OrdinalIgnoreCase);
                if (unread != null)
                {
                    present.UnionWith(unread);
                }
                foreach (string key in _active
                    .Where(p => p.Value.Kind == kind && !present.Contains(p.Key) && now - p.Value.LastSeen >= grace)
                    .Select(p => p.Key)
                    .ToList())
                {
                    _active.Remove(key);
                }
                foreach (PanelAlert alert in found)
                {
                    if (_active.TryGetValue(alert.Key, out ActiveAlert? known))
                    {
                        known.LastSeen = now;
                        continue;
                    }
                    _active[alert.Key] = new ActiveAlert { Kind = kind, LastSeen = now };
                    fresh.Add(alert);
                }
            }
            return ApplySwitches(fresh);
        }

        private IReadOnlyList<PanelAlert> ApplySwitches(List<PanelAlert> alerts)
        {
            if (alerts.Count > 0)
            {
                NotificationPreferencesRecord settings = _settings();
                int hour = _clock().Hour;
                foreach (PanelAlert alert in alerts)
                {
                    alert.HeldBackBy = HeldBackReason(alert.IsCritical, settings, hour);
                }
            }
            return alerts;
        }

        private static string Clean(string? value, string fallback)
        {
            string text = (value ?? string.Empty).Trim();
            return text.Length > 0 ? text : fallback;
        }
    }
}
