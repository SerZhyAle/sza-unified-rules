#nullable enable
// CANONR-1021 (child 4/6 of CANONR-0943): REMOTE-CONTROL rule 10 "Ask on PC" pending confirmation queue.
// Bounded slots, 60-second default timeout -> declined (exit 16), live PendingChanged event for section T2,
// and immediate abort to not-permitted (exit 12) when a device is revoked or remote listening is switched off.
// Pure .NET: no sockets, no listeners, no process starts, no WPF.
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.RemoteBridge
{
    public enum RemoteConsentDecision
    {
        Pending,
        Allowed,
        Declined,
        TimedOut,
        Revoked,
        BridgeDisabled,
        Cancelled,
    }

    public sealed class RemoteConsentRequestSnapshot
    {
        public RemoteConsentRequestSnapshot(
            string consentId,
            string requestId,
            string deviceId,
            string deviceName,
            string verb,
            string title,
            string riskClass,
            RemoteRiskTier tier,
            IReadOnlyDictionary<string, string> redactedArgs,
            DateTimeOffset createdAtUtc,
            DateTimeOffset expiresAtUtc)
        {
            ConsentId = consentId;
            RequestId = requestId;
            DeviceId = deviceId;
            DeviceName = deviceName;
            Verb = verb;
            Title = title;
            RiskClass = riskClass;
            Tier = tier;
            RedactedArgs = redactedArgs;
            CreatedAtUtc = createdAtUtc;
            ExpiresAtUtc = expiresAtUtc;
        }

        public string ConsentId { get; }
        public string RequestId { get; }
        public string DeviceId { get; }
        public string DeviceName { get; }
        public string Verb { get; }
        public string Title { get; }
        public string RiskClass { get; }
        public RemoteRiskTier Tier { get; }
        public IReadOnlyDictionary<string, string> RedactedArgs { get; }
        public DateTimeOffset CreatedAtUtc { get; }
        public DateTimeOffset ExpiresAtUtc { get; }

        public int GetRemainingSeconds(DateTimeOffset nowUtc)
        {
            double remaining = (ExpiresAtUtc - nowUtc).TotalSeconds;
            if (remaining <= 0) return 0;
            return (int)Math.Ceiling(remaining);
        }
    }

    public sealed class RemoteConsentResult
    {
        public RemoteConsentResult(RemoteConsentDecision decision, RemoteOutcome outcome, string reason)
        {
            Decision = decision;
            Outcome = outcome;
            Reason = reason;
        }

        public RemoteConsentDecision Decision { get; }
        public RemoteOutcome Outcome { get; }
        public string Reason { get; }
        public int ExitCode { get { return RemoteOutcomes.ExitCodeOf(Outcome); } }
        public bool IsAllowed { get { return Decision == RemoteConsentDecision.Allowed; } }
    }

    public sealed class RemoteConsentPendingChangedEventArgs : EventArgs
    {
        public RemoteConsentPendingChangedEventArgs(IReadOnlyList<RemoteConsentRequestSnapshot> pending)
        {
            Pending = pending ?? Array.Empty<RemoteConsentRequestSnapshot>();
        }

        public IReadOnlyList<RemoteConsentRequestSnapshot> Pending { get; }
    }

    public sealed class RemoteConsentQueue : IDisposable
    {
        public const int DefaultMaxPendingSlots = 8;
        public static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(60);

        private sealed class PendingSlot
        {
            public readonly object Sync = new object();
            public readonly RemoteConsentRequestSnapshot Snapshot;
            public readonly string DedupeKey;
            public readonly TaskCompletionSource<RemoteConsentResult> Tcs =
                new TaskCompletionSource<RemoteConsentResult>(TaskCreationOptions.RunContinuationsAsynchronously);
            public Timer? Timer;
            public CancellationTokenRegistration CancelRegistration;
            private int completed;

            public PendingSlot(RemoteConsentRequestSnapshot snapshot, string dedupeKey)
            {
                Snapshot = snapshot;
                DedupeKey = dedupeKey;
            }

            public bool TryComplete(RemoteConsentResult result)
            {
                if (Interlocked.Exchange(ref completed, 1) != 0) return false;
                DisposeResources();
                Tcs.TrySetResult(result);
                return true;
            }

            public void DisposeResources()
            {
                Timer? timer;
                CancellationTokenRegistration reg;
                lock (Sync)
                {
                    timer = Timer;
                    Timer = null;
                    reg = CancelRegistration;
                    CancelRegistration = default;
                }
                try { timer?.Dispose(); } catch (ObjectDisposedException) { }
                try { reg.Dispose(); } catch (ObjectDisposedException) { }
            }
        }

        private readonly object gate = new object();
        private readonly int maxPendingSlots;
        private readonly TimeSpan defaultTimeout;
        private readonly Func<DateTimeOffset> clock;
        private readonly RemotePairingService? pairingService;
        private readonly List<PendingSlot> pending = new List<PendingSlot>();
        private readonly Dictionary<string, PendingSlot> byId = new Dictionary<string, PendingSlot>(StringComparer.Ordinal);
        private readonly Dictionary<string, PendingSlot> byDedupeKey = new Dictionary<string, PendingSlot>(StringComparer.Ordinal);
        private int disposed;

        public RemoteConsentQueue(
            int maxPendingSlots = DefaultMaxPendingSlots,
            TimeSpan? defaultTimeout = null,
            Func<DateTimeOffset>? clock = null,
            RemotePairingService? pairingService = null)
        {
            this.maxPendingSlots = Math.Max(1, maxPendingSlots);
            TimeSpan candidateTimeout = defaultTimeout ?? DefaultTimeout;
            this.defaultTimeout = candidateTimeout > TimeSpan.Zero ? candidateTimeout : DefaultTimeout;
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.pairingService = pairingService;
            if (this.pairingService != null)
            {
                this.pairingService.DeviceRevoked += OnDeviceRevoked;
            }
        }

        public event EventHandler<RemoteConsentPendingChangedEventArgs>? PendingChanged;

        public int MaxPendingSlots { get { return maxPendingSlots; } }
        public TimeSpan ConfiguredTimeout { get { return defaultTimeout; } }

        public int PendingCount
        {
            get
            {
                lock (gate) { return pending.Count; }
            }
        }

        public IReadOnlyList<RemoteConsentRequestSnapshot> GetPendingSnapshot()
        {
            lock (gate)
            {
                return BuildSnapshotUnlocked();
            }
        }

        public Task<RemoteConsentResult> RequestConsentAsync(
            EnrolledDeviceRecord device,
            RemoteCommandEnvelope envelope,
            RemoteVerbSpec? spec = null,
            TimeSpan? timeoutOverride = null,
            CancellationToken ct = default)
        {
            if (device == null) throw new ArgumentNullException(nameof(device));
            if (envelope == null) throw new ArgumentNullException(nameof(envelope));

            if (Volatile.Read(ref disposed) != 0)
            {
                return Task.FromResult(new RemoteConsentResult(
                    RemoteConsentDecision.BridgeDisabled,
                    RemoteOutcome.NotPermitted,
                    "listening-is-off"));
            }

            if (ct.IsCancellationRequested)
            {
                return Task.FromResult(new RemoteConsentResult(
                    RemoteConsentDecision.Cancelled,
                    RemoteOutcome.Declined,
                    "consent-cancelled"));
            }

            TimeSpan effectiveTimeout = timeoutOverride.HasValue && timeoutOverride.Value > TimeSpan.Zero
                ? timeoutOverride.Value
                : defaultTimeout;

            string verb = RemoteCommandCatalog.NormalizeVerb(envelope.Verb);
            RemoteVerbSpec? resolvedSpec = spec ?? RemoteCommandCatalog.Find(verb);
            string title = resolvedSpec != null ? resolvedSpec.Title : verb;
            string riskClass = resolvedSpec != null ? resolvedSpec.RiskClass : "unknown";
            RemoteRiskTier tier = resolvedSpec != null ? resolvedSpec.Tier : RemoteRiskTier.LocalOnly;
            string deviceId = device.DeviceId ?? envelope.ControllerDeviceId ?? "";
            string deviceName = string.IsNullOrWhiteSpace(device.DeviceName) ? deviceId : device.DeviceName;
            string requestId = envelope.RequestId ?? "";
            string dedupeKey = deviceId + "\n" + requestId;

            PendingSlot? slotToStart = null;
            IReadOnlyList<RemoteConsentRequestSnapshot>? snapshotToNotify = null;
            Task<RemoteConsentResult>? resultTask = null;

            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0)
                {
                    return Task.FromResult(new RemoteConsentResult(
                        RemoteConsentDecision.BridgeDisabled,
                        RemoteOutcome.NotPermitted,
                        "listening-is-off"));
                }

                if (requestId.Length > 0 && byDedupeKey.TryGetValue(dedupeKey, out PendingSlot? existing))
                {
                    return existing.Tcs.Task;
                }

                if (pending.Count >= maxPendingSlots)
                {
                    return Task.FromResult(new RemoteConsentResult(
                        RemoteConsentDecision.Declined,
                        RemoteOutcome.Busy,
                        "consent-queue-full"));
                }

                DateTimeOffset now = clock();
                var snapshot = new RemoteConsentRequestSnapshot(
                    Guid.NewGuid().ToString("N"),
                    requestId,
                    deviceId,
                    deviceName,
                    verb,
                    title,
                    riskClass,
                    tier,
                    RemoteRedactor.RedactArgs(envelope.Args),
                    now,
                    now.Add(effectiveTimeout));

                slotToStart = new PendingSlot(snapshot, dedupeKey);
                pending.Add(slotToStart);
                byId[snapshot.ConsentId] = slotToStart;
                if (requestId.Length > 0)
                {
                    byDedupeKey[dedupeKey] = slotToStart;
                }
                snapshotToNotify = BuildSnapshotUnlocked();
                resultTask = slotToStart.Tcs.Task;
            }

            string consentId = slotToStart.Snapshot.ConsentId;
            Timer timer = new Timer(
                _ => ResolveSlot(consentId, new RemoteConsentResult(RemoteConsentDecision.TimedOut, RemoteOutcome.Declined, "consent-timeout")),
                null,
                effectiveTimeout,
                Timeout.InfiniteTimeSpan);

            CancellationTokenRegistration reg = default;
            if (ct.CanBeCanceled)
            {
                reg = ct.Register(
                    () => ResolveSlot(consentId, new RemoteConsentResult(RemoteConsentDecision.Cancelled, RemoteOutcome.Declined, "consent-cancelled")));
            }

            bool completedEarly;
            lock (slotToStart.Sync)
            {
                completedEarly = slotToStart.Tcs.Task.IsCompleted;
                if (!completedEarly)
                {
                    slotToStart.Timer = timer;
                    slotToStart.CancelRegistration = reg;
                }
            }
            if (completedEarly)
            {
                try { timer.Dispose(); } catch (ObjectDisposedException) { }
                try { reg.Dispose(); } catch (ObjectDisposedException) { }
            }

            RaisePendingChanged(snapshotToNotify);
            return resultTask;
        }

        public bool Allow(string consentId)
        {
            return ResolveSlot(
                consentId,
                new RemoteConsentResult(RemoteConsentDecision.Allowed, RemoteOutcome.Done, "consent-allowed"));
        }

        public bool Decline(string consentId)
        {
            return ResolveSlot(
                consentId,
                new RemoteConsentResult(RemoteConsentDecision.Declined, RemoteOutcome.Declined, "consent-declined"));
        }

        public int AbortForDevice(string deviceId, string reason = "device-revoked")
        {
            if (string.IsNullOrEmpty(deviceId)) return 0;
            string safeReason = string.IsNullOrWhiteSpace(reason) ? "device-revoked" : reason;
            var result = new RemoteConsentResult(RemoteConsentDecision.Revoked, RemoteOutcome.NotPermitted, safeReason);
            List<PendingSlot> removed = new List<PendingSlot>();
            IReadOnlyList<RemoteConsentRequestSnapshot>? snapshotToNotify = null;

            lock (gate)
            {
                for (int i = pending.Count - 1; i >= 0; i--)
                {
                    PendingSlot slot = pending[i];
                    if (string.Equals(slot.Snapshot.DeviceId, deviceId, StringComparison.Ordinal))
                    {
                        RemoveSlotUnlocked(i, slot);
                        removed.Add(slot);
                    }
                }
                if (removed.Count > 0)
                {
                    snapshotToNotify = BuildSnapshotUnlocked();
                }
            }

            int completedCount = 0;
            foreach (PendingSlot slot in removed)
            {
                if (slot.TryComplete(result)) completedCount++;
            }
            if (snapshotToNotify != null)
            {
                RaisePendingChanged(snapshotToNotify);
            }
            return completedCount;
        }

        public int AbortAllForSwitchOff(string reason = "listening-is-off")
        {
            string safeReason = string.IsNullOrWhiteSpace(reason) ? "listening-is-off" : reason;
            var result = new RemoteConsentResult(RemoteConsentDecision.BridgeDisabled, RemoteOutcome.NotPermitted, safeReason);
            List<PendingSlot> removed;
            IReadOnlyList<RemoteConsentRequestSnapshot>? snapshotToNotify = null;

            lock (gate)
            {
                removed = new List<PendingSlot>(pending);
                pending.Clear();
                byId.Clear();
                byDedupeKey.Clear();
                if (removed.Count > 0)
                {
                    snapshotToNotify = BuildSnapshotUnlocked();
                }
            }

            int completedCount = 0;
            foreach (PendingSlot slot in removed)
            {
                if (slot.TryComplete(result)) completedCount++;
            }
            if (snapshotToNotify != null)
            {
                RaisePendingChanged(snapshotToNotify);
            }
            return completedCount;
        }

        private bool ResolveSlot(string consentId, RemoteConsentResult result)
        {
            if (string.IsNullOrEmpty(consentId)) return false;
            PendingSlot? target = null;
            IReadOnlyList<RemoteConsentRequestSnapshot>? snapshotToNotify = null;

            lock (gate)
            {
                if (!byId.TryGetValue(consentId, out target)) return false;
                int idx = pending.IndexOf(target);
                if (idx >= 0) RemoveSlotUnlocked(idx, target);
                else
                {
                    byId.Remove(consentId);
                    if (target.Snapshot.RequestId.Length > 0) byDedupeKey.Remove(target.DedupeKey);
                }
                snapshotToNotify = BuildSnapshotUnlocked();
            }

            bool won = target.TryComplete(result);
            if (snapshotToNotify != null)
            {
                RaisePendingChanged(snapshotToNotify);
            }
            return won;
        }

        private void RemoveSlotUnlocked(int index, PendingSlot slot)
        {
            pending.RemoveAt(index);
            byId.Remove(slot.Snapshot.ConsentId);
            if (slot.Snapshot.RequestId.Length > 0)
            {
                byDedupeKey.Remove(slot.DedupeKey);
            }
        }

        private IReadOnlyList<RemoteConsentRequestSnapshot> BuildSnapshotUnlocked()
        {
            if (pending.Count == 0) return Array.Empty<RemoteConsentRequestSnapshot>();
            var copy = new RemoteConsentRequestSnapshot[pending.Count];
            for (int i = 0; i < pending.Count; i++)
            {
                copy[i] = pending[i].Snapshot;
            }
            return copy;
        }

        private void RaisePendingChanged(IReadOnlyList<RemoteConsentRequestSnapshot> snapshot)
        {
            PendingChanged?.Invoke(this, new RemoteConsentPendingChangedEventArgs(snapshot));
        }

        private void OnDeviceRevoked(object? sender, RemoteDeviceRevokedEventArgs e)
        {
            AbortForDevice(e.DeviceId, "device-revoked");
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            if (pairingService != null)
            {
                pairingService.DeviceRevoked -= OnDeviceRevoked;
            }
            AbortAllForSwitchOff("listening-is-off");
        }
    }
}
