#nullable enable
// CANONR-1023 (child 6/6 of CANONR-0943): lifecycle coordinator owning the remote bridge stores,
// TLS certificate manager, pairing service, consent queue, stream hub/adapters, dispatcher, listener,
// and ExternalControlViewModel. Strictly OFF on fresh setup (invariant 11); stops listener cleanly
// on window/app shutdown. Pure .NET: zero WPF, zero direct socket APIs, zero process starts.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Observatory;

namespace PQShell.Modern.RemoteBridge
{
    public enum RemoteBridgeIndicatorState
    {
        Off,
        Listening,
        Connected,
        Offline,
    }

    public sealed class RemoteBridgeRuntimeOptions
    {
        public string? PortfolioRoot { get; set; }
        public string? InboxRoot { get; set; }
        public RemoteBridgeServerOptions? ServerOptions { get; set; }
        public RemoteStreamAdapterOptions? StreamAdapterOptions { get; set; }
        public RemoteDispatchOptions? DispatchOptions { get; set; }
        public IRemoteSessionLabHooks? SessionLabHooks { get; set; }
        public Func<DateTimeOffset>? Clock { get; set; }
        public IRemoteDataProtector? DataProtector { get; set; }
        public int MaxPendingConsents { get; set; } = RemoteConsentQueue.DefaultMaxPendingSlots;
        public TimeSpan ConsentTimeout { get; set; } = RemoteConsentQueue.DefaultTimeout;
    }

    public sealed class RemoteBridgeRuntime : IExternalControlBridgeRuntime, IDisposable
    {
        private readonly MutableRemoteHighRiskHooks _hooks;
        private readonly MutableRemoteSessionLabHooks _sessionLabHooks;
        private readonly Func<DateTimeOffset> _clock;
        private int _disposed;

        public RemoteBridgeRuntime(
            IPortfolioDataService? dataService = null,
            IWorkerObservatoryFeed? observatoryFeed = null,
            IRemoteHighRiskHooks? highRiskHooks = null,
            RemoteBridgeRuntimeOptions? options = null)
        {
            RemoteBridgeRuntimeOptions opts = options ?? new RemoteBridgeRuntimeOptions();
            _clock = opts.Clock ?? (() => DateTimeOffset.UtcNow);
            _hooks = new MutableRemoteHighRiskHooks(highRiskHooks);
            _sessionLabHooks = new MutableRemoteSessionLabHooks(opts.SessionLabHooks ?? opts.DispatchOptions?.SessionLabHooks);

            PortfolioRoot = ResolvePortfolioRoot(opts.PortfolioRoot, dataService?.PortfolioRoot);
            ConfigStore = new RemoteBridgeConfigStore(PortfolioRoot);
            CertificateManager = new RemoteTlsCertificateManager(PortfolioRoot, _clock, opts.DataProtector);
            PairingService = new RemotePairingService(ConfigStore, _clock);
            ReplayRing = new RemoteReplayRingStore(PortfolioRoot, _clock);
            AuditLog = new RemoteAuditLogStore(PortfolioRoot, _clock);
            DriveFallback = new RemoteDriveFallbackAdapter(opts.InboxRoot, _clock);
            ConsentQueue = new RemoteConsentQueue(opts.MaxPendingConsents, opts.ConsentTimeout, _clock, PairingService);
            StreamHub = new RemoteStreamHub();
            StreamAdapters = new RemoteStreamAdapters(StreamHub, observatoryFeed, opts.StreamAdapterOptions);

            RemoteDispatchOptions dispatchOpts = CopyDispatchOptions(opts.DispatchOptions);
            if (dispatchOpts.DriveFallback == null)
            {
                dispatchOpts.DriveFallback = DriveFallback;
            }
            if (dispatchOpts.HealthProvider == null)
            {
                dispatchOpts.HealthProvider = GetHealthStatus;
            }
            if (dispatchOpts.BuildTracker == null)
            {
                dispatchOpts.BuildTracker = StreamAdapters.Builds;
            }
            if (dispatchOpts.Clock == null)
            {
                dispatchOpts.Clock = _clock;
            }
            if (dispatchOpts.OnPortfolioMutatedAsync == null && dataService != null)
            {
                dispatchOpts.OnPortfolioMutatedAsync = async ct =>
                {
                    if (Volatile.Read(ref _disposed) != 0) return;
                    PortfolioSnapshot refreshed = await dataService.GetSnapshotAsync(10, ct).ConfigureAwait(false);
                    PublishPortfolioSnapshot(refreshed);
                    StreamAdapters.Portfolio.FlushNow();
                };
            }

            Dispatcher = new RemoteCommandDispatcher(
                ConfigStore,
                ReplayRing,
                AuditLog,
                ConsentQueue,
                dataService,
                observatoryFeed,
                StreamAdapters.Terminal,
                _hooks,
                dispatchOpts,
                _sessionLabHooks);

            Server = new RemoteBridgeServer(
                ConfigStore,
                CertificateManager,
                PairingService,
                StreamHub,
                AuditLog,
                ReplayRing,
                Dispatcher.CreateServerHandler(),
                DriveFallback,
                opts.ServerOptions,
                _clock);

            ViewModel = new ExternalControlViewModel(
                ConfigStore,
                CertificateManager,
                PairingService,
                ConsentQueue,
                AuditLog,
                DriveFallback,
                this,
                _clock);

            ViewModel.StateChanged += OnComponentStateChanged;
            PairingService.DeviceRevoked += OnDeviceRevoked;
            ConsentQueue.PendingChanged += OnConsentPendingChanged;
        }

