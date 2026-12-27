#nullable enable
// CANONR-1022 (child 5/6 of CANONR-0943): pure-.NET controller for the External control window
// implementing REMOTE-CONTROL WINDOW.md sections T1-T5, pairing QR/token state, risk-tier presets,
// per-verb access matrix with confirm:device cap and elevation confirmation, instant revoke, and
// filtered local audit tail. Zero WPF, zero sockets, zero process starts, zero literal Enabled=true.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.RemoteBridge
{
    public enum ExternalControlStateKey
    {
        StateOff,
        StateReady,
        StateOffline,
    }

    public enum ExternalControlRiskPreset
    {
        NoAccess,
        ReadOnly,
        EverydayControl,
        HighRiskControl,
    }

    public interface IExternalControlBridgeRuntime
    {
        bool IsListening { get; }
        int BoundPort { get; }
        int ActiveConnectionCount { get; }
        int ActiveStreamCount { get; }
        string CertSha256Fingerprint { get; }
        string SpkiSha256Fingerprint { get; }
        int GetDeviceStreamCount(string deviceId);
        Task<RemoteBridgeStartResult> StartAsync(CancellationToken ct = default);
        Task StopAsync();
    }

    public sealed class RemoteBridgeServerRuntimeAdapter : IExternalControlBridgeRuntime
    {
        private readonly RemoteBridgeServer server;
        private readonly RemoteStreamHub? streamHub;

        public RemoteBridgeServerRuntimeAdapter(RemoteBridgeServer server, RemoteStreamHub? streamHub = null)
        {
            this.server = server ?? throw new ArgumentNullException(nameof(server));
            this.streamHub = streamHub;
        }

        public bool IsListening { get { return server.IsListening; } }
        public int BoundPort { get { return server.BoundPort; } }
        public int ActiveConnectionCount { get { return server.ActiveConnectionCount; } }
        public int ActiveStreamCount { get { return server.ActiveStreamCount; } }
        public string CertSha256Fingerprint { get { return server.CertSha256Fingerprint; } }
        public string SpkiSha256Fingerprint { get { return server.SpkiSha256Fingerprint; } }

        public int GetDeviceStreamCount(string deviceId)
        {
            return streamHub != null ? streamHub.GetDeviceSubscriberCount(deviceId) : 0;
        }

        public Task<RemoteBridgeStartResult> StartAsync(CancellationToken ct = default)
        {
            return server.StartAsync(ct);
        }

        public Task StopAsync()
        {
            return server.StopAsync();
        }
    }

    public sealed class ExternalControlPendingConsentItem
    {
        public string ConsentId { get; set; } = "";
        public string RequestId { get; set; } = "";
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public string Verb { get; set; } = "";
        public string Title { get; set; } = "";
        public string RiskClass { get; set; } = "";
        public string RiskClassLabel { get; set; } = "";
        public string RedactedArgsSummary { get; set; } = "";
        public int RemainingSeconds { get; set; }
        public string PromptTitle { get; set; } = "";
        public string PromptKind { get; set; } = "";
        public string PromptCountdown { get; set; } = "";
    }

    public sealed class ExternalControlDeviceSummary
    {
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public string KeyFingerprint { get; set; } = "";
        public string KeyFingerprintShort { get; set; } = "";
        public DateTimeOffset EnrolledAtUtc { get; set; } = DateTimeOffset.MinValue;
        public bool IsOnline { get; set; }
        public bool IsStreaming { get; set; }
        public int ActiveStreamCount { get; set; }
        public string StatusBadge { get; set; } = "";
        public string SummaryKey { get; set; } = "sum-none";
        public string SummaryLabel { get; set; } = "no access";
        public RemoteGrantLevel ReadOnlyGrant { get; set; } = RemoteGrantLevel.None;
        public RemoteGrantLevel EverydayGrant { get; set; } = RemoteGrantLevel.None;
        public RemoteGrantLevel HighRiskGrant { get; set; } = RemoteGrantLevel.None;
        public bool PersonalLinked { get; set; }
        public bool Revoked { get; set; }
        public string LinkHint { get; set; } = "";
        public bool HasTableRows { get; set; }
    }

    public sealed class ExternalControlPairingView
    {
        public string SessionId { get; set; } = "";
        public string Token { get; set; } = "";
        public string PairingUri { get; set; } = "";
        public QrCodeMatrix? QrMatrix { get; set; }
        public int Port { get; set; }
        public string Host { get; set; } = "";
        public string LanAddress { get; set; } = "";
        public string CertSha256Fingerprint { get; set; } = "";
        public string SpkiSha256Fingerprint { get; set; } = "";
        public string OptInNotice { get; set; } = "";
        public DateTimeOffset ExpiresAtUtc { get; set; } = DateTimeOffset.MinValue;
        public int RemainingSeconds { get; set; }
        public bool IsExpired { get; set; }
    }

    public sealed class ExternalControlVerbRow
    {
        public string RowId { get; set; } = "";
        public string AutomationId { get; set; } = "";
        public string CellIdPrefix { get; set; } = "";
        public string Caption { get; set; } = "";
        public string RiskClass { get; set; } = "";
        public RemoteRiskTier Tier { get; set; } = RemoteRiskTier.ReadOnly;
        public RemoteConfirmMode ConfirmMode { get; set; } = RemoteConfirmMode.Grant;
        public bool IsConfirmDevice { get; set; }
        public RemoteGrantLevel EffectiveLevel { get; set; } = RemoteGrantLevel.None;
        public bool IsMixed { get; set; }
        public string SelectedColumnId { get; set; } = "none";
        public string Badge { get; set; } = "";
        public IReadOnlyList<string> Verbs { get; set; } = Array.Empty<string>();
    }

    public sealed class ExternalControlVerbGroup
    {
        public string RiskClass { get; set; } = "";
        public string AutomationId { get; set; } = "";
        public string CellIdPrefix { get; set; } = "";
        public string AcceptedAutomationId { get; set; } = "";
        public string Caption { get; set; } = "";
        public string SelectedColumnId { get; set; } = "none";
        public bool IsMixed { get; set; }
        public string Badge { get; set; } = "";
        public IReadOnlyList<ExternalControlVerbRow> Rows { get; set; } = Array.Empty<ExternalControlVerbRow>();
    }

    public sealed class ExternalControlElevationPrompt
    {
        public string Title { get; set; } = "Always allow this kind?";
        public string Body { get; set; } = "";
        public IReadOnlyList<string> AffectedClasses { get; set; } = Array.Empty<string>();
        public string ConfirmButtonLabel { get; set; } = "Always allow";
        public string CancelButtonLabel { get; set; } = "Cancel";
        public bool DefaultIsCancel { get; set; } = true;
        public string TargetDescription { get; set; } = "";
    }

    public sealed class ExternalControlGrantChangeResult
    {
        public bool Applied { get; set; }
        public bool NeedsConfirmation { get; set; }
        public ExternalControlElevationPrompt? Confirmation { get; set; }
        public int ChangedCount { get; set; }
        public bool CanUndo { get; set; }
        public string UndoSummary { get; set; } = "";
        public string ErrorMessage { get; set; } = "";
        public string Reason { get; set; } = "";
    }

    public sealed class ExternalControlAuditRow
    {
        public DateTimeOffset TimeUtc { get; set; } = DateTimeOffset.MinValue;
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public string Verb { get; set; } = "";
        public string VerbSummary { get; set; } = "";
        public string RiskClass { get; set; } = "";
        public RemoteRiskTier Tier { get; set; } = RemoteRiskTier.LocalOnly;
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.Refused;
        public string OutcomeWord { get; set; } = "";
        public string Reason { get; set; } = "";
        public bool IsUnverified { get; set; }
        public string FormattedLine { get; set; } = "";
    }

    public sealed class ExternalControlActionResult
    {
        public bool Succeeded { get; set; }
        public string Reason { get; set; } = "";
        public string Message { get; set; } = "";

        public static ExternalControlActionResult Ok(string message = "", string reason = "ok")
        {
            return new ExternalControlActionResult { Succeeded = true, Reason = reason, Message = message };
        }

        public static ExternalControlActionResult Fail(string reason, string message)
        {
            return new ExternalControlActionResult { Succeeded = false, Reason = reason, Message = message };
        }
    }

    public sealed class ExternalControlViewModel : IDisposable
    {
        public const string WindowTitle = "External control";
        public const string ProgramName = "PQShell";
        public const string AllDevicesPickerId = "all-devices";
        public const string BasicsRowId = "row-basics";
        public const string BasicsCaption = "See that this program is on and what it can do";
        public const string AsksHereLabel = "Asks on this device every time";
        public const string DiffersLabel = "differs";
        public const string SaveFailedMessage = "This change was not saved. Try again.";
        public const string AllOutcomeFilter = "all";
        public const int DefaultAuditLimit = 20;
        public const int MinAuditLimit = 1;
        public const int MaxAuditLimit = 200;

        public const string StateOffText = "Off. Commands from other devices are not accepted.";
        public const string StateReadyText = "On. The devices you allow can send commands now.";
        public const string StateOfflineText = "On. The exchange server cannot be reached right now.";

        public const int DefaultListenPort = 47831;
        public const string AllInterfacesBindAddress = "0.0.0.0";
        public const string MyDevicesTitle = "My devices";
        public const string AddDeviceLabel = "Add device";
        public const string RemoveDeviceLabel = "Remove";
        public const string MyDevicesEmptyText = "No linked devices yet. Add a device to open its files and control it.";
        public const string UnmarkedDeviceHint = "Link again to use it without questions";
        public const string AccessModeTitle = "Access mode";
        public const string AccessModePersonalLabel = "Personal";
        public const string AccessModeStrictLabel = "Strict";
        public const string AccessModeNote = "Personal mode lets your linked devices open files and run commands without questions. Strict mode asks and checks each permission.";
        public const string LinkScreenTitle = "Link a device";
        public const string LinkQrLabel = "Scan this QR code on the new device.";
        public const string LinkOptInNote = "Linking opens the listening port on this PC. Your linked devices will be able to open the files on this one and control it.";

        public static readonly IReadOnlyList<string> ClassOrder = new string[]
        {
            "safe",
            "reads-user-data",
            "writes-user-data",
            "leaves-machine",
            "device-power",
            "runs-code",
        };

        private static readonly string[] BasicsVerbNames = new string[] { "commands", "version", "status" };

        private sealed class UndoSnapshot
        {
            public readonly List<EnrolledDeviceRecord> PriorDevices;
            public readonly int ChangedCount;

            public UndoSnapshot(List<EnrolledDeviceRecord> priorDevices, int changedCount)
            {
                PriorDevices = priorDevices;
                ChangedCount = changedCount;
            }
        }

        private sealed class OneActLinkRollbackState
        {
            public readonly bool PriorEnabled;
            public readonly Dictionary<string, (DateTimeOffset EnrolledAtUtc, bool PersonalLinked)> PriorDevices;
            public string SessionId;

            public OneActLinkRollbackState(
                bool priorEnabled,
                Dictionary<string, (DateTimeOffset EnrolledAtUtc, bool PersonalLinked)> priorDevices,
                string sessionId)
            {
                PriorEnabled = priorEnabled;
                PriorDevices = priorDevices;
                SessionId = sessionId;
            }
        }

        private readonly object gate = new object();
        private readonly RemoteBridgeConfigStore configStore;
        private readonly RemoteTlsCertificateManager? certManager;
        private readonly RemotePairingService? pairingService;
        private readonly RemoteConsentQueue? consentQueue;
        private readonly RemoteAuditLogStore? auditLog;
        private readonly RemoteDriveFallbackAdapter? driveFallback;
        private readonly IExternalControlBridgeRuntime? runtime;
        private readonly Func<DateTimeOffset> clock;
        private readonly Func<string> lanAddressProvider;

        private RemoteBridgeConfig config = RemoteBridgeConfig.CreateDefault();
        private ExternalControlStateKey stateKey = ExternalControlStateKey.StateOff;
        private string certSha256 = "";
        private string spkiSha256 = "";
        private int activeConnectionCount;
        private int activeStreamCount;
        private DriveOfflineQueueStatus? driveStatus;
        private IReadOnlyList<ExternalControlPendingConsentItem> pendingConsents = Array.Empty<ExternalControlPendingConsentItem>();
        private IReadOnlyList<ExternalControlDeviceSummary> devices = Array.Empty<ExternalControlDeviceSummary>();
        private ExternalControlPairingView? activePairing;
        private IReadOnlyList<ExternalControlAuditRow> auditEntries = Array.Empty<ExternalControlAuditRow>();
        private string selectedTargetId = AllDevicesPickerId;
        private bool userPickedTarget;
        private string auditFilterText = "";
        private string auditOutcomeFilter = AllOutcomeFilter;
        private int auditLimit = DefaultAuditLimit;
        private string lastError = "";
        private UndoSnapshot? lastUndo;
        private OneActLinkRollbackState? pendingOneActRollback;
        private bool disposed;

        public ExternalControlViewModel(
            RemoteBridgeConfigStore configStore,
            RemoteTlsCertificateManager? certManager = null,
            RemotePairingService? pairingService = null,
            RemoteConsentQueue? consentQueue = null,
            RemoteAuditLogStore? auditLog = null,
            RemoteDriveFallbackAdapter? driveFallback = null,
            IExternalControlBridgeRuntime? runtime = null,
            Func<DateTimeOffset>? clock = null)
            : this(configStore, certManager, pairingService, consentQueue, auditLog, driveFallback, runtime, clock, null)
        {
        }

        public ExternalControlViewModel(
            RemoteBridgeConfigStore configStore,
            RemoteTlsCertificateManager? certManager,
            RemotePairingService? pairingService,
            RemoteConsentQueue? consentQueue,
            RemoteAuditLogStore? auditLog,
            RemoteDriveFallbackAdapter? driveFallback,
            IExternalControlBridgeRuntime? runtime,
            Func<DateTimeOffset>? clock,
            Func<string>? lanAddressProvider)
        {
            this.configStore = configStore ?? throw new ArgumentNullException(nameof(configStore));
            this.certManager = certManager;
            this.pairingService = pairingService;
            this.consentQueue = consentQueue;
            this.auditLog = auditLog;
            this.driveFallback = driveFallback;
            this.runtime = runtime;
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.lanAddressProvider = lanAddressProvider ?? DetectLocalLanAddress;

            if (this.consentQueue != null)
            {
                this.consentQueue.PendingChanged += OnConsentPendingChanged;
            }
            if (this.pairingService != null)
            {
                this.pairingService.DeviceRevoked += OnDeviceRevoked;
            }

            RefreshCore(raiseEvent: false);
        }

        public event EventHandler? StateChanged;

        // ---- T1: This device ----
        public bool IsListeningEnabled { get { lock (gate) { return config.Enabled; } } }
        public RemoteAccessMode AccessMode { get { lock (gate) { return config.AccessMode; } } }
        public bool IsPersonalMode { get { lock (gate) { return config.AccessMode == RemoteAccessMode.Personal; } } }
        public bool ShowStrictGrantControls { get { lock (gate) { return config.AccessMode == RemoteAccessMode.Strict; } } }
        public bool HasUnmarkedDevices { get { lock (gate) { return devices.Any(d => !d.PersonalLinked); } } }
        public bool HasPendingOneActLink { get { lock (gate) { return pendingOneActRollback != null; } } }
        public ExternalControlStateKey StateKey { get { lock (gate) { return stateKey; } } }

        public string StateAutomationId
        {
            get
            {
                switch (StateKey)
                {
                    case ExternalControlStateKey.StateReady: return "state-ready";
                    case ExternalControlStateKey.StateOffline: return "state-offline";
                    default: return "state-off";
                }
            }
        }

        public string StateLine
        {
            get
            {
                switch (StateKey)
                {
                    case ExternalControlStateKey.StateReady: return StateReadyText;
                    case ExternalControlStateKey.StateOffline: return StateOfflineText;
                    default: return StateOffText;
                }
            }
        }

        public int ListenPort { get { lock (gate) { return config.ListenPort; } } }
        public string BindAddress { get { lock (gate) { return config.BindAddress; } } }
        public string PublicHost { get { lock (gate) { return config.PublicHost; } } }
        public string LanAddress { get { lock (gate) { return config.LanAddress; } } }
        public string CertSha256Fingerprint { get { lock (gate) { return certSha256; } } }
        public string SpkiSha256Fingerprint { get { lock (gate) { return spkiSha256; } } }

        public string CertFingerprintDisplay
        {
            get
            {
                string fp = CertSha256Fingerprint;
                return fp.Length == 0 ? "Not generated yet" : FormatFingerprintDisplay(fp);
            }
        }

        public int ActiveConnectionCount { get { lock (gate) { return activeConnectionCount; } } }
        public int ActiveStreamCount { get { lock (gate) { return activeStreamCount; } } }

        public string ActiveConnectionsLine
        {
            get
            {
                int conns;
                int streams;
                lock (gate)
                {
                    conns = activeConnectionCount;
                    streams = activeStreamCount;
                }
                return string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} active connection(s), {1} stream(s)",
                    conns,
                    streams);
            }
        }

        public DriveOfflineQueueStatus? DriveFallbackStatus { get { lock (gate) { return driveStatus; } } }

        public string DriveFallbackLine
        {
            get
            {
                DriveOfflineQueueStatus? status = DriveFallbackStatus;
                if (status == null) return "Offline Drive fallback status unavailable";
                return string.IsNullOrWhiteSpace(status.Summary) ? "Offline Drive inbox checked" : status.Summary;
            }
        }

        public string LastError { get { lock (gate) { return lastError; } } }

        // ---- T2: Waiting for your answer ----
        public IReadOnlyList<ExternalControlPendingConsentItem> PendingConsents { get { lock (gate) { return pendingConsents; } } }
        public bool HasPendingConsents { get { lock (gate) { return pendingConsents.Count > 0; } } }

        // ---- T3: Who can control this device ----
        public ExternalControlPairingView? ActivePairing { get { lock (gate) { return activePairing; } } }
        public IReadOnlyList<ExternalControlDeviceSummary> Devices { get { lock (gate) { return devices; } } }
        public string SelectedTargetId { get { lock (gate) { return selectedTargetId; } } }
        public bool CanUndo { get { lock (gate) { return lastUndo != null; } } }

        public string UndoSummary
        {
            get
            {
                lock (gate)
                {
                    if (lastUndo == null) return "";
                    return "Changed: " + lastUndo.ChangedCount.ToString(CultureInfo.InvariantCulture);
                }
            }
        }

        // ---- T5: Local audit log viewer ----
        public string AuditFilterText { get { lock (gate) { return auditFilterText; } } }
        public string AuditOutcomeFilter { get { lock (gate) { return auditOutcomeFilter; } } }
        public int AuditLimit { get { lock (gate) { return auditLimit; } } }
        public IReadOnlyList<ExternalControlAuditRow> AuditEntries { get { lock (gate) { return auditEntries; } } }
        public string AuditLogFilePath { get { return auditLog != null ? auditLog.FilePath : ""; } }

        public void Refresh()
        {
            RefreshCore(raiseEvent: true);
        }

        public ExternalControlActionResult SetListeningEnabled(bool enabled)
        {
            return SetListeningEnabledAsync(enabled, CancellationToken.None).GetAwaiter().GetResult();
        }

        public async Task<ExternalControlActionResult> SetListeningEnabledAsync(bool enabled, CancellationToken ct = default)
        {
            return await SetListeningEnabledCoreAsync(enabled, clearPendingOneAct: true, ct).ConfigureAwait(false);
        }

        private async Task<ExternalControlActionResult> SetListeningEnabledCoreAsync(bool enabled, bool clearPendingOneAct, CancellationToken ct)
        {
            if (clearPendingOneAct)
            {
                lock (gate) { pendingOneActRollback = null; }
            }

            RemoteConfigChangeResult change = configStore.TrySetEnabled(enabled, RemoteChangeOrigin.LocalPerson);
            if (!change.Applied)
            {
                string message = string.Equals(change.Reason, "port-not-set", StringComparison.Ordinal)
                    ? "Set a valid listening port (1024-65535) before turning listening on."
                    : "Listening switch could not be changed (" + change.Reason + ").";
                SetLastError(message);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail(change.Reason, message);
            }

            if (enabled)
            {
                if (runtime != null)
                {
                    RemoteBridgeStartResult start;
                    try
                    {
                        start = await runtime.StartAsync(ct).ConfigureAwait(false);
                    }
                    catch (Exception ex)
                    {
                        configStore.TrySetEnabled(false, RemoteChangeOrigin.LocalPerson);
                        string msg = "Could not start listener: " + ex.Message;
                        SetLastError(msg);
                        AppendLocalAudit("setup listen", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Failed, "start-failed");
                        RefreshCore(raiseEvent: true);
                        return ExternalControlActionResult.Fail("start-failed", msg);
                    }

                    if (!start.Started)
                    {
                        configStore.TrySetEnabled(false, RemoteChangeOrigin.LocalPerson);
                        string msg = "Could not start listener (" + start.Reason + ").";
                        SetLastError(msg);
                        AppendLocalAudit("setup listen", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Failed, start.Reason);
                        RefreshCore(raiseEvent: true);
                        return ExternalControlActionResult.Fail(start.Reason, msg);
                    }
                }

                SetLastError("");
                AppendLocalAudit("setup listen", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Done, "listening-on");
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Ok("Listening is on.", "listening-on");
            }

            consentQueue?.AbortAllForSwitchOff("listening-is-off");
            if (runtime != null)
            {
                try
                {
                    await runtime.StopAsync().ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    SetLastError("Listener stop warning: " + ex.Message);
                }
            }

            SetLastError("");
            AppendLocalAudit("setup listen", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Done, "listening-off");
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Listening is off.", "listening-off");
        }

        public ExternalControlActionResult SetAccessMode(RemoteAccessMode mode)
        {
            RemoteConfigChangeResult change = configStore.TrySetAccessMode(mode, RemoteChangeOrigin.LocalPerson);
            if (!change.Applied)
            {
                string message = "Access mode could not be changed (" + change.Reason + ").";
                SetLastError(message);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail(change.Reason, message);
            }

            string reason = mode == RemoteAccessMode.Personal ? "mode-personal" : "mode-strict";
            string label = mode == RemoteAccessMode.Personal ? AccessModePersonalLabel : AccessModeStrictLabel;
            AppendLocalAudit("setup mode", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Done, reason);
            SetLastError("");
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Access mode set to " + label + ".", reason);
        }

        public static string DetectLocalLanAddress()
        {
            string fallbackAnyPrivate = "";
            string fallbackGatewayIp = "";
            try
            {
                foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
                        ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel)
                    {
                        continue;
                    }

                    IPInterfaceProperties props;
                    try
                    {
                        props = ni.GetIPProperties();
                    }
                    catch
                    {
                        continue;
                    }

                    bool hasGateway = false;
                    foreach (GatewayIPAddressInformation gw in props.GatewayAddresses)
                    {
                        if (gw.Address != null && !IPAddress.Any.Equals(gw.Address) && !IPAddress.IPv6Any.Equals(gw.Address))
                        {
                            hasGateway = true;
                            break;
                        }
                    }

                    foreach (UnicastIPAddressInformation ua in props.UnicastAddresses)
                    {
                        IPAddress ip = ua.Address;
                        if (ip == null) continue;
                        byte[] bytes = ip.GetAddressBytes();
                        if (bytes.Length != 4) continue;
                        if (bytes[0] == 127 || bytes[0] == 0) continue;
                        if (bytes[0] == 169 && bytes[1] == 254) continue;

                        bool isPrivate =
                            bytes[0] == 10 ||
                            (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
                            (bytes[0] == 192 && bytes[1] == 168);

                        string text = ip.ToString();
                        if (isPrivate && hasGateway) return text;
                        if (isPrivate && fallbackAnyPrivate.Length == 0) fallbackAnyPrivate = text;
                        if (hasGateway && fallbackGatewayIp.Length == 0) fallbackGatewayIp = text;
                    }
                }
            }
            catch
            {
                return "";
            }

            if (fallbackAnyPrivate.Length > 0) return fallbackAnyPrivate;
            return fallbackGatewayIp;
        }

        public ExternalControlActionResult SetListenPort(int port)
        {
            RemoteBridgeConfig current = configStore.Load().Config;
            if (port == 0 && !current.Enabled)
            {
                current.ListenPort = 0;
                if (!TrySaveConfig(current, out string saveErr))
                {
                    return ExternalControlActionResult.Fail("save-failed", saveErr);
                }
                SetLastError("");
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Ok("Listening port cleared.", "port-cleared");
            }

            if (!RemoteBridgeConfig.IsValidPort(port))
            {
                string msg = "Port must be between 1024 and 65535.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("invalid-port", msg);
            }

            current.ListenPort = port;
            if (!TrySaveConfig(current, out string err))
            {
                return ExternalControlActionResult.Fail("save-failed", err);
            }

            SetLastError("");
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Listening port saved.", "port-saved");
        }

        public ExternalControlActionResult SetListenPortText(string? portText)
        {
            string trimmed = (portText ?? "").Trim();
            if (trimmed.Length == 0)
            {
                return SetListenPort(0);
            }
            if (!int.TryParse(trimmed, NumberStyles.None, CultureInfo.InvariantCulture, out int port))
            {
                string msg = "Port must be a number between 1024 and 65535.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("invalid-port", msg);
            }
            return SetListenPort(port);
        }

        public ExternalControlActionResult SetNetworkAddresses(string? bindAddress, string? publicHost, string? lanAddress)
        {
            string bind = (bindAddress ?? "").Trim();
            string pub = (publicHost ?? "").Trim();
            string lan = (lanAddress ?? "").Trim();

            if (!IsValidHostToken(bind, allowPercent: true))
            {
                string msg = "Bind address contains invalid characters or is empty.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("invalid-bind-address", msg);
            }
            if (pub.Length > 0 && !IsValidHostToken(pub, allowPercent: false))
            {
                string msg = "Static IP or public hostname contains invalid characters.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("invalid-public-host", msg);
            }
            if (lan.Length > 0 && !IsValidHostToken(lan, allowPercent: false))
            {
                string msg = "LAN address contains invalid characters.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("invalid-lan-address", msg);
            }

            RemoteBridgeConfig current = configStore.Load().Config;
            current.BindAddress = bind;
            current.PublicHost = pub;
            if (!string.Equals(current.LanAddress, lan, StringComparison.Ordinal)) current.DetectedLanAddress = "";
            current.LanAddress = lan;
            if (!TrySaveConfig(current, out string err))
            {
                return ExternalControlActionResult.Fail("save-failed", err);
            }

            SetLastError("");
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Network addresses saved.", "addresses-saved");
        }

        public ExternalControlActionResult RotateCertificate()
        {
            if (certManager == null)
            {
                string msg = "Certificate manager is not available.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("cert-manager-missing", msg);
            }

            try
            {
                RemoteBridgeConfig current = configStore.Load().Config;
                using (RemoteTlsCertificateInfo info = certManager.Rotate(current))
                {
                    lock (gate)
                    {
                        certSha256 = info.CertSha256Fingerprint;
                        spkiSha256 = info.SpkiSha256Fingerprint;
                        lastError = "";
                    }
                }
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Ok("TLS certificate rotated.", "cert-rotated");
            }
            catch (Exception ex)
            {
                string msg = "Certificate rotation failed: " + ex.Message;
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("cert-rotate-failed", msg);
            }
        }

        public bool AllowPendingConsent(string consentId)
        {
            bool ok = consentQueue != null && consentQueue.Allow(consentId);
            RefreshCore(raiseEvent: true);
            return ok;
        }

        public bool DeclinePendingConsent(string consentId)
        {
            bool ok = consentQueue != null && consentQueue.Decline(consentId);
            RefreshCore(raiseEvent: true);
            return ok;
        }

        public ExternalControlActionResult StartPairing(int ttlSeconds = RemotePairingService.DefaultTtlSeconds)
        {
            if (pairingService == null)
            {
                string msg = "Pairing service is not available.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("pairing-unavailable", msg);
            }

            RemoteBridgeConfig current = configStore.Load().Config;
            if (!RemoteBridgeConfig.IsValidPort(current.ListenPort))
            {
                string msg = "Set a valid listening port (1024-65535) before pairing a device.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("port-not-set", msg);
            }

            (ExternalControlActionResult syncRes, string fp, string spki) =
                EnsureCertificateAndSyncRuntimeAsync(current, bindOrPortChanged: false, turnOnIfOff: false, CancellationToken.None)
                    .GetAwaiter().GetResult();
            if (!syncRes.Succeeded)
            {
                return syncRes;
            }
            if (fp.Length == 0)
            {
                string msg = "TLS certificate fingerprint is required before pairing.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("cert-fingerprint-missing", msg);
            }

            try
            {
                pairingService.StartPairingSession(current.PublicHost, current.LanAddress, current.ListenPort, fp, spki, ttlSeconds);
                SetLastError("");
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Ok("Pairing session started.", "pairing-started");
            }
            catch (Exception ex)
            {
                string msg = "Could not start pairing: " + ex.Message;
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("pairing-failed", msg);
            }
        }

        public ExternalControlActionResult StartOneActLink(int ttlSeconds = RemotePairingService.DefaultTtlSeconds)
        {
            return StartOneActLinkAsync(ttlSeconds, CancellationToken.None).GetAwaiter().GetResult();
        }

        public async Task<ExternalControlActionResult> StartOneActLinkAsync(
            int ttlSeconds = RemotePairingService.DefaultTtlSeconds,
            CancellationToken ct = default)
        {
            if (pairingService == null)
            {
                string msg = "Pairing service is not available.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("pairing-unavailable", msg);
            }

            RemoteBridgeConfig current = configStore.Load().Config;
            OneActLinkRollbackState priorState;
            lock (gate)
            {
                if (pendingOneActRollback != null)
                {
                    priorState = pendingOneActRollback;
                }
                else
                {
                    priorState = new OneActLinkRollbackState(current.Enabled, SnapshotActiveDevices(current), "");
                }
            }

            bool networkChanged = false;
            bool bindOrPortChanged = false;
            if (!RemoteBridgeConfig.IsValidPort(current.ListenPort))
            {
                current.ListenPort = DefaultListenPort;
                networkChanged = true;
                bindOrPortChanged = true;
            }
            if (IsLoopbackBindAddress(current.BindAddress))
            {
                current.BindAddress = AllInterfacesBindAddress;
                networkChanged = true;
                bindOrPortChanged = true;
            }
            // An empty or program-filled address follows this PC; a typed one (no matching record) is never overwritten.
            // An address equal to the detected one is recorded as program-filled, which covers earlier builds.
            bool programFilled = string.IsNullOrWhiteSpace(current.LanAddress) ||
                string.Equals(current.LanAddress, current.DetectedLanAddress, StringComparison.Ordinal);
            string detected = ResolveLanAddress();
            if (detected.Length > 0 && IsValidHostToken(detected, allowPercent: false) && !IsLoopbackBindAddress(detected) &&
                (programFilled || string.Equals(current.LanAddress, detected, StringComparison.Ordinal)) &&
                (!string.Equals(current.LanAddress, detected, StringComparison.Ordinal) ||
                 !string.Equals(current.DetectedLanAddress, detected, StringComparison.Ordinal)))
            {
                current.LanAddress = detected;
                current.DetectedLanAddress = detected;
                networkChanged = true;
            }

            if (networkChanged && !TrySaveConfig(current, out string saveErr))
            {
                return ExternalControlActionResult.Fail("save-failed", saveErr);
            }

            (ExternalControlActionResult syncRes, string fp, string spki) =
                await EnsureCertificateAndSyncRuntimeAsync(current, bindOrPortChanged, turnOnIfOff: true, ct).ConfigureAwait(false);
            if (!syncRes.Succeeded)
            {
                return syncRes;
            }
            if (fp.Length == 0)
            {
                string msg = "TLS certificate fingerprint is required before pairing.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("cert-fingerprint-missing", msg);
            }

            try
            {
                RemotePairingSession session = pairingService.StartPairingSession(
                    current.PublicHost,
                    current.LanAddress,
                    current.ListenPort,
                    fp,
                    spki,
                    ttlSeconds);

                priorState.SessionId = session.SessionId;
                lock (gate)
                {
                    pendingOneActRollback = priorState;
                }

                SetLastError("");
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Ok("Link screen ready.", "pairing-started");
            }
            catch (Exception ex)
            {
                if (!priorState.PriorEnabled)
                {
                    await SetListeningEnabledCoreAsync(false, clearPendingOneAct: true, ct).ConfigureAwait(false);
                }
                string msg = "Could not start pairing: " + ex.Message;
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("pairing-failed", msg);
            }
        }

        public void CancelPairing()
        {
            CancelPairingAsync().GetAwaiter().GetResult();
        }

        public async Task CancelPairingAsync()
        {
            pairingService?.CancelActiveSession();
            OneActLinkRollbackState? rollback;
            lock (gate)
            {
                rollback = pendingOneActRollback;
                pendingOneActRollback = null;
            }

            if (rollback != null)
            {
                RemoteBridgeConfig loaded = configStore.Load().Config;
                if (!HasPhoneLinkedSince(loaded, rollback.PriorDevices) && !rollback.PriorEnabled)
                {
                    await SetListeningEnabledCoreAsync(false, clearPendingOneAct: true, CancellationToken.None).ConfigureAwait(false);
                    return;
                }
            }

            RefreshCore(raiseEvent: true);
        }

        public ExternalControlActionResult RemoveDevice(string deviceId)
        {
            ExternalControlActionResult res = RevokeDevice(deviceId);
            if (!res.Succeeded) return res;
            string msg = res.Message.StartsWith("Revoked ", StringComparison.Ordinal)
                ? "Removed " + res.Message.Substring("Revoked ".Length)
                : res.Message;
            return ExternalControlActionResult.Ok(msg, res.Reason);
        }

        public void SelectTarget(string targetId)
        {
            string requested = string.IsNullOrWhiteSpace(targetId) ? AllDevicesPickerId : targetId.Trim();
            lock (gate)
            {
                if (string.Equals(requested, AllDevicesPickerId, StringComparison.Ordinal))
                {
                    selectedTargetId = AllDevicesPickerId;
                    userPickedTarget = true;
                }
                else if (devices.Any(d => string.Equals(d.DeviceId, requested, StringComparison.Ordinal)))
                {
                    selectedTargetId = requested;
                    userPickedTarget = true;
                }
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        public ExternalControlActionResult RevokeDevice(string deviceId)
        {
            if (string.IsNullOrWhiteSpace(deviceId))
            {
                return ExternalControlActionResult.Fail("device-id-missing", "Select a device to revoke.");
            }
            string cleanId = deviceId.Trim();
            string deviceName = cleanId;
            bool revokedOk = false;

            EnrolledDeviceRecord? existing = configStore.Load().Config.FindDevice(cleanId);
            if (existing != null && !string.IsNullOrWhiteSpace(existing.DeviceName))
            {
                deviceName = existing.DeviceName;
            }

            if (pairingService != null)
            {
                revokedOk = pairingService.RevokeDevice(cleanId);
            }
            else if (existing != null)
            {
                EnrolledDeviceRecord updated = existing.Clone();
                updated.Revoked = true;
                updated.RevokedAtUtc = clock();
                updated.PersonalLinked = false;
                updated.ReadOnlyGrant = RemoteGrantLevel.None;
                updated.EverydayGrant = RemoteGrantLevel.None;
                updated.HighRiskGrant = RemoteGrantLevel.None;
                updated.VerbGrants.Clear();
                revokedOk = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, updated).Applied;
            }

            if (!revokedOk)
            {
                string msg = "Device was not found or could not be revoked.";
                SetLastError(msg);
                RefreshCore(raiseEvent: true);
                return ExternalControlActionResult.Fail("revoke-failed", msg);
            }

            consentQueue?.AbortForDevice(cleanId, "device-revoked");
            AppendLocalAudit("setup revoke", "writes-user-data", RemoteRiskTier.Everyday, RemoteOutcome.Done, "device-revoked", cleanId, deviceName);
            SetLastError("");
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Revoked " + deviceName + ".", "device-revoked");
        }

        public IReadOnlyList<ExternalControlVerbGroup> GetVerbGroups()
        {
            RemoteBridgeConfig snapshot;
            string targetId;
            lock (gate)
            {
                snapshot = config.Clone();
                targetId = selectedTargetId;
            }

            List<EnrolledDeviceRecord> targets = ResolveTargetDevices(snapshot, targetId);
            return BuildVerbGroupsForTargets(targets);
        }

        public IReadOnlyList<ExternalControlVerbGroup> GetVerbGroupsForDevice(string deviceId)
        {
            if (string.IsNullOrWhiteSpace(deviceId)) return Array.Empty<ExternalControlVerbGroup>();
            RemoteBridgeConfig snapshot;
            lock (gate)
            {
                snapshot = config.Clone();
            }

            List<EnrolledDeviceRecord> targets = ResolveTargetDevices(snapshot, deviceId.Trim());
            if (targets.Count == 0) return Array.Empty<ExternalControlVerbGroup>();
            return BuildVerbGroupsForTargets(targets);
        }

        private static IReadOnlyList<ExternalControlVerbGroup> BuildVerbGroupsForTargets(List<EnrolledDeviceRecord> targets)
        {
            var groups = new List<ExternalControlVerbGroup>();

            foreach (string riskClass in ClassOrder)
            {
                List<RemoteVerbSpec> classVerbs = GetRemoteVerbsForClass(riskClass);
                if (classVerbs.Count == 0) continue;

                var rows = new List<ExternalControlVerbRow>();
                if (string.Equals(riskClass, "safe", StringComparison.Ordinal))
                {
                    rows.Add(BuildRowSnapshot(BasicsRowId, BasicsCaption, riskClass, classVerbs, targets));
                }
                else
                {
                    foreach (RemoteVerbSpec spec in classVerbs)
                    {
                        rows.Add(BuildRowSnapshot(spec.Name, spec.Title, riskClass, new List<RemoteVerbSpec> { spec }, targets));
                    }
                }

                bool allConfirmDevice = rows.All(r => r.IsConfirmDevice);
                bool groupMixed = false;
                RemoteGrantLevel? firstLevel = null;
                foreach (ExternalControlVerbRow row in rows)
                {
                    if (row.IsMixed) { groupMixed = true; break; }
                    if (!firstLevel.HasValue) firstLevel = row.EffectiveLevel;
                    else if (firstLevel.Value != row.EffectiveLevel) { groupMixed = true; break; }
                }

                groups.Add(new ExternalControlVerbGroup
                {
                    RiskClass = riskClass,
                    AutomationId = "class-" + riskClass,
                    CellIdPrefix = "cell.class-" + riskClass,
                    AcceptedAutomationId = "accepted-class." + riskClass,
                    Caption = GetClassCaption(riskClass),
                    SelectedColumnId = groupMixed ? "" : LevelToColumnId(firstLevel ?? RemoteGrantLevel.None),
                    IsMixed = groupMixed,
                    Badge = groupMixed ? DiffersLabel : (allConfirmDevice ? AsksHereLabel : ""),
                    Rows = rows,
                });
            }

            return groups;
        }

        public IReadOnlyList<ExternalControlVerbGroup> GetAcceptedCommandGroups()
        {
            var groups = new List<ExternalControlVerbGroup>();
            foreach (string riskClass in ClassOrder)
            {
                List<RemoteVerbSpec> classVerbs = GetRemoteVerbsForClass(riskClass);
                if (classVerbs.Count == 0) continue;

                var rows = new List<ExternalControlVerbRow>();
                foreach (RemoteVerbSpec spec in classVerbs)
                {
                    bool isConfirmDevice = spec.Confirm == RemoteConfirmMode.Device;
                    string idToken = spec.Name.Replace(' ', '-');
                    rows.Add(new ExternalControlVerbRow
                    {
                        RowId = spec.Name,
                        AutomationId = "accepted." + idToken,
                        CellIdPrefix = "",
                        Caption = spec.Title,
                        RiskClass = spec.RiskClass,
                        Tier = spec.Tier,
                        ConfirmMode = spec.Confirm,
                        IsConfirmDevice = isConfirmDevice,
                        Badge = isConfirmDevice ? AsksHereLabel : "",
                        Verbs = new string[] { spec.Name },
                    });
                }

                groups.Add(new ExternalControlVerbGroup
                {
                    RiskClass = riskClass,
                    AutomationId = "accepted-class." + riskClass,
                    CellIdPrefix = "",
                    AcceptedAutomationId = "accepted-class." + riskClass,
                    Caption = GetClassCaption(riskClass),
                    Rows = rows,
                });
            }
            return groups;
        }

        public ExternalControlGrantChangeResult ApplyRiskPreset(ExternalControlRiskPreset preset, bool elevationConfirmed = false)
        {
            return ApplyDeviceMutation(
                targets =>
                {
                    foreach (EnrolledDeviceRecord dev in targets)
                    {
                        dev.VerbGrants.Clear();
                        switch (preset)
                        {
                            case ExternalControlRiskPreset.NoAccess:
                                dev.ReadOnlyGrant = RemoteGrantLevel.None;
                                dev.EverydayGrant = RemoteGrantLevel.None;
                                dev.HighRiskGrant = RemoteGrantLevel.None;
                                foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
                                {
                                    if (spec.IsRemote && string.Equals(spec.RiskClass, "safe", StringComparison.Ordinal))
                                    {
                                        dev.VerbGrants[spec.Name] = RemoteGrantLevel.None;
                                    }
                                }
                                break;
                            case ExternalControlRiskPreset.ReadOnly:
                                dev.ReadOnlyGrant = RemoteGrantLevel.Always;
                                dev.EverydayGrant = RemoteGrantLevel.None;
                                dev.HighRiskGrant = RemoteGrantLevel.None;
                                break;
                            case ExternalControlRiskPreset.EverydayControl:
                                dev.ReadOnlyGrant = RemoteGrantLevel.Always;
                                dev.EverydayGrant = RemoteGrantLevel.Always;
                                dev.HighRiskGrant = RemoteGrantLevel.None;
                                break;
                            case ExternalControlRiskPreset.HighRiskControl:
                                dev.ReadOnlyGrant = RemoteGrantLevel.Always;
                                dev.EverydayGrant = RemoteGrantLevel.Always;
                                dev.HighRiskGrant = RemoteGrantLevel.Always;
                                break;
                        }
                    }
                },
                elevationConfirmed,
                cappedAtAsk: false);
        }

        public ExternalControlGrantChangeResult ApplyBulkAsk()
        {
            return ApplyDeviceMutation(
                targets =>
                {
                    foreach (EnrolledDeviceRecord dev in targets)
                    {
                        dev.VerbGrants.Clear();
                        dev.ReadOnlyGrant = RemoteGrantLevel.Ask;
                        dev.EverydayGrant = RemoteGrantLevel.Ask;
                        dev.HighRiskGrant = RemoteGrantLevel.Ask;
                        foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
                        {
                            if (spec.IsRemote && string.Equals(spec.RiskClass, "safe", StringComparison.Ordinal))
                            {
                                dev.VerbGrants[spec.Name] = RemoteGrantLevel.Ask;
                            }
                        }
                    }
                },
                elevationConfirmed: true,
                cappedAtAsk: false);
        }

        public ExternalControlGrantChangeResult SetVerbGrant(string rowIdOrVerb, RemoteGrantLevel level, bool elevationConfirmed = false)
        {
            return SetVerbGrantCore(null, rowIdOrVerb, level, elevationConfirmed);
        }

        public ExternalControlGrantChangeResult SetVerbGrantForDevice(
            string deviceId,
            string rowIdOrVerb,
            RemoteGrantLevel level,
            bool elevationConfirmed = false)
        {
            return SetVerbGrantCore(deviceId, rowIdOrVerb, level, elevationConfirmed);
        }

        private ExternalControlGrantChangeResult SetVerbGrantCore(
            string? overrideTargetId,
            string rowIdOrVerb,
            RemoteGrantLevel level,
            bool elevationConfirmed)
        {
            List<RemoteVerbSpec> specs = ResolveRowVerbs(rowIdOrVerb);
            if (specs.Count == 0)
            {
                return new ExternalControlGrantChangeResult
                {
                    Applied = false,
                    Reason = "unknown-verb",
                    ErrorMessage = "Unknown command row: " + rowIdOrVerb,
                };
            }

            bool capped = false;
            return ApplyDeviceMutation(
                targets =>
                {
                    foreach (EnrolledDeviceRecord dev in targets)
                    {
                        foreach (RemoteVerbSpec spec in specs)
                        {
                            RemoteGrantLevel effective = level;
                            if (spec.Confirm == RemoteConfirmMode.Device && effective > RemoteGrantLevel.Ask)
                            {
                                effective = RemoteGrantLevel.Ask;
                                capped = true;
                            }
                            dev.VerbGrants[spec.Name] = effective;
                        }
                    }
                },
                elevationConfirmed,
                cappedAtAsk: false,
                postCapFlag: () => capped,
                overrideTargetId: overrideTargetId);
        }

        public ExternalControlGrantChangeResult SetClassGrant(string riskClass, RemoteGrantLevel level, bool elevationConfirmed = false)
        {
            return SetClassGrantCore(null, riskClass, level, elevationConfirmed);
        }

        public ExternalControlGrantChangeResult SetClassGrantForDevice(
            string deviceId,
            string riskClass,
            RemoteGrantLevel level,
            bool elevationConfirmed = false)
        {
            return SetClassGrantCore(deviceId, riskClass, level, elevationConfirmed);
        }

        private ExternalControlGrantChangeResult SetClassGrantCore(
            string? overrideTargetId,
            string riskClass,
            RemoteGrantLevel level,
            bool elevationConfirmed)
        {
            List<RemoteVerbSpec> specs = GetRemoteVerbsForClass(riskClass);
            if (specs.Count == 0)
            {
                return new ExternalControlGrantChangeResult
                {
                    Applied = false,
                    Reason = "unknown-class",
                    ErrorMessage = "Unknown command class: " + riskClass,
                };
            }

            bool capped = false;
            return ApplyDeviceMutation(
                targets =>
                {
                    foreach (EnrolledDeviceRecord dev in targets)
                    {
                        foreach (RemoteVerbSpec spec in specs)
                        {
                            RemoteGrantLevel effective = level;
                            if (spec.Confirm == RemoteConfirmMode.Device && effective > RemoteGrantLevel.Ask)
                            {
                                effective = RemoteGrantLevel.Ask;
                                capped = true;
                            }
                            dev.VerbGrants[spec.Name] = effective;
                        }
                    }
                },
                elevationConfirmed,
                cappedAtAsk: false,
                postCapFlag: () => capped,
                overrideTargetId: overrideTargetId);
        }

        public ExternalControlActionResult UndoLastGrantChange()
        {
            UndoSnapshot? undo;
            lock (gate)
            {
                undo = lastUndo;
            }
            if (undo == null)
            {
                return ExternalControlActionResult.Fail("nothing-to-undo", "No grant change to undo.");
            }

            RemoteBridgeConfig current = configStore.Load().Config;
            foreach (EnrolledDeviceRecord prior in undo.PriorDevices)
            {
                RemoteConfigChangeResult saved = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, prior.Clone());
                if (!saved.Applied)
                {
                    SetLastError(SaveFailedMessage);
                    RefreshCore(raiseEvent: true);
                    return ExternalControlActionResult.Fail("save-failed", SaveFailedMessage);
                }
            }

            lock (gate)
            {
                lastUndo = null;
                lastError = "";
            }
            _ = current;
            RefreshCore(raiseEvent: true);
            return ExternalControlActionResult.Ok("Previous access levels restored.", "undone");
        }

        public void SetAuditFilter(string? searchText, string? outcomeFilter = null, int? limit = null)
        {
            lock (gate)
            {
                auditFilterText = (searchText ?? "").Trim();
                if (outcomeFilter != null)
                {
                    string norm = outcomeFilter.Trim().ToLowerInvariant();
                    auditOutcomeFilter = norm.Length == 0 ? AllOutcomeFilter : norm;
                }
                if (limit.HasValue)
                {
                    auditLimit = Math.Clamp(limit.Value, MinAuditLimit, MaxAuditLimit);
                }
            }
            RefreshCore(raiseEvent: true);
        }

        public string GetFullAuditText(int maxEntries = MaxAuditLimit)
        {
            if (auditLog == null) return "No requests yet.";
            IReadOnlyList<RemoteAuditEntry> raw = auditLog.ReadRecent(Math.Clamp(maxEntries, 1, 1000));
            if (raw.Count == 0) return "No requests yet.";
            var sb = new StringBuilder();
            for (int i = raw.Count - 1; i >= 0; i--)
            {
                ExternalControlAuditRow row = FormatAuditRow(raw[i]);
                sb.AppendLine(row.FormattedLine);
            }
            return sb.ToString().TrimEnd();
        }

        public static string GetClassCaption(string riskClass)
        {
            switch (riskClass)
            {
                case "safe": return "Safe commands";
                case "reads-user-data": return "Commands that read your data";
                case "writes-user-data": return "Commands that change your data";
                case "leaves-machine": return "Commands that send your data off this device";
                case "device-power": return "Commands that control this device's power and screen";
                case "runs-code": return "Commands that run your terminal text on this device";
                default: return riskClass;
            }
        }

        public static string FormatOutcomeWord(RemoteOutcome outcome)
        {
            switch (outcome)
            {
                case RemoteOutcome.Done: return "done";
                case RemoteOutcome.BadArgument: return "wrong arguments";
                case RemoteOutcome.Busy: return "busy";
                case RemoteOutcome.NotPermitted: return "not allowed";
                case RemoteOutcome.UnknownVerb: return "no such command";
                case RemoteOutcome.Expired: return "too late";
                case RemoteOutcome.Refused: return "refused";
                case RemoteOutcome.Declined: return "declined";
                case RemoteOutcome.SealedFailed: return "could not be opened";
                case RemoteOutcome.Failed: return "failed";
                default: return "failed";
            }
        }

        public static string LevelToColumnId(RemoteGrantLevel level)
        {
            switch (level)
            {
                case RemoteGrantLevel.Ask: return "ask";
                case RemoteGrantLevel.Always: return "always";
                default: return "none";
            }
        }

        public static bool TryColumnIdToLevel(string? columnId, out RemoteGrantLevel level)
        {
            string norm = (columnId ?? "").Trim().ToLowerInvariant();
            switch (norm)
            {
                case "none":
                case "no-access":
                    level = RemoteGrantLevel.None;
                    return true;
                case "ask":
                    level = RemoteGrantLevel.Ask;
                    return true;
                case "always":
                    level = RemoteGrantLevel.Always;
                    return true;
                default:
                    level = RemoteGrantLevel.None;
                    return false;
            }
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            if (consentQueue != null)
            {
                consentQueue.PendingChanged -= OnConsentPendingChanged;
            }
            if (pairingService != null)
            {
                pairingService.DeviceRevoked -= OnDeviceRevoked;
            }
        }

        private ExternalControlGrantChangeResult ApplyDeviceMutation(
            Action<List<EnrolledDeviceRecord>> mutate,
            bool elevationConfirmed,
            bool cappedAtAsk,
            Func<bool>? postCapFlag = null,
            string? overrideTargetId = null)
        {
            RemoteBridgeConfig current = configStore.Load().Config;
            string targetId;
            if (!string.IsNullOrWhiteSpace(overrideTargetId))
            {
                targetId = overrideTargetId!.Trim();
            }
            else
            {
                lock (gate)
                {
                    targetId = selectedTargetId;
                }
            }

            List<EnrolledDeviceRecord> originals = ResolveTargetDevices(current, targetId);
            if (originals.Count == 0)
            {
                return new ExternalControlGrantChangeResult
                {
                    Applied = false,
                    Reason = "no-target-device",
                    ErrorMessage = "No paired device is selected.",
                };
            }

            List<EnrolledDeviceRecord> beforeClones = originals.Select(d => d.Clone()).ToList();
            List<EnrolledDeviceRecord> afterClones = originals.Select(d => d.Clone()).ToList();
            mutate(afterClones);

            var elevatedClasses = new List<string>();
            int changedLevels = 0;
            for (int i = 0; i < beforeClones.Count; i++)
            {
                EnrolledDeviceRecord before = beforeClones[i];
                EnrolledDeviceRecord after = afterClones[i];
                foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
                {
                    if (!spec.IsRemote) continue;
                    RemoteGrantLevel oldLvl = RemotePermissionEvaluator.EffectiveGrant(before, spec);
                    RemoteGrantLevel newLvl = RemotePermissionEvaluator.EffectiveGrant(after, spec);
                    if (oldLvl != newLvl) changedLevels++;
                    if (spec.Tier != RemoteRiskTier.ReadOnly &&
                        spec.Confirm != RemoteConfirmMode.Device &&
                        oldLvl < RemoteGrantLevel.Always &&
                        newLvl == RemoteGrantLevel.Always &&
                        !elevatedClasses.Contains(spec.RiskClass))
                    {
                        elevatedClasses.Add(spec.RiskClass);
                    }
                }
            }

            bool wasCapped = cappedAtAsk || (postCapFlag != null && postCapFlag());
            if (elevatedClasses.Count > 0 && !elevationConfirmed)
            {
                var orderedClasses = ClassOrder.Where(c => elevatedClasses.Contains(c)).ToList();
                string who = originals.Count == 1
                    ? (string.IsNullOrWhiteSpace(originals[0].DeviceName) ? originals[0].DeviceId : originals[0].DeviceName)
                    : string.Format(CultureInfo.InvariantCulture, "All devices ({0})", originals.Count);
                string classNames = string.Join("; ", orderedClasses.Select(GetClassCaption));
                string body = (orderedClasses.Count == 1 && originals.Count == 1)
                    ? who + " will run commands of this kind on this device without asking you. (" + classNames + ")"
                    : who + ": these commands will run on this device without asking you: " + classNames + ".";

                return new ExternalControlGrantChangeResult
                {
                    Applied = false,
                    NeedsConfirmation = true,
                    Reason = "elevation-confirmation-required",
                    Confirmation = new ExternalControlElevationPrompt
                    {
                        Title = "Always allow this kind?",
                        Body = body,
                        AffectedClasses = orderedClasses,
                        ConfirmButtonLabel = "Always allow",
                        CancelButtonLabel = "Cancel",
                        DefaultIsCancel = true,
                        TargetDescription = who,
                    },
                };
            }

            if (changedLevels == 0)
            {
                return new ExternalControlGrantChangeResult
                {
                    Applied = true,
                    ChangedCount = 0,
                    Reason = wasCapped ? "confirm-device-capped-at-ask" : "no-change",
                    CanUndo = CanUndo,
                    UndoSummary = UndoSummary,
                };
            }

            var written = new List<EnrolledDeviceRecord>();
            for (int i = 0; i < afterClones.Count; i++)
            {
                RemoteConfigChangeResult saved = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, afterClones[i]);
                if (!saved.Applied)
                {
                    foreach (EnrolledDeviceRecord rollback in written)
                    {
                        configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, rollback);
                    }
                    SetLastError(SaveFailedMessage);
                    RefreshCore(raiseEvent: true);
                    return new ExternalControlGrantChangeResult
                    {
                        Applied = false,
                        Reason = "save-failed",
                        ErrorMessage = SaveFailedMessage,
                    };
                }
                written.Add(beforeClones[i]);
            }

            lock (gate)
            {
                lastUndo = new UndoSnapshot(beforeClones, changedLevels);
                lastError = "";
            }

            RefreshCore(raiseEvent: true);
            return new ExternalControlGrantChangeResult
            {
                Applied = true,
                ChangedCount = changedLevels,
                CanUndo = true,
                UndoSummary = "Changed: " + changedLevels.ToString(CultureInfo.InvariantCulture),
                Reason = wasCapped ? "confirm-device-capped-at-ask" : "updated",
            };
        }

        private void RefreshCore(bool raiseEvent)
        {
            DateTimeOffset now = clock();
            RemoteBridgeConfig loaded = configStore.Load().Config;

            string loadedCertFp = runtime != null ? runtime.CertSha256Fingerprint : "";
            string loadedSpkiFp = runtime != null ? runtime.SpkiSha256Fingerprint : "";
            if (loadedCertFp.Length == 0 && certManager != null)
            {
                try
                {
                    using (RemoteTlsCertificateInfo? info = certManager.TryLoadCertificate())
                    {
                        if (info != null)
                        {
                            loadedCertFp = info.CertSha256Fingerprint;
                            loadedSpkiFp = info.SpkiSha256Fingerprint;
                        }
                    }
                }
                catch
                {
                    // Ignore certificate read error during refresh; action methods report it explicitly.
                }
            }

            int conns = runtime != null ? runtime.ActiveConnectionCount : 0;
            int streams = runtime != null ? runtime.ActiveStreamCount : 0;
            ExternalControlStateKey nextState;
            if (!loaded.Enabled)
            {
                nextState = ExternalControlStateKey.StateOff;
            }
            else if (runtime == null || runtime.IsListening)
            {
                nextState = ExternalControlStateKey.StateReady;
            }
            else
            {
                nextState = ExternalControlStateKey.StateOffline;
            }

            DriveOfflineQueueStatus? nextDrive = null;
            if (driveFallback != null)
            {
                try
                {
                    nextDrive = driveFallback.GetStatus();
                }
                catch
                {
                    nextDrive = null;
                }
            }

            var nextPending = new List<ExternalControlPendingConsentItem>();
            if (consentQueue != null)
            {
                foreach (RemoteConsentRequestSnapshot item in consentQueue.GetPendingSnapshot())
                {
                    int remaining = item.GetRemainingSeconds(now);
                    string classLabel = GetClassCaption(item.RiskClass);
                    nextPending.Add(new ExternalControlPendingConsentItem
                    {
                        ConsentId = item.ConsentId,
                        RequestId = item.RequestId,
                        DeviceId = item.DeviceId,
                        DeviceName = item.DeviceName,
                        Verb = item.Verb,
                        Title = item.Title,
                        RiskClass = item.RiskClass,
                        RiskClassLabel = classLabel,
                        RedactedArgsSummary = FormatArgsSummary(item.RedactedArgs),
                        RemainingSeconds = remaining,
                        PromptTitle = item.DeviceName + " asks " + ProgramName,
                        PromptKind = "Kind: " + classLabel,
                        PromptCountdown = string.Format(
                            CultureInfo.InvariantCulture,
                            "Answer within {0} s. Without an answer the command is not run.",
                            remaining),
                    });
                }
            }

            ExternalControlPairingView? nextPairing = null;
            if (pairingService != null)
            {
                RemotePairingSession? session = pairingService.GetActiveSession();
                if (session != null)
                {
                    int remaining = (int)Math.Ceiling((session.ExpiresAtUtc - now).TotalSeconds);
                    if (remaining > 0)
                    {
                        nextPairing = new ExternalControlPairingView
                        {
                            SessionId = session.SessionId,
                            Token = session.Token,
                            PairingUri = session.PairingUri,
                            QrMatrix = session.QrMatrix,
                            Port = session.Port,
                            Host = session.Host,
                            LanAddress = session.LanAddress,
                            CertSha256Fingerprint = session.CertSha256Fingerprint,
                            SpkiSha256Fingerprint = session.SpkiSha256Fingerprint,
                            OptInNotice = LinkOptInNote,
                            ExpiresAtUtc = session.ExpiresAtUtc,
                            RemainingSeconds = remaining,
                            IsExpired = false,
                        };
                    }
                }
            }

            var nextDevices = new List<ExternalControlDeviceSummary>();
            string firstAllowedId = "";
            foreach (EnrolledDeviceRecord dev in loaded.Devices)
            {
                if (dev.Revoked) continue;
                int devStreams = runtime != null ? runtime.GetDeviceStreamCount(dev.DeviceId) : 0;
                bool isOnline = devStreams > 0;
                (string sumKey, string sumLabel) = ComputeDeviceSummary(loaded, dev);
                if (firstAllowedId.Length == 0 && !string.Equals(sumKey, "sum-none", StringComparison.Ordinal))
                {
                    firstAllowedId = dev.DeviceId;
                }
                nextDevices.Add(new ExternalControlDeviceSummary
                {
                    DeviceId = dev.DeviceId,
                    DeviceName = string.IsNullOrWhiteSpace(dev.DeviceName) ? dev.DeviceId : dev.DeviceName,
                    KeyFingerprint = dev.KeyFingerprint,
                    KeyFingerprintShort = FormatFingerprintShort(dev.KeyFingerprint),
                    EnrolledAtUtc = dev.EnrolledAtUtc,
                    IsOnline = isOnline,
                    IsStreaming = isOnline,
                    ActiveStreamCount = devStreams,
                    StatusBadge = isOnline ? "Online (streaming)" : "Offline",
                    SummaryKey = sumKey,
                    SummaryLabel = sumLabel,
                    ReadOnlyGrant = dev.ReadOnlyGrant,
                    EverydayGrant = dev.EverydayGrant,
                    HighRiskGrant = dev.HighRiskGrant,
                    PersonalLinked = dev.PersonalLinked,
                    Revoked = dev.Revoked,
                    LinkHint = dev.PersonalLinked ? "" : UnmarkedDeviceHint,
                    HasTableRows = loaded.AccessMode == RemoteAccessMode.Strict || !dev.PersonalLinked,
                });
            }

            string filterText;
            string outcomeFilter;
            int limit;
            lock (gate)
            {
                filterText = auditFilterText;
                outcomeFilter = auditOutcomeFilter;
                limit = auditLimit;
            }

            var nextAudit = new List<ExternalControlAuditRow>();
            if (auditLog != null)
            {
                IReadOnlyList<RemoteAuditEntry> raw = auditLog.ReadRecent(Math.Max(limit, MaxAuditLimit));
                for (int i = raw.Count - 1; i >= 0; i--)
                {
                    ExternalControlAuditRow row = FormatAuditRow(raw[i]);
                    if (!MatchesAuditFilter(row, filterText, outcomeFilter)) continue;
                    nextAudit.Add(row);
                    if (nextAudit.Count >= limit) break;
                }
            }

            lock (gate)
            {
                config = loaded;
                stateKey = nextState;
                if (loadedCertFp.Length > 0) certSha256 = loadedCertFp;
                if (loadedSpkiFp.Length > 0) spkiSha256 = loadedSpkiFp;
                activeConnectionCount = conns;
                activeStreamCount = streams;
                driveStatus = nextDrive;
                pendingConsents = nextPending;
                activePairing = nextPairing;
                devices = nextDevices;
                auditEntries = nextAudit;

                bool selectedStillExists = string.Equals(selectedTargetId, AllDevicesPickerId, StringComparison.Ordinal) ||
                    nextDevices.Any(d => string.Equals(d.DeviceId, selectedTargetId, StringComparison.Ordinal));
                if (!selectedStillExists)
                {
                    selectedTargetId = AllDevicesPickerId;
                    userPickedTarget = false;
                }
                if (!userPickedTarget)
                {
                    selectedTargetId = firstAllowedId.Length > 0 ? firstAllowedId : AllDevicesPickerId;
                }
                if (pendingOneActRollback != null && HasPhoneLinkedSince(loaded, pendingOneActRollback.PriorDevices))
                {
                    pendingOneActRollback = null;
                }
            }

            if (raiseEvent)
            {
                StateChanged?.Invoke(this, EventArgs.Empty);
            }
        }

        private void OnConsentPendingChanged(object? sender, RemoteConsentPendingChangedEventArgs e)
        {
            RefreshCore(raiseEvent: true);
        }

        private void OnDeviceRevoked(object? sender, RemoteDeviceRevokedEventArgs e)
        {
            RefreshCore(raiseEvent: true);
        }

        private bool TrySaveConfig(RemoteBridgeConfig updated, out string error)
        {
            try
            {
                configStore.Save(updated);
                error = "";
                return true;
            }
            catch (Exception ex)
            {
                error = SaveFailedMessage + " (" + ex.Message + ")";
                SetLastError(error);
                RefreshCore(raiseEvent: true);
                return false;
            }
        }

        private void SetLastError(string message)
        {
            lock (gate)
            {
                lastError = message ?? "";
            }
        }

        private void AppendLocalAudit(
            string verb,
            string riskClass,
            RemoteRiskTier tier,
            RemoteOutcome outcome,
            string reason,
            string deviceId = "local",
            string deviceName = "This PC")
        {
            if (auditLog == null) return;
            try
            {
                auditLog.Append(new RemoteAuditEntry
                {
                    TimeUtc = clock(),
                    DeviceId = deviceId,
                    DeviceName = deviceName,
                    Verb = verb,
                    RiskClass = riskClass,
                    Tier = tier,
                    Outcome = outcome,
                    ExitCode = RemoteOutcomes.ExitCodeOf(outcome),
                    Reason = reason,
                    Origin = "external-control-ui",
                });
            }
            catch
            {
                // Audit write errors must not prevent local switch/revoke state changes from completing.
            }
        }

        private static List<EnrolledDeviceRecord> ResolveTargetDevices(RemoteBridgeConfig cfg, string targetId)
        {
            if (string.Equals(targetId, AllDevicesPickerId, StringComparison.Ordinal))
            {
                return cfg.Devices.Where(d => !d.Revoked).ToList();
            }
            EnrolledDeviceRecord? single = cfg.FindDevice(targetId);
            if (single == null || single.Revoked) return new List<EnrolledDeviceRecord>();
            return new List<EnrolledDeviceRecord> { single };
        }

        private static List<RemoteVerbSpec> GetRemoteVerbsForClass(string riskClass)
        {
            return RemoteCommandCatalog.All
                .Where(v => v.IsRemote && string.Equals(v.RiskClass, riskClass, StringComparison.Ordinal))
                .ToList();
        }

        private static List<RemoteVerbSpec> ResolveRowVerbs(string rowIdOrVerb)
        {
            string norm = RemoteCommandCatalog.NormalizeVerb(rowIdOrVerb);
            if (string.Equals(norm, BasicsRowId, StringComparison.Ordinal) ||
                string.Equals(norm, "row.row-basics", StringComparison.Ordinal))
            {
                return RemoteCommandCatalog.All
                    .Where(v => v.IsRemote && BasicsVerbNames.Contains(v.Name, StringComparer.Ordinal))
                    .ToList();
            }
            if (norm.StartsWith("row.", StringComparison.Ordinal))
            {
                norm = norm.Substring(4).Replace('-', ' ');
            }
            RemoteVerbSpec? single = RemoteCommandCatalog.Find(norm);
            if (single != null && single.IsRemote)
            {
                return new List<RemoteVerbSpec> { single };
            }
            return new List<RemoteVerbSpec>();
        }

        private static ExternalControlVerbRow BuildRowSnapshot(
            string rowId,
            string caption,
            string riskClass,
            List<RemoteVerbSpec> verbs,
            List<EnrolledDeviceRecord> targets)
        {
            bool isConfirmDevice = verbs.Count == 1 && verbs[0].Confirm == RemoteConfirmMode.Device;
            string token = string.Equals(rowId, BasicsRowId, StringComparison.Ordinal)
                ? BasicsRowId
                : rowId.Replace(' ', '-');

            bool isMixed = false;
            RemoteGrantLevel? firstLevel = null;
            foreach (EnrolledDeviceRecord dev in targets)
            {
                foreach (RemoteVerbSpec spec in verbs)
                {
                    RemoteGrantLevel lvl = RemotePermissionEvaluator.EffectiveGrant(dev, spec);
                    if (!firstLevel.HasValue) firstLevel = lvl;
                    else if (firstLevel.Value != lvl) { isMixed = true; break; }
                }
                if (isMixed) break;
            }

            RemoteGrantLevel effective = firstLevel ?? RemoteGrantLevel.None;
            string badge = isMixed ? DiffersLabel : (isConfirmDevice ? AsksHereLabel : "");

            return new ExternalControlVerbRow
            {
                RowId = rowId,
                AutomationId = "row." + token,
                CellIdPrefix = "cell." + token,
                Caption = caption,
                RiskClass = riskClass,
                Tier = verbs[0].Tier,
                ConfirmMode = isConfirmDevice ? RemoteConfirmMode.Device : RemoteConfirmMode.Grant,
                IsConfirmDevice = isConfirmDevice,
                EffectiveLevel = effective,
                IsMixed = isMixed,
                SelectedColumnId = isMixed ? "" : LevelToColumnId(effective),
                Badge = badge,
                Verbs = verbs.Select(v => v.Name).ToArray(),
            };
        }

        private static (string Key, string Label) ComputeDeviceSummary(RemoteBridgeConfig cfg, EnrolledDeviceRecord dev)
        {
            bool anyAboveNone = false;
            bool allNonSafeAlways = true;
            bool anyNonSafeAboveNone = false;
            bool allSafeAlways = true;

            foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
            {
                if (!spec.IsRemote) continue;
                RemoteGrantLevel lvl = RemotePermissionEvaluator.EffectiveGrant(cfg, dev, spec);
                if (lvl > RemoteGrantLevel.None) anyAboveNone = true;

                if (string.Equals(spec.RiskClass, "safe", StringComparison.Ordinal))
                {
                    if (lvl != RemoteGrantLevel.Always) allSafeAlways = false;
                }
                else if (spec.Tier == RemoteRiskTier.ReadOnly)
                {
                    if (lvl != RemoteGrantLevel.Always) allNonSafeAlways = false;
                    if (lvl > RemoteGrantLevel.None) anyNonSafeAboveNone = true;
                }
                else
                {
                    RemoteGrantLevel maxAllowed = spec.Confirm == RemoteConfirmMode.Device
                        ? RemoteGrantLevel.Ask
                        : RemoteGrantLevel.Always;
                    if (lvl < maxAllowed) allNonSafeAlways = false;
                    if (lvl > RemoteGrantLevel.None) anyNonSafeAboveNone = true;
                }
            }

            if (!anyAboveNone) return ("sum-none", "no access");
            if (allSafeAlways && !anyNonSafeAboveNone) return ("sum-safe", "safe only");
            if (allSafeAlways && allNonSafeAlways) return ("sum-all", "everything allowed");
            return ("sum-custom", "set by hand");
        }

        private static ExternalControlAuditRow FormatAuditRow(RemoteAuditEntry entry)
        {
            bool isUnverified = entry.Outcome == RemoteOutcome.SealedFailed;
            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(entry.Verb);
            string verbSummary = spec != null ? spec.Title : entry.Verb;
            string who = string.IsNullOrWhiteSpace(entry.DeviceName) ? entry.DeviceId : entry.DeviceName;
            if (isUnverified) who = who + " (unverified)";
            string outcomeWord = FormatOutcomeWord(entry.Outcome);
            string timeText = entry.TimeUtc == DateTimeOffset.MinValue
                ? "--:--:--"
                : entry.TimeUtc.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture);

            return new ExternalControlAuditRow
            {
                TimeUtc = entry.TimeUtc,
                DeviceId = entry.DeviceId,
                DeviceName = entry.DeviceName,
                Verb = entry.Verb,
                VerbSummary = verbSummary,
                RiskClass = entry.RiskClass,
                Tier = entry.Tier,
                Outcome = entry.Outcome,
                OutcomeWord = outcomeWord,
                Reason = entry.Reason,
                IsUnverified = isUnverified,
                FormattedLine = timeText + " " + who + " - " + verbSummary + ": " + outcomeWord,
            };
        }

        private static bool MatchesAuditFilter(ExternalControlAuditRow row, string text, string outcomeFilter)
        {
            if (!string.Equals(outcomeFilter, AllOutcomeFilter, StringComparison.Ordinal))
            {
                string rowOutcome = row.Outcome.ToString().ToLowerInvariant();
                if (!string.Equals(rowOutcome, outcomeFilter, StringComparison.Ordinal) &&
                    !string.Equals(row.OutcomeWord, outcomeFilter, StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
            }
            if (text.Length == 0) return true;
            return row.FormattedLine.Contains(text, StringComparison.OrdinalIgnoreCase) ||
                   row.Verb.Contains(text, StringComparison.OrdinalIgnoreCase) ||
                   row.DeviceId.Contains(text, StringComparison.OrdinalIgnoreCase) ||
                   row.Reason.Contains(text, StringComparison.OrdinalIgnoreCase);
        }

        private static string FormatArgsSummary(IReadOnlyDictionary<string, string> args)
        {
            if (args == null || args.Count == 0) return "";
            var parts = new List<string>(args.Count);
            foreach (KeyValuePair<string, string> pair in args)
            {
                parts.Add(pair.Key + "=" + pair.Value);
            }
            return string.Join(", ", parts);
        }

        private static string FormatFingerprintDisplay(string fp)
        {
            string clean = fp.Trim().ToLowerInvariant();
            if (clean.Length <= 16) return clean;
            var sb = new StringBuilder(clean.Length + clean.Length / 4);
            for (int i = 0; i < clean.Length; i++)
            {
                if (i > 0 && i % 4 == 0) sb.Append(':');
                sb.Append(clean[i]);
            }
            return sb.ToString();
        }

        private static string FormatFingerprintShort(string fp)
        {
            if (string.IsNullOrEmpty(fp)) return "";
            return fp.Length <= 12 ? fp : fp.Substring(0, 12);
        }

        private async Task<(ExternalControlActionResult Result, string CertFp, string SpkiFp)> EnsureCertificateAndSyncRuntimeAsync(
            RemoteBridgeConfig current,
            bool bindOrPortChanged,
            bool turnOnIfOff,
            CancellationToken ct)
        {
            string fp = CertSha256Fingerprint;
            string spki = SpkiSha256Fingerprint;
            bool certRotated = false;
            if (certManager != null)
            {
                try
                {
                    using (RemoteTlsCertificateInfo info = certManager.EnsureCertificate(current))
                    {
                        fp = info.CertSha256Fingerprint;
                        spki = info.SpkiSha256Fingerprint;
                        certRotated = info.Rotated;
                    }
                    lock (gate)
                    {
                        certSha256 = fp;
                        spkiSha256 = spki;
                    }
                }
                catch (Exception ex)
                {
                    string msg = "Could not load TLS certificate: " + ex.Message;
                    SetLastError(msg);
                    RefreshCore(raiseEvent: true);
                    return (ExternalControlActionResult.Fail("cert-error", msg), "", "");
                }
            }

            bool runtimeMismatch = runtime != null && runtime.IsListening &&
                (bindOrPortChanged || certRotated ||
                 (!string.IsNullOrEmpty(fp) && !string.IsNullOrEmpty(runtime.CertSha256Fingerprint) &&
                  !string.Equals(runtime.CertSha256Fingerprint, fp, StringComparison.OrdinalIgnoreCase)));

            if (turnOnIfOff && (!current.Enabled || (runtime != null && !runtime.IsListening)))
            {
                ExternalControlActionResult listenRes =
                    await SetListeningEnabledCoreAsync(true, clearPendingOneAct: false, ct).ConfigureAwait(false);
                if (!listenRes.Succeeded)
                {
                    return (listenRes, "", "");
                }
            }
            else if (runtimeMismatch && runtime != null)
            {
                try
                {
                    await runtime.StopAsync().ConfigureAwait(false);
                    RemoteBridgeStartResult restarted = await runtime.StartAsync(ct).ConfigureAwait(false);
                    if (!restarted.Started)
                    {
                        string msg = "Could not restart listener (" + restarted.Reason + ").";
                        SetLastError(msg);
                        RefreshCore(raiseEvent: true);
                        return (ExternalControlActionResult.Fail(restarted.Reason, msg), "", "");
                    }
                }
                catch (Exception ex)
                {
                    string msg = "Could not restart listener: " + ex.Message;
                    SetLastError(msg);
                    RefreshCore(raiseEvent: true);
                    return (ExternalControlActionResult.Fail("restart-failed", msg), "", "");
                }
            }

            if (runtime != null)
            {
                if (!string.IsNullOrEmpty(runtime.CertSha256Fingerprint)) fp = runtime.CertSha256Fingerprint;
                if (!string.IsNullOrEmpty(runtime.SpkiSha256Fingerprint)) spki = runtime.SpkiSha256Fingerprint;
            }

            return (ExternalControlActionResult.Ok(), fp, spki);
        }

        private string ResolveLanAddress()
        {
            try
            {
                return (lanAddressProvider() ?? "").Trim();
            }
            catch
            {
                return "";
            }
        }

        private static bool IsLoopbackBindAddress(string? bindAddress)
        {
            string trimmed = (bindAddress ?? "").Trim();
            return trimmed.Length == 0 ||
                   string.Equals(trimmed, RemoteBridgeConfig.DefaultBindAddress, StringComparison.Ordinal) ||
                   string.Equals(trimmed, "::1", StringComparison.Ordinal) ||
                   string.Equals(trimmed, "localhost", StringComparison.OrdinalIgnoreCase);
        }

        private static Dictionary<string, (DateTimeOffset EnrolledAtUtc, bool PersonalLinked)> SnapshotActiveDevices(RemoteBridgeConfig config)
        {
            var snapshot = new Dictionary<string, (DateTimeOffset, bool)>(StringComparer.Ordinal);
            foreach (EnrolledDeviceRecord dev in config.Devices)
            {
                if (dev.Revoked) continue;
                snapshot[dev.DeviceId] = (dev.EnrolledAtUtc, dev.PersonalLinked);
            }
            return snapshot;
        }

        private static bool HasPhoneLinkedSince(
            RemoteBridgeConfig config,
            Dictionary<string, (DateTimeOffset EnrolledAtUtc, bool PersonalLinked)> priorDevices)
        {
            foreach (EnrolledDeviceRecord dev in config.Devices)
            {
                if (dev.Revoked) continue;
                if (!priorDevices.TryGetValue(dev.DeviceId, out (DateTimeOffset EnrolledAtUtc, bool PersonalLinked) prior))
                {
                    return true;
                }
                if (dev.EnrolledAtUtc > prior.EnrolledAtUtc || (!prior.PersonalLinked && dev.PersonalLinked))
                {
                    return true;
                }
            }
            return false;
        }

        private static bool IsValidHostToken(string value, bool allowPercent)
        {
            if (value.Length == 0 || value.Length > 253) return false;
            foreach (char c in value)
            {
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                          c == '.' || c == '-' || c == ':' || (allowPercent && c == '%');
                if (!ok) return false;
            }
            return true;
        }
    }
}