        public event EventHandler? StatusChanged;

        public string PortfolioRoot { get; }
        public RemoteBridgeConfigStore ConfigStore { get; }
        public RemoteTlsCertificateManager CertificateManager { get; }
        public RemotePairingService PairingService { get; }
        public RemoteReplayRingStore ReplayRing { get; }
        public RemoteAuditLogStore AuditLog { get; }
        public RemoteDriveFallbackAdapter DriveFallback { get; }
        public RemoteConsentQueue ConsentQueue { get; }
        public RemoteStreamHub StreamHub { get; }
        public RemoteStreamAdapters StreamAdapters { get; }
        public RemoteCommandDispatcher Dispatcher { get; }
        public RemoteBridgeServer Server { get; }
        public ExternalControlViewModel ViewModel { get; }

        public bool IsEnabled { get { return ConfigStore.Load().Config.Enabled; } }
        public bool IsListening { get { return Server.IsListening; } }
        public int BoundPort { get { return Server.BoundPort; } }
        public int ActiveConnectionCount { get { return Server.ActiveConnectionCount; } }
        public int ActiveStreamCount { get { return Server.ActiveStreamCount; } }
        public string CertSha256Fingerprint { get { return Server.CertSha256Fingerprint; } }
        public string SpkiSha256Fingerprint { get { return Server.SpkiSha256Fingerprint; } }

        public void SetHighRiskHooks(IRemoteHighRiskHooks? hooks)
        {
            _hooks.SetInner(hooks);
        }

        public void SetSessionLabHooks(IRemoteSessionLabHooks? hooks)
        {
            _sessionLabHooks.SetInner(hooks);
        }

        public int GetDeviceStreamCount(string deviceId)
        {
            return StreamHub.GetDeviceSubscriberCount(deviceId);
        }

        public async Task<RemoteBridgeStartResult> StartAsync(CancellationToken ct = default)
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return new RemoteBridgeStartResult { Started = false, Reason = "runtime-disposed" };
            }

            RemoteBridgeStartResult result = await Server.StartAsync(ct).ConfigureAwait(false);
            RaiseStatusChanged();
            return result;
        }

        public Task<RemoteBridgeStartResult> StartIfEnabledAsync(CancellationToken ct = default)
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return Task.FromResult(new RemoteBridgeStartResult { Started = false, Reason = "runtime-disposed" });
            }

            RemoteBridgeConfig config = ConfigStore.Load().Config;
            if (!config.Enabled)
            {
                return Task.FromResult(new RemoteBridgeStartResult { Started = false, Reason = "listening-is-off" });
            }

            return StartAsync(ct);
        }

        public async Task StopAsync()
        {
            ConsentQueue.AbortAllForSwitchOff("listening-is-off");
            await Server.StopAsync().ConfigureAwait(false);
            RaiseStatusChanged();
        }

        public ExternalControlActionResult SetListeningFromSettings(bool enabled)
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return ExternalControlActionResult.Fail("runtime-disposed", "Remote bridge is shutting down.");
            }
            ExternalControlActionResult result = ViewModel.SetListeningEnabled(enabled);
            RaiseStatusChanged();
            return result;
        }

        public async Task<ExternalControlActionResult> SetListeningFromSettingsAsync(bool enabled, CancellationToken ct = default)
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return ExternalControlActionResult.Fail("runtime-disposed", "Remote bridge is shutting down.");
            }
            ExternalControlActionResult result = await ViewModel.SetListeningEnabledAsync(enabled, ct).ConfigureAwait(false);
            RaiseStatusChanged();
            return result;
        }

        public void PublishPortfolioSnapshot(PortfolioSnapshot snapshot)
        {
            if (Volatile.Read(ref _disposed) != 0 || snapshot == null)
            {
                return;
            }
            StreamAdapters.Portfolio.PublishPortfolioRefresh(snapshot);
        }

        public RemoteHealthStatus GetHealthStatus()
        {
            return new RemoteHealthStatus
            {
                Listening = Server.IsListening,
                BoundPort = Server.BoundPort,
                CertSha256Fingerprint = Server.CertSha256Fingerprint,
                SpkiSha256Fingerprint = Server.SpkiSha256Fingerprint,
                ActiveConnections = Server.ActiveConnectionCount,
                ActiveStreams = Server.ActiveStreamCount,
                ServerTimeUtc = _clock(),
                DriveOfflineQueueStatus = DriveFallback.GetStatus(),
            };
        }

        public RemoteBridgeIndicatorState GetIndicatorState()
        {
            if (Server.IsListening)
            {
                return Server.ActiveConnectionCount > 0
                    ? RemoteBridgeIndicatorState.Connected
                    : RemoteBridgeIndicatorState.Listening;
            }

            return IsEnabled
                ? RemoteBridgeIndicatorState.Offline
                : RemoteBridgeIndicatorState.Off;
        }

        public string FormatShellStatusBadge()
        {
            switch (GetIndicatorState())
            {
                case RemoteBridgeIndicatorState.Connected:
                    return Server.ActiveConnectionCount.ToString(CultureInfo.InvariantCulture) + " connected";
                case RemoteBridgeIndicatorState.Listening:
                    return "Listening";
                case RemoteBridgeIndicatorState.Offline:
                    return "Offline";
                default:
                    return "Off";
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            ViewModel.StateChanged -= OnComponentStateChanged;
            PairingService.DeviceRevoked -= OnDeviceRevoked;
            ConsentQueue.PendingChanged -= OnConsentPendingChanged;

            try { ConsentQueue.AbortAllForSwitchOff("bridge-shutdown"); } catch { }
            try { Server.StopAsync().GetAwaiter().GetResult(); } catch { }
            try { Server.Dispose(); } catch { }
            try { ViewModel.Dispose(); } catch { }
            try { StreamAdapters.Dispose(); } catch { }
            try { ConsentQueue.Dispose(); } catch { }
        }

        private void OnComponentStateChanged(object? sender, EventArgs e)
        {
            RaiseStatusChanged();
        }

        private void OnDeviceRevoked(object? sender, RemoteDeviceRevokedEventArgs e)
        {
            RaiseStatusChanged();
        }

        private void OnConsentPendingChanged(object? sender, RemoteConsentPendingChangedEventArgs e)
        {
            RaiseStatusChanged();
        }

        private void RaiseStatusChanged()
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return;
            }
            StatusChanged?.Invoke(this, EventArgs.Empty);
        }

        private static RemoteDispatchOptions CopyDispatchOptions(RemoteDispatchOptions? source)
        {
            var copy = new RemoteDispatchOptions();
            if (source == null)
            {
                return copy;
            }
            copy.ProductVersion = source.ProductVersion;
            copy.CliVersion = source.CliVersion;
            copy.HealthProvider = source.HealthProvider;
            copy.DriveFallback = source.DriveFallback;
            copy.TriageAndReader = source.TriageAndReader;
            copy.SessionLabHooks = source.SessionLabHooks;
            copy.AllowRawShellRemote = source.AllowRawShellRemote;
            copy.PortfolioRoot = source.PortfolioRoot;
            copy.Clock = source.Clock;
            copy.ConsentTimeoutOverride = source.ConsentTimeoutOverride;
            copy.BuildTracker = source.BuildTracker;
            copy.OnPortfolioMutatedAsync = source.OnPortfolioMutatedAsync;
            return copy;
        }

        private static string ResolvePortfolioRoot(string? explicitRoot, string? dataServiceRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitRoot))
            {
                return Path.GetFullPath(explicitRoot!);
            }
            if (!string.IsNullOrWhiteSpace(dataServiceRoot))
            {
                return Path.GetFullPath(dataServiceRoot!);
            }
            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot!);
            }
            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(userProfile, ".sza", "portfolio");
        }

        private sealed class MutableRemoteHighRiskHooks : IRemoteHighRiskHooks
        {
            private IRemoteHighRiskHooks _inner;

            public MutableRemoteHighRiskHooks(IRemoteHighRiskHooks? inner)
            {
                _inner = inner ?? NullRemoteHighRiskHooks.Instance;
            }

            public void SetInner(IRemoteHighRiskHooks? inner)
            {
                Volatile.Write(ref _inner, inner ?? NullRemoteHighRiskHooks.Instance);
            }

            private IRemoteHighRiskHooks Current { get { return Volatile.Read(ref _inner); } }

            public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
                => Current.ForceKillWorkerAsync(workerId, doubleConfirmation, ct);

            public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.LaunchSessionAsync(projectKey, args, ct);

            public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.RunBuildAsync(projectKey, args, ct);

            public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
                => Current.WakeStageAsync(stageName, ct);

            public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
                => Current.SleepStageAsync(stageName, ct);

            public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.RunScriptPresetAsync(presetName, args, ct);

            public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
                => Current.CaptureScreenshotAsync(target, ct);

            public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.SubmitVoiceTaskAsync(text, args, ct);

            public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default)
                => Current.DecideApprovalAsync(approvalId, decision, ct);

            public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default)
                => Current.AnswerQuizAsync(questionId, answer, ct);

            public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.DecideOwnerActionAsync(target, decision, args, ct);

            public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.DecideDeviceTestAsync(projectKey, ticketId, decision, args, ct);

            public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default)
                => Current.ShowReportAsync(reportName, ct);

            public Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default)
                => Current.ShowPageAsync(page, ct);

            public Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default)
                => Current.RequestQuitAsync(ct);
        }

        private sealed class MutableRemoteSessionLabHooks : IRemoteSessionLabHooks
        {
            private IRemoteSessionLabHooks _inner;

            public MutableRemoteSessionLabHooks(IRemoteSessionLabHooks? inner)
            {
                _inner = inner ?? NullRemoteSessionLabHooks.Instance;
            }

            public void SetInner(IRemoteSessionLabHooks? inner)
            {
                Volatile.Write(ref _inner, inner ?? NullRemoteSessionLabHooks.Instance);
            }

            private IRemoteSessionLabHooks Current { get { return Volatile.Read(ref _inner); } }

            public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default)
                => Current.ListSessionsAsync(projectKey, ct);

            public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default)
                => Current.AttachSessionAsync(sessionId, sinceSequence, ct);

            public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.SendSessionInputAsync(sessionId, text, key, args, ct);

            public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.StopSessionAsync(sessionId, mode, args, ct);

            public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default)
                => Current.ListSkillsAsync(projectKey, ct);

            public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default)
                => Current.ListScriptsAsync(projectKey, ct);

            public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
                => Current.RunSkillAsync(skillName, args, doubleConfirmation, ct);

            public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.ListLabAsync(args, ct);

            public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
                => Current.SetLabHoldAsync(target, holdOn, note, args, ct);

            public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
                => Current.RequiresDoubleConfirmation(skillName, args);
        }
    }
}
